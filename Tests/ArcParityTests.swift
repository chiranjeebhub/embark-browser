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

    @Test func aFewFavoritesFillTheRow() {
        #expect(FavoriteLayout.columns(forWidth: 254, minTile: 52, spacing: 8, count: 0) == 1)
        #expect(FavoriteLayout.columns(forWidth: 254, minTile: 52, spacing: 8, count: 1) == 1)
        #expect(FavoriteLayout.columns(forWidth: 254, minTile: 52, spacing: 8, count: 2) == 2)
        #expect(FavoriteLayout.columns(forWidth: 254, minTile: 52, spacing: 8, count: 9) == 4)
        #expect(FavoriteLayout.columns(forWidth: 149, minTile: 52, spacing: 8, count: 3) == 2)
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

struct LibraryTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    @Test func headingsFollowTheCalendar() {
        // Thursday 3 December 2026.
        let now = date("2026-12-03T12:00:00Z")
        #expect(LibraryGroups.title(for: date("2026-12-03T01:00:00Z"), now: now, calendar: calendar) == "Today")
        #expect(LibraryGroups.title(for: date("2026-12-02T23:00:00Z"), now: now, calendar: calendar) == "Yesterday")
        #expect(LibraryGroups.title(for: date("2026-11-30T09:00:00Z"), now: now, calendar: calendar) == "Earlier This Week")
        #expect(LibraryGroups.title(for: date("2026-11-20T09:00:00Z"), now: now, calendar: calendar) == "November")
        #expect(LibraryGroups.title(for: date("2025-11-20T09:00:00Z"), now: now, calendar: calendar) == "November 2025")
    }

    @Test func itemsGroupUnderTheirHeadingsInOrder() {
        let now = date("2026-12-03T12:00:00Z")
        let dates = ["2026-12-03T10:00:00Z", "2026-12-03T08:00:00Z", "2026-12-02T08:00:00Z"].map(date)
        let groups = LibraryGroups.grouped(dates, now: now, calendar: calendar) { $0 }
        #expect(groups.map(\.title) == ["Today", "Yesterday"])
        #expect(groups.map(\.items.count) == [2, 1])
    }

    @Test func recentFilesAreNewestFirstAndFiltered() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, age) in [("old.png", 300.0), ("new.PNG", 10), ("notes.txt", 5), ("movie.crdownload", 1), (".hidden.png", 1)] {
            let url = folder.appending(path: name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try FileManager.default.createDirectory(at: folder.appending(path: "sub.png"), withIntermediateDirectories: true)
        #expect(LibraryFiles.recent(in: [folder]).map(\.name) == ["notes.txt", "new.PNG", "old.png"])
        #expect(LibraryFiles.recent(in: [folder], extensions: LibraryFiles.mediaExtensions).map(\.name) == ["new.PNG", "old.png"])
        #expect(LibraryFiles.recent(in: [folder], limit: 1).map(\.name) == ["notes.txt"])
    }

    @Test func spaceOutlineListsFoldersThenLooseTabs() {
        var space = Space(name: "Work", tint: .blue, profileID: UUID())
        let open = Folder(name: "Open")
        var closed = Folder(name: "Closed")
        closed.isExpanded = false
        space.folders = [open, closed]
        var inOpen = BrowserTab(title: "A", url: URL(string: "https://a.com")!)
        inOpen.folderID = open.id
        var inClosed = BrowserTab(title: "B", url: URL(string: "https://b.com")!)
        inClosed.folderID = closed.id
        let loose = BrowserTab(title: "C", url: URL(string: "https://c.com")!)
        space.tabs = [inOpen, inClosed, loose]
        #expect(SpaceOutline.pinned(in: space).map(\.title) == ["Open", "A", "Closed"])
        #expect(SpaceOutline.pinned(in: space).map(\.depth) == [0, 1, 0])
        #expect(SpaceOutline.today(in: space).map(\.title) == ["C"])
        #expect(SpaceOutline.pinned(in: space)[0].tabID == nil)
        #expect(SpaceOutline.today(in: space)[0].tabID == loose.id)
    }

    @Test func movingASpaceLandsOnTheTarget() {
        let spaces = ["A", "B", "C"].map { Space(name: $0, tint: .blue, profileID: UUID()) }
        #expect(SpaceOutline.moving(spaces, spaces[0].id, to: spaces[2].id).map(\.name) == ["B", "C", "A"])
        #expect(SpaceOutline.moving(spaces, spaces[2].id, to: spaces[0].id).map(\.name) == ["C", "A", "B"])
        #expect(SpaceOutline.moving(spaces, spaces[1].id, to: spaces[1].id).map(\.name) == ["A", "B", "C"])
    }

    @Test func aTabDraggedToAnotherCardMovesToThatSpace() {
        var work = Space(name: "Work", tint: .blue, profileID: UUID())
        var home = Space(name: "Home", tint: .blue, profileID: UUID())
        let folder = Folder(name: "Docs")
        home.folders = [folder]
        let a = BrowserTab(title: "A", url: URL(string: "https://a.com")!)
        let b = BrowserTab(title: "B", url: URL(string: "https://b.com")!)
        let c = BrowserTab(title: "C", url: URL(string: "https://c.com")!)
        work.tabs = [a, b]
        work.selectedTabID = a.id
        home.tabs = [c]
        var spaces = SpaceOutline.movingTab([work, home], a.id, to: home.id, folder: nil, before: c.id)
        #expect(spaces[0].tabs.map(\.title) == ["B"])
        #expect(spaces[0].selectedTabID == b.id)
        #expect(spaces[1].tabs.map(\.title) == ["A", "C"])
        spaces = SpaceOutline.movingTab(spaces, b.id, to: home.id, folder: folder.id, before: nil)
        #expect(spaces[0].tabs.isEmpty)
        #expect(spaces[1].tabs.first { $0.id == b.id }?.folderID == folder.id)
        // Within a card it only changes place; onto itself, nothing.
        spaces = SpaceOutline.movingTab(spaces, c.id, to: home.id, folder: nil, before: a.id)
        #expect(SpaceOutline.today(in: spaces[1]).map(\.title) == ["C", "A"])
        #expect(SpaceOutline.movingTab(spaces, c.id, to: home.id, folder: nil, before: c.id) == spaces)
    }

    @Test func aDropLandsBeforeOrAfterTheRowUnderThePointer() {
        var space = Space(name: "Work", tint: .blue, profileID: UUID())
        let folder = Folder(name: "Docs")
        space.folders = [folder]
        var inFolder = BrowserTab(title: "A", url: URL(string: "https://a.com")!)
        inFolder.folderID = folder.id
        let b = BrowserTab(title: "B", url: URL(string: "https://b.com")!)
        let c = BrowserTab(title: "C", url: URL(string: "https://c.com")!)
        space.tabs = [inFolder, b, c]
        let pinned = SpaceOutline.pinned(in: space), today = SpaceOutline.today(in: space)
        func row(_ item: SpaceOutline.Item?, _ y: CGFloat, _ height: CGFloat = 40) -> SpaceOutline.Row {
            SpaceOutline.Row(space: space.id, item: item, frame: CGRect(x: 0, y: y, width: 200, height: height))
        }
        let rows = [row(pinned[0], 0), row(pinned[1], 41), row(nil, 82, 17), row(today[0], 100), row(today[1], 141)]
        let dragged = UUID()
        func drop(_ y: CGFloat) -> SpaceOutline.Drop { SpaceOutline.drop(of: dragged, atY: y, rows: rows, in: space) }
        #expect(drop(10) == SpaceOutline.Drop(space: space.id, folder: folder.id, anchor: nil, lineY: nil))
        #expect(drop(50) == SpaceOutline.Drop(space: space.id, folder: folder.id, anchor: inFolder.id, lineY: 41))
        #expect(drop(75) == SpaceOutline.Drop(space: space.id, folder: folder.id, anchor: nil, lineY: 81))
        #expect(drop(90) == SpaceOutline.Drop(space: space.id, folder: nil, anchor: b.id, lineY: 99))
        #expect(drop(130) == SpaceOutline.Drop(space: space.id, folder: nil, anchor: c.id, lineY: 140))
        #expect(drop(170) == SpaceOutline.Drop(space: space.id, folder: nil, anchor: nil, lineY: 181))
        #expect(drop(400) == SpaceOutline.Drop(space: space.id, folder: nil, anchor: nil, lineY: 181))
    }

    @Test func aCaptureSelectionIsCroppedInThePicturesPixels() {
        let view = CGSize(width: 800, height: 600)
        #expect(Capture.selection(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50), in: view)
            == CGRect(x: 100, y: 50, width: 200, height: 150))
        // A click, or a drag too small to mean an area, is the whole page.
        #expect(Capture.selection(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 103, y: 180), in: view) == nil)
        // Dragged past the page's edge, it stops at the edge.
        #expect(Capture.selection(from: CGPoint(x: 700, y: 500), to: CGPoint(x: 900, y: 700), in: view)
            == CGRect(x: 700, y: 500, width: 100, height: 100))
        let image = CGSize(width: 1600, height: 1200)
        #expect(Capture.pixelRect(selection: CGRect(x: 100, y: 50, width: 200, height: 150), viewSize: view, imageSize: image)
            == CGRect(x: 200, y: 100, width: 400, height: 300))
        #expect(Capture.pixelRect(selection: nil, viewSize: view, imageSize: image) == CGRect(origin: .zero, size: image))
        let date = Date(timeIntervalSince1970: 0)
        #expect(Capture.fileName(at: date, timeZone: TimeZone(identifier: "UTC")!) == "Embark Capture 1970-01-01 at 00.00.00.png")
    }

    @Test func aDraggedCardTakesANeighborsPlacePastHalfway() {
        #expect(SpaceOutline.dropIndex(start: 1, translation: 120, pitch: 260, count: 4) == 1)
        #expect(SpaceOutline.dropIndex(start: 1, translation: 140, pitch: 260, count: 4) == 2)
        #expect(SpaceOutline.dropIndex(start: 1, translation: -400, pitch: 260, count: 4) == 0)
        #expect(SpaceOutline.dropIndex(start: 1, translation: 2000, pitch: 260, count: 4) == 3)
    }

    @Test func searchMatchesAnyCase() {
        #expect(LibraryGroups.matches("Screenshot 2026.png", query: " screen "))
        #expect(LibraryGroups.matches("anything", query: ""))
        #expect(!LibraryGroups.matches("report.pdf", query: "png"))
    }
}
