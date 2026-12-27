import Foundation

/// Moves system-wide `/Library` items to the Trash and back. macOS asks for an admin password
/// each time. Every item is handled on its own, so one failure never hides what did move.
enum AdminMover {
    /// Runs a shell script and returns its exit code and output.
    typealias Runner = (String) -> (exitCode: Int32, output: String)

    static let askForPassword: Runner = { script in
        let escaped = script
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return ProcessRunner.run("/usr/bin/osascript", args: ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
    }

    /// The only folders items are taken from, and so the only ones Undo may write to as admin.
    static let systemFolders: Set<String> = [
        "Application Support", "Caches", "Preferences", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"
    ]

    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isSystemItem(_ path: String, library: String = "/Library") -> Bool {
        path.hasPrefix(library + "/")
    }

    // MARK: - To the Trash

    /// `preCommands` run first and their failures are ignored; used to stop launchd jobs
    /// before their plists are moved.
    static func moveToTrash(
        urls: [URL],
        preCommands: [String] = [],
        trash: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
        run: Runner = askForPassword
    ) -> (freed: Int64, moved: [TrashedItem], error: String?) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var planned: [(item: TrashedItem, size: Int64)] = []
        var script = preCommands.map { "\($0) >/dev/null 2>&1; " }.joined()

        for (idx, url) in urls.enumerated() where fm.fileExists(atPath: url.path) {
            var dest = trash.appendingPathComponent(url.lastPathComponent).path
            if fm.fileExists(atPath: dest) || planned.contains(where: { $0.item.trashed == dest }) {
                dest += "-\(stamp)-\(idx)"
            }
            let item = TrashedItem(original: url.path, trashed: dest, owners: owners(of: url))
            // The Trash belongs to the user, so hand items over or they can't be emptied.
            script += "if [ ! -e \(quote(dest)) ] && mv \(quote(url.path)) \(quote(dest)) 2>&1; "
                + "then echo; echo MOVED:\(planned.count); chown -R \(getuid()) \(quote(dest)) 2>&1; fi; "
            planned.append((item, FileScanner.directorySize(at: url)))
        }
        guard !planned.isEmpty else { return (0, [], nil) }

        // Always finish with 0: on any other exit macOS throws the output away.
        let result = run(script + "exit 0")
        guard result.exitCode == 0 else { return (0, [], message(result.output)) }

        let done = finished("MOVED", in: result.output)
        let moved = planned.indices.filter(done.contains).map { planned[$0] }
        let failed = planned.indices.filter { !done.contains($0) }.map { URL(fileURLWithPath: planned[$0].item.original).lastPathComponent }
        return (
            moved.reduce(0) { $0 + $1.size },
            moved.map { $0.item },
            failed.isEmpty ? nil : "Couldn't move \(failed.joined(separator: ", ")) to the Trash"
        )
    }

    // MARK: - Undo

    /// Puts items back with their original owners. launchd ignores a daemon that isn't owned by root.
    static func putBack(
        _ items: [TrashedItem],
        trash: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
        library: String = "/Library",
        run: Runner = askForPassword
    ) -> (restored: [TrashedItem], error: String?) {
        var script = ""
        for (idx, item) in items.enumerated() where canPutBack(item, trash: trash, library: library) {
            let src = quote(item.trashed), dst = quote(item.original)
            // Records from older versions have no owners; /Library belongs to root.
            let owners = item.owners ?? ["": "0:0"]
            script += "if [ ! -e \(dst) ] && [ ! -L \(dst) ] && mv \(src) \(dst) 2>&1; then echo; echo BACK:\(idx); "
            // Outer folders first, so nested exceptions are applied last.
            for (path, owner) in owners.sorted(by: { $0.key.count < $1.key.count }) {
                let target = path.isEmpty ? item.original : item.original + "/" + path
                script += "chown -Rh \(owner) \(quote(target)) 2>&1; "
            }
            script += "fi; "
        }
        guard !script.isEmpty else { return ([], nil) }

        let result = run(script + "exit 0")
        guard result.exitCode == 0 else { return ([], message(result.output)) }
        let done = finished("BACK", in: result.output)
        return (items.indices.filter(done.contains).map { items[$0] }, nil)
    }

    /// The history file can be edited by any app the user runs, and this moves files as admin,
    /// so accept only what `moveToTrash` could have written.
    static func canPutBack(_ item: TrashedItem, trash: URL, library: String) -> Bool {
        func plain(_ path: String) -> Bool {
            !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." }
        }
        let original = URL(fileURLWithPath: item.original)
        let trashed = URL(fileURLWithPath: item.trashed)
        guard plain(item.original), plain(item.trashed),
              trashed.deletingLastPathComponent().path == trash.path,
              systemFolders.contains(where: { original.deletingLastPathComponent().path == "\(library)/\($0)" }) else { return false }

        return (item.owners ?? [:]).allSatisfy { path, owner in
            let validOwner = owner.range(of: "^[0-9]+:[0-9]+$", options: .regularExpression) != nil
            // Don't let a link inside the item lead chown somewhere else.
            let parent = trashed.appendingPathComponent(path).deletingLastPathComponent()
            let staysInside = path.isEmpty
                || parent.resolvingSymlinksInPath().path == trashed.resolvingSymlinksInPath().path + parent.path.dropFirst(trashed.path.count)
            return validOwner && plain(path) && !path.hasPrefix("/") && staysInside
        }
    }

    /// Owner of the item (key "") and of anything inside whose owner differs from its folder's.
    static func owners(of url: URL) -> [String: String] {
        let fm = FileManager.default
        func owner(_ path: String) -> String? {
            guard let a = try? fm.attributesOfItem(atPath: path),
                  let uid = a[.ownerAccountID] as? NSNumber, let gid = a[.groupOwnerAccountID] as? NSNumber else { return nil }
            return "\(uid):\(gid)"
        }
        var result = ["": owner(url.path) ?? "0:0"]
        var folders = result
        guard let paths = fm.enumerator(atPath: url.path) else { return result }
        for case let path as String in paths {
            guard let own = owner(path.isEmpty ? url.path : url.path + "/" + path) else { continue }
            if own != folders[(path as NSString).deletingLastPathComponent] { result[path] = own }
            if paths.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { folders[path] = own }
            if result.count >= 500 { break } // keep the admin command to a sane length
        }
        return result
    }

    // MARK: - Helpers

    /// Reads "MARKER:3" lines. AppleScript turns line endings into \r, so accept any newline.
    private static func finished(_ marker: String, in output: String) -> Set<Int> {
        Set(output.split(whereSeparator: \.isNewline).compactMap {
            $0.hasPrefix(marker + ":") ? Int($0.dropFirst(marker.count + 1)) : nil
        })
    }

    private static func message(_ output: String) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.contains("-128") ? "Admin authorization cancelled." : text
    }
}
