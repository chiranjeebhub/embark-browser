import Foundation

extension PreferenceKey {
    /// The first-run welcome has been shown (or wasn't needed).
    static let hasSeenWelcome = "hasSeenWelcome"
    /// The welcome step someone is on, kept until they finish or skip, so quitting Kite partway
    /// (for example to let Full Disk Access take effect) brings them back to the same step.
    static let welcomeStep = "welcomeStep"
    /// The browser the import sheet was reading when Kite quit and reopened for Full Disk Access.
    static let pendingImportSource = "pendingImportSource"
}

/// The welcome shown the first time Kite opens. It fills the window, one thing at a time:
/// hello, bring your things over, become the default browser, pick a color, a short tour of
/// what's different, and off you go.
enum Welcome {
    enum Step: Int, CaseIterable, Identifiable {
        case hello, bringOver, defaultBrowser, look, tour, ready

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .hello: "A browser that gets out of your way."
            case .bringOver: "Bring your things with you"
            case .defaultBrowser: "Open every link in Kite"
            case .look: "Make it feel like yours"
            case .tour: "A few things work differently"
            case .ready: "You're ready to fly"
            }
        }

        var detail: String {
            switch self {
            case .hello: "Welcome to Kite."
            case .bringOver: "Bookmarks from Arc, Chrome, Brave, Edge or Safari land in a space you choose. Your old browser stays exactly as it is."
            case .defaultBrowser: "Links you click in Mail, Slack and everywhere else open here. macOS asks you to confirm once."
            case .look: "Every space has its own colors, so you always know where you are. Drag the dot, or pick one below."
            case .tour: "Tabs sit down the side, and most things are one shortcut away."
            case .ready: "Press the shortcut below any time to search, open a page or run a command."
            }
        }

        var next: Step? { Step(rawValue: rawValue + 1) }
        var previous: Step? { Step(rawValue: rawValue - 1) }

        /// Steps between the hello and the send-off are counted: "2 of 4".
        var position: (index: Int, count: Int)? {
            let counted: [Step] = [.bringOver, .defaultBrowser, .look, .tour]
            return counted.firstIndex(of: self).map { ($0 + 1, counted.count) }
        }
    }

    /// The part of the browser a tour stop points at.
    enum Part: Equatable {
        case sidebar, spaces, commandBar, split
    }

    /// The tour's stops, each with the command whose shortcut it shows.
    struct Stop: Identifiable, Equatable {
        let part: Part
        let title: String
        let detail: String
        let command: ShortcutCommand?
        var id: String { title }
    }

    static let tour: [Stop] = [
        Stop(part: .sidebar, title: "Tabs live in the sidebar", detail: "Favorites on top, folders for what you keep, today's tabs below. Hide it all for a full-width page.", command: .toggleSidebar),
        Stop(part: .commandBar, title: "One bar does everything", detail: "Search, open a page, switch tabs or run a command.", command: .newTab),
        Stop(part: .spaces, title: "Spaces keep things apart", detail: "Work, personal, a side project: each with its own tabs, colors and logins. Swipe with two fingers to switch.", command: .nextSpace),
        Stop(part: .split, title: "Two pages, side by side", detail: "Open a split to read and write at once.", command: .newSplit),
    ]

    /// Which stop the tour is on `elapsed` seconds in, moving on every `interval` and going round.
    static func stopIndex(elapsed: TimeInterval, interval: TimeInterval = 3.2) -> Int {
        guard interval > 0, elapsed > 0 else { return 0 }
        return Int(elapsed / interval) % tour.count
    }

    /// Only a browser opened for the first time gets the welcome, and it keeps coming back until
    /// it's finished or skipped. Someone updating from an earlier version, who has spaces saved
    /// already, goes straight to their tabs.
    static func isFirstRun(seen: Bool, isFirstLaunch: Bool, inProgress: Bool = false) -> Bool {
        !seen && (isFirstLaunch || inProgress)
    }

    /// The step to open on: where someone left off, or the hello.
    static func resumeStep(saved: Int?) -> Step {
        saved.flatMap(Step.init(rawValue:)) ?? .hello
    }

    /// The opening moment on the very first launch: Kite's colors sweep over the whole screen,
    /// the icon lands, and it all clears to show the window. Times are in seconds.
    enum Curtain {
        enum Phase { case waiting, covering, leaving }

        /// The colors take this long to reach the corners of the screen.
        static let sweep = 0.8
        /// The fade starts this long after the curtain appears.
        static let hold = 1.8
        static let fade = 0.6
        static var total: Double { hold + fade }

        static func phase(elapsed: Double) -> Phase {
            elapsed <= 0 ? .waiting : elapsed < hold ? .covering : .leaving
        }
    }
}
