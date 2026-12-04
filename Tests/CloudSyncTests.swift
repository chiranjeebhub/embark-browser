import Foundation
import Testing

struct CloudSyncTests {
    @Test func mergesConcurrentAdditionsAcrossTwoMacs() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)
        let t2 = Date(timeIntervalSince1970: 3_000)

        let profile = Profile(name: "Personal", tint: .blue)
        let folder = Folder(name: "Reading")
        let baseSpace = Space(name: "Personal", profileID: profile.id, favorites: [], tabs: [], folders: [folder])

        let base = CloudSync.capture(profiles: [profile], spaces: [baseSpace], previous: nil, now: t0)

        // Mac A pins GitHub and adds a bookmark to Reading.
        var spaceA = baseSpace
        let favA = Favorite(title: "GitHub", url: URL(string: "https://github.com")!)
        let tabA = BrowserTab(title: "Swift", url: URL(string: "https://swift.org")!, folderID: folder.id)
        spaceA.favorites.append(favA)
        spaceA.tabs.append(tabA)
        let snapA = CloudSync.capture(profiles: [profile], spaces: [spaceA], previous: base, now: t1)

        // Mac B pins YouTube and adds another bookmark to Reading.
        var spaceB = baseSpace
        let favB = Favorite(title: "YouTube", url: URL(string: "https://youtube.com")!)
        let tabB = BrowserTab(title: "Apple", url: URL(string: "https://apple.com")!, folderID: folder.id)
        spaceB.favorites.append(favB)
        spaceB.tabs.append(tabB)
        let snapB = CloudSync.capture(profiles: [profile], spaces: [spaceB], previous: base, now: t2)

        let merged = CloudSync.merge(local: snapA, remote: snapB)
        #expect(merged.spaces.count == 1)
        #expect(merged.spaces[0].favorites.map(\.title) == ["GitHub", "YouTube"])
        #expect(merged.spaces[0].folderTabs.map(\.title) == ["Swift", "Apple"])
    }

    @Test func tombstonesPropagateDeletionsAcrossMacs() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)

        let profile = Profile(name: "Work", tint: .purple)
        let fav1 = Favorite(title: "Mail", url: URL(string: "https://mail.google.com")!)
        let fav2 = Favorite(title: "Docs", url: URL(string: "https://docs.google.com")!)
        let baseSpace = Space(name: "Work", profileID: profile.id, favorites: [fav1, fav2])
        let base = CloudSync.capture(profiles: [profile], spaces: [baseSpace], previous: nil, now: t0)

        // Mac A removes fav1 at t1; Mac B still has base (from t0).
        var spaceA = baseSpace
        spaceA.favorites.removeAll { $0.id == fav1.id }
        let snapA = CloudSync.capture(profiles: [profile], spaces: [spaceA], previous: base, now: t1)

        let merged = CloudSync.merge(local: base, remote: snapA)
        #expect(merged.spaces[0].favorites.map(\.id) == [fav2.id])
    }

    @Test func applyPreservesLocalLooseTabsAndPrivateProfiles() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)

        let profile = Profile(name: "Personal", tint: .blue)
        let privateProfile = Profile(name: "Private", tint: .graphite, isPrivate: true)
        let folder = Folder(name: "Saved")
        let looseTab = BrowserTab(title: "Scratch", url: URL(string: "https://example.com")!)
        let fav = Favorite(title: "GitHub", url: URL(string: "https://github.com")!,
                           tab: BrowserTab(title: "GitHub Notifications", url: URL(string: "https://github.com/notifications")!))
        let localSpace = Space(name: "Personal", profileID: profile.id, favorites: [fav], tabs: [looseTab], folders: [folder])

        // Remote adds a new bookmark in `Saved` and renames the space.
        let remoteTab = BrowserTab(title: "Remote Bookmark", url: URL(string: "https://swift.org")!, folderID: folder.id)
        var remoteSpace = localSpace
        remoteSpace.name = "Home"
        remoteSpace.tabs = [remoteTab]
        let base = CloudSync.capture(profiles: [profile, privateProfile], spaces: [localSpace], previous: nil, now: t0)
        let remote = CloudSync.capture(profiles: [profile], spaces: [remoteSpace], previous: base, now: t1)
        #expect(base.profiles.count == 1) // Private profile excluded from sync.

        let applied = CloudSync.apply(remote, to: [profile, privateProfile], spaces: [localSpace])
        #expect(applied.changed)
        #expect(applied.profiles.contains { $0.isPrivate == true })
        #expect(applied.spaces[0].name == "Home")
        // Live favorite page stays intact.
        #expect(applied.spaces[0].favorites[0].tab?.url.path() == "/notifications")
        // Local loose tab stays intact, and remote bookmark arrives unloaded.
        #expect(applied.spaces[0].tabs.contains { $0.id == looseTab.id })
        let pulled = applied.spaces[0].tabs.first { $0.id == remoteTab.id }
        #expect(pulled?.isUnloaded == true)
    }
}
