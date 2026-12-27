import Foundation

enum ProcessRunner {
    /// Runs an executable and drains its output pipe *before* `waitUntilExit()` so
    /// >64 KB stdout/stderr never deadlocks the child process.
    static func run(_ executable: String, args: [String], mergeStderr: Bool = true) -> (exitCode: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = mergeStderr ? pipe : FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            return (process.terminationStatus, text)
        } catch {
            return (1, error.localizedDescription)
        }
    }
}

final class FileScanner {
    static let fm = FileManager.default

    static func directorySize(at url: URL) -> Int64 {
        let linkVals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        if linkVals?.isSymbolicLink == true { return 0 }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return Int64(vals?.totalFileAllocatedSize ?? vals?.fileSize ?? 0)
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
        }
        return total
    }

    static func diskSpace() -> (total: Int64, available: Int64) {
        let root = URL(fileURLWithPath: "/")
        let vals = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let total = Int64(vals?.volumeTotalCapacity ?? 0)
        let avail = vals?.volumeAvailableCapacityForImportantUsage ?? 0
        return (total, avail)
    }

    static func buildDefaultTargets(home: URL = fm.homeDirectoryForCurrentUser) -> [CleanupTarget] {
        let lib = home.appendingPathComponent("Library")

        return [
            CleanupTarget(
                name: "Claude Desktop VM & Caches",
                category: .aiAndVMs,
                safety: .review,
                explanation: "Local Linux VM bundle and app caches. Re-downloads automatically if you use Claude sandbox features.",
                paths: [
                    lib.appendingPathComponent("Application Support/Claude/vm_bundles"),
                    lib.appendingPathComponent("Application Support/Claude/claude-code-vm"),
                    lib.appendingPathComponent("Application Support/Claude/Cache"),
                    lib.appendingPathComponent("Application Support/Claude/Code Cache"),
                    lib.appendingPathComponent("Application Support/Claude/GPUCache")
                ]
            ),
            CleanupTarget(
                name: "Ollama Local AI Models",
                category: .aiAndVMs,
                safety: .review,
                explanation: "Downloaded open-source LLMs. Safe to remove if you are done testing them; re-downloadable anytime.",
                paths: [home.appendingPathComponent(".ollama/models")]
            ),
            CleanupTarget(
                name: "UTM Virtual Machines",
                category: .aiAndVMs,
                safety: .caution,
                explanation: "Full guest OS virtual machine disk images. Only trash if you no longer need your VMs.",
                paths: [lib.appendingPathComponent("Containers/com.utmapp.UTM/Data/Documents")]
            ),
            CleanupTarget(
                name: "Xcode DerivedData",
                category: .developer,
                safety: .safe,
                explanation: "Temporary build artifacts and indexes. Xcode rebuilds them automatically when needed.",
                paths: [lib.appendingPathComponent("Developer/Xcode/DerivedData")]
            ),
            CleanupTarget(
                name: "iOS Simulator Devices",
                category: .developer,
                safety: .review,
                explanation: "Simulated iPhone/iPad storage. Safe to clear if you aren't actively testing iOS apps.",
                paths: [lib.appendingPathComponent("Developer/CoreSimulator/Devices")]
            ),
            CleanupTarget(
                name: "Xcode Archives",
                category: .developer,
                safety: .review,
                explanation: "Builds you archived for App Store or TestFlight. Keep the ones you may need to symbolicate crash reports.",
                paths: [lib.appendingPathComponent("Developer/Xcode/Archives")]
            ),
            CleanupTarget(
                name: "iOS Device Support Files",
                category: .developer,
                safety: .safe,
                explanation: "Debug symbols copied from every iPhone/iPad you've connected. Xcode re-copies them the next time you plug a device in.",
                paths: [
                    lib.appendingPathComponent("Developer/Xcode/iOS DeviceSupport"),
                    lib.appendingPathComponent("Developer/Xcode/watchOS DeviceSupport")
                ]
            ),
            CleanupTarget(
                name: "JavaScript Package Caches (npm, Yarn, pnpm)",
                category: .developer,
                safety: .safe,
                explanation: "Downloaded package tarballs. Installed node_modules in your projects aren't touched; packages re-download when needed.",
                paths: [
                    home.appendingPathComponent(".npm/_cacache"),
                    lib.appendingPathComponent("Caches/Yarn"),
                    lib.appendingPathComponent("pnpm/store")
                ]
            ),
            CleanupTarget(
                name: "Python Cache (pip)",
                category: .developer,
                safety: .safe,
                explanation: "Packages downloaded by pip. Existing virtual environments keep working.",
                paths: [lib.appendingPathComponent("Caches/pip")]
            ),
            CleanupTarget(
                name: "Conda Package Cache",
                category: .developer,
                safety: .review,
                explanation: "Packages downloaded by Conda. Environments that link to this folder will break. Running 'conda clean --tarballs' in Terminal is the safer option.",
                paths: [
                    home.appendingPathComponent("miniconda3/pkgs"),
                    home.appendingPathComponent("anaconda3/pkgs"),
                    home.appendingPathComponent("opt/anaconda3/pkgs")
                ]
            ),
            CleanupTarget(
                name: "Gradle, CocoaPods, Cargo & Go Caches",
                category: .developer,
                safety: .safe,
                explanation: "Dependency download caches for Android/Java, iOS, Rust, and Go. The next build re-downloads what it needs.",
                paths: [
                    home.appendingPathComponent(".gradle/caches"),
                    lib.appendingPathComponent("Caches/CocoaPods"),
                    home.appendingPathComponent(".cargo/registry/cache"),
                    home.appendingPathComponent("go/pkg/mod/cache")
                ]
            ),
            CleanupTarget(
                name: "Shared Tool Cache (~/.cache)",
                category: .developer,
                safety: .review,
                explanation: "Used by many command-line tools, including Hugging Face models, which can be large to re-download.",
                paths: [home.appendingPathComponent(".cache")]
            ),
            CleanupTarget(
                name: "Homebrew Download Cache",
                category: .developer,
                safety: .safe,
                explanation: "Old formula installers downloaded by Homebrew. Safe to trash anytime.",
                paths: [lib.appendingPathComponent("Caches/Homebrew")]
            ),
            CleanupTarget(
                name: "WhatsApp Local Media",
                category: .messaging,
                safety: .review,
                explanation: "Local copies of received videos, photos, and documents. Requires Full Disk Access to scan.",
                paths: [lib.appendingPathComponent("Group Containers/group.net.whatsapp.WhatsApp.shared/Message/Media")]
            ),
            CleanupTarget(
                name: "Telegram Local Data",
                category: .messaging,
                safety: .caution,
                explanation: "Telegram's whole local container, including its database. Cloud chats re-download, but you'll be logged out and Secret Chats (stored only on this Mac) will be lost. Prefer Telegram → Settings → Data and Storage → Storage Usage → Clear Cache.",
                paths: [lib.appendingPathComponent("Group Containers/6N38VWS5BX.ru.keepcoder.Telegram")]
            ),
            CleanupTarget(
                name: "User App Caches",
                category: .system,
                safety: .safe,
                explanation: "Temporary files created by apps to load faster. JetBrains and Android Studio folders and Poetry environments are skipped because they hold data that can't be rebuilt.",
                paths: [lib.appendingPathComponent("Caches")]
            ),
            CleanupTarget(
                name: "User App Logs",
                category: .system,
                safety: .safe,
                explanation: "Diagnostic and crash logs from apps. Safe to clear unless you're still investigating a crash.",
                paths: [lib.appendingPathComponent("Logs")]
            ),
            CleanupTarget(
                name: "Chrome AI & Model Caches",
                category: .aiAndVMs,
                safety: .safe,
                explanation: "Downloadable Chrome on-device AI models, speech/caption packs, and extension component caches. Chrome recreates them if needed without affecting profiles or logins.",
                paths: [
                    lib.appendingPathComponent("Application Support/Google/Chrome/OptGuideOnDeviceModel"),
                    lib.appendingPathComponent("Application Support/Google/Chrome/OptGuideOnDeviceClassifierModel"),
                    lib.appendingPathComponent("Application Support/Google/Chrome/SODALanguagePacks"),
                    lib.appendingPathComponent("Application Support/Google/Chrome/screen_ai"),
                    lib.appendingPathComponent("Application Support/Google/Chrome/component_crx_cache")
                ]
            ),
            CleanupTarget(
                name: "VS Code Caches",
                category: .developer,
                safety: .safe,
                explanation: "Cached extension .vsix archives, compiled cache data, and general VS Code cache files. Safe to clear; keeps your settings and installed extensions.",
                paths: [
                    lib.appendingPathComponent("Application Support/Code/CachedExtensionVSIXs"),
                    lib.appendingPathComponent("Application Support/Code/CachedData"),
                    lib.appendingPathComponent("Application Support/Code/Cache")
                ]
            )
        ]
    }

    static func scanTargets(home: URL = fm.homeDirectoryForCurrentUser) -> [CleanupTarget] {
        let all = buildDefaultTargets(home: home)
        let allPaths = (all.flatMap { $0.paths } + CleaningGuard.protectedPaths(home: home))
            .map { $0.standardizedFileURL.path }
        var sizeCache: [String: Int64] = [:]
        func cachedSize(_ path: String) -> Int64 {
            if let s = sizeCache[path] { return s }
            let s = directorySize(at: URL(fileURLWithPath: path))
            sizeCache[path] = s
            return s
        }

        var results: [CleanupTarget] = []
        for var target in all {
            var total: Int64 = 0
            var anyExists = false
            for url in target.paths {
                let path = url.standardizedFileURL.path
                guard fm.fileExists(atPath: path) else { continue }
                anyExists = true
                // Don't count space twice: e.g. ~/Library/Caches contains Caches/Homebrew
                // and Caches/pip, which are already reported as their own targets. Protected
                // folders are never cleaned, so they don't count either.
                let nested = allPaths.filter { $0 != path && $0.hasPrefix(path + "/") && fm.fileExists(atPath: $0) }
                let nestedBytes = nested.reduce(Int64(0)) { $0 + cachedSize($1) }
                total += max(0, cachedSize(path) - nestedBytes)
            }
            target.sizeBytes = total
            target.exists = anyExists && total > 0
            if target.exists {
                results.append(target)
            }
        }
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Moves the contents of `urls` to the Trash, leaving `excluding` and
    /// `CleaningGuard.protectedPaths` in place wherever they are nested.
    static func cleanTargetContents(
        urls: [URL],
        excluding: [URL],
        home: URL = fm.homeDirectoryForCurrentUser
    ) -> (freed: Int64, errors: [String], moved: [TrashedItem]) {
        let fm = FileManager.default
        let keep = excluding + CleaningGuard.protectedPaths(home: home)
        var freed: Int64 = 0
        var skipped = 0
        var moved: [TrashedItem] = []

        func sizeOf(_ url: URL) -> Int64 {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
            if !isDir.boolValue {
                return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]))
                    .map { Int64($0.totalFileAllocatedSize ?? $0.fileSize ?? 0) } ?? 0
            }
            var total: Int64 = 0
            if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey], options: [], errorHandler: { _, _ in true }) {
                for case let f as URL in en {
                    if let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) {
                        total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
                    }
                }
            }
            return total
        }

        func trash(_ url: URL) {
            if keep.contains(where: { CleaningGuard.contains($0, url) }) { return }
            // Something inside must stay, so go in and trash only what's around it.
            if keep.contains(where: { CleaningGuard.contains(url, $0) && fm.fileExists(atPath: $0.path) }) {
                trashContents(of: url)
                return
            }
            let sz = sizeOf(url)
            // Only ever move to Trash. If that fails, skip the item rather than
            // deleting it permanently, so everything cleaned stays recoverable.
            do {
                if let item = try fm.trashItemRecording(at: url) { moved.append(item) }
                freed += sz
            } catch {
                skipped += 1
            }
        }

        func trashContents(of dir: URL) {
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? []
            children.forEach(trash)
        }

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue { trashContents(of: url) } else { trash(url) }
        }

        let errors = skipped > 0 ? ["Skipped \(skipped) item(s) that couldn't be moved to Trash (in use or protected by macOS)"] : []
        return (freed, errors, moved)
    }

    static func moveToTrash(urls: [URL]) -> (freed: Int64, errors: [String], moved: [TrashedItem]) {
        var freed: Int64 = 0
        var errors: [String] = []
        var moved: [TrashedItem] = []

        for url in urls {
            let isSymlink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            guard isSymlink || fm.fileExists(atPath: url.path) else { continue }
            let size = isSymlink ? 0 : directorySize(at: url)
            do {
                if let item = try fm.trashItemRecording(at: url) { moved.append(item) }
                freed += size
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (freed, errors, moved)
    }

    /// Trashes a mix of regular files/folders and `~/Library/Containers/<id>` entries,
    /// routing container folders through `moveContainersToTrash` so macOS doesn't reject them.
    static func trashUserLeftovers(urls: [URL]) -> (freed: Int64, errors: [String], moved: [TrashedItem]) {
        let containerMarker = "/Library/Containers/"
        let containers = urls.filter { $0.path.contains(containerMarker) }
        let regular = urls.filter { !$0.path.contains(containerMarker) }

        let r1 = moveToTrash(urls: regular)
        let r2 = moveContainersToTrash(urls: containers)
        return (r1.freed + r2.freed, r1.errors + r2.errors, r1.moved + r2.moved)
    }

    /// Orphaned app containers (~/Library/Containers/<id>) can't be moved to the Trash as a
    /// whole: macOS answers "Operation not permitted" even with Full Disk Access. Their
    /// contents can be moved though, so try the folder first and otherwise trash what is
    /// inside it. Symlinks (a container links out to the real Desktop, Downloads, ...) are
    /// never touched. The empty shell left behind is a few KB.
    static func moveContainersToTrash(urls: [URL]) -> (freed: Int64, errors: [String], moved: [TrashedItem]) {
        var freed: Int64 = 0
        var errors: [String] = []
        var moved: [TrashedItem] = []
        for url in urls {
            trashRecursively(url, depth: 0, freed: &freed, errors: &errors, moved: &moved)
        }
        return (freed, errors, moved)
    }

    private static func trashRecursively(_ url: URL, depth: Int, freed: inout Int64,
                                         errors: inout [String], moved: inout [TrashedItem]) {
        let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if vals?.isSymbolicLink == true { return }
        guard fm.fileExists(atPath: url.path) else { return }

        let size = directorySize(at: url)
        let failure: Error
        do {
            if let item = try fm.trashItemRecording(at: url) { moved.append(item) }
            freed += size
            return
        } catch {
            failure = error
        }

        guard vals?.isDirectory == true, depth < 6,
              let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: []) else {
            errors.append("\(url.lastPathComponent): \(failure.localizedDescription)")
            return
        }
        for child in children {
            trashRecursively(child, depth: depth + 1, freed: &freed, errors: &errors, moved: &moved)
        }
    }
}
