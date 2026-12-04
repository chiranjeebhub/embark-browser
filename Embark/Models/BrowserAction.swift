import Foundation

/// Things the ⌘T bar can do besides opening pages, found by typing part of their name.
enum BrowserAction: String, CaseIterable, Identifiable {
    case newWindow, newPrivateWindow, newSpace, newFolder, newSplit
    case addToFavorites, copyURL, copyMarkdownLink, renameTab, sharePage, reload, closeTab, reopenClosedTab
    case showReader, translatePage
    case findOnPage, zoomIn, zoomOut, actualSize, print, developerTools
    case showHistory, clearHistory, toggleSidebar, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newWindow: "New Window"
        case .newPrivateWindow: "New Private Window"
        case .newSpace: "New Space"
        case .newFolder: "New Folder"
        case .newSplit: "New Split View"
        case .addToFavorites: "Add to Favorites"
        case .copyURL: "Copy URL"
        case .copyMarkdownLink: "Copy Markdown Link"
        case .renameTab: "Rename Tab"
        case .sharePage: "Share Page"
        case .showReader: "Show Reader"
        case .translatePage: "Translate Page"
        case .reload: "Reload Page"
        case .closeTab: "Close Tab"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .findOnPage: "Find on Page"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .print: "Print"
        case .developerTools: "Developer Tools"
        case .showHistory: "Show History"
        case .clearHistory: "Clear History"
        case .toggleSidebar: "Toggle Sidebar"
        case .settings: "Settings"
        }
    }

    /// Other words people type for it.
    private var keywords: [String] {
        switch self {
        case .newPrivateWindow: ["incognito"]
        case .newSplit: ["side by side"]
        case .addToFavorites: ["pin", "bookmark"]
        case .copyURL: ["link", "address"]
        case .copyMarkdownLink: ["link", "markdown", "title"]
        case .renameTab: ["name", "title"]
        case .sharePage: ["send", "airdrop", "email", "messages"]
        case .showReader: ["reader mode", "article", "read"]
        case .translatePage: ["language"]
        case .reload: ["refresh"]
        case .developerTools: ["inspect", "console", "devtools"]
        case .clearHistory: ["delete", "browsing data"]
        case .toggleSidebar: ["hide", "show"]
        case .settings: ["preferences"]
        default: []
        }
    }

    var symbol: String {
        switch self {
        case .newWindow: "macwindow.badge.plus"
        case .newPrivateWindow: "eyeglasses"
        case .newSpace: "plus.square.on.square"
        case .newFolder: "folder.badge.plus"
        case .newSplit: "rectangle.split.2x1"
        case .addToFavorites: "star"
        case .copyURL: "link"
        case .copyMarkdownLink: "text.badge.plus"
        case .renameTab: "pencil"
        case .sharePage: "square.and.arrow.up"
        case .showReader: "doc.plaintext"
        case .translatePage: "translate"
        case .reload: "arrow.clockwise"
        case .closeTab: "xmark"
        case .reopenClosedTab: "arrow.uturn.backward"
        case .findOnPage: "text.magnifyingglass"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        case .actualSize: "1.magnifyingglass"
        case .print: "printer"
        case .developerTools: "hammer"
        case .showHistory: "clock"
        case .clearHistory: "clock.badge.xmark"
        case .toggleSidebar: "sidebar.left"
        case .settings: "gearshape"
        }
    }

    /// Precomputed lowercase words for each action, so keystrokes in ⌘T never split or lowercase them again.
    private struct SearchEntry {
        let action: BrowserAction
        let titleLower: String
        let titleWords: [String]
        let keywordWords: [String]
    }

    private static let searchIndex: [SearchEntry] = allCases.map { action in
        let titleLower = action.title.lowercased()
        return SearchEntry(
            action: action,
            titleLower: titleLower,
            titleWords: titleLower.split(separator: " ").map(String.init),
            keywordWords: action.keywords.flatMap { $0.split(separator: " ").map(String.init) }
        )
    }

    /// Actions whose name or keywords start with each typed word, best first. Needs at least
    /// two letters so typing a site name doesn't fill the list with actions.
    static func matching(_ query: String) -> [BrowserAction] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return [] }
        let queryLower = query.lowercased()
        let words = queryLower.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }

        var scored: [(action: BrowserAction, score: Int, order: Int)] = []
        for (order, entry) in searchIndex.enumerated() {
            var total = 0
            var matchedAll = true
            for word in words {
                if entry.titleWords.contains(where: { $0.hasPrefix(word) }) { total += 2 }
                else if entry.keywordWords.contains(where: { $0.hasPrefix(word) }) { total += 1 }
                else { matchedAll = false; break }
            }
            guard matchedAll else { continue }
            if entry.titleLower.hasPrefix(queryLower) { total += 3 }
            scored.append((entry.action, total, order))
        }
        // Ties keep the declared order, so the list doesn't shuffle as you type.
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        return scored.map(\.action)
    }
}
