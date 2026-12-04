import Foundation
import Testing

struct ShortcutsTests {
    @Test func defaultsAreAllDifferentAndAllowed() {
        let defaults = ShortcutCommand.allCases.map(\.defaultShortcut)
        #expect(Set(defaults).count == defaults.count)
        #expect(defaults.allSatisfy { $0.problem == nil })
    }

    @Test func keyCapsPutModifiersInTheMacsOrder() {
        #expect(Shortcut("t").keyCaps == ["⌘", "T"])
        #expect(Shortcut("left", [.command, .option]).keyCaps == ["⌥", "⌘", "←"])
        #expect(Shortcut("=", [.shift, .control]).keyCaps == ["⌃", "⇧", "="])
    }

    @Test func aShortcutNeedsAModifierAndMustNotBeAFixedOne() {
        #expect(Shortcut("t", []).problem != nil)
        #expect(Shortcut("t", .shift).problem != nil)
        #expect(Shortcut("q").problem != nil)
        #expect(Shortcut("3").problem != nil)
        #expect(Shortcut("3", .control).problem != nil)
        #expect(Shortcut("3", [.command, .shift]).problem == nil)
        #expect(Shortcut("e", .control).problem == nil)
    }

    @Test func aChangedShortcutIsKeptAndTakenFromWhoeverHadIt() {
        var map = ShortcutMap()
        #expect(map.shortcut(for: .newTab) == Shortcut("t"))
        // ⌘R is Reload's; giving it to Reader leaves Reload with none.
        #expect(map.set(Shortcut("r"), for: .reader) == .reload)
        #expect(map.shortcut(for: .reader) == Shortcut("r"))
        #expect(map.shortcut(for: .reload) == nil)
        #expect(map.command(for: Shortcut("r")) == .reader)
        #expect(map.isChanged(.reload) && map.isChanged(.reader))
        // It survives saving and loading.
        #expect(ShortcutMap(data: map.data) == map)
        // Reset takes ⌘R back for Reload; Reader is left with none until it's reset too.
        map.reset(.reload)
        #expect(map.shortcut(for: .reload) == Shortcut("r"))
        #expect(map.shortcut(for: .reader) == nil)
        map.reset(.reader)
        #expect(map == ShortcutMap())
        // Removing one.
        map.set(nil, for: .print)
        #expect(map.shortcut(for: .print) == nil)
        #expect(ShortcutMap(data: Data("junk".utf8)) == ShortcutMap())
    }

    @Test func onlyAnUnusedBrowserGetsTheWelcome() {
        #expect(Welcome.isFirstRun(seen: false, isFirstLaunch: true))
        #expect(!Welcome.isFirstRun(seen: true, isFirstLaunch: true))
        #expect(!Welcome.isFirstRun(seen: false, isFirstLaunch: false))
        #expect(Welcome.isFirstRun(seen: false, isFirstLaunch: false, inProgress: true))
        #expect(!Welcome.isFirstRun(seen: true, isFirstLaunch: false, inProgress: true))
        #expect(Welcome.resumeStep(saved: nil) == .hello)
        #expect(Welcome.resumeStep(saved: Welcome.Step.bringOver.rawValue) == .bringOver)
        #expect(Welcome.resumeStep(saved: 99) == .hello)
        #expect(Welcome.Step.hello.previous == nil && Welcome.Step.ready.next == nil)
        #expect(Welcome.Curtain.phase(elapsed: 0) == .waiting && Welcome.Curtain.phase(elapsed: 1) == .covering)
        #expect(Welcome.Curtain.phase(elapsed: Welcome.Curtain.hold) == .leaving && Welcome.Curtain.sweep < Welcome.Curtain.hold)
        #expect(Welcome.Step.hello.position == nil && Welcome.Step.ready.position == nil)
        #expect(Welcome.Step.bringOver.position.map { [$0.index, $0.count] } == [1, 4])
        #expect(Welcome.Step.tour.position.map { [$0.index, $0.count] } == [4, 4])
        // The tour shows whatever its commands' shortcuts are, and goes round by itself.
        #expect(Welcome.tour.allSatisfy { stop in stop.command.map { ShortcutMap().shortcut(for: $0) != nil } ?? true })
        #expect(Welcome.stopIndex(elapsed: 0) == 0)
        #expect(Welcome.stopIndex(elapsed: 3.3) == 1)
        #expect(Welcome.stopIndex(elapsed: 3.2 * Double(Welcome.tour.count) + 0.1) == 0)
    }

    @Test func aNoteIsNamedByItsFirstLineAndIsNeverArchived() {
        #expect(Note.title(for: "") == Note.untitled)
        #expect(Note.title(for: "\n  \n  Groceries  \nmilk") == "Groceries")
        #expect(Note.title(for: String(repeating: "a", count: 100)).count == 60)
        var space = Space(name: "Personal", tint: .blue, profileID: UUID())
        var note = BrowserTab.newNote()
        note.lastActive = .distantPast
        var page = BrowserTab(title: "A", url: URL(string: "https://a.com")!)
        page.lastActive = .distantPast
        space.tabs = [note, page]
        space.updateNote(note.id, text: "Ideas\nfirst")
        #expect(space.tabs[0].title == "Ideas" && space.tabs[0].note == "Ideas\nfirst")
        // Typing in a page's tab does nothing.
        space.updateNote(page.id, text: "x")
        #expect(space.tabs[1].note == nil)
        space.tabs[0].lastActive = .distantPast
        #expect(space.archiveTabs(openedBefore: .now, limit: 10) == [page.id])
        #expect(space.tabs.map(\.id) == [note.id])
        // Saved state from before notes still loads.
        let old = Data(#"{"id":"\#(UUID().uuidString)","title":"A","url":"https://a.com","lastActive":0}"#.utf8)
        #expect((try? JSONDecoder().decode(BrowserTab.self, from: old))?.isNote == false)
    }

    @Test func aFoldersPanelListsItsTabsNewestFirstAndSearchesThem() {
        var space = Space(name: "Work", tint: .blue, profileID: UUID())
        let docs = Folder(name: "Docs")
        var sub = Folder(name: "Sub")
        sub.parentID = docs.id
        space.folders = [docs, sub]
        let now = Date(timeIntervalSince1970: 100_000)
        func tab(_ title: String, _ url: String, _ folder: Folder.ID?, ago: TimeInterval) -> BrowserTab {
            var tab = BrowserTab(title: title, url: URL(string: url)!)
            tab.folderID = folder
            tab.lastActive = now.addingTimeInterval(-ago)
            return tab
        }
        space.tabs = [tab("Old", "https://old.com", docs.id, ago: 3600), tab("New", "https://new.com", sub.id, ago: 60),
                      tab("Loose", "https://loose.com", nil, ago: 1)]
        #expect(FolderPeek.tabs(in: space, folder: docs.id).map(\.title) == ["New", "Old"])
        #expect(FolderPeek.tabs(in: space, folder: sub.id).map(\.title) == ["New"])
        #expect(FolderPeek.tabs(in: space, folder: docs.id, query: "OLD").map(\.title) == ["Old"])
        #expect(FolderPeek.tabs(in: space, folder: docs.id, query: "new.com").map(\.title) == ["New"])
        #expect(FolderPeek.tabs(in: space, folder: docs.id, query: "loose").isEmpty)
        #expect(FolderPeek.age(of: now.addingTimeInterval(-20), now: now) == "Just now")
        #expect(FolderPeek.age(of: now.addingTimeInterval(-60), now: now) == "1 minute ago")
        #expect(FolderPeek.age(of: now.addingTimeInterval(-11 * 60), now: now) == "11 minutes ago")
        #expect(FolderPeek.age(of: now.addingTimeInterval(-17 * 3600), now: now) == "17 hours ago")
        #expect(FolderPeek.age(of: now.addingTimeInterval(-3 * 86400), now: now) == "3 days ago")
    }
}
