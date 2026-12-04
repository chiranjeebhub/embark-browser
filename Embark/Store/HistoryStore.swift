import AppKit
import Observation

/// Browsing history, saved to Application Support as JSON a moment after each change.
/// Reading and writing the file happen off the main thread: it holds up to 20,000 pages.
@MainActor
@Observable
final class HistoryStore {
    private(set) var history = History()
    /// Observed by views (such as HistoryView) so they refresh cached search results only when history changes.
    private(set) var revision = 0
    @ObservationIgnored private var saveGeneration = 0
    /// Bumped by every change, so a search is only narrowed from one made on the same history.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var lastSearch: (key: String, profileID: Profile.ID?, changeCount: Int, indices: [Int])?
    @ObservationIgnored private let fileURL: URL
    /// Until the saved file is read, nothing is written over it.
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var savesWhenLoaded = false
    private static let disk = DispatchQueue(label: "dev.embark.history", qos: .utility)

    init(fileURL: URL = BrowserStore.supportDirectory.appending(path: "history.json")) {
        self.fileURL = fileURL
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(History.self, from: $0) }
            }.value
            self?.finishLoading(saved)
        }
        let store = self
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { store.writeNow(waiting: true) }
        }
    }

    /// Visits made while the file was being read go on top of the saved history.
    private func finishLoading(_ saved: History?) {
        if var merged = saved {
            for entry in history.entries.reversed() {
                merged.recordVisit(to: entry.url, title: entry.title, profileID: entry.profileID, at: entry.lastVisited)
            }
            history = merged
            changeCount += 1
            revision += 1
        }
        isLoaded = true
        if savesWhenLoaded { save() }
        // Warm recent site favicons off-main-thread so the first ⌘T popup renders from RAM.
        let recentURLs = history.recentSites(profileID: nil, limit: 12).map(\.url)
        if !recentURLs.isEmpty { FaviconCache.shared.preload(urls: recentURLs) }
    }

    var entries: [HistoryEntry] { history.entries }

    func recordVisit(to url: URL, title: String?, profileID: Profile.ID) {
        history.recordVisit(to: url, title: title, profileID: profileID)
        changeCount += 1
        revision += 1
        save()
    }

    func updateTitle(_ title: String, for url: URL, profileID: Profile.ID) {
        if history.updateTitle(title, for: url, profileID: profileID) {
            changeCount += 1
            revision += 1
            save()
        }
    }

    func search(_ query: String, profileID: Profile.ID? = nil, limit: Int = 50) -> [HistoryEntry] {
        let key = query.trimmingCharacters(in: .whitespaces).lowercased()
        if key.isEmpty {
            return history.search("", profileID: profileID, limit: limit)
        }
        // Typing narrows the last search instead of going through all 20,000 pages again.
        let among = lastSearch.flatMap { last in
            last.changeCount == changeCount && last.profileID == profileID && !last.key.isEmpty && key.hasPrefix(last.key)
                ? last.indices : nil
        }
        let indices = history.matchIndices(key, profileID: profileID, among: among)
        lastSearch = (key, profileID, changeCount, indices)
        return history.rankIndices(indices, for: key, limit: limit)
    }

    func remove(_ ids: Set<HistoryEntry.ID>) {
        history.remove(ids)
        changeCount += 1
        revision += 1
        save()
    }

    func clear(since date: Date? = nil, profileID: Profile.ID? = nil) {
        history.clear(since: date, profileID: profileID)
        changeCount += 1
        revision += 1
        save()
    }

    func removeProfile(_ profileID: Profile.ID) {
        history.removeProfile(profileID)
        changeCount += 1
        revision += 1
        save()
    }

    /// Waits a few seconds so a page that changes its title repeatedly writes once.
    private func save() {
        guard isLoaded else { savesWhenLoaded = true; return }
        saveGeneration += 1
        let generation = saveGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard saveGeneration == generation else { return }
            writeNow()
        }
    }

    /// Encodes only `entries` (identical JSON format to `History`), leaving the in-memory
    /// search index unshared so subsequent mutations never trigger Copy-on-Write on it.
    private struct Snapshot: Encodable, Sendable {
        let entries: [HistoryEntry]
    }

    private func writeNow(waiting: Bool = false) {
        guard isLoaded else { return }
        let snapshot = Snapshot(entries: history.entries)
        let fileURL = fileURL
        let write: @Sendable () -> Void = {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
        if waiting { Self.disk.sync(execute: write) } else { Self.disk.async(execute: write) }
    }
}
