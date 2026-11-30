import Foundation
import os
import QuartzCore

/// Timings for comparing Embark with other browsers (scripts/bench, docs/BENCHMARKS.md).
///
/// Always emitted as signposts, so Instruments' Points of Interest track shows them. When the
/// EMBARK_PERF_LOG environment variable names a file, each timing is also appended to it as a
/// line of JSON, which `scripts/bench/bench.py tabs` summarizes. Only used on the main thread.
enum Perf {
    private static let signposter = OSSignposter(subsystem: "dev.embark.browser", category: .pointsOfInterest)
    private static let logger = Logger(subsystem: "dev.embark.browser", category: "Performance")

    private static let logFile: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["EMBARK_PERF_LOG"], !path.isEmpty else { return nil }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        let handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
        return handle
    }()

    /// When the kernel started this process, so launch times include dyld and everything
    /// before `main`.
    static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return .now }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }()

    // MARK: Launch

    enum Milestone: String {
        /// AppKit finished launching; Chromium has started.
        case appReady = "launch.appReady"
        /// The first browser window is on screen.
        case windowShown = "launch.windowShown"
        /// The first page finished loading.
        case firstPageLoaded = "launch.firstPageLoaded"
    }

    nonisolated(unsafe) private static var reached: Set<Milestone> = []

    /// Records the time from process start to `milestone`, once per launch.
    static func reach(_ milestone: Milestone) {
        guard reached.insert(milestone).inserted else { return }
        record(milestone.rawValue, ms: Date.now.timeIntervalSince(processStart) * 1000)
    }

    // MARK: Tab switching

    nonisolated(unsafe) private static var pendingSwitch: (tab: UUID, start: CFTimeInterval, state: OSSignpostIntervalState)?

    /// The user picked another tab. Ends when that tab's page is in the window.
    static func tabSwitchBegan(to tab: UUID) {
        let state = signposter.beginInterval("Tab switch")
        pendingSwitch = (tab, CACurrentMediaTime(), state)
    }

    /// `tab`'s page view went into the window. The switch counts as done once Core Animation
    /// has committed that change, which is when it can reach the screen.
    static func tabShown(_ tab: UUID) {
        guard let pending = pendingSwitch, pending.tab == tab else { return }
        pendingSwitch = nil
        CATransaction.setCompletionBlock {
            signposter.endInterval("Tab switch", pending.state)
            record("tab.switch", ms: (CACurrentMediaTime() - pending.start) * 1000)
        }
    }

    // MARK: Output

    static func record(_ name: String, ms: Double) {
        signposter.emitEvent("Timing", "\(name, privacy: .public) \(ms, format: .fixed(precision: 1), privacy: .public) ms")
        logger.debug("\(name, privacy: .public): \(ms, format: .fixed(precision: 1), privacy: .public) ms")
        guard let logFile else { return }
        let line = #"{"name":"\#(name)","ms":\#(String(format: "%.1f", ms)),"at":\#(Date.now.timeIntervalSince1970)}"# + "\n"
        try? logFile.write(contentsOf: Data(line.utf8))
    }
}
