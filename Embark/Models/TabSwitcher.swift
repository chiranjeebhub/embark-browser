import Foundation

/// The ⌃Tab switcher: the space's open pages, most recently used first, and the one the
/// highlight is on. Releasing ⌃ opens it, like ⌘Tab for apps.
struct TabSwitcher: Equatable {
    var tabIDs: [BrowserTab.ID]
    var index: Int

    /// Arc keeps the switcher to the last five pages, so every tile is a quick choice.
    static let limit = 5

    /// Starts on the page used before the current one (or the last, going backward), so a
    /// quick ⌃Tab flips between the two most recent pages.
    init?(space: Space, backward: Bool = false) {
        let ids = Self.recentPages(in: space)
        guard ids.count > 1 else { return nil }
        tabIDs = ids
        index = backward ? ids.count - 1 : 1
    }

    var selectedID: BrowserTab.ID { tabIDs[index] }

    mutating func advance(backward: Bool) {
        index = (index + (backward ? -1 : 1) + tabIDs.count) % tabIDs.count
    }

    /// Takes the highlighted page out (⌃W closes it while the switcher is open). Returns its
    /// id; the highlight stays at the same place, or moves to the new last tile.
    @discardableResult
    mutating func removeSelected() -> BrowserTab.ID {
        let id = tabIDs.remove(at: index)
        index = tabIDs.isEmpty ? 0 : min(index, tabIDs.count - 1)
        return id
    }

    /// Loaded tabs and favorites' pages, the selected one first, then by when they were last
    /// used.
    static func recentPages(in space: Space) -> [BrowserTab.ID] {
        let pages = space.tabs.filter { $0.isUnloaded != true } + space.favorites.compactMap(\.tab)
        let sorted = pages.sorted { a, b in
            if a.id == space.selectedTabID { return true }
            if b.id == space.selectedTabID { return false }
            return a.lastActive > b.lastActive
        }
        return Array(sorted.prefix(limit).map(\.id))
    }
}

/// A short confirmation shown over the page, such as "Copied URL".
struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let symbol: String

    /// What copying a page's address says: whether trackers were taken out of it.
    static func copiedURL(original: URL, copied: URL) -> Toast {
        original == copied
            ? Toast(message: "Copied Current URL", symbol: "link")
            : Toast(message: "Copied a clean link without trackers", symbol: "sparkles")
    }
}

/// A name typed in the sidebar for a tab or split: trimmed, and nil when empty so the page's
/// own title shows again.
enum SidebarName {
    static func clean(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// How many favorite tiles fit across the sidebar.
enum FavoriteLayout {
    /// Arc never shows more than four across; a wider sidebar makes the tiles wider.
    static let maxColumns = 4

    /// As many tiles at least `minTile` wide as fit, between two and four. Before the grid has
    /// been measured (width 0), four, as at the standard width.
    static func columns(forWidth width: CGFloat, minTile: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0 else { return maxColumns }
        return min(maxColumns, max(2, Int((width + spacing) / (minTile + spacing))))
    }

    /// The same, but never more columns than tiles, so a few favorites stretch to fill the
    /// row: one is full width, two are half each, as in Arc.
    static func columns(forWidth width: CGFloat, minTile: CGFloat, spacing: CGFloat, count: Int) -> Int {
        min(columns(forWidth: width, minTile: minTile, spacing: spacing), max(count, 1))
    }
}

extension Space {
    /// The tabs Arc's Clear closes: everything below the divider that isn't in a folder.
    var todayTabIDs: [BrowserTab.ID] {
        tabs.filter { $0.folderID == nil }.map(\.id)
    }
}

/// The sidebar's tab list, top to bottom: the space's name, the pinned rows (folders and
/// their contents), the divider, New Tab, then the loose tabs. Rows are Arc's 40pt, 1pt apart.
enum TabListLayout {
    static let rowHeight: CGFloat = 40
    static let spacing: CGFloat = 1
    static let dividerHeight: CGFloat = 17
    /// Row highlights are 35pt tall inside the 40pt rows, leaving Arc's ~6pt between them.
    static let highlightInset: CGFloat = 2.5

    /// Where a point `y` from the list's top falls among the rows, as a row index with a
    /// fraction (2.5 is halfway down the third row). The name, divider and New Tab aren't
    /// rows: over the name it's 0 or less, and over the divider or New Tab it's `pinnedCount`,
    /// the boundary between the pinned rows and the loose tabs.
    static func rowPosition(atY y: CGFloat, pinnedCount: Int) -> CGFloat {
        let pitch = rowHeight + spacing
        let pinnedTop = pitch
        let pinnedBottom = pinnedTop + CGFloat(pinnedCount) * pitch
        let looseTop = pinnedBottom + dividerHeight + spacing + pitch
        if y < pinnedBottom { return (y - pinnedTop) / pitch }
        if y < looseTop { return CGFloat(pinnedCount) }
        return CGFloat(pinnedCount) + (y - looseTop) / pitch
    }
}
