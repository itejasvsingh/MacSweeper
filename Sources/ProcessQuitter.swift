import AppKit

/// Quits a process the way macOS does: apps are asked, so they can offer to save first.
enum ProcessQuitter {
    enum Outcome { case asked, stopped, notPermitted, failed }

    /// The app behind a process, or nil for background processes, which can't ask you to save.
    static func app(for pid: Int32) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited else { return nil }
        return app
    }

    static func quit(pid: Int32, force: Bool) -> Outcome {
        if !force, let app = app(for: pid) { return app.terminate() ? .asked : .failed }
        if kill(pid, force ? SIGKILL : SIGTERM) == 0 { return .stopped }
        return errno == EPERM ? .notPermitted : .failed
    }
}
