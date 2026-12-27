import Foundation

struct LargeSystemFolder: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
    let location: String
    let sizeBytes: Int64
    let advice: String
}

final class SystemDataAdvisor {
    static let fm = FileManager.default

    static func hasFullDiskAccess() -> Bool {
        let protectedPaths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari/Bookmarks.plist").path
        ]
        return protectedPaths.contains { fm.isReadableFile(atPath: $0) }
    }

    static func trashSize() -> Int64 {
        let trashURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard fm.fileExists(atPath: trashURL.path) else { return 0 }
        return FileScanner.directorySize(at: trashURL)
    }

    static func emptyTrash() -> (freed: Int64, errors: [String]) {
        let trashURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: [.isSymbolicLinkKey])
        } catch {
            return (0, ["Could not access Trash (grant Full Disk Access in System Settings): \(error.localizedDescription)"])
        }
        var freed: Int64 = 0
        var errors: [String] = []
        for item in items {
            let isSymlink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            let size = isSymlink ? 0 : FileScanner.directorySize(at: item)
            do {
                try fm.removeItem(at: item)
                freed += size
            } catch {
                errors.append("\(item.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (freed, errors)
    }

    static func scanTopSystemHogs() -> [LargeSystemFolder] {
        let lib = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let dirs: [(String, URL, String)] = [
            ("Application Support", lib.appendingPathComponent("Application Support"), "App data & local databases. Safe to delete only if you no longer use this app."),
            ("Caches", lib.appendingPathComponent("Caches"), "Temporary cache files. Safe to clear; the app will rebuild what it needs."),
            ("Containers", lib.appendingPathComponent("Containers"), "Sandboxed app storage. Remove if the app is already uninstalled."),
            ("Group Containers", lib.appendingPathComponent("Group Containers"), "Shared app data (e.g., Office, WhatsApp). Review carefully before deleting.")
        ]

        let minSize: Int64 = 200 * 1024 * 1024 // 200 MB
        var results: [LargeSystemFolder] = []
        let protected = CleaningGuard.protectedPaths()

        for (label, dir, defaultAdvice) in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for item in items {
                if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                let name = item.lastPathComponent
                if name.hasPrefix("com.apple.") || name == "Apple" { continue }
                let size = FileScanner.directorySize(at: item)
                if size >= minSize {
                    let holdsProtected = protected.contains {
                        CleaningGuard.contains(item, $0) && fm.fileExists(atPath: $0.path)
                    }
                    results.append(LargeSystemFolder(
                        name: name,
                        url: item,
                        location: "~/Library/\(label)",
                        sizeBytes: size,
                        advice: holdsProtected
                            ? "Holds IDE edit history or Python environments that can't be rebuilt. Don't delete the whole folder."
                            : defaultAdvice
                    ))
                }
            }
        }

        return Array(results.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(12))
    }

    static func countLocalSnapshots() -> Int {
        let res = ProcessRunner.run("/usr/bin/tmutil", args: ["listlocalsnapshots", "/"])
        guard res.exitCode == 0 else { return 0 }
        return res.output
            .split(separator: "\n")
            .filter { $0.contains("com.apple.TimeMachine") }
            .count
    }

    static func thinLocalSnapshots() -> String {
        let res = ProcessRunner.run("/usr/bin/tmutil", args: ["thinlocalsnapshots", "/", "10000000000", "4"])
        let text = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if res.exitCode != 0 && text.isEmpty {
            return "Could not thin snapshots."
        }
        return text.isEmpty ? "Requested macOS to thin local Time Machine snapshots." : text
    }
}
