import Foundation

/// The Library's sections, shown down its left rail.
enum LibrarySection: String, CaseIterable, Identifiable {
    case media, downloads, spaces, archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: "Media"
        case .downloads: "Downloads"
        case .spaces: "Spaces"
        case .archived: "Archived Tabs"
        }
    }

    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .downloads: "arrow.down.circle"
        case .spaces: "square.on.square"
        case .archived: "archivebox"
        }
    }

    var searchPrompt: String {
        switch self {
        case .media: "Search Media…"
        case .downloads: "Search Downloads…"
        case .spaces: "Search Spaces…"
        case .archived: "Search Archived Tabs…"
        }
    }
}

/// A file listed in the Library.
struct LibraryFile: Identifiable, Equatable, Sendable {
    let url: URL
    let modified: Date

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

enum LibraryFiles {
    /// What Media shows: screenshots, pictures and recordings.
    static let mediaExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "mov", "mp4", "m4v",
    ]

    /// The newest files directly inside the folders, newest first. Hidden files, folders and
    /// unfinished downloads are left out; `extensions` narrows it to those kinds.
    static func recent(in folders: [URL], extensions: Set<String>? = nil, limit: Int = 200) -> [LibraryFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        var files: [LibraryFile] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard !unfinishedExtensions.contains(ext) else { continue }
                if let extensions, !extensions.contains(ext) { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                files.append(LibraryFile(url: url, modified: values.contentModificationDate ?? .distantPast))
            }
        }
        return Array(files.sorted { $0.modified > $1.modified }.prefix(limit))
    }

    private static let unfinishedExtensions: Set<String> = ["crdownload", "download", "part"]
}

/// The Library's date headings: Today, Yesterday, Earlier This Week, then by month.
enum LibraryGroups {
    private static let formatterLock = NSLock()
    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]

    static func title(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        return title(for: date, now: now, yesterday: yesterday, calendar: calendar)
    }

    private static func title(for date: Date, now: Date, yesterday: Date?, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday, calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if date < now, calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "Earlier This Week" }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        formatterLock.lock()
        let formatter = monthFormatterLocked(sameYear: sameYear, calendar: calendar)
        let result = formatter.string(from: date)
        formatterLock.unlock()
        return result
    }

    private static func monthFormatterLocked(sameYear: Bool, calendar: Calendar) -> DateFormatter {
        let format = sameYear ? "MMMM" : "MMMM yyyy"
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(format)"
        if let existing = formatters[key] { return existing }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatters[key] = formatter
        return formatter
    }

    /// Items under their headings, keeping the order they came in (newest first).
    static func grouped<Item>(_ items: [Item], now: Date = .now, calendar: Calendar = .current,
                              date: (Item) -> Date) -> [(title: String, items: [Item])] {
        guard !items.isEmpty else { return [] }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        let todayBounds = calendar.dateInterval(of: .day, for: now)
        let yesterdayBounds = yesterday.flatMap { calendar.dateInterval(of: .day, for: $0) }
        let weekBounds = calendar.dateInterval(of: .weekOfYear, for: now)
        var groups: [(title: String, items: [Item])] = []
        // Cache the last resolved month bucket so consecutive files in the same month skip DateFormatter.
        var cachedBucketStart = Date.distantFuture
        var cachedBucketEnd = Date.distantPast
        var cachedBucketTitle = ""
        for item in items {
            let d = date(item)
            let heading: String
            if let todayBounds, d >= todayBounds.start && d < todayBounds.end {
                heading = "Today"
            } else if let yesterdayBounds, d >= yesterdayBounds.start && d < yesterdayBounds.end {
                heading = "Yesterday"
            } else if let weekBounds, d < now && d >= weekBounds.start && d < weekBounds.end {
                heading = "Earlier This Week"
            } else if d >= cachedBucketStart && d < cachedBucketEnd {
                heading = cachedBucketTitle
            } else {
                heading = title(for: d, now: now, yesterday: yesterday, calendar: calendar)
                if heading != "Earlier This Week", let month = calendar.dateInterval(of: .month, for: d) {
                    cachedBucketStart = month.start
                    cachedBucketEnd = month.end
                    cachedBucketTitle = heading
                }
            }
            if groups.last?.title == heading {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append((heading, [item]))
            }
        }
        return groups
    }

    /// Whether a name matches what's typed in the Library's search field.
    static func matches(_ name: String, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }
}

/// A space as the Library's Spaces cards list it: folders with what's open inside them, then
/// the loose tabs.
enum SpaceOutline {
    struct Item: Identifiable, Equatable {
        enum Kind: Equatable {
            case folder(isOpen: Bool)
            case tab(url: URL, isUnloaded: Bool)
        }

        let id: UUID
        let title: String
        let depth: Int
        let kind: Kind
        /// The folder a tab is in; nil for loose tabs and for folders themselves.
        var folderID: Folder.ID?

        /// The tab to open on a click; folders have none.
        var tabID: BrowserTab.ID? {
            if case .tab = kind { id } else { nil }
        }
    }

    /// The folders, each followed by its subfolders and tabs when expanded.
    /// Single-pass O(F + T) grouping so spaces with hundreds of folders stay fast.
    static func pinned(in space: Space) -> [Item] {
        let allFolders = space.allFolders
        guard !allFolders.isEmpty else { return [] }
        var foldersByParent: [Folder.ID?: [Folder]] = [:]
        foldersByParent.reserveCapacity(allFolders.count)
        for folder in allFolders {
            foldersByParent[folder.parentID, default: []].append(folder)
        }
        var tabsByFolder: [Folder.ID: [BrowserTab]] = [:]
        for tab in space.tabs {
            if let folderID = tab.folderID { tabsByFolder[folderID, default: []].append(tab) }
        }
        var items: [Item] = []
        items.reserveCapacity(allFolders.count + space.tabs.count)
        func append(_ folder: Folder, depth: Int) {
            items.append(Item(id: folder.id, title: folder.name, depth: depth, kind: .folder(isOpen: folder.isExpanded)))
            guard folder.isExpanded, depth < Folder.maxDepth else { return }
            if let subs = foldersByParent[folder.id] {
                for sub in subs { append(sub, depth: depth + 1) }
            }
            if let folderTabs = tabsByFolder[folder.id] {
                for tab in folderTabs { items.append(item(tab, depth: depth + 1)) }
            }
        }
        for folder in foldersByParent[nil] ?? [] { append(folder, depth: 0) }
        return items
    }

    /// The tabs outside folders.
    static func today(in space: Space) -> [Item] {
        space.tabs.filter { $0.folderID == nil }.map { item($0, depth: 0) }
    }

    private static func item(_ tab: BrowserTab, depth: Int) -> Item {
        Item(id: tab.id, title: tab.displayTitle, depth: depth, kind: .tab(url: tab.url, isUnloaded: tab.isUnloaded == true),
             folderID: tab.folderID)
    }

    /// Where a card that started at `start` belongs after being dragged `translation` points
    /// sideways along a row of `count` cards `pitch` apart: it takes a neighbor's place once
    /// it's more than halfway over it.
    static func dropIndex(start: Int, translation: CGFloat, pitch: CGFloat, count: Int) -> Int {
        guard pitch > 0, count > 0 else { return start }
        let moved = Int((translation / pitch).rounded())
        return min(max(start + moved, 0), count - 1)
    }

    /// The spaces with one moved to where `target` is: dragged right it lands after the
    /// target, dragged left before it.
    static func moving(_ spaces: [Space], _ id: Space.ID, to target: Space.ID) -> [Space] {
        guard id != target, let from = spaces.firstIndex(where: { $0.id == id }),
              let to = spaces.firstIndex(where: { $0.id == target }) else { return spaces }
        var spaces = spaces
        let space = spaces.remove(at: from)
        spaces.insert(space, at: to)
        return spaces
    }

    /// A row of a Spaces card and where it is on the board: a folder, a tab, or (with no item)
    /// the line between a card's folders and its loose tabs.
    struct Row: Equatable {
        let space: Space.ID
        let item: Item?
        let frame: CGRect
    }

    /// Where a tab dragged over a Spaces card would land.
    struct Drop: Equatable {
        let space: Space.ID
        /// The folder it goes into; nil for the loose tabs.
        let folder: Folder.ID?
        /// The tab it goes before; nil for the end of the folder or of the loose tabs.
        let anchor: BrowserTab.ID?
        /// Where the line marking the spot is drawn; nil when it lands on a folder's own row,
        /// which lights up instead.
        let lineY: CGFloat?
    }

    /// Where a tab dropped at height `y` over a space's card lands: on a folder's row, into
    /// the folder; on a tab's upper half, before it; on its lower half, after it; on the
    /// dividing line, first among the loose tabs; below everything, last.
    static func drop(of dragged: BrowserTab.ID, atY y: CGFloat, rows: [Row], in space: Space) -> Drop {
        let rows = rows.filter { $0.space == space.id }.sorted { $0.frame.minY < $1.frame.minY }
        func distance(_ row: Row) -> CGFloat { max(row.frame.minY - y, y - row.frame.maxY, 0) }
        guard let nearest = rows.min(by: { distance($0) < distance($1) }), let last = rows.last,
              y <= last.frame.maxY + 4 else {
            return Drop(space: space.id, folder: nil, anchor: nil, lineY: rows.last?.frame.maxY)
        }
        guard let item = nearest.item else {
            let first = space.tabs.first { $0.folderID == nil && $0.id != dragged }
            return Drop(space: space.id, folder: nil, anchor: first?.id, lineY: nearest.frame.maxY)
        }
        if case .folder = item.kind {
            return Drop(space: space.id, folder: item.id, anchor: nil, lineY: nil)
        }
        if y < nearest.frame.midY {
            return Drop(space: space.id, folder: item.folderID, anchor: item.id, lineY: nearest.frame.minY)
        }
        let after = space.tabs.firstIndex { $0.id == item.id }.flatMap { index in
            space.tabs[(index + 1)...].first { $0.folderID == item.folderID && $0.id != dragged }
        }
        return Drop(space: space.id, folder: item.folderID, anchor: after?.id, lineY: nearest.frame.maxY)
    }

    /// The spaces with a tab moved into a folder (or the loose tabs) of the space `target`,
    /// before `anchor` or last. Leaving a space, it leaves any split there, and that space
    /// selects another tab if it was the selected one.
    static func movingTab(_ spaces: [Space], _ id: BrowserTab.ID, to target: Space.ID,
                          folder: Folder.ID?, before anchor: BrowserTab.ID?) -> [Space] {
        guard anchor != id, let from = spaces.firstIndex(where: { space in space.tabs.contains { $0.id == id } }),
              let to = spaces.firstIndex(where: { $0.id == target }) else { return spaces }
        var spaces = spaces
        if from != to, let index = spaces[from].tabs.firstIndex(where: { $0.id == id }) {
            let tab = spaces[from].tabs.remove(at: index)
            spaces[from].splits = spaces[from].splits?.compactMap { split in
                var split = split
                split.tabIDs.removeAll { $0 == id }
                guard split.tabIDs.count >= 2 else { return nil }
                split.evenOut()
                return split
            }
            if spaces[from].selectedTabID == id {
                spaces[from].selectedTabID = spaces[from].tabs.first { $0.isUnloaded != true }?.id
            }
            spaces[to].tabs.append(tab)
        }
        spaces[to].moveTabs([id], to: folder, before: anchor)
        return spaces
    }

    /// Moves a folder, with its subfolders and their tabs and notes, to the top level of
    /// another space's pinned folders. Tabs keep their order, ids and pages.
    static func movingFolder(_ spaces: [Space], _ id: Folder.ID, to target: Space.ID) -> [Space] {
        guard let from = spaces.firstIndex(where: { $0.folder(id) != nil }),
              let to = spaces.firstIndex(where: { $0.id == target }), from != to else { return spaces }
        var spaces = spaces
        let folderIDs = Set(spaces[from].folderAndDescendants(id))
        var moved = spaces[from].allFolders.filter { folderIDs.contains($0.id) }
        for i in moved.indices where moved[i].id == id { moved[i].parentID = nil }
        let tabs = spaces[from].tabs.filter { $0.folderID.map(folderIDs.contains) ?? false }
        let tabIDs = Set(tabs.map(\.id))

        spaces[from].folders = spaces[from].allFolders.filter { !folderIDs.contains($0.id) }
        spaces[from].tabs.removeAll { tabIDs.contains($0.id) }
        spaces[from].splits = spaces[from].splits?.compactMap { split in
            var split = split
            split.tabIDs.removeAll { tabIDs.contains($0) }
            guard split.tabIDs.count >= 2 else { return nil }
            split.evenOut()
            return split
        }
        if let selected = spaces[from].selectedTabID, tabIDs.contains(selected) {
            spaces[from].selectedTabID = spaces[from].tabs.first { $0.isUnloaded != true }?.id
        }

        spaces[to].folders = spaces[to].allFolders + moved
        spaces[to].tabs.append(contentsOf: tabs)
        return spaces
    }
}
