import SwiftUI

struct BrowserCacheItem: Identifiable {
    let id = UUID()
    let name: String
    let path: URL
    var bytes: Int64
    var isSelected: Bool = true
}

struct BrowserCleanerView: View {
    @State private var items: [BrowserCacheItem] = []
    @State private var status = "Safely cleans browser caches without touching passwords, bookmarks, or logins."
    @State private var isScanning = false
    @State private var isCleaning = false
    @State private var openBrowsersWarning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(status)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Rescan") { scan() }
                    .buttonStyle(.bordered)
                    .disabled(isScanning || isCleaning)
                Button("Clean Selected") {
                    let paths = items.filter { $0.isSelected }.map { $0.path }
                    openBrowsersWarning = CleaningGuard.warning(for: CleaningGuard.openApps(using: paths))
                    if openBrowsersWarning == nil { cleanSelected() }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(isScanning || isCleaning || items.filter { $0.isSelected && $0.bytes > 0 }.isEmpty)
            }

            if isScanning {
                ProgressView("Scanning browser caches...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                Spacer()
                Text("No browser caches found.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List($items) { $item in
                    HStack {
                        Toggle("", isOn: $item.isSelected)
                            .labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.body.weight(.medium))
                            Text(item.path.path)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
        }
        .padding()
        .onAppear { scan() }
        .alert("Browser Still Open", isPresented: Binding(
            get: { openBrowsersWarning != nil },
            set: { if !$0 { openBrowsersWarning = nil } }
        )) {
            Button("Cancel", role: .cancel) {}
            Button("Clean Anyway", role: .destructive) { cleanSelected() }
        } message: {
            Text(openBrowsersWarning ?? "")
        }
    }

    private func scan() {
        guard !isScanning, !isCleaning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let targets: [(String, String)] = [
                ("Google Chrome Cache", "Library/Caches/Google/Chrome"),
                ("Safari Cache", "Library/Containers/com.apple.Safari/Data/Library/Caches"),
                ("Safari Cache (Legacy)", "Library/Caches/com.apple.Safari"),
                ("Arc Browser Cache", "Library/Caches/company.thebrowser.Browser"),
                ("Brave Browser Cache", "Library/Caches/BraveSoftware/Brave-Browser"),
                ("Firefox Cache", "Library/Caches/Firefox"),
                ("Microsoft Edge Cache", "Library/Caches/Microsoft Edge")
            ]

            var found: [BrowserCacheItem] = []
            for (name, rel) in targets {
                let url = home.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: url.path) {
                    let bytes = FileScanner.directorySize(at: url)
                    if bytes > 0 {
                        found.append(BrowserCacheItem(name: name, path: url, bytes: bytes))
                    }
                }
            }

            DispatchQueue.main.async {
                self.items = found
                self.isScanning = false
            }
        }
    }

    private func cleanSelected() {
        guard !isScanning, !isCleaning else { return }
        let selected = items.filter { $0.isSelected }.map { $0.path }
        guard !selected.isEmpty else { return }
        isCleaning = true
        status = "Moving browser caches to Trash..."
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var freed: Int64 = 0
            var skipped = 0
            var moved: [TrashedItem] = []
            for dir in selected {
                if (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
                for child in children {
                    let isSymlink = (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                    let size = isSymlink ? 0 : FileScanner.directorySize(at: child)
                    do {
                        if let item = try fm.trashItemRecording(at: child) { moved.append(item) }
                        freed += size
                    } catch {
                        skipped += 1
                    }
                }
            }
            HistoryManager.shared.add(title: "Cleaned browser caches", bytes: freed, items: moved)
            DispatchQueue.main.async {
                let freedText = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
                self.status = skipped == 0
                    ? "Moved \(freedText) of browser cache to Trash."
                    : "Moved \(freedText) of browser cache to Trash. Skipped \(skipped) item(s) in use — quit the browser and try again."
                self.isCleaning = false
                self.scan()
            }
        }
    }
}
