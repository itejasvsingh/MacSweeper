import Foundation
import AppKit
import CoreServices

final class AppUninstaller {
    static let fm = FileManager.default
    static let protectedVendors: Set<String> = [
        "google", "microsoft", "adobe", "apple", "mozilla", "jetbrains", "oracle", "meta", "zoom"
    ]

    static func scanInstalledApps(
        appDirs: [URL] = defaultAppDirs, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [InstalledApp] {
        let installedIds = installedApps(in: appDirs).map { $0.bundleId }
        let runningIds = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        var apps: [InstalledApp] = []

        for dir in appDirs {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "app" {
                let bundle = Bundle(url: url)
                let bundleId = bundle?.bundleIdentifier ?? ""
                if bundleId.hasPrefix("com.apple.") { continue }

                let name = url.deletingPathExtension().lastPathComponent
                let appSize = FileScanner.directorySize(at: url)
                let related = excludingOtherApps(
                    findRelatedFiles(appName: name, bundleId: bundleId, home: home),
                    bundleId: bundleId, installedIds: installedIds
                )
                let isRunning = !bundleId.isEmpty && runningIds.contains(bundleId)

                apps.append(InstalledApp(
                    name: name,
                    bundleId: bundleId,
                    appURL: url,
                    appSize: appSize,
                    relatedFiles: related,
                    isRunning: isRunning,
                    lastUsed: lastUsedDate(for: url)
                ))
            }
        }
        return apps.sorted { $0.totalSize > $1.totalSize }
    }

    /// Spotlight's "Last opened" date for an app bundle.
    static func lastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static func findRelatedFiles(
        appName: String, bundleId: String, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [RelatedFile] {
        let userLib = home.appendingPathComponent("Library")
        let sysLib = URL(fileURLWithPath: "/Library")

        let searchLocations: [(String, URL, Bool)] = [
            ("~/Library/Application Support", userLib.appendingPathComponent("Application Support"), false),
            ("~/Library/Application Scripts", userLib.appendingPathComponent("Application Scripts"), false),
            ("~/Library/Containers", userLib.appendingPathComponent("Containers"), false),
            ("~/Library/Group Containers", userLib.appendingPathComponent("Group Containers"), false),
            ("~/Library/Caches", userLib.appendingPathComponent("Caches"), false),
            ("~/Library/HTTPStorages", userLib.appendingPathComponent("HTTPStorages"), false),
            ("~/Library/WebKit", userLib.appendingPathComponent("WebKit"), false),
            ("~/Library/Logs", userLib.appendingPathComponent("Logs"), false),
            ("~/Library/Cookies", userLib.appendingPathComponent("Cookies"), false),
            ("~/Library/Preferences", userLib.appendingPathComponent("Preferences"), false),
            ("~/Library/Preferences/ByHost", userLib.appendingPathComponent("Preferences/ByHost"), false),
            ("~/Library/Saved State", userLib.appendingPathComponent("Saved Application State"), false),
            ("~/Library/LaunchAgents", userLib.appendingPathComponent("LaunchAgents"), false),
            ("/Library/Application Support", sysLib.appendingPathComponent("Application Support"), true),
            ("/Library/Caches", sysLib.appendingPathComponent("Caches"), true),
            ("/Library/Preferences", sysLib.appendingPathComponent("Preferences"), true),
            ("/Library/LaunchAgents", sysLib.appendingPathComponent("LaunchAgents"), true),
            ("/Library/LaunchDaemons", sysLib.appendingPathComponent("LaunchDaemons"), true),
            ("/Library/PrivilegedHelperTools", sysLib.appendingPathComponent("PrivilegedHelperTools"), true)
        ]

        let lowerBundle = bundleId.lowercased()
        let lowerName = appName.lowercased()
        let allowNameMatch = lowerName.count >= 4 && !protectedVendors.contains(lowerName)
        var found: [RelatedFile] = []

        for (label, dir, isSystem) in searchLocations {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                let itemName = item.lastPathComponent.lowercased()
                if itemName.hasPrefix("com.apple.") { continue }

                let matchesBundle = !lowerBundle.isEmpty && (
                    itemName == lowerBundle
                        || itemName.hasPrefix(lowerBundle + ".")
                        || itemName.hasPrefix(lowerBundle + "-")
                        || itemName == "group.\(lowerBundle)"
                        || itemName.hasPrefix("group.\(lowerBundle).")
                )
                let matchesName = allowNameMatch && (itemName == lowerName || itemName == "\(lowerName).plist")

                if matchesBundle || matchesName {
                    let size = FileScanner.directorySize(at: item)
                    found.append(RelatedFile(url: item, location: label, size: size, isSelected: !isSystem, isSystemWide: isSystem))
                }
            }
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Another copy of an app that is still installed, ignoring copies in the Trash. Updaters
    /// often trash the old version, and its data then still belongs to the new one.
    static func installedCopy(
        appName: String,
        bundleId: String,
        appDirs: [URL] = defaultAppDirs,
        lookup: (String) -> [URL] = { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
    ) -> URL? {
        let id = bundleId.lowercased(), name = appName.lowercased()
        if let match = installedApps(in: appDirs).first(where: { (!id.isEmpty && $0.bundleId == id) || $0.name == name }) {
            return match.url
        }
        guard !id.isEmpty else { return nil }
        return lookup(bundleId).first {
            !$0.pathComponents.contains(".Trash") && !$0.pathComponents.contains(".Trashes") && fm.fileExists(atPath: $0.path)
        }
    }

    static var defaultAppDirs: [URL] {
        [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    /// Names and bundle IDs are lowercased.
    static func installedApps(in dirs: [URL]) -> [(url: URL, name: String, bundleId: String)] {
        dirs.flatMap { dir -> [(url: URL, name: String, bundleId: String)] in
            guard let items = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
            return items.compactMap { $0 as? URL }.filter { $0.pathExtension == "app" }.map {
                ($0, $0.deletingPathExtension().lastPathComponent.lowercased(), Bundle(url: $0)?.bundleIdentifier?.lowercased() ?? "")
            }
        }
    }

    /// Drops files that belong to a different installed app whose ID starts the same way,
    /// such as com.example.app.beta when com.example.app is removed. `installedIds` are lowercased.
    static func excludingOtherApps(_ files: [RelatedFile], bundleId: String, installedIds: [String]) -> [RelatedFile] {
        let id = bundleId.lowercased()
        guard !id.isEmpty else { return files }
        let others = installedIds.filter { $0.hasPrefix(id + ".") || $0.hasPrefix(id + "-") }
        return files.filter { file in
            let name = file.url.lastPathComponent.lowercased()
            return !others.contains { other in
                [other, "group." + other].contains { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "-") }
            }
        }
    }

    /// Unregisters the app from Launch Services (so Finder stops associating file
    /// types and icons with it) and removes any pinned icon from the macOS Dock.
    static func cleanupSystemIntegration(appName: String, bundleId: String, appPaths: [String]) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if fm.fileExists(atPath: lsregister) {
            for path in Set(appPaths) where !path.isEmpty {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: lsregister)
                p.arguments = ["-u", path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            // Garbage-collect any remaining stale entries (e.g. unmounted DMGs or nested helpers).
            let gc = Process()
            gc.executableURL = URL(fileURLWithPath: lsregister)
            gc.arguments = ["-gc"]
            gc.standardOutput = FileHandle.nullDevice
            gc.standardError = FileHandle.nullDevice
            try? gc.run()
            gc.waitUntilExit()
        }

        removeFromDock(appName: appName, bundleId: bundleId, appPaths: appPaths)

        // Restart Finder so cached file-type icons (e.g. .mkv) refresh immediately.
        let killFinder = Process()
        killFinder.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killFinder.arguments = ["Finder"]
        killFinder.standardOutput = FileHandle.nullDevice
        killFinder.standardError = FileHandle.nullDevice
        try? killFinder.run()
        killFinder.waitUntilExit()
    }

    private static func removeFromDock(appName: String, bundleId: String, appPaths: [String]) {
        let dockDomain = "com.apple.dock" as CFString
        let key = "persistent-apps" as CFString
        guard let existing = CFPreferencesCopyAppValue(key, dockDomain) as? [[String: Any]] else { return }

        let lowerBundle = bundleId.lowercased()
        let appSuffix = "/\(appName.lowercased()).app"
        let lowerPaths = Set(appPaths.map { $0.lowercased() })

        let filtered = existing.filter { item in
            guard let tileData = item["tile-data"] as? [String: Any] else { return true }
            if !lowerBundle.isEmpty,
               let tileBundle = (tileData["bundle-identifier"] as? String)?.lowercased(),
               tileBundle == lowerBundle {
                return false
            }
            if let fileData = tileData["file-data"] as? [String: Any],
               let rawURL = fileData["_CFURLString"] as? String {
                let decoded = (URL(string: rawURL)?.path ?? rawURL).lowercased()
                let trimmed = decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
                if lowerPaths.contains(trimmed) || trimmed.hasSuffix(appSuffix) {
                    return false
                }
            }
            return true
        }

        guard filtered.count != existing.count else { return }
        CFPreferencesSetAppValue(key, filtered as CFPropertyList, dockDomain)
        CFPreferencesAppSynchronize(dockDomain)

        let killDock = Process()
        killDock.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killDock.arguments = ["Dock"]
        killDock.standardOutput = FileHandle.nullDevice
        killDock.standardError = FileHandle.nullDevice
        try? killDock.run()
        killDock.waitUntilExit()
    }

    static func scanOrphans(installedApps: [InstalledApp]) -> [OrphanFolder] {
        var installedBundles = Set(installedApps.map { $0.bundleId.lowercased() }.filter { !$0.isEmpty })
        var installedNames = Set(installedApps.map { $0.name.lowercased() })

        // Include apps on external drives or outside /Applications so live apps aren't flagged.
        let spotlight = ProcessRunner.run("/usr/bin/mdfind", args: ["kMDItemContentType == 'com.apple.application-bundle'"], mergeStderr: false)
        if spotlight.exitCode == 0 {
            for line in spotlight.output.split(separator: "\n") {
                let path = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty, !path.contains("/.Trash/") else { continue }
                let appURL = URL(fileURLWithPath: path)
                installedNames.insert(appURL.deletingPathExtension().lastPathComponent.lowercased())
                if let bid = Bundle(url: appURL)?.bundleIdentifier?.lowercased(), !bid.isEmpty {
                    installedBundles.insert(bid)
                }
            }
        }

        let containersDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers")
        let trashDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path

        guard let items = try? fm.contentsOfDirectory(at: containersDir, includingPropertiesForKeys: nil) else {
            return []
        }

        var orphans: [OrphanFolder] = []
        let minSize: Int64 = 10 * 1024 * 1024 // 10 MB threshold

        for item in items {
            let folderName = item.lastPathComponent
            let lower = folderName.lowercased()
            if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") { continue }

            // ~/Library/Containers uses symlinks; resolve the real path and skip
            // anything that has already been moved to the Trash (the symlink is
            // gone or its target now lives inside ~/.Trash).
            let resolved = item.resolvingSymlinksInPath()
            if !fm.fileExists(atPath: item.path) { continue }
            if resolved.path.hasPrefix(trashDir) { continue }

            let isInstalled = installedBundles.contains(where: { lower.contains($0) || $0.contains(lower) })
                || installedNames.contains(where: { $0.count >= 4 && lower.contains($0) })

            if !isInstalled {
                let size = FileScanner.directorySize(at: item)
                if size >= minSize {
                    orphans.append(OrphanFolder(name: folderName, url: item, location: "Containers", size: size))
                }
            }
        }
        return orphans.sorted { $0.size > $1.size }
    }
}
