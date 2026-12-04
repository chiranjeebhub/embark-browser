import Foundation
import Testing

struct TabSleepTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func tab(_ minutesAgo: Double, pinned: Bool = false) -> BrowserTab {
        var tab = BrowserTab(title: "t", url: URL(string: "https://example.com")!)
        tab.lastActive = now.addingTimeInterval(-minutesAgo * 60)
        if pinned { tab.folderID = UUID() }
        return tab
    }

    private func space(tabs: [BrowserTab], favorites: [BrowserTab] = []) -> Space {
        var space = Space(name: "S", profileID: UUID())
        space.tabs = tabs
        space.favorites = favorites.map { Favorite(title: "f", url: $0.url, tab: $0) }
        return space
    }

    @Test func pinnedTabsAndFavoritesStayLoaded() {
        let pinned = tab(600, pinned: true), favorite = tab(600), today = tab(45)
        let spaces = [space(tabs: [pinned, today], favorites: [favorite])]
        #expect(TabSleep.pagesToSleep(in: spaces, keeping: [], limits: .normal, now: now) == [today.id])
        #expect(TabSleep.pagesToSleep(in: spaces, keeping: [], limits: .pressure, now: now) == [today.id])
    }

    @Test func recentlySeenTodayTabsStayLoaded() {
        let seen = tab(4), old = tab(31)
        let spaces = [space(tabs: [seen, old])]
        #expect(TabSleep.pagesToSleep(in: spaces, keeping: [], limits: .normal, now: now) == [old.id])
        #expect(TabSleep.pagesToSleep(in: spaces, keeping: [], limits: .pressure, now: now) == [old.id])
    }

    @Test func criticalMemoryLetsLongUnseenPinnedPagesGo() {
        let pinned = tab(11, pinned: true), favorite = tab(11), recentPinned = tab(5, pinned: true), visible = tab(90)
        let spaces = [space(tabs: [pinned, recentPinned, visible], favorites: [favorite])]
        let ids = TabSleep.pagesToSleep(in: spaces, keeping: [visible.id], limits: .critical, now: now)
        #expect(Set(ids) == [pinned.id, favorite.id])
    }

    @Test func unloadedTabsAreSkipped() {
        var unloaded = tab(120)
        unloaded.isUnloaded = true
        #expect(TabSleep.pagesToSleep(in: [space(tabs: [unloaded])], keeping: [], limits: .normal, now: now).isEmpty)
    }

    @Test func preloadsPinnedPagesCurrentSpaceFirst() {
        let pinnedA = tab(1, pinned: true), favoriteA = tab(1), todayA = tab(1)
        var closedPinned = tab(1, pinned: true)
        closedPinned.isUnloaded = true
        var note = BrowserTab.newNote()
        note.folderID = UUID()
        let pinnedB = tab(1, pinned: true)
        var a = space(tabs: [todayA, pinnedA, closedPinned, note], favorites: [favoriteA])
        a.name = "A"
        let b = space(tabs: [pinnedB])
        let order = TabSleep.pagesToPreload(in: [b, a], selected: a.id, limit: 10).map(\.tab.id)
        #expect(order == [favoriteA.id, pinnedA.id, pinnedB.id])
        #expect(TabSleep.pagesToPreload(in: [b, a], selected: a.id, limit: 2).map(\.tab.id) == [favoriteA.id, pinnedA.id])
    }
}
