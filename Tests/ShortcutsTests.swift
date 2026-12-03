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
        #expect(Welcome.Step.hello.previous == nil && Welcome.Step.keys.next == nil)
        // Its keys show whatever the commands' shortcuts are.
        #expect(Welcome.keys.allSatisfy { ShortcutMap().shortcut(for: $0.command) != nil })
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
}
