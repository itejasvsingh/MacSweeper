import Foundation

struct DockerStatus {
    let installed: Bool
    let running: Bool
    let output: String
}

final class DockerCleaner {
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Docker.app") || dockerBinaryPath() != nil
    }

    static func dockerBinaryPath() -> String? {
        let candidates = [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func runDocker(args: [String]) -> (exitCode: Int32, output: String) {
        guard let bin = dockerBinaryPath() else {
            return (127, "Docker CLI not found.")
        }
        let res = ProcessRunner.run(bin, args: args)
        return (res.exitCode, res.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func checkStatus() -> DockerStatus {
        guard isInstalled else {
            return DockerStatus(installed: false, running: false, output: "Docker Desktop is not installed.")
        }
        let res = runDocker(args: ["system", "df"])
        if res.exitCode == 0 {
            return DockerStatus(installed: true, running: true, output: res.output)
        } else {
            return DockerStatus(installed: true, running: false, output: "Docker Desktop is currently closed. Open Docker Desktop to inspect or prune images.")
        }
    }

    static func pruneAll() -> String {
        // No "-a": only dangling images are removed, so tagged images the user
        // pulled on purpose survive. "-f" is fine because the UI confirms first.
        let res = runDocker(args: ["system", "prune", "-f"])
        return res.output.isEmpty ? "Docker prune completed." : res.output
    }
}
