import XCTest
@testable import MacSweeper

/// Everything here happens inside a temporary folder. Nothing touches the real home folder,
/// Trash, /Library or cleaning history, and nothing asks for a password.
class SandboxedTestCase: XCTestCase {
    let fm = FileManager.default
    var root: URL!
    var trash: URL { root.appendingPathComponent("home/.Trash") }
    var library: URL { root.appendingPathComponent("Library") }
    var me: String { "\(getuid()):\(getgid())" }

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacSweeperTests-\(UUID().uuidString)")
        for dir in [trash, library.appendingPathComponent("LaunchDaemons"), library.appendingPathComponent("Application Support")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    @discardableResult
    func write(_ path: String, _ text: String = "data") throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func makeApp(_ path: String, id: String) throws {
        try write(path + "/Contents/Info.plist",
                  "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>")
    }

    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    /// Runs the real script without admin rights, returning \r line endings like AppleScript does.
    let shell: AdminMover.Runner = { script in
        let r = ProcessRunner.run("/bin/sh", args: ["-c", script])
        return (r.exitCode, r.output.replacingOccurrences(of: "\n", with: "\r"))
    }
}

final class AdminMoverTests: SandboxedTestCase {
    func testOneFailureStillReportsWhatMoved() throws {
        let first = try write("Library/LaunchDaemons/a.plist")
        let locked = try write("Library/Application Support/locked/b's file")
        let last = try write("Library/LaunchDaemons/c.plist")
        let lockedDir = locked.deletingLastPathComponent().path
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir) }

        let r = AdminMover.moveToTrash(urls: [first, locked, last], preCommands: ["false"], trash: trash, run: shell)

        XCTAssertEqual(r.moved.map(\.original), [first.path, last.path])
        XCTAssertTrue(r.moved.allSatisfy { fm.fileExists(atPath: $0.trashed) })
        XCTAssertTrue(exists(locked))
        XCTAssertEqual(r.error, "Couldn't move b's file to the Trash")
        XCTAssertGreaterThan(r.freed, 0)
    }

    func testSameNamesDoNotOverwriteEachOther() throws {
        try write("home/.Trash/x.plist", "already there")
        let a = try write("Library/LaunchDaemons/x.plist", "one")
        let b = try write("Library/Application Support/x.plist", "two")
        let r = AdminMover.moveToTrash(urls: [a, b], trash: trash, run: shell)
        XCTAssertNil(r.error)
        XCTAssertEqual(try r.moved.map { try String(contentsOfFile: $0.trashed) }, ["one", "two"])
        XCTAssertEqual(try String(contentsOf: trash.appendingPathComponent("x.plist")), "already there")
    }

    func testCancelledPasswordMovesNothing() throws {
        let a = try write("Library/LaunchDaemons/a.plist")
        let r = AdminMover.moveToTrash(urls: [a], trash: trash) { _ in (1, "execution error: User canceled. (-128)\n") }
        XCTAssertTrue(r.moved.isEmpty)
        XCTAssertEqual(r.error, "Admin authorization cancelled.")
        XCTAssertTrue(exists(a))
    }

    func testPutBackRestoresOwners() {
        let item = TrashedItem(original: "\(library.path)/LaunchDaemons/a", trashed: trash.appendingPathComponent("a").path,
                               owners: ["": "0:0", "sub": "501:20"])
        let old = TrashedItem(original: "\(library.path)/LaunchDaemons/b", trashed: trash.appendingPathComponent("b").path)
        var script = ""
        _ = AdminMover.putBack([item, old], trash: trash, library: library.path) { script = $0; return (0, "") }
        let top = script.range(of: "chown -Rh 0:0 '\(item.original)'")
        let sub = script.range(of: "chown -Rh 501:20 '\(item.original)/sub'")
        XCTAssertNotNil(top); XCTAssertNotNil(sub)
        if let top, let sub { XCTAssertTrue(top.lowerBound < sub.lowerBound) }
        XCTAssertTrue(script.contains("chown -Rh 0:0 '\(old.original)'"), "older records go back to root")
    }

    func testOwnersOnlyListsDifferences() throws {
        let f = try write("Library/Application Support/Vendor/sub/file")
        let vendor = f.deletingLastPathComponent().deletingLastPathComponent()
        let owners = AdminMover.owners(of: vendor)
        XCTAssertEqual(Array(owners.keys), [""])
        XCTAssertTrue(owners[""]!.hasPrefix("\(getuid()):"))
    }

    func testPutBackRefusesAnythingItCouldNotHaveMoved() throws {
        let good = "\(library.path)/LaunchDaemons/a", src = try write("home/.Trash/a").path
        try fm.createDirectory(at: trash.appendingPathComponent("d"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: trash.appendingPathComponent("d/link"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        func allowed(_ o: String, _ t: String, _ owners: [String: String]? = nil) -> Bool {
            AdminMover.canPutBack(TrashedItem(original: o, trashed: t, owners: owners), trash: trash, library: library.path)
        }
        XCTAssertTrue(allowed(good, src, ["": "0:0", "x/y": "501:20"]))
        XCTAssertFalse(allowed("/etc/sudoers", src))
        XCTAssertFalse(allowed("\(library.path)/LaunchDaemons/../../etc/a", src))
        XCTAssertFalse(allowed("\(library.path)/Other/a", src))
        XCTAssertFalse(allowed("\(library.path)/LaunchDaemons/deep/a", src))
        XCTAssertFalse(allowed(good, "/tmp/a"))
        XCTAssertFalse(allowed(good, trash.path + "/../a"))
        XCTAssertFalse(allowed(good, src, ["": "0:0; rm -rf /"]))
        XCTAssertFalse(allowed(good, src, ["../../x": "0:0"]))
        XCTAssertFalse(allowed(good, trash.appendingPathComponent("d").path, ["link/passwd": "501:20"]))
    }
}

final class HistoryTests: SandboxedTestCase {
    func manager(_ run: @escaping AdminMover.Runner) -> HistoryManager {
        HistoryManager(fileURL: root.appendingPathComponent("history.json"), trash: trash, library: library.path, runAsAdmin: run)
    }

    func testSystemItemRoundTrip() throws {
        let daemon = try write("Library/LaunchDaemons/a.plist", "plist")
        let nested = try write("Library/Application Support/Vendor/it's/file")
        let vendor = nested.deletingLastPathComponent().deletingLastPathComponent()
        let r = AdminMover.moveToTrash(urls: [daemon, vendor], trash: trash, run: shell)
        XCTAssertFalse(exists(daemon) || exists(vendor))
        manager(shell).add(title: "t", bytes: r.freed, items: r.moved)

        // A second manager reads the saved file, like the app does after a relaunch.
        let history = manager(shell)
        let result = history.restore(history.records()[0].id)
        XCTAssertEqual(result.restored, 2)
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(try String(contentsOf: daemon), "plist")
        XCTAssertTrue(exists(nested))
        XCTAssertTrue(history.records().isEmpty)
    }

    func testCancelledUndoKeepsSystemItemsForLater() throws {
        let daemon = try write("Library/LaunchDaemons/a.plist")
        let mine = try write("home/file")
        let moved = AdminMover.moveToTrash(urls: [daemon, mine], trash: trash, run: shell).moved
        let history = manager { _ in (1, "User canceled. (-128)") }
        history.add(title: "t", bytes: 1, items: moved)
        let result = history.restore(history.records()[0].id)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(result.failed, ["a.plist: Admin authorization cancelled."])
        XCTAssertTrue(exists(mine))
        XCTAssertEqual(history.records().first?.items.map(\.original), [daemon.path])
    }

    func testClearingHistoryDuringPasswordPromptDoesNotHang() throws {
        let daemon = try write("Library/LaunchDaemons/a.plist")
        let moved = AdminMover.moveToTrash(urls: [daemon], trash: trash, run: shell).moved
        var history: HistoryManager!
        let cleared = expectation(description: "cleared while the prompt is open")
        history = manager { [shell] script in
            DispatchQueue.global().async { history.clear(); cleared.fulfill() }
            _ = XCTWaiter.wait(for: [cleared], timeout: 5)
            return shell(script)
        }
        history.add(title: "t", bytes: 1, items: moved)
        XCTAssertEqual(history.restore(history.records()[0].id).restored, 1)
        XCTAssertTrue(history.records().isEmpty)
    }

    func testOldHistoryFilesStillLoad() throws {
        let id = UUID()
        try write("history.json", """
        [{"id":"\(id.uuidString)","date":"2026-12-01T10:00:00Z","title":"Old","bytes":5,"items":[{"original":"/a","trashed":"/b"}]}]
        """)
        let records = manager(shell).records()
        XCTAssertEqual(records.map(\.id), [id])
        XCTAssertNil(records.first?.items.first?.owners)
    }
}

final class SmartDeleteTests: SandboxedTestCase {
    var home: URL { root.appendingPathComponent("home") }
    var apps: URL { root.appendingPathComponent("Applications") }
    let id = "com.macsweepertests.decoy"

    func prompt(name: String = "DecoyZed") -> SmartDeletePrompt? {
        TrashWatcher.prompt(appName: name, bundleId: id, home: home, appDirs: [apps])
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try write("home/Library/Application Support/\(id)/user.db")
    }

    func testOffersLeftoversOfAnAppThatIsGone() {
        XCTAssertEqual(prompt()?.relatedFiles.map { $0.url.lastPathComponent }, [id])
    }

    func testNoOfferWhileTheAppIsInstalled() throws {
        try makeApp("Applications/Folder/Renamed.app", id: id)
        XCTAssertNil(prompt(), "same bundle ID under another name")
    }

    func testNoOfferWhenSameNameIsInstalled() throws {
        try makeApp("Applications/DecoyZed.app", id: "com.macsweepertests.newid")
        XCTAssertNil(prompt())
    }

    func testLeavesOtherAppsWithLongerIDsAlone() throws {
        try write("home/Library/Application Support/\(id).beta/user.db")
        try write("home/Library/Application Support/\(id).helper/cache")
        try makeApp("Applications/Decoy Beta.app", id: id + ".beta")
        XCTAssertEqual(Set(prompt()?.relatedFiles.map { $0.url.lastPathComponent } ?? []), [id, id + ".helper"])
    }

    func testUninstallerLeavesOtherAppsWithLongerIDsAlone() throws {
        try write("home/Library/Application Support/\(id).beta/user.db")
        try write("home/Library/Preferences/\(id).beta.plist")
        try write("home/Library/Preferences/\(id).plist")
        try makeApp("Applications/Decoy.app", id: id)
        try makeApp("Applications/Decoy Beta.app", id: id + ".beta")
        let found = AppUninstaller.scanInstalledApps(appDirs: [apps], home: home)
        func files(_ bundleId: String) -> Set<String> {
            Set(found.first { $0.bundleId == bundleId }?.relatedFiles.map { $0.url.lastPathComponent } ?? [])
        }
        XCTAssertEqual(files(id), [id, id + ".plist"])
        XCTAssertEqual(files(id + ".beta"), [id + ".beta", id + ".beta.plist"])
    }

    func testCopiesInTheTrashDoNotCount() throws {
        try makeApp("home/.Trash/DecoyZed.app", id: id)
        try makeApp("Elsewhere/DecoyZed.app", id: id)
        let trashed = trash.appendingPathComponent("DecoyZed.app"), other = root.appendingPathComponent("Elsewhere/DecoyZed.app")
        func find(_ found: [URL]) -> URL? {
            AppUninstaller.installedCopy(appName: "DecoyZed", bundleId: id, appDirs: [apps], lookup: { _ in found })
        }
        XCTAssertNil(find([trashed]))
        XCTAssertNil(find([root.appendingPathComponent("Gone.app")]))
        XCTAssertEqual(find([trashed, other]), other)
    }
}

final class ProcessQuitterTests: XCTestCase {
    func testBackgroundProcessIsNotTreatedAsAnApp() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        XCTAssertNil(ProcessQuitter.app(for: p.processIdentifier))
        XCTAssertEqual(ProcessQuitter.quit(pid: p.processIdentifier, force: false), .stopped)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, SIGTERM)
    }
}
