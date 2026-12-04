import AppKit

/// Quits Kite and opens it again, for changes macOS only applies at launch (Full Disk Access).
enum AppRelauncher {
    static func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let bundle = Bundle.main.bundleURL.path
        // A detached shell waits for this process to exit, then opens Kite again.
        let task = Process()
        task.executableURL = URL(filePath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", bundle]
        do {
            try task.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }
}
