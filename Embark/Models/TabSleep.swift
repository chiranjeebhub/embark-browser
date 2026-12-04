import Foundation

/// Which pages Kite closes to save memory, as in Arc: pinned tabs (the ones in folders above
/// the divider) and favorites stay loaded, so switching spaces never reloads them. Only Today
/// tabs not seen for a while sleep, and they load again when opened. Pinned pages give way
/// only when macOS is critically short of memory.
enum TabSleep {
    /// How long a page may go unseen before it sleeps.
    struct Limits: Equatable {
        /// Today tabs.
        var today: TimeInterval
        /// Pinned tabs and favorites; nil keeps them loaded.
        var pinned: TimeInterval?

        /// Every minute: Today tabs unseen for half an hour.
        static let normal = Limits(today: 30 * 60, pinned: nil)
        /// macOS warns it's short of memory.
        static let pressure = Limits(today: 5 * 60, pinned: nil)
        /// macOS is critically short of memory: pinned pages unseen for 10 minutes go too.
        static let critical = Limits(today: 60, pinned: 10 * 60)
    }

    /// The pages to close: last seen (`lastActive`, which is also set when a page leaves the
    /// screen) before their limit, and not on screen or playing (`keeping`).
    static func pagesToSleep(in spaces: [Space], keeping: Set<BrowserTab.ID>, limits: Limits, now: Date = .now) -> [BrowserTab.ID] {
        var ids: [BrowserTab.ID] = []
        for space in spaces {
            for tab in space.tabs where !keeping.contains(tab.id) && tab.isUnloaded != true {
                let limit = tab.folderID == nil ? limits.today : limits.pinned
                if let limit, tab.lastActive < now.addingTimeInterval(-limit) { ids.append(tab.id) }
            }
            if let limit = limits.pinned {
                for tab in space.favorites.compactMap(\.tab)
                where !keeping.contains(tab.id) && tab.isUnloaded != true && tab.lastActive < now.addingTimeInterval(-limit) {
                    ids.append(tab.id)
                }
            }
        }
        return ids
    }
}
