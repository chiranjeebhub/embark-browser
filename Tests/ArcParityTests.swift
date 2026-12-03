import Foundation
import Testing

/// Copying clean links, the ⌃Tab switcher, and naming tabs and splits.
struct ArcParityTests {
    @Test func cleaningRemovesTrackingButKeepsRealParameters() {
        let url = URL(string: "https://example.com/a?id=7&utm_source=x&utm_medium=y&fbclid=abc&q=shoes")!
        #expect(LinkCleaner.clean(url).absoluteString == "https://example.com/a?id=7&q=shoes")
    }

    @Test func cleaningALinkWithOnlyTrackingDropsTheQuestionMark() {
        let url = URL(string: "https://example.com/post?gclid=1&utm_campaign=z")!
        #expect(LinkCleaner.clean(url).absoluteString == "https://example.com/post")
    }

    @Test func shareTrackersAreOnlyRemovedWhereTheyTrack() {
        #expect(LinkCleaner.clean(URL(string: "https://youtu.be/abc?si=XYZ&t=10")!).absoluteString == "https://youtu.be/abc?t=10")
        #expect(LinkCleaner.clean(URL(string: "https://example.com/?si=1")!).absoluteString == "https://example.com/?si=1")
        #expect(LinkCleaner.clean(URL(string: "https://github.com/x?ref=main")!).absoluteString == "https://github.com/x?ref=main")
    }

    @Test func amazonRefPathIsRemoved() {
        let url = URL(string: "https://www.amazon.com/dp/B0ABC/ref=sr_1_3?ref=x&th=1")!
        #expect(LinkCleaner.clean(url).absoluteString == "https://www.amazon.com/dp/B0ABC?th=1")
    }

    @Test func markdownLinkEscapesBrackets() {
        let link = LinkCleaner.markdownLink(title: "A [draft]", url: URL(string: "https://e.com/?utm_x=1")!)
        #expect(link == "[A \\[draft\\]](https://e.com/)")
    }

    private func space() -> Space {
        var space = Space(name: "Test", tint: .blue, profileID: UUID())
        let now = Date.now
        space.tabs = (0..<4).map { i in
            var tab = BrowserTab(title: "\(i)", url: URL(string: "https://\(i).com")!)
            tab.lastActive = now.addingTimeInterval(Double(-i * 60))
            return tab
        }
        space.tabs[3].isUnloaded = true
        space.selectedTabID = space.tabs[2].id
        return space
    }

    @Test func switcherListsRecentPagesWithTheCurrentOneFirst() throws {
        let space = space()
        let switcher = try #require(TabSwitcher(space: space))
        #expect(switcher.tabIDs == [space.tabs[2].id, space.tabs[0].id, space.tabs[1].id])
        #expect(switcher.selectedID == space.tabs[0].id)
    }

    @Test func switcherWrapsBothWays() throws {
        var switcher = try #require(TabSwitcher(space: space()))
        switcher.advance(backward: false)
        switcher.advance(backward: false)
        #expect(switcher.index == 0)
        switcher.advance(backward: true)
        #expect(switcher.index == 2)
        let backward = try #require(TabSwitcher(space: space(), backward: true))
        #expect(backward.index == 2)
    }

    @Test func switcherNeedsTwoPages() {
        var space = space()
        space.tabs = [space.tabs[0]]
        #expect(TabSwitcher(space: space) == nil)
    }

    @Test func switcherKeepsTheLastFivePages() throws {
        var space = space()
        space.tabs = (0..<8).map { i in
            var tab = BrowserTab(title: "\(i)", url: URL(string: "https://\(i).com")!)
            tab.lastActive = Date.now.addingTimeInterval(Double(-i * 60))
            return tab
        }
        space.selectedTabID = space.tabs[0].id
        let switcher = try #require(TabSwitcher(space: space))
        #expect(switcher.tabIDs == space.tabs.prefix(5).map(\.id))
    }

    @Test func closingTheHighlightedPageKeepsTheHighlightInPlace() throws {
        let space = space()
        var switcher = try #require(TabSwitcher(space: space))
        #expect(switcher.removeSelected() == space.tabs[0].id)
        #expect(switcher.tabIDs == [space.tabs[2].id, space.tabs[1].id])
        #expect(switcher.selectedID == space.tabs[1].id)
        switcher.removeSelected()
        #expect(switcher.selectedID == space.tabs[2].id)
    }

    @Test func favoritesReflowAsTheSidebarResizes() {
        // Grid width is the sidebar minus its two 8pt margins.
        #expect(FavoriteLayout.columns(forWidth: 270 - 16, minTile: 52, spacing: 8) == 4)
        #expect(FavoriteLayout.columns(forWidth: 205 - 16, minTile: 52, spacing: 8) == 3)
        #expect(FavoriteLayout.columns(forWidth: 165 - 16, minTile: 52, spacing: 8) == 2)
        #expect(FavoriteLayout.columns(forWidth: 500 - 16, minTile: 52, spacing: 8) == 4)
        #expect(FavoriteLayout.columns(forWidth: 0, minTile: 52, spacing: 8) == 4)
    }

    @Test func clearTodayKeepsFolderTabs() {
        var space = space()
        let folder = Folder(name: "Work")
        space.tabs[1].folderID = folder.id
        #expect(space.todayTabIDs == [space.tabs[0].id, space.tabs[2].id, space.tabs[3].id])
    }

    @Test func tabListRowsSkipTheNameDividerAndNewTab() {
        // Name 0..<41, two pinned rows 41..<123, divider and New Tab 123..<182, loose tabs after.
        #expect(TabListLayout.rowPosition(atY: 20, pinnedCount: 2) < 0)
        #expect(TabListLayout.rowPosition(atY: 41, pinnedCount: 2) == 0)
        #expect(TabListLayout.rowPosition(atY: 41 + 61.5, pinnedCount: 2) == 1.5)
        #expect(TabListLayout.rowPosition(atY: 130, pinnedCount: 2) == 2)
        #expect(TabListLayout.rowPosition(atY: 170, pinnedCount: 2) == 2)
        #expect(TabListLayout.rowPosition(atY: 182, pinnedCount: 2) == 2)
        #expect(TabListLayout.rowPosition(atY: 182 + 41, pinnedCount: 2) == 3)
        #expect(TabListLayout.rowPosition(atY: 41 + 59, pinnedCount: 0) == 0)
    }

    @Test func copyToastSaysWhenTrackersWereRemoved() {
        let plain = URL(string: "https://example.com/a")!
        #expect(Toast.copiedURL(original: plain, copied: plain).message == "Copied Current URL")
        let tracked = URL(string: "https://example.com/a?utm_source=x")!
        #expect(Toast.copiedURL(original: tracked, copied: LinkCleaner.clean(tracked)).message
            == "Copied a clean link without trackers")
    }

    @Test func customTitleWinsUntilCleared() {
        var tab = BrowserTab(title: "Inbox (3) - Mail", url: URL(string: "https://mail.com")!)
        #expect(tab.displayTitle == "Inbox (3) - Mail")
        tab.customTitle = SidebarName.clean("  Mail  ")
        #expect(tab.displayTitle == "Mail")
        tab.customTitle = SidebarName.clean("   ")
        #expect(tab.displayTitle == "Inbox (3) - Mail")
    }
}

struct PageBadgeTests {
    @Test func readsUnreadCountsFromTitles() {
        #expect(PageBadge.unreadCount(inTitle: "Inbox (3) - me@example.com - Gmail") == 3)
        #expect(PageBadge.unreadCount(inTitle: "(12) Home / X") == 12)
        #expect(PageBadge.unreadCount(inTitle: "(1,204) Feed") == 1204)
        #expect(PageBadge.unreadCount(inTitle: "Slack (20+)") == 20)
    }

    @Test func ignoresTitlesWithoutACount() {
        #expect(PageBadge.unreadCount(inTitle: "Calendar - Week of Dec 1") == nil)
        #expect(PageBadge.unreadCount(inTitle: "Swift (programming language)") == nil)
        #expect(PageBadge.unreadCount(inTitle: "Inbox (0)") == nil)
    }

    @Test func largeCountsAreShortened() {
        #expect(PageBadge.label(5) == "5")
        #expect(PageBadge.label(250) == "99+")
    }
}
