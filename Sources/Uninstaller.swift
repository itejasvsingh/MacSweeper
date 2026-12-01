import Foundation
import AppKit
import CoreServices

final class AppUninstaller {
    static let fm = FileManager.default
    static let protectedVendors: Set<String> = [
        "google", "microsoft", "adobe", "apple", "mozilla", "jetbrains", "oracle", "meta", "zoom"
    ]

    static func scanInstalledApps() -> [InstalledApp] {
        let appDirs = [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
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
                let related = findRelatedFiles(appName: name, bundleId: bundleId)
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

    static func findRelatedFiles(appName: String, bundleId: String) -> [RelatedFile] {
        let userLib = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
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

    /// `preCommands` run first (as root) and their failures are ignored — used to
    /// unload launchd jobs before their plists are moved.
    static func removeSystemWideItems(urls: [URL], preCommands: [String] = []) -> (freed: Int64, moved: [TrashedItem], error: String?) {
        guard !urls.isEmpty else { return (0, [], nil) }

        let trashDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        let stamp = Int(Date().timeIntervalSince1970)
        let owner = shellEscape(NSUserName())
        var totalSize: Int64 = 0
        var shellCommands: [String] = []
        var plannedMoves: [TrashedItem] = []
        let prefix = preCommands.map { "\($0) >/dev/null 2>&1; " }.joined()

        for (idx, url) in urls.enumerated() {
            guard fm.fileExists(atPath: url.path) else { continue }
            totalSize += FileScanner.directorySize(at: url)
            let src = shellEscape(url.path)
            let base = url.lastPathComponent
            let plainPath = "\(trashDir)/\(base)"
            let uniquePath = "\(trashDir)/\(base)-\(stamp)-\(idx)"
            let useUnique = fm.fileExists(atPath: plainPath)
                || plannedMoves.contains(where: { $0.trashed == plainPath })
            let destPath = useUnique ? uniquePath : plainPath
            let dest = shellEscape(destPath)
            plannedMoves.append(TrashedItem(original: url.path, trashed: destPath))
            shellCommands.append("mv \(src) \(dest) && chown -R \(owner) \(dest)")
        }

        guard !shellCommands.isEmpty else { return (0, [], nil) }

        let combined = prefix + shellCommands.joined(separator: " && ")
        let escapedForAS = combined
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let script = "do shell script \"\(escapedForAS)\" with administrator privileges"
        let res = ProcessRunner.run("/usr/bin/osascript", args: ["-e", script])
        if res.exitCode == 0 {
            return (totalSize, plannedMoves, nil)
        }
        let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return (0, [], errText.isEmpty ? "Admin authorization cancelled." : errText)
    }

    static func shellEscape(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
