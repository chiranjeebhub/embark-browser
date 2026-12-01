import Foundation
import Observation

/// Keeps the ad and tracker list up to date and hands it to the engine (see ContentBlocking).
/// Only the Chromium engine blocks; in the WebKit build this does nothing.
@MainActor
@Observable
final class ContentBlocker {
    static let shared = ContentBlocker()

    /// Domains on the list in use, 0 until it has loaded.
    private(set) var domainCount = 0
    /// When the list in use was downloaded.
    private(set) var listDate: Date?
    private(set) var allowedSites: Set<String>

    static var isSupported: Bool {
        #if ENGINE_CEF
        return true
        #else
        return false
        #endif
    }

    @ObservationIgnored private let listFile = BrowserStore.supportDirectory.appending(path: "Blocklist.txt")
    @ObservationIgnored private var isUpdating = false

    private init() {
        allowedSites = Set(UserDefaults.standard.stringArray(forKey: PreferenceKey.adBlockingAllowedSites) ?? [])
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: PreferenceKey.blocksAdsAndTrackers) }

    /// At launch: loads the saved list, then fetches a newer one if it's old.
    func start() {
        guard Self.isSupported else { return }
        apply(enabled: isEnabled)
        applyAllowedSites()
        let file = listFile
        Task {
            let loaded = await Task.detached(priority: .utility) { () -> (Int, Date?)? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (Self.install(data), date)
            }.value
            if let loaded {
                domainCount = loaded.0
                listDate = loaded.1
            }
            if listDate.map({ Date.now.timeIntervalSince($0) > ContentBlocking.refreshInterval }) ?? true {
                await update()
            }
        }
    }

    /// Settings ▸ Privacy ▸ Block ads and trackers.
    func apply(enabled: Bool) {
        #if ENGINE_CEF
        EMBCEFRuntime.setBlocksContent(enabled)
        #endif
    }

    func isAllowed(_ host: String) -> Bool { ContentBlocking.isAllowed(host, in: allowedSites) }

    /// Whether pages on `host` get their empty ad slots hidden.
    func hidesAdSlots(on host: String) -> Bool { Self.isSupported && isEnabled && !isAllowed(host) }

    /// Turns blocking off (or back on) for a site, from page info.
    func setAllowed(_ allowed: Bool, host: String) {
        if allowed {
            allowedSites.insert(ContentBlocking.exceptionKey(for: host))
        } else {
            // Whichever saved exceptions cover this host.
            allowedSites = allowedSites.filter { !ContentBlocking.isAllowed(host, in: [$0]) }
        }
        UserDefaults.standard.set(allowedSites.sorted(), forKey: PreferenceKey.adBlockingAllowedSites)
        applyAllowedSites()
    }

    private func applyAllowedSites() {
        #if ENGINE_CEF
        EMBCEFRuntime.setContentBlockingAllowedSites(allowedSites.sorted())
        #endif
    }

    /// Downloads the latest list, saves it and starts using it.
    func update() async {
        guard Self.isSupported, !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        for url in ContentBlocking.listURLs {
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let file = listFile
            let count = await Task.detached(priority: .utility) { () -> Int? in
                guard let text = String(data: data, encoding: .utf8), ContentBlocking.isValidList(text) else { return nil }
                try? data.write(to: file, options: .atomic)
                return Self.install(data)
            }.value
            if let count {
                domainCount = count
                listDate = .now
                return
            }
        }
    }

    /// Gives the list to the engine. Slow (a few hundred thousand domains), so off the main thread.
    nonisolated private static func install(_ data: Data) -> Int {
        #if ENGINE_CEF
        return EMBCEFRuntime.setContentBlockList(data)
        #else
        return 0
        #endif
    }
}
