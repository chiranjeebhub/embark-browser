import Foundation
import Testing

struct LibraryNotesTests {
    private func note(_ text: String, minutesAgo: Double, folder: Folder.ID? = nil) -> BrowserTab {
        var tab = BrowserTab.newNote()
        tab.note = text
        tab.title = Note.title(for: text)
        tab.lastActive = Date.now.addingTimeInterval(-minutesAgo * 60)
        tab.folderID = folder
        return tab
    }

    @Test func listsEveryNoteInEverySpaceLastUsedFirst() {
        let groceries = note("Groceries\nmilk\neggs", minutesAgo: 30)
        let ideas = note("Ideas\nA browser that gets out of the way", minutesAgo: 2, folder: UUID())
        var work = Space(name: "Work", profileID: UUID())
        work.tabs = [BrowserTab(title: "Site", url: URL(string: "https://example.com")!), ideas]
        var home = Space(name: "Home", profileID: UUID())
        home.tabs = [groceries]

        let items = LibraryNotes.items(in: [home, work])
        #expect(items.map(\.id) == [ideas.id, groceries.id])
        #expect(items.map(\.spaceName) == ["Work", "Home"])
        #expect(items[1].title == "Groceries")
        #expect(items[1].preview == "milk eggs")
    }

    @Test func searchesTitlesAndText() {
        var space = Space(name: "S", profileID: UUID())
        space.tabs = [note("Trip\nbook the flight", minutesAgo: 1), note("Meeting\nagenda", minutesAgo: 2)]
        #expect(LibraryNotes.items(in: [space], matching: "FLIGHT").map(\.title) == ["Trip"])
        #expect(LibraryNotes.items(in: [space], matching: "meet").map(\.title) == ["Meeting"])
        #expect(LibraryNotes.items(in: [space], matching: "nothing").isEmpty)
    }

    @Test func previewSkipsTheTitleAndBlankLines() {
        #expect(LibraryNotes.preview(of: "\n  Title \n\n first  \nsecond") == "first second")
        #expect(LibraryNotes.preview(of: "Only a title").isEmpty)
    }

    @Test func pinnedNotesComeFirstUnderPinned() {
        var pinned = note("Pinned plan", minutesAgo: 600)
        pinned.isPinnedNote = true
        let recent = note("Recent", minutesAgo: 1)
        var space = Space(name: "S", profileID: UUID())
        space.tabs = [recent, pinned]
        let groups = LibraryNotes.groups(LibraryNotes.items(in: [space]))
        #expect(groups.first?.title == "Pinned")
        #expect(groups.first?.items.map(\.id) == [pinned.id])
        #expect(groups.dropFirst().flatMap(\.items).map(\.id) == [recent.id])
        #expect(LibraryNotes.groups(LibraryNotes.items(in: [Space(name: "E", profileID: UUID())])).isEmpty)
    }
}
