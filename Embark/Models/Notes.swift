import Foundation

/// A note is a tab with words in it instead of a page, as in Arc. It lives in the sidebar
/// with the other tabs: in a folder, in a split, renamed, dragged about.
enum Note {
    /// What a note's tab has for an address; no page is ever loaded for it.
    static let url = URL(string: "embark://note")!
    static let untitled = "New Note"

    /// A note is called by its first line with something on it.
    static func title(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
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
