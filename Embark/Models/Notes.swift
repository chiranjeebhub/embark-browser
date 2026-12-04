import Foundation

/// A note is a tab with words in it instead of a page, as in Arc. It lives in the sidebar
/// with the other tabs: in a folder, in a split, renamed, dragged about.
enum Note {
    /// What a note's tab has for an address; no page is ever loaded for it.
    static let url = URL(string: "embark://note")!
    static let untitled = "New Note"

    /// A note is called by its first line with words on it, its Markdown marks left out.
    static func title(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { NoteMarkdown.plainText(String($0)) }
            .first { !$0.isEmpty } ?? ""
        return line.isEmpty ? untitled : String(line.prefix(60))
    }
}

extension BrowserTab {
    var isNote: Bool { note != nil }

    static func newNote() -> BrowserTab {
        var tab = BrowserTab(title: Note.untitled, url: Note.url)
        tab.note = ""
        return tab
    }
}

extension Space {
    /// Saves what's typed in a note and names its tab after the first line.
    mutating func updateNote(_ id: BrowserTab.ID, text: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id && $0.isNote }) else { return }
        tabs[index].note = text
        tabs[index].title = Note.title(for: text)
        tabs[index].lastActive = .now
    }
}

/// The Library's Notes: every note in every space, last edited first.
enum LibraryNotes {
    struct Item: Identifiable, Equatable {
        let tab: BrowserTab
        let spaceID: Space.ID
        let spaceName: String
        let spaceIcon: String?
        var id: BrowserTab.ID { tab.id }
        /// A name given in the sidebar, else the note's first line.
        var title: String { tab.customTitle ?? Note.title(for: tab.note ?? "") }
        /// The first line of text after the title, for the row's second line.
        var preview: String { LibraryNotes.preview(of: tab.note ?? "") }
    }

    /// Pinned notes first, under "Pinned", then the rest by day.
    static func groups(_ items: [Item], now: Date = .now) -> [(title: String, items: [Item])] {
        let pinned = items.filter { $0.tab.isPinnedNote == true }
        let rest = items.filter { $0.tab.isPinnedNote != true }
        return (pinned.isEmpty ? [] : [("Pinned", pinned)]) + LibraryGroups.grouped(rest, now: now) { $0.tab.lastActive }
    }

    static func items(in spaces: [Space], matching query: String = "") -> [Item] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return spaces.flatMap { space in
            space.tabs.filter(\.isNote).map { Item(tab: $0, spaceID: space.id, spaceName: space.name, spaceIcon: space.icon) }
        }
        .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || ($0.tab.note ?? "").localizedCaseInsensitiveContains(query) }
        .sorted { $0.tab.lastActive > $1.tab.lastActive }
    }

    /// The text after the first line, on one line, or nothing for a note that's only a title.
    static func preview(of text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { NoteMarkdown.plainText(String($0)) }
            .filter { !$0.isEmpty }
        return String(lines.dropFirst().joined(separator: " ").prefix(120))
    }
}
