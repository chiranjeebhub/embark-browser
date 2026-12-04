import Foundation
import Testing

struct NoteSyncTests {
    private let profile = Profile(name: "Personal", tint: .blue)
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 2_000)
    private let t2 = Date(timeIntervalSince1970: 3_000)

    private func note(_ text: String) -> BrowserTab {
        var tab = BrowserTab.newNote()
        tab.note = text
        tab.title = Note.title(for: text)
        return tab
    }

    @Test func notesInTodaySyncBetweenMacs() {
        let base = Space(name: "Personal", profileID: profile.id)
        let start = CloudSync.capture(profiles: [profile], spaces: [base], previous: nil, now: t0)

        // Mac A writes a note in Today.
        var spaceA = base
        let trip = note("Trip\nbook flights")
        spaceA.tabs = [trip]
        let snapA = CloudSync.capture(profiles: [profile], spaces: [spaceA], previous: start, now: t1)
        #expect(snapA.spaces[0].notes?.map(\.text) == ["Trip\nbook flights"])

        // Mac B, which hasn't seen it, gets it.
        let merged = CloudSync.merge(local: start, remote: snapA)
        let applied = CloudSync.apply(merged, to: [profile], spaces: [base])
        let arrived = applied.spaces[0].tabs.first { $0.id == trip.id }
        #expect(arrived?.isNote == true)
        #expect(arrived?.note == "Trip\nbook flights")
        #expect(arrived?.folderID == nil)
        #expect(applied.changed)
    }

    @Test func editsWinByTimeAndDeletionsCarryOver() {
        let shared = note("Groceries\nmilk")
        var space = Space(name: "Personal", profileID: profile.id)
        space.tabs = [shared]
        let base = CloudSync.capture(profiles: [profile], spaces: [space], previous: nil, now: t0)

        // Mac A edits it later than Mac B's edit.
        var spaceA = space
        spaceA.tabs[0].note = "Groceries\nmilk, eggs"
        var spaceB = space
        spaceB.tabs[0].note = "Groceries\nbread"
        let snapB = CloudSync.capture(profiles: [profile], spaces: [spaceB], previous: base, now: t1)
        let snapA = CloudSync.capture(profiles: [profile], spaces: [spaceA], previous: base, now: t2)
        #expect(CloudSync.merge(local: snapB, remote: snapA).spaces[0].notes?.first?.text == "Groceries\nmilk, eggs")

        // Mac A deletes it: it goes from Mac B too.
        var emptied = space
        emptied.tabs = []
        let deleted = CloudSync.capture(profiles: [profile], spaces: [emptied], previous: base, now: t2)
        let merged = CloudSync.merge(local: base, remote: deleted)
        #expect(merged.spaces[0].notes?.isEmpty == true)
        #expect(CloudSync.apply(merged, to: [profile], spaces: [space]).spaces[0].tabs.isEmpty)
    }

    @Test func aNoteNotSyncedYetStays() {
        let base = Space(name: "Personal", profileID: profile.id)
        let snapshot = CloudSync.capture(profiles: [profile], spaces: [base], previous: nil, now: t0)
        var local = base
        let fresh = note("Just written")
        let page = BrowserTab(title: "Site", url: URL(string: "https://example.com")!)
        local.tabs = [fresh, page]
        let applied = CloudSync.apply(snapshot, to: [profile], spaces: [local])
        #expect(applied.spaces[0].tabs.map(\.id) == [fresh.id, page.id])
    }

    @Test func lastUsedTimeAloneIsNotAChange() {
        var space = Space(name: "Personal", profileID: profile.id)
        space.tabs = [note("Idea")]
        let base = CloudSync.capture(profiles: [profile], spaces: [space], previous: nil, now: t0)
        space.tabs[0].lastActive = t2
        space.selectedTabID = space.tabs[0].id
        #expect(CloudSync.capture(profiles: [profile], spaces: [space], previous: base, now: t2).hasSameContent(as: base))
        space.tabs[0].note = "Idea, edited"
        #expect(!CloudSync.capture(profiles: [profile], spaces: [space], previous: base, now: t2).hasSameContent(as: base))
    }

    @Test func syncFilesFromBeforeNotesStillLoad() throws {
        var space = Space(name: "Personal", profileID: profile.id)
        space.tabs = [note("Hello")]
        let snapshot = CloudSync.capture(profiles: [profile], spaces: [space], previous: nil, now: t0)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
        var spaces = json["spaces"] as! [[String: Any]]
        spaces[0].removeValue(forKey: "notes")
        spaces[0].removeValue(forKey: "deletedNoteIDs")
        json["spaces"] = spaces
        let old = try JSONDecoder().decode(CloudSync.Snapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.spaces[0].notes == nil)
        // Merging with it keeps this Mac's notes.
        #expect(CloudSync.merge(local: snapshot, remote: old).spaces[0].notes?.count == 1)
    }
}
