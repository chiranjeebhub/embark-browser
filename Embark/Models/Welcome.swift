import Foundation

extension PreferenceKey {
    /// The first-run welcome has been shown (or wasn't needed).
    static let hasSeenWelcome = "hasSeenWelcome"
}

/// The welcome shown the first time Embark opens: what it is, bringing things over from
/// another browser, a look for the first space, and the few keys worth knowing.
enum Welcome {
    enum Step: Int, CaseIterable, Identifiable {
        case hello, bringOver, look, keys

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .hello: "Welcome to Embark"
            case .bringOver: "Make it yours"
            case .look: "Pick a look"
            case .keys: "A few keys to know"
            }
        }

        var detail: String {
            switch self {
            case .hello: "A calmer browser for the Mac. Tabs live in a sidebar, spaces keep work and life apart, and each profile has its own logins."
            case .bringOver: "Bring your bookmarks over and have links from other apps open here. Both can wait: they're in Settings too."
            case .look: "Every space has its own colors. Drag the dots to tint this one; you can change it any time from the space's menu."
            case .keys: "Everything else is in the menus, and in Settings you can change any shortcut."
            }
        }

        var next: Step? { Step(rawValue: rawValue + 1) }
        var previous: Step? { Step(rawValue: rawValue - 1) }
    }

    /// The keys shown on the last step.
    static let keys: [(command: ShortcutCommand, detail: String)] = [
        (.newTab, "Search, open a page or run a command"),
        (.toggleSidebar, "Hide the sidebar for a full-width page"),
        (.newSplit, "Two pages side by side"),
        (.capture, "A picture of the page, or part of it"),
        (.library, "Downloads, media, spaces and archived tabs"),
    ]

    /// Only a browser nobody has used yet gets the welcome: one space with nothing in it.
    /// Someone updating from an earlier version goes straight to their tabs.
    static func isFirstRun(seen: Bool, spaces: [Space]) -> Bool {
        guard !seen, spaces.count <= 1 else { return false }
        return spaces.allSatisfy { $0.tabs.isEmpty && $0.favorites.isEmpty && ($0.recentlyClosed ?? []).isEmpty }
    }
}
