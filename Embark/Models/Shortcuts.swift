import Foundation

extension PreferenceKey {
    /// The keyboard shortcuts changed in Settings ▸ Shortcuts (a ShortcutMap, as JSON).
    static let shortcuts = "shortcuts"
}

/// A key with modifiers, as a menu item's shortcut.
struct Shortcut: Codable, Hashable, Sendable {
    struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)
    }

    /// A character as typed without Shift ("t", "=", "2"), or one of `namedKeys`.
    var key: String
    var modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Keys known by name, and how a key cap shows them.
    static let namedKeys: [String: String] = [
        "left": "←", "right": "→", "up": "↑", "down": "↓",
        "return": "↩", "space": "Space", "tab": "⇥", "delete": "⌫", "escape": "⎋",
    ]

    /// The key caps, modifiers first in the Mac's usual order: ⌃ ⌥ ⇧ ⌘, then the key.
    var keyCaps: [String] {
        var caps: [String] = []
        if modifiers.contains(.control) { caps.append("⌃") }
        if modifiers.contains(.option) { caps.append("⌥") }
        if modifiers.contains(.shift) { caps.append("⇧") }
        if modifiers.contains(.command) { caps.append("⌘") }
        caps.append(Self.namedKeys[key] ?? key.uppercased())
        return caps
    }

    /// Why this can't be a command's shortcut, or nil if it can: it needs ⌘, ⌃ or ⌥ so that
    /// typing doesn't set it off, and some belong to the Mac or to things Embark keeps fixed.
    var problem: String? {
        if modifiers.isDisjoint(with: [.command, .control, .option]) { return "Add ⌘, ⌃ or ⌥ to it." }
        if Self.fixed.contains(self) { return "\(keyCaps.joined()) is kept for something else." }
        let isDigit = key.count == 1 && key >= "1" && key <= "9"
        if isDigit, modifiers == .command || modifiers == .control { return "\(keyCaps.joined()) goes to a tab or space." }
        return nil
    }

    /// Editing, the app's own and the tab switcher's shortcuts.
    private static let fixed: Set<Shortcut> = [
        Shortcut("q"), Shortcut(","), Shortcut("h"), Shortcut("m"), Shortcut("s"),
        Shortcut("c"), Shortcut("v"), Shortcut("x"), Shortcut("a"), Shortcut("z"), Shortcut("z", [.command, .shift]),
        Shortcut("tab", .control), Shortcut("tab", [.control, .shift]), Shortcut("tab", .command), Shortcut("space", .command),
    ]
}

/// What a keyboard shortcut can be set for in Settings ▸ Shortcuts.
enum ShortcutCommand: String, CaseIterable, Identifiable, Codable {
    case newTab, openLocation, closeTab, reopenClosedTab, newNote, quickNote, newFolder, addToFavorites
    case nextTab, previousTab, copyURL, copyMarkdownLink, clearToday
    case back, forward, reload, stop, find, findNext, findPrevious
    case zoomIn, zoomOut, actualSize, reader, capture, print, developerTools
    case nextSpace, previousSpace, toggleSidebar, library, downloads, history
    case newSplit, previousPane, nextPane
    case newWindow, newPrivateWindow

    var id: String { rawValue }

    enum Group: String, CaseIterable, Identifiable {
        case tabs = "Tabs", page = "Page", spaces = "Spaces and sidebar", split = "Split view", windows = "Windows"
        var id: String { rawValue }
        var commands: [ShortcutCommand] { ShortcutCommand.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .newTab, .openLocation, .closeTab, .reopenClosedTab, .newNote, .quickNote, .newFolder, .addToFavorites,
             .nextTab, .previousTab, .copyURL, .copyMarkdownLink, .clearToday: .tabs
        case .back, .forward, .reload, .stop, .find, .findNext, .findPrevious,
             .zoomIn, .zoomOut, .actualSize, .reader, .capture, .print, .developerTools: .page
        case .nextSpace, .previousSpace, .toggleSidebar, .library, .downloads, .history: .spaces
        case .newSplit, .previousPane, .nextPane: .split
        case .newWindow, .newPrivateWindow: .windows
        }
    }

    var title: String {
        switch self {
        case .newTab: "New tab or search"
        case .openLocation: "Open location"
        case .closeTab: "Close tab"
        case .reopenClosedTab: "Reopen closed tab"
        case .newNote: "New note"
        case .quickNote: "Quick note"
        case .newFolder: "New folder"
        case .addToFavorites: "Add to favorites"
        case .nextTab: "Next tab"
        case .previousTab: "Previous tab"
        case .copyURL: "Copy URL"
        case .copyMarkdownLink: "Copy URL as Markdown"
        case .clearToday: "Clear today's tabs"
        case .back: "Back"
        case .forward: "Forward"
        case .reload: "Reload"
        case .stop: "Stop loading"
        case .find: "Find on page"
        case .findNext: "Find next"
        case .findPrevious: "Find previous"
        case .zoomIn: "Zoom in"
        case .zoomOut: "Zoom out"
        case .actualSize: "Actual size"
        case .reader: "Reader"
        case .capture: "Capture"
        case .print: "Print"
        case .developerTools: "Developer tools"
        case .nextSpace: "Next space"
        case .previousSpace: "Previous space"
        case .toggleSidebar: "Toggle sidebar"
        case .library: "Library"
        case .downloads: "Downloads"
        case .history: "History"
        case .newSplit: "New split"
        case .previousPane: "Previous pane"
        case .nextPane: "Next pane"
        case .newWindow: "New window"
        case .newPrivateWindow: "New private window"
        }
    }

    /// The shortcut it comes with.
    var defaultShortcut: Shortcut {
        switch self {
        case .newTab: Shortcut("t")
        case .openLocation: Shortcut("l")
        case .closeTab: Shortcut("w")
        case .reopenClosedTab: Shortcut("t", [.command, .shift])
        case .newNote: Shortcut("n", .control)
        case .quickNote: Shortcut("n", [.control, .shift])
        case .newFolder: Shortcut("n", [.command, .option])
        case .addToFavorites: Shortcut("d")
        case .nextTab: Shortcut("down", [.command, .option])
        case .previousTab: Shortcut("up", [.command, .option])
        case .copyURL: Shortcut("c", [.command, .shift])
        case .copyMarkdownLink: Shortcut("c", [.command, .shift, .option])
        case .clearToday: Shortcut("k", [.command, .shift])
        case .back: Shortcut("[")
        case .forward: Shortcut("]")
        case .reload: Shortcut("r")
        case .stop: Shortcut(".")
        case .find: Shortcut("f")
        case .findNext: Shortcut("g")
        case .findPrevious: Shortcut("g", [.command, .shift])
        case .zoomIn: Shortcut("=")
        case .zoomOut: Shortcut("-")
        case .actualSize: Shortcut("0")
        case .reader: Shortcut("r", [.command, .shift])
        case .capture: Shortcut("2", [.command, .shift])
        case .print: Shortcut("p")
        case .developerTools: Shortcut("i", [.command, .option])
        case .nextSpace: Shortcut("right", [.command, .option])
        case .previousSpace: Shortcut("left", [.command, .option])
        case .toggleSidebar: Shortcut("b")
        case .library: Shortcut("l", [.command, .shift])
        case .downloads: Shortcut("j", [.command, .shift])
        case .history: Shortcut("y")
        case .newSplit: Shortcut("=", [.control, .shift])
        case .previousPane: Shortcut("[", [.control, .shift])
        case .nextPane: Shortcut("]", [.control, .shift])
        case .newWindow: Shortcut("n")
        case .newPrivateWindow: Shortcut("n", [.command, .shift])
        }
    }
}

/// Every command's shortcut: the defaults, with what was changed in Settings over them.
struct ShortcutMap: Equatable {
    /// A changed command: its new shortcut, or none at all.
    struct Change: Codable, Equatable {
        var shortcut: Shortcut?
    }

    /// By command; only the ones that differ from their default.
    private(set) var changes: [String: Change] = [:]

    init() {}

    /// From what's saved; anything unreadable is the defaults.
    init(data: Data) {
        if data.isEmpty {
            changes = [:]
        } else {
            changes = (try? JSONDecoder().decode([String: Change].self, from: data)) ?? [:]
        }
    }

    /// Reuses the last decoded map for identical saved bytes so menu updates don't re-parse JSON.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedPair: (data: Data, map: ShortcutMap)?

    static func cached(for data: Data) -> ShortcutMap {
        if data.isEmpty { return ShortcutMap() }
        cacheLock.lock()
        if let pair = cachedPair, pair.data == data {
            cacheLock.unlock()
            return pair.map
        }
        cacheLock.unlock()
        let map = ShortcutMap(data: data)
        cacheLock.lock()
        cachedPair = (data, map)
        cacheLock.unlock()
        return map
    }

    var data: Data { (try? JSONEncoder().encode(changes)) ?? Data() }

    func shortcut(for command: ShortcutCommand) -> Shortcut? {
        if let change = changes[command.rawValue] { return change.shortcut }
        return command.defaultShortcut
    }

    func isChanged(_ command: ShortcutCommand) -> Bool { changes[command.rawValue] != nil }

    /// The command a shortcut sets off.
    func command(for shortcut: Shortcut) -> ShortcutCommand? {
        ShortcutCommand.allCases.first { self.shortcut(for: $0) == shortcut }
    }

    /// Gives a command a shortcut (nil for none). A command that had it loses it, so no two
    /// share one. Returns that command, if there was one.
    @discardableResult
    mutating func set(_ shortcut: Shortcut?, for command: ShortcutCommand) -> ShortcutCommand? {
        var previous: ShortcutCommand?
        if let shortcut, let holder = self.command(for: shortcut), holder != command {
            store(nil, for: holder)
            previous = holder
        }
        store(shortcut, for: command)
        return previous
    }

    mutating func reset(_ command: ShortcutCommand) {
        set(command.defaultShortcut, for: command)
    }

    private mutating func store(_ shortcut: Shortcut?, for command: ShortcutCommand) {
        changes[command.rawValue] = shortcut == command.defaultShortcut ? nil : Change(shortcut: shortcut)
    }
}
