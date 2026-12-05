import SwiftUI

/// One line of the ⌘T bar or of the sidebar address field's suggestions.
enum OmniboxResult: Identifiable, Equatable {
    case tab(BrowserTab), favorite(Favorite), history(HistoryEntry), action(BrowserAction), go(URL), search(String), suggestion(String)

    var id: String {
        switch self {
        case .tab(let t): "tab-\(t.id)"
        case .favorite(let f): "fav-\(f.id)"
        case .history(let h): "history-\(h.id)"
        case .action(let a): "action-\(a.id)"
        case .go(let u): "go-\(u)"
        case .search(let q): "search-\(q)"
        case .suggestion(let q): "suggestion-\(q)"
        }
    }

    /// The page this result opens, if it is one.
    var pageURL: URL? {
        switch self {
        case .tab(let t): t.url
        case .favorite(let f): f.url
        case .history(let h): h.url
        case .go(let u): u
        case .action, .search, .suggestion: nil
        }
    }
}

/// What the ⌘T bar and the address field have in common: finding results and search suggestions.
enum Omnibox {
    /// Where results come from. The ⌘T bar finds actions and, with nothing typed, open tabs
    /// and recent pages; the address field is about addresses and searches.
    struct Sources {
        var actions = true
        var tabLimit = 5
        var recentWhenEmpty = true

        static let commandBar = Sources()
        static let addressField = Sources(actions: false, tabLimit: 3, recentWhenEmpty: false)
    }

    /// Combined suggestion payload so query + items update atomically (one result recompute, not two).
    struct SuggestionBatch: Equatable {
        var query = ""
        var items: [String] = []
    }

    /// Results for `query`, best first. Searching history goes through up to 20,000 pages, so
    /// this runs when the query or suggestions change, not on every redraw.
    @MainActor static func results(for query: String, sources: Sources, store: BrowserStore, pool: PagePool,
                                   suggestions: [String], suggestionsQuery: String) -> [OmniboxResult] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let space = store.selectedSpace else { return [] }
        var out: [OmniboxResult] = []
        out.reserveCapacity(sources.tabLimit + 10)

        // Empty query fast path (most common when pressing ⌘T): avoid lowercasing, filtering,
        // and temporary URL array allocations.
        if q.isEmpty {
            for tab in space.tabs.prefix(sources.tabLimit) {
                out.append(.tab(tab))
            }
            if sources.recentWhenEmpty, !store.isPrivate {
                var openSites = Set<String>()
                openSites.reserveCapacity(space.tabs.count + space.favorites.count)
                for tab in space.tabs { openSites.insert(History.site(of: tab.url)) }
                for fav in space.favorites { openSites.insert(History.site(of: fav.url)) }
                for entry in pool.history.history.recentSites(profileID: nil, excluding: openSites, limit: 4) {
                    out.append(.history(entry))
                }
            }
            return out
        }

        if let url = url(from: q) { out.append(.go(url)) }
        // While splitting, only pages make sense.
        if sources.actions, store.pendingSplitTabID == nil {
            for action in BrowserAction.matching(q).prefix(3) {
                out.append(.action(action))
            }
        }
        var tabMatches = 0
        for tab in space.tabs {
            if tab.displayTitle.range(of: q, options: .caseInsensitive) != nil
                || tab.title.range(of: q, options: .caseInsensitive) != nil
                || tab.url.absoluteString.range(of: q, options: .caseInsensitive) != nil {
                out.append(.tab(tab))
                tabMatches += 1
                if tabMatches >= sources.tabLimit { break }
            }
        }
        var favMatches = 0
        for fav in space.favorites {
            if fav.title.range(of: q, options: .caseInsensitive) != nil {
                out.append(.favorite(fav))
                favMatches += 1
                if favMatches >= 3 { break }
            }
        }
        // Pages already open as a tab or favorite show up above instead.
        var open = Set<URL>()
        open.reserveCapacity(space.tabs.count + space.favorites.count)
        for tab in space.tabs { open.insert(tab.url) }
        for fav in space.favorites { open.insert(fav.url) }
        // History here is shared by every profile, so the bar suggests the same pages in any space.
        var historyMatches = 0
        for entry in History.uniquePages(pool.history.search(q, limit: 24)) where !open.contains(entry.url) {
            out.append(.history(entry))
            historyMatches += 1
            if historyMatches >= 5 { break }
        }
        out.append(.search(q))
        if suggestionsQuery == q {
            for item in suggestions where item != q { out.append(.suggestion(item)) }
        }
        return out
    }

    /// The search engine's suggestions for `query` once typing pauses, or nil if typing went on
    /// (the caller's task was cancelled). Addresses, and private windows, don't ask.
    static func suggestions(for query: String, isPrivate: Bool) async -> [String]? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !isPrivate, url(from: q) == nil else { return [] }
        try? await Task.sleep(for: .milliseconds(75))
        guard !Task.isCancelled else { return nil }
        let fetched = await SearchSuggestions.fetch(q)
        return Task.isCancelled ? nil : fetched
    }

    /// Treats "example.com" or a full URL as an address; anything with spaces is a search.
    static func url(from text: String) -> URL? {
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return URL(string: text) }
        // Browser pages: chrome://extensions and chrome://settings open Kite's Settings, extension
        // pages open as tabs.
        let lower = text.lowercased()
        if lower.hasPrefix("chrome://") || lower.hasPrefix("chrome-extension://") || lower.hasPrefix("about:") {
            return URL(string: text)
        }
        guard text.contains("."), let url = URL(string: "https://\(text)"), url.host() != nil else { return nil }
        return url
    }

    /// The address a result goes to when it replaces the current page, if it isn't a tab switch.
    static func destination(of result: OmniboxResult) -> URL? {
        switch result {
        case .history(let entry): entry.url
        case .go(let url): url
        case .search(let q), .suggestion(let q): SearchEngine.current().url(searching: q)
        case .tab, .favorite, .action: nil
        }
    }
}

/// A result as a row: an icon tile, a title with the address under it, and what picking it
/// does. The highlighted row fills with the space's color, as in Arc.
struct OmniboxRow: View, Equatable {
    let result: OmniboxResult
    let isHighlighted: Bool
    let accent: Color
    /// The sidebar's address field is narrow: smaller rows, no action label.
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 9 : 12) {
            icon
                .frame(width: compact ? 22 : 30, height: compact ? 22 : 30)
                .background {
                    RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous)
                        .fill(tileFill)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: compact ? 13 : 14, weight: .medium))
                    .lineLimit(1)
                if let subtitle, !compact || !isSearch {
                    Text(subtitle)
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if !compact {
                Text(detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                if isHighlighted {
                    Image(systemName: "return")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 18)
                        .background(.white.opacity(0.22), in: .rect(cornerRadius: 5))
                }
            }
        }
        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, compact ? 7 : 10)
        .frame(height: compact ? 36 : 48)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous).fill(accent.gradient)
            }
        }
        .contentShape(.rect)
    }

    /// Site icons are drawn for white, so on the highlighted (accent) row their tile turns
    /// near-white; symbol glyphs keep a faint tile since they're drawn in white there.
    private var tileFill: AnyShapeStyle {
        guard isHighlighted else { return AnyShapeStyle(.primary.opacity(0.06)) }
        return showsFavicon ? AnyShapeStyle(.white.opacity(0.92)) : AnyShapeStyle(.white.opacity(0.22))
    }

    private var showsFavicon: Bool {
        switch result {
        case .tab, .favorite, .history: true
        case .action, .go, .search, .suggestion: false
        }
    }

    private var isSearch: Bool {
        if case .search = result { return true }
        if case .suggestion = result { return true }
        return false
    }

    @ViewBuilder private var icon: some View {
        let symbolSize: CGFloat = compact ? 11 : 13
        switch result {
        case .tab(let tab): FaviconView(url: tab.url, size: compact ? 14 : 16)
        case .favorite(let fav): FaviconView(url: fav.url, size: compact ? 14 : 16)
        case .history(let entry): FaviconView(url: entry.url, size: compact ? 14 : 16)
        case .action(let action): Image(systemName: action.symbol).font(.system(size: symbolSize, weight: .medium))
        case .go: Image(systemName: "globe").font(.system(size: symbolSize, weight: .medium))
        case .search, .suggestion: Image(systemName: "magnifyingglass").font(.system(size: symbolSize, weight: .medium))
        }
    }

    private var title: String {
        switch result {
        case .tab(let tab): tab.displayTitle.isEmpty ? (tab.url.host() ?? tab.url.absoluteString) : tab.displayTitle
        case .favorite(let fav): fav.title
        case .history(let entry): entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title
        case .action(let action): action.title
        case .go(let url): Self.displayAddress(url)
        case .search(let q), .suggestion(let q): q
        }
    }

    private var subtitle: String? {
        switch result {
        case .tab(let tab): Self.displayAddress(tab.url)
        case .favorite(let fav): Self.displayAddress(fav.url)
        case .history(let entry): Self.displayAddress(entry.url)
        case .action, .go: nil
        // Only the typed search names the engine; repeating it under every suggestion is noise.
        case .search: SearchEngine.current().title
        case .suggestion: nil
        }
    }

    private var detail: String {
        switch result {
        case .tab: "Switch to Tab"
        case .favorite: "Favorite"
        case .history: "Open"
        case .action: "Run"
        case .go: "Open"
        case .search: "Search"
        case .suggestion: "Search"
        }
    }

    /// "example.com/path" without the scheme or a lone trailing slash.
    static func displayAddress(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
