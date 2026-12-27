import SwiftUI
import Foundation

struct SystemCheckItem: Identifiable {
    enum Status {
        case ok
        /// An optional tool that isn't installed. Not a problem, so not counted as one.
        case notInstalled
        case issue

        var label: String {
            switch self {
            case .ok: return "OK"
            case .notInstalled: return "Optional"
            case .issue: return "Issue"
            }
        }

        var icon: String {
            switch self {
            case .ok: return "checkmark.circle.fill"
            case .notInstalled: return "minus.circle.fill"
            case .issue: return "exclamationmark.triangle.fill"
            }
        }

        var color: Color {
            switch self {
            case .ok: return .green
            case .notInstalled: return .secondary
            case .issue: return .orange
            }
        }
    }

    let name: String
    let detail: String
    let status: Status

    var id: String { name }
}

enum SystemChecker {
    static func runAll() async -> [SystemCheckItem] {
        async let endpoint = checkReleasesEndpoint()
        // ProcessRunner blocks, so keep it off the main actor.
        let local = await Task.detached(priority: .userInitiated) {
            [checkDisk(), checkPower(), checkHomebrew(), checkDocker()]
        }.value
        return local + [await endpoint]
    }

    static func summary(for items: [SystemCheckItem]) -> String {
        let required = items.filter { $0.status != .notInstalled }
        let issues = required.filter { $0.status == .issue }.count
        let skipped = items.count - required.count
        let result = issues == 0
            ? "All \(required.count) checks passed."
            : "\(issues) of \(required.count) checks found an issue."
        return skipped == 0 ? result : result + " \(skipped) optional tool\(skipped == 1 ? "" : "s") not installed."
    }

    private static func checkDisk() -> SystemCheckItem {
        commandCheck(name: "Disk Info (diskutil)", executable: "/usr/sbin/diskutil", args: ["info", "/"])
    }

    private static func checkPower() -> SystemCheckItem {
        // Succeeds on desktop Macs too; they just report AC power with no battery.
        commandCheck(name: "Power Info (pmset)", executable: "/usr/bin/pmset", args: ["-g", "batt"])
    }

    private static func commandCheck(name: String, executable: String, args: [String]) -> SystemCheckItem {
        let res = ProcessRunner.run(executable, args: args, mergeStderr: false)
        let ok = res.exitCode == 0
        return SystemCheckItem(
            name: name,
            detail: ok ? "\(executable) responded normally" : "\(executable) failed (exit code \(res.exitCode))",
            status: ok ? .ok : .issue
        )
    }

    private static func checkHomebrew() -> SystemCheckItem {
        toolCheck(name: "Homebrew CLI", path: HomebrewManager.brewPath)
    }

    private static func checkDocker() -> SystemCheckItem {
        toolCheck(name: "Docker CLI", path: DockerCleaner.dockerBinaryPath())
    }

    private static func toolCheck(name: String, path: String?) -> SystemCheckItem {
        SystemCheckItem(
            name: name,
            detail: path.map { "Found at \($0)" } ?? "Not installed. Only needed if you use it.",
            status: path == nil ? .notInstalled : .ok
        )
    }

    private static func checkReleasesEndpoint() async -> SystemCheckItem {
        let name = "GitHub Releases Endpoint"
        switch await UpdateChecker.checkForUpdates() {
        case .updateAvailable(let version, _, _):
            return SystemCheckItem(name: name, detail: "Reachable. Version \(version) is available.", status: .ok)
        case .upToDate:
            return SystemCheckItem(name: name, detail: "Reachable. No newer version found.", status: .ok)
        case .error(let message):
            return SystemCheckItem(name: name, detail: message, status: .issue)
        }
    }
}

struct SystemCheckView: View {
    @State private var checks: [SystemCheckItem] = []
    @State private var isRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(checks.isEmpty
                     ? "Checks macOS disk and power commands, optional tools, and the update server."
                     : SystemChecker.summary(for: checks))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                if isRunning && !checks.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    Task { await runChecks() }
                } label: {
                    Label(isRunning ? "Checking..." : "Run System Check", systemImage: "checkmark.shield")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunning)
            }

            if checks.isEmpty {
                ProgressView("Running checks...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(checks) { item in
                    row(item)
                }
            }
        }
        .padding()
        .onAppear { Task { await runChecks() } }
    }

    private func row(_ item: SystemCheckItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.status.icon)
                .foregroundColor(item.status.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body.weight(.medium))
                Text(item.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Text(item.status.label)
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(item.status.color.opacity(0.18))
                .foregroundColor(item.status.color)
                .cornerRadius(6)
        }
        .padding(.vertical, 2)
    }

    @MainActor
    private func runChecks() async {
        guard !isRunning else { return }
        isRunning = true
        checks = await SystemChecker.runAll()
        isRunning = false
    }
}
