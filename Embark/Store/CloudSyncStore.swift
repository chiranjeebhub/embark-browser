import AppKit
import Foundation
import Observation

/// Syncs Spaces, Profiles, Favorites, Folders and Bookmarks across Macs via Apple iCloud.
///
/// Transport priority:
///   1. Private iCloud ubiquity container (`iCloud.com.chiranjeebhub.kite`) when authorized by
///      an Apple Direct Distribution provisioning profile.
///   2. iCloud Drive (`~/Library/Mobile Documents/com~apple~CloudDocs/Kite`, or a user-chosen
///      iCloud Drive folder), so iCloud sync works immediately even before provisioning the
///      dedicated container.
///
/// All reads/writes use `NSFileCoordinator` and merge concurrent edits via `CloudSync.merge`.
@MainActor @Observable
final class CloudSyncStore {
    static let shared = CloudSyncStore()

    enum Status: Equatable {
        case disabled
        case unavailable(String)
        case needsFolderPermission
        case idle
        case syncing
        case synced(Date)
        case failed(String)
    }

    enum Transport: Equatable {
        case none
        case privateContainer
        case iCloudDrive(URL)

        var label: String {
            switch self {
            case .none: "Not connected"
            case .privateContainer: "iCloud (Private Container)"
            case .iCloudDrive(let url): "iCloud Drive (\(url.lastPathComponent))"
            }
        }
    }

    private(set) var status = Status.idle
    private(set) var transport = Transport.none
    private(set) var lastSyncedAt: Date?
    private(set) var isSyncing = false

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: PreferenceKey.iCloudSyncEnabled)
            if isEnabled {
                startIfNeeded()
                syncNow()
            } else {
                stopWatching()
                status = .disabled
            }
        }
    }

    private static let customFolderBookmarkKey = "iCloudSyncFolderBookmark"

    @ObservationIgnored private weak var library: BrowserLibrary?
    @ObservationIgnored private var syncDirectoryURL: URL?
    @ObservationIgnored private var securityScopedFolder: URL?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var queryObservers: [Any] = []
    @ObservationIgnored private var folderSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var folderFD: Int32 = -1
    @ObservationIgnored private var activeObserver: Any?
    @ObservationIgnored private var pendingPush: Task<Void, Never>?
    @ObservationIgnored private var activeSync: Task<Void, Never>?
    @ObservationIgnored private var isApplyingRemote = false
    @ObservationIgnored private var baseline: CloudSync.Snapshot?
    /// Sync Now was pressed: the next sync shows its progress.
    @ObservationIgnored private var showsProgress = false
    @ObservationIgnored private var lastSeenRemoteChange: Date?
    @ObservationIgnored private let baselineURL = BrowserStore.supportDirectory.appending(path: "sync-baseline.json")

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PreferenceKey.iCloudSyncEnabled) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: PreferenceKey.iCloudSyncEnabled)
        }
        if let data = try? Data(contentsOf: baselineURL),
           let decoded = try? JSONDecoder().decode(CloudSync.Snapshot.self, from: data) {
            baseline = decoded
        }
    }

    /// Starts iCloud container resolution and remote change monitoring. Safe to call repeatedly.
    func start(library: BrowserLibrary) {
        self.library = library
        guard isEnabled else {
            status = .disabled
            return
        }
        startIfNeeded()
    }

    /// Called by `BrowserLibrary` whenever profiles or spaces change locally.
    func localLibraryChanged() {
        guard isEnabled, !isApplyingRemote else { return }
        pendingPush?.cancel()
        pendingPush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            // Most changes are to things that don't sync (which tab is open, when a tab was
            // last seen): those don't sync at all.
            if let library = self.library, let baseline = self.baseline,
               CloudSync.capture(profiles: library.profiles, spaces: library.spaces, previous: baseline)
                .hasSameContent(as: baseline) { return }
            self.syncNow()
        }
    }

    /// Sync Now in Settings: the same merge, showing "Syncing…" while it runs.
    func syncNowShowingProgress() {
        showsProgress = true
        syncNow()
    }

    /// Triggers an immediate two-way merge with iCloud.
    func syncNow() {
        guard isEnabled else {
            status = .disabled
            return
        }
        if syncDirectoryURL == nil {
            startIfNeeded()
            return
        }
        guard activeSync == nil else { return }
        activeSync = Task { @MainActor [weak self] in
            defer { self?.activeSync = nil }
            await self?.performSync()
        }
    }

    /// Lets the user pick an iCloud Drive (or other synced) folder if macOS blocks automatic access.
    func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose a folder in iCloud Drive to sync Kite’s Spaces, Favorites and Bookmarks."
        let icloudDrive = Self.iCloudDriveRoot
        if FileManager.default.fileExists(atPath: icloudDrive.path) {
            panel.directoryURL = icloudDrive
        }
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.adoptCustomFolder(url)
            }
        }
        if let keyWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: keyWindow, completionHandler: handle)
        } else {
            panel.begin(completionHandler: handle)
        }
    }

    private func adoptCustomFolder(_ url: URL) {
        stopWatching()
        if let old = securityScopedFolder { old.stopAccessingSecurityScopedResource() }
        securityScopedFolder = nil
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: Self.customFolderBookmarkKey)
        }
        if url.startAccessingSecurityScopedResource() { securityScopedFolder = url }
        syncDirectoryURL = url
        transport = .iCloudDrive(url)
        startWatchingFolder(at: url)
        syncNow()
    }

    // MARK: - Container & Folder Resolution

    private nonisolated static var iCloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
    }

    private func startIfNeeded() {
        guard isEnabled else { return }
        if syncDirectoryURL != nil {
            if activeObserver == nil { installActiveObserver() }
            return
        }

        // First check if the user explicitly chose a sync folder via bookmark.
        if let bookmark = UserDefaults.standard.data(forKey: Self.customFolderBookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
                if url.startAccessingSecurityScopedResource() { securityScopedFolder = url }
                if FileManager.default.fileExists(atPath: url.path) {
                    syncDirectoryURL = url
                    transport = .iCloudDrive(url)
                    startWatchingFolder(at: url)
                    syncNow()
                    return
                }
            }
        }

        status = .syncing
        isSyncing = true
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            // 1. Native private iCloud container (when backed by Direct provisioning profile).
            if fm.ubiquityIdentityToken != nil,
               let root = fm.url(forUbiquityContainerIdentifier: CloudSync.containerID) {
                let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
                try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
                await MainActor.run { [weak self] in
                    guard let self, self.isEnabled else { return }
                    self.syncDirectoryURL = docs
                    self.transport = .privateContainer
                    self.startWatchingUbiquityContainer()
                    self.syncNow()
                }
                return
            }

            // 2. Fallback: iCloud Drive/Kite folder (works immediately when iCloud Drive is enabled).
            let cloudDrive = Self.iCloudDriveRoot
            if fm.fileExists(atPath: cloudDrive.path) {
                let kiteDir = cloudDrive.appending(path: "Kite", directoryHint: .isDirectory)
                do {
                    try fm.createDirectory(at: kiteDir, withIntermediateDirectories: true)
                    // Verify write access before adopting.
                    let probe = kiteDir.appending(path: ".kite-probe")
                    try Data().write(to: probe, options: .atomic)
                    try? fm.removeItem(at: probe)
                    await MainActor.run { [weak self] in
                        guard let self, self.isEnabled else { return }
                        self.syncDirectoryURL = kiteDir
                        self.transport = .iCloudDrive(kiteDir)
                        self.startWatchingFolder(at: kiteDir)
                        self.syncNow()
                    }
                    return
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.isEnabled else { return }
                        self.isSyncing = false
                        self.status = .needsFolderPermission
                    }
                    return
                }
            }

            await MainActor.run { [weak self] in
                guard let self, self.isEnabled else { return }
                self.isSyncing = false
                self.status = .unavailable("Sign in to iCloud Drive in System Settings to sync across Macs.")
            }
        }
    }

    private func startWatchingUbiquityContainer() {
        guard query == nil else { return }
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, CloudSync.fileName)
        let center = NotificationCenter.default
        let obs1 = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleQueryUpdate() }
        }
        let obs2 = center.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleQueryUpdate() }
        }
        queryObservers = [obs1, obs2]
        query = q
        q.start()
        installActiveObserver()
    }

    private func startWatchingFolder(at directory: URL) {
        stopFolderSource()
        let fd = open(directory.path, O_EVTONLY)
        if fd >= 0 {
            folderFD = fd
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled, self.activeSync == nil else { return }
                    self.syncNow()
                }
            }
            source.setCancelHandler { close(fd) }
            folderSource = source
            source.resume()
        }
        installActiveObserver()
    }

    private func installActiveObserver() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.syncNow()
            }
        }
    }

    private func stopFolderSource() {
        folderSource?.cancel()
        folderSource = nil
        folderFD = -1
    }

    private func stopWatching() {
        pendingPush?.cancel()
        pendingPush = nil
        query?.stop()
        query = nil
        for obs in queryObservers { NotificationCenter.default.removeObserver(obs) }
        queryObservers = []
        stopFolderSource()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
    }

    private func handleQueryUpdate() {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }
        var changed = false
        for item in q.results {
            guard let md = item as? NSMetadataItem, let url = md.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            // iCloud reports every step of its own upload and download; only a file whose
            // content changed since it was last read or written here is worth a sync.
            let modified = md.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
            let downloaded = (md.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String)
                != NSMetadataUbiquitousItemDownloadingStatusNotDownloaded
            if downloaded, modified == nil || modified != lastSeenRemoteChange { changed = true }
        }
        if changed { syncNow() }
    }

    /// When the sync file last changed as far as this Mac knows: by its own write, or by a read.
    private func noteRemoteFileSeen(_ url: URL) {
        lastSeenRemoteChange = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: - Coordinated Two-Way Sync

    private func performSync() async {
        guard let docsURL = syncDirectoryURL, let library else { return }
        let remoteURL = docsURL.appending(path: CloudSync.fileName)
        // Background syncs happen quietly; only Sync Now (or the first sync) shows "Syncing…",
        // so the status doesn't flicker every few seconds.
        let visible = showsProgress || lastSyncedAt == nil
        showsProgress = false
        if visible {
            isSyncing = true
            status = .syncing
        }

        let localSnapshot = CloudSync.capture(profiles: library.profiles, spaces: library.spaces, previous: baseline)
        let baselineURL = baselineURL
        // A fresh install's starter spaces give way to the ones already in iCloud.
        let adoptRemote = baseline == nil && library.isUntouchedSeed

        let outcome: Result<CloudSync.Snapshot, Error> = await Task.detached(priority: .utility) {
            do {
                let merged = try Self.coordinatedMergeAndWrite(remoteURL: remoteURL, local: localSnapshot, adoptRemote: adoptRemote)
                if let baselineData = try? JSONEncoder().encode(merged) {
                    try? baselineData.write(to: baselineURL, options: .atomic)
                }
                return .success(merged)
            } catch {
                return .failure(error)
            }
        }.value

        isSyncing = false
        switch outcome {
        case .success(let merged):
            baseline = merged
            let applied = CloudSync.apply(merged, to: library.profiles, spaces: library.spaces)
            if applied.changed {
                isApplyingRemote = true
                library.applySynced(profiles: applied.profiles, spaces: applied.spaces)
                isApplyingRemote = false
            }
            let now = Date.now
            lastSyncedAt = now
            status = .synced(now)
            noteRemoteFileSeen(remoteURL)
        case .failure(let error):
            NSLog("Kite: iCloud sync failed: \(error.localizedDescription)")
            status = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func coordinatedMergeAndWrite(remoteURL: URL, local: CloudSync.Snapshot, adoptRemote: Bool = false) throws -> CloudSync.Snapshot {
        let fm = FileManager.default
        if fm.fileExists(atPath: remoteURL.path) {
            try? fm.startDownloadingUbiquitousItem(at: remoteURL)
        }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var innerError: Error?
        var merged = local
        var existingRemote: CloudSync.Snapshot?

        coordinator.coordinate(readingItemAt: remoteURL, options: [], error: &coordinationError) { url in
            if let data = try? Data(contentsOf: url),
               let remote = try? JSONDecoder().decode(CloudSync.Snapshot.self, from: data) {
                existingRemote = remote
                merged = adoptRemote && !remote.spaces.isEmpty ? remote : CloudSync.merge(local: merged, remote: remote)
            }
            if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty {
                for version in conflicts {
                    if let data = try? Data(contentsOf: version.url),
                       let conflictSnap = try? JSONDecoder().decode(CloudSync.Snapshot.self, from: data) {
                        merged = CloudSync.merge(local: merged, remote: conflictSnap)
                    }
                    version.isResolved = true
                }
                try? NSFileVersion.removeOtherVersionsOfItem(at: url)
            }
        }
        if let coordinationError { throw coordinationError }

        if existingRemote != merged {
            let encoded = try JSONEncoder().encode(merged)
            coordinator.coordinate(writingItemAt: remoteURL, options: .forReplacing, error: &coordinationError) { url in
                do {
                    try encoded.write(to: url, options: .atomic)
                } catch {
                    innerError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let innerError { throw innerError }
        }
        return merged
    }
}
