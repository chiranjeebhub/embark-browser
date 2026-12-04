import SwiftUI

/// A browsing profile: its own cookies, logins, cache and history on disk.
struct Profile: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    /// Extensions shown as tiles at the top of the extensions popover, in order. Optional so
    /// older saved state loads.
    var pinnedExtensionIDs: [String]?
    /// The color of the profile's badge. Optional so older saved state loads.
    var tint: SpaceTint?
    /// A private window's profile: nothing it does is kept after the window closes.
    var isPrivate: Bool?
}

/// A site pinned to a space's favorites grid. Like Arc, a favorite is its own tab: it has its
/// own page, separate from the tab list.
struct Favorite: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    /// Where the favorite starts. Its page may have navigated elsewhere since.
    var url: URL
    /// The favorite's page, made the first time it's opened (or brought along when a tab is
    /// pinned). Optional so older saved state loads.
    var tab: BrowserTab?
}

/// An open page in a space's tab list.
struct BrowserTab: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
    var lastActive = Date.now
    /// The folder the tab is in; nil for the space's loose tabs.
    var folderID: Folder.ID?
    /// A folder's tab whose page was closed: it stays in the folder, dimmed, until reopened.
    /// Optional so older saved state loads.
    var isUnloaded: Bool?
    /// A name given in the sidebar, shown instead of the page's title. Optional so older
    /// saved state loads.
    var customTitle: String?
    /// The words of a note (see Note); nil for a page. Optional so older saved state loads.
    var note: String?
    /// A note pinned to the top of the Library's Notes. Optional so older saved state loads.
    var isPinnedNote: Bool?

    /// What the sidebar, switcher and command bar call the tab.
    var displayTitle: String { customTitle ?? title }
}

/// A space groups favorites and tabs under one profile and one theme.
struct Space: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    /// The color saved before themes; `theme` replaces it (see `resolvedTheme`).
    var tint: SpaceTint?
    /// Colors, grain and appearance. nil for state saved before themes.
    var theme: SpaceTheme?
    /// Shown in the space switcher: one of Embark's icons, or text (see `SpaceIcon.Kind`). nil shows the
    /// name's first letter.
    var icon: String?
    var profileID: Profile.ID
    var favorites: [Favorite] = []
    var tabs: [BrowserTab] = []
    var selectedTabID: BrowserTab.ID?
    /// Recently closed tabs, newest last, for the Library. Optional so older saved state loads.
    var recentlyClosed: [BrowserTab]?
    /// Tabs shown side by side. Optional so older saved state loads.
    var splits: [Split]?
    /// Folders in the tab list, siblings in this order. Optional so older saved state loads.
    var folders: [Folder]?
    /// The photo behind the new tab page. nil is the picture of the day.
    var wallpaper: Wallpaper?
}

/// Two to four tabs of a space shown side by side (or stacked) as one item in the tab list.
/// The panes stay ordinary tabs; the space's selected tab is the active pane.
struct Split: Identifiable, Codable, Hashable {
    var id = UUID()
    var tabIDs: [BrowserTab.ID]
    var isVertical = false
    /// Each pane's share of the space, summing to 1.
    var fractions: [Double]
    /// A name given in the sidebar; the row shows it instead of the panes' titles.
    var name: String?
    /// An emoji or symbol shown before the name.
    var icon: String?

    static let maxPanes = 4

    init(tabIDs: [BrowserTab.ID], isVertical: Bool = false) {
        self.tabIDs = tabIDs
        self.isVertical = isVertical
        fractions = Array(repeating: 1 / Double(tabIDs.count), count: tabIDs.count)
    }

    mutating func evenOut() {
        fractions = Array(repeating: 1 / Double(tabIDs.count), count: tabIDs.count)
    }
}

enum SpaceIcon {
    /// Emoji offered in the icon picker; any other can be typed.
    static let emoji = [
        "💼", "🏠", "🎓", "🧪", "🎨", "🎧", "🛒", "✈️", "📚", "💡", "🚀", "🌱",
        "🔥", "⭐️", "❤️", "🎮", "📈", "🧘", "☕️", "🌙", "🐶", "⚽️", "🍳", "🏝️",
        "💻", "📷", "🎬", "🎵", "🧠", "💰", "🏋️", "🌍", "🌸", "🍀", "⚡️", "🦄",
    ]

    /// What a space's `icon` holds.
    enum Kind: Equatable {
        /// An icon from Embark's own set (`SpaceIconPack`), saved as "icon:" and its name.
        case pack(String)
        /// An SF Symbol name, as saved before Embark had its own icons.
        case symbol(String)
        /// An emoji or up to two letters, saved as "text:" and the text.
        case text(String)
        /// None: the space's first letter.
        case initial
    }

    private static let textPrefix = "text:"
    private static let packPrefix = "icon:"

    static func kind(of icon: String?) -> Kind {
        guard let icon, !icon.isEmpty else { return .initial }
        if icon.hasPrefix(textPrefix) {
            let text = String(icon.dropFirst(textPrefix.count))
            return text.isEmpty ? .initial : .text(text)
        }
        if icon.hasPrefix(packPrefix) {
            let name = String(icon.dropFirst(packPrefix.count))
            return SpaceIconPack.names.contains(name) ? .pack(name) : .initial
        }
        // Symbols picked before Embark had its own icons show as the matching one, so every
        // space's icon is drawn the same way.
        if let name = legacySymbols[icon] { return .pack(name) }
        return .symbol(icon)
    }

    /// The `icon` value for an icon from Embark's set.
    static func pack(_ name: String) -> String { packPrefix + name }

    /// The `icon` value for text: an emoji, or one or two letters. Empty text means none.
    static func text(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : textPrefix + String(trimmed.prefix(2))
    }

    /// Icons that fit a space's name, best first, as `icon` values: "Work" suggests a briefcase.
    static func suggestions(for name: String) -> [String] {
        let words = name.lowercased().split { !$0.isLetter }.map(String.init)
        var result: [String] = []
        for word in words {
            // Short keywords must match a whole word, so "me" doesn't match "meeting".
            for (keywords, icons) in keywordIcons
            where keywords.contains(where: { word == $0 || ($0.count >= 3 && word.hasPrefix($0)) }) {
                for icon in icons.map(pack) where !result.contains(icon) { result.append(icon) }
            }
        }
        return result
    }

    private static let keywordIcons: [([String], [String])] = [
        (["work", "job", "office", "business", "client"], ["briefcase", "building-2", "chart-line"]),
        (["home", "personal", "family", "life", "me"], ["house", "users", "heart"]),
        (["study", "school", "class", "uni", "college", "learn", "course"], ["graduation-cap", "book-open", "brain"]),
        (["read", "book", "news"], ["book-open", "library", "newspaper"]),
        (["code", "dev", "program", "engineer", "project", "side", "build"], ["code", "square-terminal", "hammer"]),
        (["design", "art", "draw", "paint", "creative"], ["paintbrush", "palette", "pen-tool"]),
        (["shop", "buy", "store"], ["shopping-cart", "store", "credit-card"]),
        (["money", "finance", "bank", "invest", "budget", "tax"], ["wallet", "piggy-bank", "trending-up"]),
        (["travel", "trip", "vacation", "holiday", "flight"], ["plane", "map", "globe"]),
        (["music", "song", "audio", "podcast"], ["music", "headphones", "mic"]),
        (["game", "gaming", "play", "fun"], ["gamepad-2", "joystick", "dices"]),
        (["photo", "camera", "picture"], ["camera", "aperture", "image"]),
        (["video", "movie", "film", "watch", "stream"], ["clapperboard", "popcorn", "tv"]),
        (["health", "fitness", "gym", "sport", "run", "workout"], ["dumbbell", "footprints", "heart-pulse"]),
        (["food", "cook", "recipe", "kitchen"], ["cooking-pot", "utensils", "coffee"]),
        (["research", "science", "lab"], ["flask-conical", "atom", "microscope"]),
        (["idea", "think", "note"], ["lightbulb", "sparkles", "notebook-pen"]),
        (["mail", "email", "chat", "social"], ["mail", "messages-square", "users-round"]),
        (["pet", "dog", "cat"], ["paw-print", "dog", "cat"]),
        (["private", "secret", "incognito"], ["venetian-mask", "glasses", "lock-keyhole"]),
    ]

    /// The symbols Embark offered before it had its own icons, and the icon each now shows as.
    static let legacySymbols: [String: String] = [
        "house.fill": "house", "briefcase.fill": "briefcase", "person.fill": "smile", "person.2.fill": "users",
        "graduationcap.fill": "graduation-cap", "book.fill": "book-open", "books.vertical.fill": "library",
        "newspaper.fill": "newspaper", "hammer.fill": "hammer", "wrench.and.screwdriver.fill": "toolbox",
        "chevron.left.forwardslash.chevron.right": "code", "terminal.fill": "square-terminal",
        "paintbrush.fill": "paintbrush", "paintpalette.fill": "palette", "pencil.and.scribble": "pen-tool",
        "camera.fill": "camera", "photo.fill": "image", "film.fill": "clapperboard", "music.note": "music",
        "headphones": "headphones", "gamecontroller.fill": "gamepad-2", "tv.fill": "tv",
        "cart.fill": "shopping-cart", "bag.fill": "shopping-basket", "creditcard.fill": "credit-card",
        "banknote.fill": "wallet", "chart.line.uptrend.xyaxis": "chart-line", "chart.pie.fill": "chart-pie",
        "building.2.fill": "building-2", "storefront.fill": "store", "airplane": "plane",
        "car.fill": "car", "map.fill": "map", "globe.americas.fill": "earth",
        "heart.fill": "heart", "star.fill": "star", "flag.fill": "flag", "bookmark.fill": "bookmark",
        "leaf.fill": "leaf", "tree.fill": "tree-deciduous", "flame.fill": "flame", "bolt.fill": "zap", "drop.fill": "droplet",
        "sun.max.fill": "sun", "moon.fill": "moon", "cloud.fill": "cloud", "sparkles": "sparkles",
        "wand.and.stars": "wand-sparkles", "lightbulb.fill": "lightbulb", "brain.head.profile": "brain", "atom": "atom",
        "flask.fill": "flask-conical", "stethoscope": "stethoscope", "figure.run": "footprints",
        "dumbbell.fill": "dumbbell", "fork.knife": "utensils", "cup.and.saucer.fill": "coffee",
        "pawprint.fill": "paw-print", "gift.fill": "gift", "calendar": "calendar-days", "envelope.fill": "mail",
        "bubble.left.and.bubble.right.fill": "messages-square", "lock.fill": "lock-keyhole", "shield.fill": "shield",
        "eyeglasses": "glasses",
    ]
}

enum SpaceTint: String, Codable, CaseIterable {
    case purple, indigo, blue, teal, green, yellow, orange, red, pink, graphite

    var color: Color {
        switch self {
        case .purple: Color(red: 0.54, green: 0.31, blue: 0.85)
        case .indigo: Color(red: 0.35, green: 0.34, blue: 0.84)
        case .blue: Color(red: 0.04, green: 0.39, blue: 0.85)
        case .teal: Color(red: 0.06, green: 0.58, blue: 0.53)
        case .green: Color(red: 0.2, green: 0.63, blue: 0.32)
        case .yellow: Color(red: 0.84, green: 0.63, blue: 0.08)
        case .orange: Color(red: 0.91, green: 0.35, blue: 0.05)
        case .red: Color(red: 0.84, green: 0.2, blue: 0.23)
        case .pink: Color(red: 0.86, green: 0.15, blue: 0.47)
        case .graphite: Color(red: 0.35, green: 0.36, blue: 0.40)
        }
    }
}

extension Profile {
    /// Profiles no space uses that share a name with another profile, left behind by earlier
    /// installs that each added their own Personal and Work. The first of each name is kept, so
    /// a profile someone made and named themselves stays, used or not.
    static func leftoverDuplicates(_ profiles: [Profile], spaces: [Space]) -> Set<Profile.ID> {
        let used = Set(spaces.map(\.profileID))
        var keptNames = Set(profiles.filter { used.contains($0.id) }.map { $0.name.lowercased() })
        var drop = Set<Profile.ID>()
        for profile in profiles where profile.isPrivate != true && !used.contains(profile.id) {
            let name = profile.name.lowercased()
            if keptNames.contains(name) { drop.insert(profile.id) } else { keptNames.insert(name) }
        }
        return drop
    }
}
