import Foundation

extension PreferenceKey {
    /// Settings ▸ iCloud Sync: sync Spaces, Favorites, Folders and Bookmarks via iCloud.
    static let iCloudSyncEnabled = "iCloudSyncEnabled"
}

/// Pure, conflict-free (LWW-Element-Set) sync model for Kite's Spaces, Profiles, Favorites,
/// Folders and bookmarked (foldered) tabs. Ephemeral open "Today" tabs, active selection,
/// splits and browsing history stay local per Mac.
enum CloudSync {
    static let containerID = "iCloud.com.chiranjeebhub.kite"
    static let fileName = "kite-sync.json"
    /// Tombstones older than 90 days are pruned so the sync file never grows unbounded.
    static let tombstoneRetention: TimeInterval = 90 * 24 * 60 * 60

    struct SyncedProfile: Codable, Equatable {
        var id: Profile.ID
        var name: String
        var tint: SpaceTint?
        var updatedAt: Date

        init(profile: Profile, updatedAt: Date) {
            id = profile.id
            name = profile.name
            tint = profile.tint
            self.updatedAt = updatedAt
        }

        func matchesContent(_ other: Profile) -> Bool {
            id == other.id && name == other.name && tint == other.tint
        }
    }

    struct SyncedFavorite: Codable, Equatable {
        var id: Favorite.ID
        var title: String
        var url: URL
        var updatedAt: Date

        init(favorite: Favorite, updatedAt: Date) {
            id = favorite.id
            title = favorite.title
            url = favorite.url
            self.updatedAt = updatedAt
        }

        func matchesContent(_ other: Favorite) -> Bool {
            id == other.id && title == other.title && url == other.url
        }
    }

    struct SyncedFolder: Codable, Equatable {
        var id: Folder.ID
        var name: String
        var parentID: Folder.ID?
        var updatedAt: Date

        init(folder: Folder, updatedAt: Date) {
            id = folder.id
            name = folder.name
            parentID = folder.parentID
            self.updatedAt = updatedAt
        }

        func matchesContent(_ other: Folder) -> Bool {
            id == other.id && name == other.name && parentID == other.parentID
        }
    }

    struct SyncedTab: Codable, Equatable {
        var id: BrowserTab.ID
        var title: String
        var url: URL
        var folderID: Folder.ID
        var customTitle: String?
        var note: String?
        var updatedAt: Date

        init?(tab: BrowserTab, updatedAt: Date) {
            guard let folderID = tab.folderID else { return nil }
            id = tab.id
            title = tab.title
            url = tab.url
            self.folderID = folderID
            customTitle = tab.customTitle
            note = tab.note
            self.updatedAt = updatedAt
        }

        func matchesContent(_ other: BrowserTab) -> Bool {
            id == other.id && title == other.title && url == other.url
                && folderID == other.folderID && customTitle == other.customTitle && note == other.note
        }
    }

    /// A note in a space's Today list (notes in folders sync as folder tabs). Its last-used
    /// time isn't synced: that changes on every glance and isn't the note's content.
    struct SyncedNote: Codable, Equatable {
        var id: BrowserTab.ID
        var title: String
        var text: String
        var customTitle: String?
        var isPinned: Bool?
        var updatedAt: Date

        init?(tab: BrowserTab, updatedAt: Date) {
            guard tab.folderID == nil, let text = tab.note else { return nil }
            id = tab.id
            title = tab.title
            self.text = text
            customTitle = tab.customTitle
            isPinned = tab.isPinnedNote
            self.updatedAt = updatedAt
        }

        func matchesContent(_ other: BrowserTab) -> Bool {
            id == other.id && title == other.title && text == other.note && customTitle == other.customTitle
                && isPinned == other.isPinnedNote
        }
    }

    struct SyncedSpace: Codable, Equatable {
        var id: Space.ID
        var name: String
        var tint: SpaceTint?
        var theme: SpaceTheme?
        var icon: String?
        var profileID: Profile.ID
        var wallpaper: Wallpaper?
        var updatedAt: Date

        var favorites: [SyncedFavorite] = []
        var folders: [SyncedFolder] = []
        var folderTabs: [SyncedTab] = []

        var deletedFavoriteIDs: [UUID: Date] = [:]
        var deletedFolderIDs: [UUID: Date] = [:]
        var deletedTabIDs: [UUID: Date] = [:]
        /// Optional so sync files from versions before notes synced still load, and older
        /// versions ignore them.
        var notes: [SyncedNote]? = nil
        var deletedNoteIDs: [UUID: Date]? = nil

        func matchesMetadata(_ other: Space) -> Bool {
            id == other.id && name == other.name && tint == other.tint
                && theme == other.theme && icon == other.icon
                && profileID == other.profileID && wallpaper == other.wallpaper
        }
    }

    struct Snapshot: Codable, Equatable {
        var schemaVersion: Int = 1
        var updatedAt: Date = .distantPast
        var profiles: [SyncedProfile] = []
        var spaces: [SyncedSpace] = []
        var deletedProfileIDs: [UUID: Date] = [:]
        var deletedSpaceIDs: [UUID: Date] = [:]

        var favoriteCount: Int { spaces.reduce(0) { $0 + $1.favorites.count } }
        var bookmarkCount: Int { spaces.reduce(0) { $0 + $1.folderTabs.count } }
        /// Notes anywhere: in Today lists, and in folders.
        var noteCount: Int { spaces.reduce(0) { $0 + ($1.notes?.count ?? 0) + $1.folderTabs.filter { $0.note != nil }.count } }

        /// The same content, whatever the time it was captured.
        func hasSameContent(as other: Snapshot) -> Bool {
            profiles == other.profiles && spaces == other.spaces
                && deletedProfileIDs == other.deletedProfileIDs && deletedSpaceIDs == other.deletedSpaceIDs
        }
    }

    // MARK: - Capture

    /// Builds a snapshot of the local library, diffing against `previous` so unchanged items
    /// keep their original `updatedAt` and removed items are recorded as tombstones.
    static func capture(profiles: [Profile], spaces: [Space], previous: Snapshot?, now: Date = .now) -> Snapshot {
        let cutoff = now.addingTimeInterval(-tombstoneRetention)
        let publicProfiles = profiles.filter { $0.isPrivate != true }
        let publicProfileIDs = Set(publicProfiles.map(\.id))
        let publicSpaces = spaces.filter { publicProfileIDs.contains($0.profileID) }

        let prevProfiles = Dictionary(uniqueKeysWithValues: (previous?.profiles ?? []).map { ($0.id, $0) })
        let prevSpaces = Dictionary(uniqueKeysWithValues: (previous?.spaces ?? []).map { ($0.id, $0) })

        var deletedProfiles = prune(previous?.deletedProfileIDs ?? [:], cutoff: cutoff)
        let currentProfileIDs = Set(publicProfiles.map(\.id))
        for prevID in prevProfiles.keys where !currentProfileIDs.contains(prevID) {
            deletedProfiles[prevID] = maxDate(deletedProfiles[prevID], now)
        }
        for id in currentProfileIDs { deletedProfiles.removeValue(forKey: id) }

        let syncedProfiles: [SyncedProfile] = publicProfiles.map { profile in
            if let old = prevProfiles[profile.id], old.matchesContent(profile) {
                return old
            }
            return SyncedProfile(profile: profile, updatedAt: now)
        }

        var deletedSpaces = prune(previous?.deletedSpaceIDs ?? [:], cutoff: cutoff)
        let currentSpaceIDs = Set(publicSpaces.map(\.id))
        for prevID in prevSpaces.keys where !currentSpaceIDs.contains(prevID) {
            deletedSpaces[prevID] = maxDate(deletedSpaces[prevID], now)
        }
        for id in currentSpaceIDs { deletedSpaces.removeValue(forKey: id) }

        let syncedSpaces: [SyncedSpace] = publicSpaces.map { space in
            let prev = prevSpaces[space.id]
            let metaUpdatedAt = (prev?.matchesMetadata(space) == true) ? prev!.updatedAt : now

            let prevFavs = Dictionary(uniqueKeysWithValues: (prev?.favorites ?? []).map { ($0.id, $0) })
            var deletedFavs = prune(prev?.deletedFavoriteIDs ?? [:], cutoff: cutoff)
            let currentFavIDs = Set(space.favorites.map(\.id))
            for id in prevFavs.keys where !currentFavIDs.contains(id) {
                deletedFavs[id] = maxDate(deletedFavs[id], now)
            }
            for id in currentFavIDs { deletedFavs.removeValue(forKey: id) }
            let syncedFavs = space.favorites.map { fav in
                if let old = prevFavs[fav.id], old.matchesContent(fav) { return old }
                return SyncedFavorite(favorite: fav, updatedAt: now)
            }

            let prevFolders = Dictionary(uniqueKeysWithValues: (prev?.folders ?? []).map { ($0.id, $0) })
            var deletedFolders = prune(prev?.deletedFolderIDs ?? [:], cutoff: cutoff)
            let localFolders = space.allFolders
            let currentFolderIDs = Set(localFolders.map(\.id))
            for id in prevFolders.keys where !currentFolderIDs.contains(id) {
                deletedFolders[id] = maxDate(deletedFolders[id], now)
            }
            for id in currentFolderIDs { deletedFolders.removeValue(forKey: id) }
            let syncedFolders = localFolders.map { folder in
                if let old = prevFolders[folder.id], old.matchesContent(folder) { return old }
                return SyncedFolder(folder: folder, updatedAt: now)
            }

            let prevTabs = Dictionary(uniqueKeysWithValues: (prev?.folderTabs ?? []).map { ($0.id, $0) })
            var deletedTabs = prune(prev?.deletedTabIDs ?? [:], cutoff: cutoff)
            let localFolderTabs = space.tabs.filter { $0.folderID != nil }
            let currentTabIDs = Set(localFolderTabs.map(\.id))
            for id in prevTabs.keys where !currentTabIDs.contains(id) {
                deletedTabs[id] = maxDate(deletedTabs[id], now)
            }
            for id in currentTabIDs { deletedTabs.removeValue(forKey: id) }
            let syncedTabs: [SyncedTab] = localFolderTabs.compactMap { tab in
                if let old = prevTabs[tab.id], old.matchesContent(tab) { return old }
                return SyncedTab(tab: tab, updatedAt: now)
            }

            let prevNotes = Dictionary(uniqueKeysWithValues: (prev?.notes ?? []).map { ($0.id, $0) })
            var deletedNotes = prune(prev?.deletedNoteIDs ?? [:], cutoff: cutoff)
            let localNotes = space.tabs.filter { $0.folderID == nil && $0.isNote }
            let currentNoteIDs = Set(localNotes.map(\.id))
            for id in prevNotes.keys where !currentNoteIDs.contains(id) {
                deletedNotes[id] = maxDate(deletedNotes[id], now)
            }
            for id in currentNoteIDs { deletedNotes.removeValue(forKey: id) }
            let syncedNotes: [SyncedNote] = localNotes.compactMap { tab in
                if let old = prevNotes[tab.id], old.matchesContent(tab) { return old }
                return SyncedNote(tab: tab, updatedAt: now)
            }

            return SyncedSpace(
                id: space.id, name: space.name, tint: space.tint, theme: space.theme,
                icon: space.icon, profileID: space.profileID, wallpaper: space.wallpaper,
                updatedAt: metaUpdatedAt, favorites: syncedFavs, folders: syncedFolders,
                folderTabs: syncedTabs, deletedFavoriteIDs: deletedFavs,
                deletedFolderIDs: deletedFolders, deletedTabIDs: deletedTabs,
                notes: syncedNotes, deletedNoteIDs: deletedNotes
            )
        }

        let latestUpdate = max(
            previous?.updatedAt ?? .distantPast,
            max(
                syncedProfiles.map(\.updatedAt).max() ?? .distantPast,
                syncedSpaces.map { s in
                    max(s.updatedAt,
                        max(s.favorites.map(\.updatedAt).max() ?? .distantPast,
                            max(s.folders.map(\.updatedAt).max() ?? .distantPast,
                                max(s.folderTabs.map(\.updatedAt).max() ?? .distantPast,
                                    (s.notes ?? []).map(\.updatedAt).max() ?? .distantPast))))
                }.max() ?? .distantPast
            )
        )

        return Snapshot(
            schemaVersion: 1,
            updatedAt: max(latestUpdate, now),
            profiles: syncedProfiles,
            spaces: syncedSpaces,
            deletedProfileIDs: deletedProfiles,
            deletedSpaceIDs: deletedSpaces
        )
    }

    // MARK: - Merge

    /// Deterministically merges two snapshots (local + remote) without losing concurrent edits.
    static func merge(local: Snapshot, remote: Snapshot) -> Snapshot {
        let deletedProfiles = mergeTombstones(local.deletedProfileIDs, remote.deletedProfileIDs)
        let mergedProfiles = mergeList(
            local: local.profiles,
            remote: remote.profiles,
            tombstones: deletedProfiles,
            id: \.id,
            updatedAt: \.updatedAt
        )
        let survivingProfileIDs = Set(mergedProfiles.map(\.id))
        let fallbackProfileID = mergedProfiles.first?.id

        let deletedSpaces = mergeTombstones(local.deletedSpaceIDs, remote.deletedSpaceIDs)
        let localSpaceMap = Dictionary(uniqueKeysWithValues: local.spaces.map { ($0.id, $0) })
        let remoteSpaceMap = Dictionary(uniqueKeysWithValues: remote.spaces.map { ($0.id, $0) })
        let orderedSpaceIDs = orderedUnion(local.spaces.map(\.id), remote.spaces.map(\.id))

        var mergedSpaces: [SyncedSpace] = []
        for id in orderedSpaceIDs {
            let l = localSpaceMap[id]
            let r = remoteSpaceMap[id]
            let tombstone = deletedSpaces[id]
            let merged: SyncedSpace
            switch (l, r) {
            case (let l?, let r?):
                let newestTouch = max(latestActivity(in: l), latestActivity(in: r))
                if let tombstone, tombstone >= newestTouch { continue }
                merged = mergeSpace(local: l, remote: r)
            case (let l?, nil):
                if let tombstone, tombstone >= latestActivity(in: l) { continue }
                merged = l
            case (nil, let r?):
                if let tombstone, tombstone >= latestActivity(in: r) { continue }
                merged = r
            case (nil, nil):
                continue
            }
            var fixed = merged
            if !survivingProfileIDs.contains(fixed.profileID), let fallbackProfileID {
                fixed.profileID = fallbackProfileID
            }
            mergedSpaces.append(fixed)
        }

        return Snapshot(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            updatedAt: max(local.updatedAt, remote.updatedAt),
            profiles: mergedProfiles,
            spaces: mergedSpaces,
            deletedProfileIDs: deletedProfiles,
            deletedSpaceIDs: deletedSpaces
        )
    }

    private static func mergeSpace(local: SyncedSpace, remote: SyncedSpace) -> SyncedSpace {
        let winner = remote.updatedAt > local.updatedAt ? remote : local
        let deletedFavs = mergeTombstones(local.deletedFavoriteIDs, remote.deletedFavoriteIDs)
        let favs = mergeList(local: local.favorites, remote: remote.favorites, tombstones: deletedFavs, id: \.id, updatedAt: \.updatedAt)

        let deletedFolders = mergeTombstones(local.deletedFolderIDs, remote.deletedFolderIDs)
        var folders = mergeList(local: local.folders, remote: remote.folders, tombstones: deletedFolders, id: \.id, updatedAt: \.updatedAt)
        let folderIDs = Set(folders.map(\.id))
        for i in folders.indices {
            if let parent = folders[i].parentID, !folderIDs.contains(parent) {
                folders[i].parentID = nil
            }
        }

        let deletedTabs = mergeTombstones(local.deletedTabIDs, remote.deletedTabIDs)
        let tabs = mergeList(local: local.folderTabs, remote: remote.folderTabs, tombstones: deletedTabs, id: \.id, updatedAt: \.updatedAt)
            .filter { folderIDs.contains($0.folderID) }

        let deletedNotes = mergeTombstones(local.deletedNoteIDs ?? [:], remote.deletedNoteIDs ?? [:])
        let notes = mergeList(local: local.notes ?? [], remote: remote.notes ?? [], tombstones: deletedNotes,
                              id: \.id, updatedAt: \.updatedAt)

        return SyncedSpace(
            id: winner.id,
            name: winner.name,
            tint: winner.tint,
            theme: winner.theme,
            icon: winner.icon,
            profileID: winner.profileID,
            wallpaper: winner.wallpaper,
            updatedAt: winner.updatedAt,
            favorites: favs,
            folders: folders,
            folderTabs: tabs,
            deletedFavoriteIDs: deletedFavs,
            deletedFolderIDs: deletedFolders,
            deletedTabIDs: deletedTabs,
            notes: notes,
            deletedNoteIDs: deletedNotes
        )
    }

    // MARK: - Apply to Local Library

    /// Applies a merged sync snapshot onto the local `BrowserLibrary` while keeping local-only
    /// state (loose open tabs, active selection, live favorite pages, splits, recently closed,
    /// pinned extensions, private profiles) intact.
    static func apply(_ snapshot: Snapshot, to localProfiles: [Profile], spaces localSpaces: [Space]) -> (profiles: [Profile], spaces: [Space], changed: Bool) {
        guard !snapshot.profiles.isEmpty, !snapshot.spaces.isEmpty else {
            return (localProfiles, localSpaces, false)
        }
        let localProfileMap = Dictionary(uniqueKeysWithValues: localProfiles.map { ($0.id, $0) })
        var nextProfiles: [Profile] = snapshot.profiles.map { synced in
            if var existing = localProfileMap[synced.id] {
                existing.name = synced.name
                existing.tint = synced.tint ?? existing.tint
                return existing
            }
            return Profile(id: synced.id, name: synced.name, tint: synced.tint)
        }
        // Keep any local private profiles untouched.
        for p in localProfiles where p.isPrivate == true {
            nextProfiles.append(p)
        }

        let localSpaceMap = Dictionary(uniqueKeysWithValues: localSpaces.map { ($0.id, $0) })
        let nextSpaces: [Space] = snapshot.spaces.map { synced in
            let existing = localSpaceMap[synced.id]
            let existingFavMap = Dictionary(uniqueKeysWithValues: (existing?.favorites ?? []).map { ($0.id, $0) })
            let nextFavorites: [Favorite] = synced.favorites.map { sf in
                if var old = existingFavMap[sf.id] {
                    old.title = sf.title
                    old.url = sf.url
                    return old
                }
                return Favorite(id: sf.id, title: sf.title, url: sf.url)
            }

            let existingFolderMap = Dictionary(uniqueKeysWithValues: (existing?.allFolders ?? []).map { ($0.id, $0) })
            let nextFolders: [Folder] = synced.folders.map { sf in
                if var old = existingFolderMap[sf.id] {
                    old.name = sf.name
                    old.parentID = sf.parentID
                    return old
                }
                return Folder(id: sf.id, name: sf.name, parentID: sf.parentID, isExpanded: false)
            }

            let existingTabMap = Dictionary(uniqueKeysWithValues: (existing?.tabs ?? []).map { ($0.id, $0) })
            let syncedFolderTabs: [BrowserTab] = synced.folderTabs.map { st in
                if var old = existingTabMap[st.id] {
                    old.title = st.title
                    old.url = st.url
                    old.folderID = st.folderID
                    old.customTitle = st.customTitle
                    old.note = st.note
                    return old
                }
                // Bookmarks arriving from another Mac start unloaded so they don't eat RAM.
                return BrowserTab(id: st.id, title: st.title, url: st.url, folderID: st.folderID,
                                  isUnloaded: true, customTitle: st.customTitle, note: st.note)
            }
            // Today's notes come from the sync: edited and deleted ones follow it, ones written
            // here that it hasn't seen yet stay, and new ones from another Mac go on top. Other
            // loose tabs (Today) are this Mac's own and stay as they are.
            let syncedNotes = Dictionary(uniqueKeysWithValues: (synced.notes ?? []).map { ($0.id, $0) })
            let deletedNotes = synced.deletedNoteIDs ?? [:]
            var looseTabs: [BrowserTab] = []
            for tab in (existing?.tabs ?? []) where tab.folderID == nil {
                guard tab.isNote else { looseTabs.append(tab); continue }
                if let note = syncedNotes[tab.id] {
                    var tab = tab
                    tab.title = note.title
                    tab.note = note.text
                    tab.customTitle = note.customTitle
                    tab.isPinnedNote = note.isPinned
                    looseTabs.append(tab)
                } else if deletedNotes[tab.id] == nil {
                    looseTabs.append(tab)
                }
            }
            let localIDs = Set((existing?.tabs ?? []).map(\.id))
            let arriving = (synced.notes ?? []).filter { !localIDs.contains($0.id) }.map { note in
                var tab = BrowserTab(id: note.id, title: note.title, url: Note.url, customTitle: note.customTitle, note: note.text)
                tab.lastActive = note.updatedAt
                tab.isPinnedNote = note.isPinned
                return tab
            }
            let nextTabs = syncedFolderTabs + arriving + looseTabs

            var space = existing ?? Space(id: synced.id, name: synced.name, profileID: synced.profileID)
            space.name = synced.name
            space.tint = synced.tint
            space.theme = synced.theme
            space.icon = synced.icon
            space.profileID = synced.profileID
            space.wallpaper = synced.wallpaper
            space.favorites = nextFavorites
            space.folders = nextFolders.isEmpty ? nil : nextFolders
            space.tabs = nextTabs
            space.cleanFolderNames()
            return space
        }

        let changed = nextProfiles != localProfiles || nextSpaces != localSpaces
        return (nextProfiles, nextSpaces, changed)
    }

    // MARK: - Helpers

    private static func latestActivity(in space: SyncedSpace) -> Date {
        let favMax = space.favorites.map(\.updatedAt).max() ?? .distantPast
        let folderMax = space.folders.map(\.updatedAt).max() ?? .distantPast
        let tabMax = space.folderTabs.map(\.updatedAt).max() ?? .distantPast
        let noteMax = (space.notes ?? []).map(\.updatedAt).max() ?? .distantPast
        return max(space.updatedAt, max(favMax, max(folderMax, max(tabMax, noteMax))))
    }

    private static func mergeList<T>(
        local: [T],
        remote: [T],
        tombstones: [UUID: Date],
        id: KeyPath<T, UUID>,
        updatedAt: KeyPath<T, Date>
    ) -> [T] {
        let localMap = Dictionary(uniqueKeysWithValues: local.map { ($0[keyPath: id], $0) })
        let remoteMap = Dictionary(uniqueKeysWithValues: remote.map { ($0[keyPath: id], $0) })
        let orderedIDs = orderedUnion(local.map { $0[keyPath: id] }, remote.map { $0[keyPath: id] })
        var result: [T] = []
        result.reserveCapacity(orderedIDs.count)
        for itemID in orderedIDs {
            let winner: T
            switch (localMap[itemID], remoteMap[itemID]) {
            case (let l?, let r?):
                winner = r[keyPath: updatedAt] > l[keyPath: updatedAt] ? r : l
            case (let l?, nil):
                winner = l
            case (nil, let r?):
                winner = r
            case (nil, nil):
                continue
            }
            if let deleted = tombstones[itemID], deleted >= winner[keyPath: updatedAt] { continue }
            result.append(winner)
        }
        return result
    }

    private static func orderedUnion(_ a: [UUID], _ b: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        result.reserveCapacity(a.count + b.count)
        for id in a where seen.insert(id).inserted { result.append(id) }
        for id in b where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private static func mergeTombstones(_ a: [UUID: Date], _ b: [UUID: Date]) -> [UUID: Date] {
        var out = a
        for (id, date) in b {
            if let existing = out[id] {
                if date > existing { out[id] = date }
            } else {
                out[id] = date
            }
        }
        return out
    }

    private static func prune(_ tombstones: [UUID: Date], cutoff: Date) -> [UUID: Date] {
        tombstones.filter { $0.value >= cutoff }
    }

    private static func maxDate(_ a: Date?, _ b: Date) -> Date {
        if let a, a > b { return a }
        return b
    }
}
