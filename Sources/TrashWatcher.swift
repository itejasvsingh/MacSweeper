import Foundation

struct SmartDeletePrompt: Identifiable {
    let id = UUID()
    let appName: String
    let bundleId: String
    let relatedFiles: [RelatedFile]

    var totalSize: Int64 {
        relatedFiles.reduce(0) { $0 + $1.size }
    }
}

final class TrashWatcher {
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var knownTrashedApps: Set<String> = []
    private let queue = DispatchQueue(label: "com.local.macsweeper.trashWatcher", qos: .utility)
    private let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    /// Updaters can trash the old version before the new one is in place, so wait a little.
    private let delay: TimeInterval
    private let onAppTrashed: (SmartDeletePrompt) -> Void

    init(delay: TimeInterval = 3, onAppTrashed: @escaping (SmartDeletePrompt) -> Void) {
        self.delay = delay
        self.onAppTrashed = onAppTrashed
        self.knownTrashedApps = currentTrashedAppNames()
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.cancelActiveSource()
            self.knownTrashedApps = self.currentTrashedAppNames()

            let fd = open(self.trashURL.path, O_EVTONLY)
            guard fd >= 0 else { return }
            self.fileDescriptor = fd

            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: .write,
                queue: self.queue
            )
            src.setEventHandler { [weak self] in
                self?.checkForNewlyTrashedApps()
            }
            src.setCancelHandler {
                close(fd)
            }
            self.source = src
            src.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.cancelActiveSource()
        }
    }

    private func cancelActiveSource() {
        source?.cancel()
        source = nil
        fileDescriptor = -1
    }

    deinit {
        source?.cancel()
    }

    private func currentTrashedAppNames() -> Set<String> {
        guard let items = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil) else {
            return []
        }
        return Set(items.filter { $0.pathExtension == "app" }.map { $0.lastPathComponent })
    }

    private func checkForNewlyTrashedApps() {
        guard let items = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil) else {
            return
        }
        let currentApps = items.filter { $0.pathExtension == "app" }
        let currentNames = Set(currentApps.map { $0.lastPathComponent })
        let newNames = currentNames.subtracting(knownTrashedApps)
        knownTrashedApps = currentNames

        for appURL in currentApps where newNames.contains(appURL.lastPathComponent) {
            let appName = appURL.deletingPathExtension().lastPathComponent
            let bundleId = Bundle(url: appURL)?.bundleIdentifier ?? ""
            if bundleId.hasPrefix("com.apple.") { continue }

            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.source != nil, FileManager.default.fileExists(atPath: appURL.path) else { return }
                if let prompt = Self.prompt(appName: appName, bundleId: bundleId) { self.onAppTrashed(prompt) }
            }
        }
    }

    /// Nil when there is nothing to clean, or the app is still installed somewhere.
    static func prompt(
        appName: String,
        bundleId: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        appDirs: [URL] = AppUninstaller.defaultAppDirs
    ) -> SmartDeletePrompt? {
        guard AppUninstaller.installedCopy(appName: appName, bundleId: bundleId, appDirs: appDirs) == nil else { return nil }
        let leftovers = AppUninstaller.excludingOtherApps(
            AppUninstaller.findRelatedFiles(appName: appName, bundleId: bundleId, home: home),
            bundleId: bundleId, installedIds: AppUninstaller.installedApps(in: appDirs).map { $0.bundleId }
        )
        return leftovers.isEmpty ? nil : SmartDeletePrompt(appName: appName, bundleId: bundleId, relatedFiles: leftovers)
    }
}
