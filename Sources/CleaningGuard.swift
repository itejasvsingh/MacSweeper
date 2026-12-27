import AppKit
import Foundation

/// Keeps "clean this folder" from reaching data that isn't really a cache, and spots
/// open apps that are using the folders about to be cleaned.
enum CleaningGuard {
    // MARK: Paths

    /// Data that tools keep inside ~/Library/Caches but can't rebuild:
    /// - JetBrains IDEs and Android Studio store Local History (edit history) there.
    /// - Poetry stores whole virtual environments there by default.
    static func protectedPaths(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let caches = home.appendingPathComponent("Library/Caches")
        var paths = [
            caches.appendingPathComponent("JetBrains"),
            caches.appendingPathComponent("pypoetry/virtualenvs")
        ]
        // Folder names carry the version, e.g. Google/AndroidStudio2025.1 (older: AndroidStudio4.0).
        for parent in [caches.appendingPathComponent("Google"), caches] {
            let children = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            paths += children.filter { $0.lastPathComponent.lowercased().hasPrefix("androidstudio") }
        }
        return paths
    }

    /// Folders belonging to targets that were not chosen. Some targets sit inside others
    /// (Caches/Homebrew is inside Caches), so cleaning the outer one must skip these.
    static func unchosenPaths(chosen: [CleanupTarget], all: [CleanupTarget] = FileScanner.buildDefaultTargets()) -> [URL] {
        let chosenNames = Set(chosen.map { $0.name })
        let chosenPaths = chosen.flatMap { $0.paths }
        // An unchosen folder that surrounds a chosen one (Caches around Caches/Homebrew)
        // must not count, or the chosen one would be skipped too.
        return all.filter { !chosenNames.contains($0.name) }
            .flatMap { $0.paths }
            .filter { outer in !chosenPaths.contains { contains(outer, $0) } }
    }

    /// True if both are the same item or `inner` is somewhere inside `outer`.
    /// Ignores case because macOS volumes normally do.
    static func contains(_ outer: URL, _ inner: URL) -> Bool {
        let o = outer.standardizedFileURL.path.lowercased()
        let i = inner.standardizedFileURL.path.lowercased()
        return o == i || i.hasPrefix(o + "/")
    }

    // MARK: Running apps

    struct RunningApp {
        let name: String
        let bundleId: String
    }

    /// Folders (relative to ~/Library) of apps that don't simply use Caches/<bundle id>.
    private static let knownFolders: [(bundleId: String, folders: [String])] = [
        ("com.google.Chrome", ["Caches/Google/Chrome", "Application Support/Google/Chrome"]),
        ("org.mozilla.firefox", ["Caches/Firefox"]),
        ("com.microsoft.edgemac", ["Caches/Microsoft Edge"]),
        ("com.brave.Browser", ["Caches/BraveSoftware/Brave-Browser"]),
        ("com.apple.Safari", ["Containers/com.apple.Safari/Data/Library/Caches"]),
        ("com.apple.dt.Xcode", ["Developer/Xcode"]),
        ("com.apple.iphonesimulator", ["Developer/CoreSimulator"]),
        ("com.microsoft.VSCode", ["Application Support/Code"]),
        ("com.anthropic.claudefordesktop", ["Application Support/Claude"]),
        ("com.utmapp.UTM", ["Containers/com.utmapp.UTM"]),
        ("net.whatsapp.WhatsApp", ["Group Containers/group.net.whatsapp.WhatsApp.shared"]),
        ("ru.keepcoder.Telegram", ["Group Containers/6N38VWS5BX.ru.keepcoder.Telegram"])
    ]

    static func currentlyRunning() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let id = app.bundleIdentifier, id != "com.apple.finder" else { return nil }
            return RunningApp(name: app.localizedName ?? id, bundleId: id)
        }
    }

    static func isGradleRunning() -> Bool {
        ProcessRunner.run("/usr/bin/pgrep", args: ["-f", "GradleDaemon"], mergeStderr: false).exitCode == 0
    }

    /// Names of open apps whose folders overlap the ones about to be cleaned.
    static func openApps(
        using paths: [URL],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        running: [RunningApp] = currentlyRunning(),
        gradleRunning: () -> Bool = isGradleRunning
    ) -> [String] {
        let library = home.appendingPathComponent("Library")
        func overlaps(_ folder: URL) -> Bool {
            FileManager.default.fileExists(atPath: folder.path)
                && paths.contains { contains($0, folder) || contains(folder, $0) }
        }

        var names = Set<String>()
        for app in running {
            let known = knownFolders.first { $0.bundleId == app.bundleId }?.folders ?? []
            let folders = known + ["Caches/\(app.bundleId)"]
            if folders.contains(where: { overlaps(library.appendingPathComponent($0)) }) {
                names.insert(app.name)
            }
        }
        if overlaps(home.appendingPathComponent(".gradle/caches")), gradleRunning() {
            names.insert("Gradle (background build process)")
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Text to put in a confirmation, or nil if nothing relevant is open.
    static func warning(for apps: [String]) -> String? {
        guard !apps.isEmpty else { return nil }
        let shown = apps.prefix(5).joined(separator: ", ")
        let extra = apps.count > 5 ? " and \(apps.count - 5) more" : ""
        return "Still running: \(shown)\(extra). Quit first, or they may misbehave until restarted."
    }
}
