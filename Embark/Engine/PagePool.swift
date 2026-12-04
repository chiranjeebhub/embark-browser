import AppKit
import Observation

/// Keeps one live page per open tab so switching is instant, and puts tabs nobody has
/// looked at for a while to sleep to keep memory low. A sleeping tab reloads when shown.
@MainActor
@Observable
final class PagePool: BrowserPageDelegate {
    /// Per-tab UI state observed independently by each tab's loading bar, navigation row,
    /// speaker icon, Little window, and Peek card. Updating one tab's progress, navigation
    /// state, or audio never invalidates unrelated tabs or windows.
    @MainActor
    @Observable
    final class TabIndicator {
        var loadingProgress: Double?
        var isLoading = false
        var canGoBack = false
        var canGoForward = false
        var navigationRevision = 0
        var showsSpeaker = false
        var isPlayingAudio = false
        var isMuted = false
    }

    @ObservationIgnored private var tabIndicators: [BrowserTab.ID: TabIndicator] = [:]

    func indicator(for id: BrowserTab.ID) -> TabIndicator {
        if let existing = tabIndicators[id] { return existing }
        let created = TabIndicator()
        if let page = pages[id] {
            created.canGoBack = page.canGoBack
            created.canGoForward = page.canGoForward
        }
        if let progress = loadingProgress[id] {
            created.loadingProgress = progress
            created.isLoading = true
        }
        created.isMuted = mutedTabs.contains(id)
        if let state = media[id] {
            created.isPlayingAudio = state.isPlaying
            created.showsSpeaker = state.isPlaying || created.isMuted
        }
        tabIndicators[id] = created
        return created
    }

    private func syncAudioIndicator(for id: BrowserTab.ID) {
        guard let ind = tabIndicators[id] else { return }
        let muted = mutedTabs.contains(id)
        let state = media[id]
        let playing = state?.isPlaying == true
        let shows = state != nil && (playing || muted)
        if ind.isMuted != muted { ind.isMuted = muted }
        if ind.isPlayingAudio != playing { ind.isPlayingAudio = playing }
        if ind.showsSpeaker != shows { ind.showsSpeaker = shows }
    }

    @ObservationIgnored private let engine: BrowserEngine
    /// macOS's WebKit, for streaming sites the main engine can't play (see ProtectedMedia).
    /// nil when the main engine is WebKit already.
    @ObservationIgnored private let mediaEngine: BrowserEngine?
    /// Tabs whose page runs on `mediaEngine`.
    @ObservationIgnored private var mediaPages: Set<BrowserTab.ID> = []
    /// Bumped when a tab's page moves to the other engine, so its host shows the new page.
    private(set) var engineSwitches = 0
    /// Tabs whose page crashed, and whether it ran out of memory, until they're reloaded.
    private(set) var crashedTabs: [BrowserTab.ID: Bool] = [:]
    @ObservationIgnored private var pages: [BrowserTab.ID: BrowserPage] = [:]
    @ObservationIgnored private var tabIDs: [ObjectIdentifier: BrowserTab.ID] = [:]
    /// The window in front. New tabs from pages open there.
    @ObservationIgnored private(set) weak var store: BrowserStore?
    /// Changes when another window comes to the front, so pages move to it (a page can only
    /// be in one window).
    private(set) var activeStoreID: ObjectIdentifier?
    /// Pages visited, per profile.
    let history = HistoryStore()
    /// Saved passwords, in the Keychain.
    let passwords = PasswordStore()
    /// Saved addresses and cards, in the Keychain.
    let autofill = AutofillStore()
    /// Reader mode and translation.
    let tools = PageTools()
    /// Tabs whose page shows a password field.
    private(set) var loginForms: Set<BrowserTab.ID> = []
    /// "Save password?" waiting on each tab.
    private(set) var pendingLogins: [BrowserTab.ID: PendingLogin] = [:]
    /// A sign-in started on each tab, saved once it goes through.
    @ObservationIgnored private var loginCandidates: [BrowserTab.ID: (url: URL, login: PendingLogin)] = [:]
    /// Address and card forms each tab shows now.
    private(set) var autofillForms: [BrowserTab.ID: AutofillForm] = [:]
    /// The fields each tab's page shows, recognized or not, so a sent form can be read back.
    @ObservationIgnored private var autofillFields: [BrowserTab.ID: AutofillForm] = [:]
    /// The form field each tab's page has focused last, so a fill goes to that part of the page.
    @ObservationIgnored private var autofillFocus: [BrowserTab.ID: String] = [:]
    /// "Save address?" or "Save card?" waiting on each tab.
    private(set) var pendingAutofill: [BrowserTab.ID: PendingAutofill] = [:]
    /// What a sent form held, offered to save once the page moves on.
    @ObservationIgnored private var autofillCandidates: [BrowserTab.ID: (url: URL, offers: [PendingAutofill])] = [:]
    /// Each open page's profile and the address last recorded for it.
    @ObservationIgnored private var pageProfiles: [BrowserTab.ID: Profile.ID] = [:]
    @ObservationIgnored private var profilesByTab: [BrowserTab.ID: Profile] = [:]
    @ObservationIgnored private var recordedURLs: [BrowserTab.ID: URL] = [:]
    @ObservationIgnored private var liveTitles: [BrowserTab.ID: String] = [:]
    @ObservationIgnored private var liveURLs: [BrowserTab.ID: URL] = [:]
    /// Pages of private windows, which keep no history or icons.
    @ObservationIgnored private var privatePages: Set<BrowserTab.ID> = []
    /// Sign-in prompts and certificate warnings waiting on each tab.
    private(set) var credentialRequests: [BrowserTab.ID: CredentialRequest] = [:]
    private(set) var certificateWarnings: [BrowserTab.ID: CertificateWarning] = [:]
    @ObservationIgnored private var suspendedDropTypes: [(NSView, [NSPasteboard.PasteboardType])] = []
    /// Bumped when navigation state changes so toolbar buttons refresh.
    private(set) var revision = 0
    /// Permission prompts waiting for an answer, oldest first.
    private(set) var permissionRequests: [TabPermissionRequest] = []
    /// Permissions each site asked for this session, so page info can list them.
    private(set) var usedPermissions: [String: Set<SitePermission>] = [:]

    /// The tab whose find bar is open.
    private(set) var findTabID: BrowserTab.ID?
    /// Matches for the open find bar; nil until the page answers.
    private(set) var findResult: (count: Int, active: Int)?
    /// The last text searched for, offered again when the find bar reopens.
    @ObservationIgnored var lastFindText = ""
    /// Bumped by ⌘F while the bar is already open, to focus its field again.
    private(set) var findFocusRequest = 0
    /// Load progress, 0 to 1, of the tabs that are loading (observed per tab via `TabIndicator`).
    @ObservationIgnored private var loadingProgress: [BrowserTab.ID: Double] = [:]
    /// Zoom picked for each site, kept across launches.
    @ObservationIgnored private var siteZoom: [String: Double] =
        UserDefaults.standard.dictionary(forKey: "SiteZoom") as? [String: Double] ?? [:]
    @ObservationIgnored private var zoomedHosts: [BrowserTab.ID: String] = [:]
    /// Shown briefly over the page after the zoom changes.
    private(set) var zoomNotice: (tabID: BrowserTab.ID, factor: Double, count: Int)?
    /// The tab showing a video (or other element) full screen.
    private(set) var fullscreenTabID: BrowserTab.ID?

    /// What each tab's page plays, while something is playing or paused part way.
    private(set) var media: [BrowserTab.ID: MediaState] = [:]
    /// Pages in a video call, for the mini player's microphone and camera buttons.
    private(set) var calls: [BrowserTab.ID: CallState] = [:]
    /// Tabs muted from their speaker button. They stay muted when their page reloads.
    private(set) var mutedTabs: Set<BrowserTab.ID> = []
    /// Tabs the mini player leaves alone until they play again: closed from it, or paused
    /// when they left the screen.
    private(set) var quietMedia: Set<BrowserTab.ID> = []
    @ObservationIgnored private var mediaStartedAt: [BrowserTab.ID: Date] = [:]
    /// Tabs whose video needs H.264 or AAC, which the main engine can't play. They offer to
    /// play it in WebKit.
    private(set) var unsupportedVideoTabs: Set<BrowserTab.ID> = []
    /// Sites moved to WebKit with "Play in Safari Engine", kept across launches.
    @ObservationIgnored private var systemEngineSites =
        Set(UserDefaults.standard.stringArray(forKey: "SystemEngineSites") ?? [])

    /// Bumped each time macOS warns that memory is running low, so windows put idle tabs to
    /// sleep early instead of letting the Mac swap.
    private(set) var memoryPressureEvents = 0
    /// Whether the last warning was critical.
    @ObservationIgnored private(set) var isMemoryCritical = false
    @ObservationIgnored private var memoryPressureSource: DispatchSourceMemoryPressure?

    /// Downloads this session, newest first.
    private(set) var downloads: [Download] = []
    /// Bumped when a download starts, so the sidebar can show the list.
    private(set) var downloadStartCount = 0

    init(engine: BrowserEngine = Engines.make(), mediaEngine: BrowserEngine? = Engines.makeMediaEngine()) {
        self.engine = engine
        self.mediaEngine = mediaEngine
        tools.pool = self
        watchMemoryPressure()
        engine.observeDownloads { name in
            Download.destination(for: name, in: Self.downloadsFolder)
        } update: { [weak self] download in
            MainActor.assumeIsolated { self?.updateDownload(download) }
        }
        // Pre-warm Keychain login/autofill metadata off the main thread shortly after launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated {
                self?.passwords.preload()
                self?.autofill.preload()
            }
        }
    }

    func page(for tab: BrowserTab, profile: Profile) -> BrowserPage {
        if let page = pages[tab.id] { return page }
        let usesMediaEngine = mediaEngine != nil && ProtectedMedia.needsSystemEngine(tab.url, chosen: systemEngineSites)
        let page = (usesMediaEngine ? mediaEngine! : engine).makePage(url: tab.url, profile: profile)
        page.delegate = self
        pages[tab.id] = page
        tabIDs[ObjectIdentifier(page)] = tab.id
        pageProfiles[tab.id] = profile.id
        profilesByTab[tab.id] = profile
        if usesMediaEngine { mediaPages.insert(tab.id) }
        if profile.isPrivate == true { privatePages.insert(tab.id) }
        if mutedTabs.contains(tab.id) { page.setTabMuted(true) }
        return page
    }

    func existingPage(for id: BrowserTab.ID?) -> BrowserPage? {
        id.flatMap { pages[$0] }
    }

    // MARK: Extensions

    var supportsExtensions: Bool { engine.supportsExtensions }

    func extensions(for profile: Profile) -> [InstalledExtension] { engine.extensions(for: profile) }

    func loadExtensions(for profile: Profile) async -> [InstalledExtension] {
        await engine.loadExtensions(for: profile)
    }

    /// A page for an extension's popup. It belongs to no tab: the caller closes it when the
    /// popup goes away, and links it opens become tabs.
    func makeExtensionPopup(_ url: URL, profile: Profile) -> BrowserPage {
        let page = engine.makePage(url: url, profile: profile)
        page.delegate = self
        return page
    }

    /// Web views take drops themselves, which would hide the page area's own drop target while
    /// a sidebar item is dragged onto it. They stop taking drops until the mouse is released.
    func suspendPageDrops() {
        guard suspendedDropTypes.isEmpty else { return }
        func suspend(_ view: NSView) {
            if !view.registeredDraggedTypes.isEmpty {
                suspendedDropTypes.append((view, view.registeredDraggedTypes))
                view.unregisterDraggedTypes()
            }
            view.subviews.forEach(suspend)
        }
        pages.values.forEach { suspend($0.view) }
        Task {
            while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(200)) }
            for (view, types) in suspendedDropTypes { view.registerForDraggedTypes(types) }
            suspendedDropTypes = []
        }
    }

    /// Deletes a removed profile's data from disk, and its history.
    func removeData(for profile: Profile) {
        engine.removeData(for: profile)
        mediaEngine?.removeData(for: profile)
        history.removeProfile(profile.id)
        if profile.isPrivate != true {
            passwords.removeProfile(profile.id)
            autofill.removeProfile(profile.id)
        }
    }

    func activate(_ store: BrowserStore) {
        self.store = store
        activeStoreID = ObjectIdentifier(store)
    }

    // MARK: Find

    func openFind(in id: BrowserTab.ID) {
        if let current = findTabID, current != id { existingPage(for: current)?.stopFinding() }
        if findTabID == id { findFocusRequest += 1; return }
        findTabID = id
        findResult = nil
    }

    func find(_ text: String, forward: Bool = true, findNext: Bool = false) {
        lastFindText = text
        guard let page = existingPage(for: findTabID) else { return }
        if text.isEmpty {
            page.stopFinding()
            findResult = nil
        } else {
            page.find(text, forward: forward, findNext: findNext)
        }
    }

    func closeFind() {
        existingPage(for: findTabID)?.stopFinding()
        findTabID = nil
        findResult = nil
    }

    // MARK: Zoom

    func zoom(_ id: BrowserTab.ID?, _ change: (Double) -> Double) {
        guard let id, let page = existingPage(for: id) else { return }
        let factor = change(page.zoomFactor)
        page.zoomFactor = factor
        if let host = store?.spaces.lazy.compactMap({ $0.pageTab(id) }).first?.url.host() {
            siteZoom[host] = abs(factor - 1) < 0.001 ? nil : factor
            UserDefaults.standard.set(siteZoom, forKey: "SiteZoom")
        }
        zoomNotice = (id, factor, (zoomNotice?.count ?? 0) + 1)
        let count = zoomNotice?.count
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if zoomNotice?.count == count { zoomNotice = nil }
        }
    }

    /// A page arriving on a site uses the zoom picked for it before.
    private func applySiteZoom(_ page: BrowserPage, tab id: BrowserTab.ID, url: URL?) {
        guard let host = url?.host(), zoomedHosts[id] != host else { return }
        zoomedHosts[id] = host
        let factor = siteZoom[host] ?? 1
        if abs(page.zoomFactor - factor) > 0.001 { page.zoomFactor = factor }
    }

    // MARK: Full screen

    func exitFullscreen() {
        existingPage(for: fullscreenTabID)?.exitFullscreen()
    }

    // MARK: Site settings and browsing data

    var supportsSiteSettings: Bool { engine.supportsSiteSettings }
    func setBlocksThirdPartyCookies(_ block: Bool) { engine.setBlocksThirdPartyCookies(block) }
    func siteExceptions(for profile: Profile) -> [SiteException] { engine.siteExceptions(for: profile) }
    func resetSiteException(_ exception: SiteException, for profile: Profile) {
        engine.resetSiteException(exception, for: profile)
    }
    var browsingDataClearedAtLaunch: BrowsingData { engine.browsingDataClearedAtLaunch }

    /// Clears a profile's data. Its open pages reload afterwards, so they don't keep showing
    /// what was signed in.
    func clearBrowsingData(_ data: BrowsingData, for profile: Profile, completion: @escaping @MainActor () -> Void) {
        mediaEngine?.clearBrowsingData(data, for: profile) {}
        engine.clearBrowsingData(data, for: profile) { [weak self] in
            if let self, let store = self.store, data.contains(.cookies) {
                for space in store.spaces(using: profile.id) {
                    for id in space.pageIDs { self.pages[id]?.reload() }
                }
            }
            completion()
        }
    }

    func close(_ id: BrowserTab.ID) {
        if findTabID == id { findTabID = nil; findResult = nil }
        if fullscreenTabID == id { fullscreenTabID = nil }
        pageProfiles[id] = nil
        profilesByTab[id] = nil
        mediaPages.remove(id)
        crashedTabs[id] = nil
        loginForms.remove(id)
        pendingLogins[id] = nil
        loginCandidates[id] = nil
        autofillForms[id] = nil
        autofillFields[id] = nil
        autofillFocus[id] = nil
        pendingAutofill[id] = nil
        autofillCandidates[id] = nil
        recordedURLs[id] = nil
        liveTitles[id] = nil
        liveURLs[id] = nil
        loadingProgress[id] = nil
        zoomedHosts[id] = nil
        media[id] = nil
        calls[id] = nil
        quietMedia.remove(id)
        mediaStartedAt[id] = nil
        unsupportedVideoTabs.remove(id)
        privatePages.remove(id)
        if let ind = tabIndicators.removeValue(forKey: id) {
            ind.loadingProgress = nil
            ind.isLoading = false
            ind.canGoBack = false
            ind.canGoForward = false
            ind.showsSpeaker = false
            ind.isPlayingAudio = false
        }
        tools.forget(id)
        credentialRequests.removeValue(forKey: id)?.respond(nil, nil)
        certificateWarnings.removeValue(forKey: id)?.respond(false)
        guard let page = pages.removeValue(forKey: id) else { return }
        tabIDs[ObjectIdentifier(page)] = nil
        page.close()
    }

    /// Closes pages to save memory (see `TabSleep`), except the visible ones, the ones
    /// playing something and the ones on screen in another window.
    func sleepIdle(spaces: [Space], visible: Set<BrowserTab.ID>, limits: TabSleep.Limits) {
        for id in TabSleep.pagesToSleep(in: spaces, keeping: visible.union(playingTabs), limits: limits) {
            guard pages[id] != nil else { continue }
            // On screen in another window (not one that's minimized or hidden).
            if let window = pages[id]?.view.window, window.isVisible, !window.isMiniaturized { continue }
            close(id)
        }
    }

    @ObservationIgnored private var didPreloadPinned = false

    /// Loads pinned tabs and favorites in the background a few seconds after launch, so they're
    /// ready the first time they're opened, as in Arc: the current space first, one at a time,
    /// at most 30, stopping as soon as macOS is short of memory.
    func preloadPinnedPages(from store: BrowserStore) async {
        guard !didPreloadPinned, !store.isPrivate else { return }
        didPreloadPinned = true
        guard UserDefaults.standard.object(forKey: PreferenceKey.preloadsPinnedTabs) as? Bool ?? true else { return }
        try? await Task.sleep(for: .seconds(3))
        let pressureAtStart = memoryPressureEvents
        for (tab, space) in TabSleep.pagesToPreload(in: store.spaces, selected: store.selectedSpaceID, limit: 30) {
            guard !Task.isCancelled, memoryPressureEvents == pressureAtStart, !isMemoryCritical else { return }
            // Still there, and not opened or closed meanwhile.
            guard pages[tab.id] == nil, let current = store.spaces.first(where: { $0.id == space.id }),
                  let live = current.pageTab(tab.id), live.isUnloaded != true,
                  let profile = store.profile(for: current), profile.isPrivate != true else { continue }
            _ = page(for: live, profile: profile)
            try? await Task.sleep(for: .milliseconds(350))
        }
    }

    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let event = source?.data, !event.contains(.normal) else { return }
                self.isMemoryCritical = event.contains(.critical)
                self.memoryPressureEvents += 1
            }
        }
        source.activate()
        memoryPressureSource = source
    }

    // MARK: Downloads

    nonisolated static var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    var activeDownloads: [Download] { downloads.filter { $0.state == .inProgress } }

    func cancelDownload(_ id: Download.ID) { engine.cancelDownload(id) }

    /// Removes finished downloads from the list. Their files stay.
    func clearFinishedDownloads() {
        downloads.removeAll { $0.state != .inProgress }
    }

    private func updateDownload(_ download: Download) {
        if let i = downloads.firstIndex(where: { $0.id == download.id }) {
            let wasActive = downloads[i].state == .inProgress
            var updated = download
            updated.startedAt = downloads[i].startedAt
            downloads[i] = updated
            if wasActive, download.state == .complete, let file = download.fileURL {
                // Bounces the Downloads stack in the Dock, as Safari and Chrome do.
                DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: file.path)
            }
        } else {
            downloads.insert(download, at: 0)
            if download.state == .inProgress { downloadStartCount += 1 }
        }
    }

    // MARK: BrowserPageDelegate

    func page(_ page: BrowserPage, didChangeTitle title: String?, url: URL?) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { return }
        if let url, let previous = liveURLs[id], previous != url {
            // A new page: its form reports itself again, and a sign-in that led here went through.
            if loginForms.contains(id) { loginForms.remove(id) }
            if unsupportedVideoTabs.contains(id) { unsupportedVideoTabs.remove(id) }
            if let candidate = loginCandidates[id], candidate.url != url { offerToSave(id) }
            if let candidate = autofillCandidates[id], candidate.url != url { offerToSaveAutofill(id) }
        }
        let titleChanged = title != nil && liveTitles[id] != title
        let urlChanged = url != nil && liveURLs[id] != url
        store?.updateTab(id, title: title, url: url)
        if let url { tools.page(id, didChangeURL: url) }
        if let title { liveTitles[id] = title }
        if let url { liveURLs[id] = url }
        recordHistory(for: id, title: title, url: url)
        applySiteZoom(page, tab: id, url: url)
        if let ind = tabIndicators[id] {
            let back = page.canGoBack, forward = page.canGoForward
            if ind.canGoBack != back { ind.canGoBack = back }
            if ind.canGoForward != forward { ind.canGoForward = forward }
            if titleChanged || urlChanged { ind.navigationRevision += 1 }
        }
        if let url, mediaEngine != nil, !mediaPages.contains(id), ProtectedMedia.needsSystemEngine(url, chosen: systemEngineSites) {
            // Not from inside the engine's own callback.
            Task { @MainActor in self.moveToMediaEngine(id, url: url) }
        }
    }

    /// A tab that went to a streaming site carries on in WebKit. It stays there afterwards,
    /// so sign-in pages and the site's own links keep the same cookies.
    private func moveToMediaEngine(_ id: BrowserTab.ID, url: URL) {
        guard !mediaPages.contains(id) else { return }
        movePage(id, url: url, toMediaEngine: true)
    }

    private func movePage(_ id: BrowserTab.ID, url: URL, toMediaEngine: Bool) {
        guard let mediaEngine, let old = pages[id], let profile = profilesByTab[id] else { return }
        tabIDs[ObjectIdentifier(old)] = nil
        old.close()
        let page = (toMediaEngine ? mediaEngine : engine).makePage(url: url, profile: profile)
        page.delegate = self
        pages[id] = page
        tabIDs[ObjectIdentifier(page)] = id
        if toMediaEngine { mediaPages.insert(id) } else { mediaPages.remove(id) }
        if mutedTabs.contains(id) { page.setTabMuted(true) }
        loadingProgress[id] = nil
        media[id] = nil
        calls[id] = nil
        if let ind = tabIndicators[id] {
            ind.loadingProgress = nil
            ind.isLoading = false
            ind.canGoBack = false
            ind.canGoForward = false
            ind.showsSpeaker = false
            ind.isPlayingAudio = false
        }
        engineSwitches += 1
    }

    /// "Play in Safari Engine": moves the tab to WebKit, and the site's later pages with it.
    func playInSystemEngine(_ id: BrowserTab.ID) {
        unsupportedVideoTabs.remove(id)
        guard let url = liveURLs[id] else { return }
        if let site = ProtectedMedia.siteHost(url), !privatePages.contains(id) {
            systemEngineSites.insert(site)
            UserDefaults.standard.set(systemEngineSites.sorted(), forKey: "SystemEngineSites")
        }
        moveToMediaEngine(id, url: url)
    }

    func dismissUnsupportedVideo(_ id: BrowserTab.ID) {
        unsupportedVideoTabs.remove(id)
    }

    /// Whether the user moved this tab's site to WebKit, so page info can offer to undo it.
    func isSystemEngineSite(_ id: BrowserTab.ID) -> Bool {
        guard mediaPages.contains(id), let url = liveURLs[id], let site = ProtectedMedia.siteHost(url) else { return false }
        return systemEngineSites.contains(site)
    }

    /// Undoes "Play in Safari Engine" for the tab's site and reloads the tab in Chromium.
    func useMainEngine(_ id: BrowserTab.ID) {
        guard let url = liveURLs[id], let site = ProtectedMedia.siteHost(url) else { return }
        systemEngineSites.remove(site)
        UserDefaults.standard.set(systemEngineSites.sorted(), forKey: "SystemEngineSites")
        if !ProtectedMedia.needsSystemEngine(url) { movePage(id, url: url, toMediaEngine: false) }
    }

    /// Whether a tab's page runs on macOS's WebKit for protected video, for page info.
    func usesMediaEngine(_ id: BrowserTab.ID) -> Bool { mediaPages.contains(id) }

    func page(_ page: BrowserPage, didCrashOutOfMemory outOfMemory: Bool) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { return }
        crashedTabs[id] = outOfMemory
        loadingProgress[id] = nil
        media[id] = nil
        calls[id] = nil
        if let ind = tabIndicators[id] {
            ind.loadingProgress = nil
            ind.isLoading = false
            ind.showsSpeaker = false
            ind.isPlayingAudio = false
        }
        if fullscreenTabID == id { fullscreenTabID = nil }
    }

    // MARK: Media

    func page(_ page: BrowserPage, didPostMediaMessage message: String) {
        guard let id = tabIDs[ObjectIdentifier(page)], let message = MediaMessage.parse(message) else { return }
        switch message {
        case .idle:
            if media[id] != nil {
                media[id] = nil
                syncAudioIndicator(for: id)
            }
        case .media(let state):
            if state.isPlaying, media[id]?.isPlaying != true {
                mediaStartedAt[id] = .now
                if quietMedia.contains(id) { quietMedia.remove(id) }
            }
            if media[id] != state {
                media[id] = state
                syncAudioIndicator(for: id)
            }
        case .unsupportedCodec:
            if mediaEngine != nil, !mediaPages.contains(id) { unsupportedVideoTabs.insert(id) }
        case .call(let state):
            if calls[id] != state { calls[id] = state }
        }
    }

    /// Tabs with sound playing, which never go to sleep or to the archive.
    var playingTabs: Set<BrowserTab.ID> { Set(media.filter { $0.value.isPlaying }.keys) }

    func toggleMuted(_ id: BrowserTab.ID) {
        let muted = !mutedTabs.contains(id)
        if muted { mutedTabs.insert(id) } else { mutedTabs.remove(id) }
        syncAudioIndicator(for: id)
        pages[id]?.setTabMuted(muted)
    }

    func controlMedia(_ id: BrowserTab.ID, _ command: MediaCommand) {
        pages[id]?.controlMedia(command)
    }

    /// Closing the mini player pauses its tab.
    func dismissMiniPlayer(_ id: BrowserTab.ID) {
        pages[id]?.controlMedia(.pause)
        quietMedia.insert(id)
    }

    /// Media paused before its tab left the screen gets no mini player, as in Arc.
    func tabsLeftScreen(_ ids: Set<BrowserTab.ID>) {
        for id in ids where media[id]?.isPlaying == false && !quietMedia.contains(id) { quietMedia.insert(id) }
    }

    /// The tab the mini player shows, from `candidates` (the tabs off screen): playing before
    /// paused, then the one that started last.
    func miniPlayerTab(among candidates: Set<BrowserTab.ID>) -> BrowserTab.ID? {
        media.filter { candidates.contains($0.key) && !quietMedia.contains($0.key) }
            .max { a, b in
                (a.value.isPlaying ? 1 : 0, mediaStartedAt[a.key] ?? .distantPast)
                    < (b.value.isPlaying ? 1 : 0, mediaStartedAt[b.key] ?? .distantPast)
            }?.key
    }

    // MARK: Passwords

    func page(_ page: BrowserPage, didPostLoginMessage message: String) {
        guard let id = tabIDs[ObjectIdentifier(page)], !privatePages.contains(id) else { return }
        if let message = AutofillMessage.parse(message) {
            receivedAutofill(message, from: id)
            return
        }
        guard let message = LoginMessage.parse(message) else { return }
        switch message {
        case .form:
            if !loginForms.contains(id) { loginForms.insert(id) }
        case .candidate(let username, let password):
            guard let url = liveURLs[id] ?? store?.selectedTab?.url, let host = LoginHost.of(url) else { return }
            loginCandidates[id] = (url, PendingLogin(host: host, username: username, password: password, isUpdate: false))
        case .formGone:
            offerToSave(id)
        }
    }

    /// Shows "Save password?" for the tab's sign-in, unless it's saved already or the site is
    /// one never to save.
    private func offerToSave(_ id: BrowserTab.ID) {
        guard var login = loginCandidates.removeValue(forKey: id)?.login, let profileID = pageProfiles[id],
              !passwords.neverSaveHosts.contains(login.host) else { return }
        if let saved = passwords.logins(for: login.host, profileID: profileID).first(where: { $0.username == login.username }) {
            guard passwords.password(for: saved) != login.password else { return }
            login.isUpdate = true
        }
        pendingLogins[id] = login
    }

    func answerSaveLogin(for id: BrowserTab.ID, save: Bool, never: Bool = false) {
        guard let login = pendingLogins.removeValue(forKey: id) else { return }
        if never { passwords.neverSave(login.host) }
        if save, let profileID = pageProfiles[id] {
            passwords.save(host: login.host, username: login.username, password: login.password, profileID: profileID)
        }
    }

    /// Logins saved for the site a tab shows, in its profile.
    func savedLogins(for id: BrowserTab.ID) -> [SavedLogin] {
        guard let profileID = pageProfiles[id], let host = LoginHost.of(liveURLs[id]) else { return [] }
        return passwords.logins(for: host, profileID: profileID)
    }

    /// Fills the page's sign-in form, only if the page is still on the login's site.
    func fill(_ login: SavedLogin, in id: BrowserTab.ID) {
        guard let page = pages[id], LoginHost.of(liveURLs[id]) == login.host, pageProfiles[id] == login.profileID,
              let password = passwords.password(for: login) else { return }
        page.fillLogin(username: login.username, password: password)
    }

    // MARK: Addresses and cards

    private func receivedAutofill(_ message: AutofillMessage, from id: BrowserTab.ID) {
        switch message {
        case .fields(let infos):
            let form = AutofillForm(infos)
            autofillFields[id] = form
            let shown: AutofillForm? = form.isEmpty ? nil : form
            if autofillForms[id] != shown { autofillForms[id] = shown }
            // A one-page checkout swaps its form out once it's sent.
            if let candidate = autofillCandidates[id], form.isEmpty || candidate.url != liveURLs[id] { offerToSaveAutofill(id) }
        case .focused(let field):
            autofillFocus[id] = field
        case .submitted(let values):
            guard let form = autofillFields[id], let profileID = pageProfiles[id],
                  let url = liveURLs[id] ?? store?.selectedTab?.url else { return }
            let entered = form.entered(values, profileID: profileID)
            var offers: [PendingAutofill] = []
            // Cards only from secure pages, as Chrome and Safari do.
            if let card = entered.card, autofill.offersToSaveCards, url.scheme == "https" {
                if let saved = autofill.savedCard(number: card.number, profileID: profileID) {
                    var updated = saved
                    if let month = card.card.expMonth, let year = card.card.expYear { updated.expMonth = month; updated.expYear = year }
                    if !card.card.cardholder.isEmpty { updated.cardholder = card.card.cardholder }
                    if updated != saved { offers.append(.card(updated, number: card.number, isUpdate: true)) }
                } else {
                    offers.append(.card(card.card, number: card.number, isUpdate: false))
                }
            }
            if let address = entered.address, autofill.offersToSaveAddresses {
                if let saved = autofill.savedAddress(matching: address) {
                    let merged = saved.merging(address)
                    if merged != saved { offers.append(.address(merged, isUpdate: true)) }
                } else {
                    offers.append(.address(address, isUpdate: false))
                }
            }
            autofillCandidates[id] = offers.isEmpty ? nil : (url, offers)
        }
    }

    /// Shows "Save card?" or "Save address?" for what the tab's form sent; the other one, if
    /// there are both, comes after.
    private func offerToSaveAutofill(_ id: BrowserTab.ID) {
        guard var candidate = autofillCandidates[id], !candidate.offers.isEmpty, pendingAutofill[id] == nil else { return }
        pendingAutofill[id] = candidate.offers.removeFirst()
        // The rest comes after this one is answered.
        autofillCandidates[id] = candidate.offers.isEmpty ? nil : (candidate.url, candidate.offers)
    }

    func answerSaveAutofill(for id: BrowserTab.ID, save: Bool) {
        guard let pending = pendingAutofill.removeValue(forKey: id) else { return }
        if save {
            switch pending {
            case .address(let address, _): autofill.save(address)
            case .card(let card, let number, _): autofill.save(card, number: number)
            }
        }
        if let rest = autofillCandidates.removeValue(forKey: id), !rest.offers.isEmpty {
            pendingAutofill[id] = rest.offers.first
            if rest.offers.count > 1 { autofillCandidates[id] = (rest.url, Array(rest.offers.dropFirst())) }
        }
    }

    /// Saved addresses for the tab's profile, when its page shows an address form.
    func addressChoices(for id: BrowserTab.ID) -> [AutofillAddress] {
        guard autofillForms[id]?.hasAddress == true, let profileID = pageProfiles[id] else { return [] }
        return autofill.addresses(for: profileID)
    }

    /// Saved cards for the tab's profile, when its page shows a card form. Expired ones last.
    func cardChoices(for id: BrowserTab.ID) -> [AutofillCard] {
        guard autofillForms[id]?.hasCard == true, liveURLs[id]?.scheme == "https", let profileID = pageProfiles[id] else { return [] }
        return autofill.cards(for: profileID).sorted { !$0.isExpired() && $1.isExpired() }
    }

    func fill(_ address: AutofillAddress, in id: BrowserTab.ID) {
        guard let page = pages[id], pageProfiles[id] == address.profileID, let form = autofillForms[id] else { return }
        let values = form.values(for: address, focused: autofillFocus[id])
        guard !values.isEmpty else { return }
        page.evaluate(AutofillScript.fillCall(values)) { _ in }
    }

    /// Fills the card after Touch ID or the Mac's password, as Safari and Chrome ask for.
    /// The page must still be the secure page it was when the card was picked: the tab can
    /// navigate while Touch ID is up.
    func fill(_ card: AutofillCard, in id: BrowserTab.ID) async {
        guard pageProfiles[id] == card.profileID, let picked = liveURLs[id], picked.scheme == "https", let page = pages[id],
              await PasswordStore.authenticate(reason: "fill in your \(card.brand.title) card ending in \(card.last4)"),
              let now = liveURLs[id], now.scheme == "https", now.host() == picked.host(), pages[id] === page,
              pageProfiles[id] == card.profileID, let form = autofillForms[id],
              let number = autofill.number(for: card) else { return }
        let values = form.values(for: card, number: number, focused: autofillFocus[id])
        guard !values.isEmpty else { return }
        page.evaluate(AutofillScript.fillCall(values)) { _ in }
    }

    func reloadCrashedTab(_ id: BrowserTab.ID) {
        crashedTabs[id] = nil
        pages[id]?.reload()
    }

    /// A new address is a visit; a new title for the same address only renames it.
    private func recordHistory(for id: BrowserTab.ID, title: String?, url: URL?) {
        guard let url, let profileID = pageProfiles[id], !privatePages.contains(id) else { return }
        if recordedURLs[id] == url {
            if let title { history.updateTitle(title, for: url, profileID: profileID) }
        } else {
            recordedURLs[id] = url
            history.recordVisit(to: url, title: title, profileID: profileID)
        }
    }

    func page(_ page: BrowserPage, requestsNewTab url: URL) {
        guard let store else { return }
        // Links from a favorite to another site open in a peek card, as in Arc, so the
        // favorite's own page stays put and the tab list doesn't fill up.
        if let id = tabIDs[ObjectIdentifier(page)],
           let favorite = store.spaces.lazy.compactMap({ $0.favorite(withPage: id) }).first,
           url.host() != favorite.url.host(), store.peekTab == nil, FavoriteLinkOpening.current() == .peek {
            store.peek(url)
            return
        }
        store.openTab(url)
    }

    /// The live title and address of a page, including tabs the store doesn't track, like a peek.
    func currentPage(of id: BrowserTab.ID) -> (title: String?, url: URL?) {
        (liveTitles[id], liveURLs[id])
    }

    func page(_ page: BrowserPage, requestsPermission request: PermissionRequest) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { request.respond(false); return }
        permissionRequests.append(TabPermissionRequest(tabID: id, request: request))
        usedPermissions[request.host, default: []].formUnion(request.permissions)
    }

    func page(_ page: BrowserPage, dismissedPermissionRequest id: UInt64) {
        permissionRequests.removeAll { $0.request.id == id }
    }

    func page(_ page: BrowserPage, didFindMatches count: Int, active: Int) {
        guard let id = tabIDs[ObjectIdentifier(page)], id == findTabID else { return }
        findResult = (count, active)
    }

    func page(_ page: BrowserPage, didChangeLoading isLoading: Bool, progress: Double) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { return }
        let wasLoading = loadingProgress[id] != nil
        if isLoading, crashedTabs[id] != nil { crashedTabs[id] = nil }
        let nextProgress: Double? = isLoading ? max(progress, loadingProgress[id] ?? 0) : nil
        loadingProgress[id] = nextProgress
        if let ind = tabIndicators[id] {
            if ind.loadingProgress != nextProgress { ind.loadingProgress = nextProgress }
            if ind.isLoading != isLoading { ind.isLoading = isLoading }
            let back = page.canGoBack, forward = page.canGoForward
            if ind.canGoBack != back { ind.canGoBack = back }
            if ind.canGoForward != forward { ind.canGoForward = forward }
        }
        if wasLoading, !isLoading {
            tools.pageFinishedLoading(id)
            Perf.reach(.firstPageLoaded)
        }
    }

    func page(_ page: BrowserPage, didChangeFavicon png: Data?) {
        guard let id = tabIDs[ObjectIdentifier(page)], !privatePages.contains(id), let png,
              let spaces = store?.library.spaces,
              let url = spaces.lazy.compactMap({ $0.pageTab(id) }).first?.url else { return }
        FaviconCache.shared.store(png, for: url)
        // A favorite that redirects (to a sign-in page, say) shows the page's icon too, until
        // its own site gives it one.
        if let favorite = spaces.lazy.compactMap({ $0.favorite(withPage: id) }).first,
           favorite.url.host() != url.host(), !FaviconCache.shared.hasIcon(for: favorite.url) {
            FaviconCache.shared.store(png, for: favorite.url)
        }
    }

    func page(_ page: BrowserPage, requestsCredentials request: CredentialRequest) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { request.respond(nil, nil); return }
        credentialRequests.removeValue(forKey: id)?.respond(nil, nil)
        credentialRequests[id] = request
    }

    func page(_ page: BrowserPage, hitCertificateError warning: CertificateWarning) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { warning.respond(false); return }
        certificateWarnings.removeValue(forKey: id)?.respond(false)
        certificateWarnings[id] = warning
    }

    func answerCredentials(for id: BrowserTab.ID, user: String?, password: String?) {
        credentialRequests.removeValue(forKey: id)?.respond(user, password)
    }

    /// Going back leaves the untrusted site; visiting anyway loads it.
    func answerCertificateWarning(for id: BrowserTab.ID, proceed: Bool) {
        certificateWarnings.removeValue(forKey: id)?.respond(proceed)
        if !proceed, let page = pages[id], page.canGoBack { page.goBack() }
    }

    func page(_ page: BrowserPage, didChangeFullscreen fullscreen: Bool) {
        guard let id = tabIDs[ObjectIdentifier(page)] else { return }
        if fullscreen {
            fullscreenTabID = id
        } else if fullscreenTabID == id {
            fullscreenTabID = nil
        }
    }

    /// Answers a prompt shown for `request`.
    func answer(_ request: TabPermissionRequest, allow: Bool) {
        permissionRequests.removeAll { $0.id == request.id }
        request.request.respond(allow)
    }

    /// Mutes or unmutes every open page of a site, after its sound setting changes.
    func setSiteMuted(_ muted: Bool, host: String) {
        guard let store else { return }
        for tab in store.spaces.flatMap(\.tabs) where tab.url.host() == host {
            pages[tab.id]?.setAudioMuted(muted)
        }
    }
}

/// A permission prompt and the tab it came from.
struct TabPermissionRequest: Identifiable {
    let tabID: BrowserTab.ID
    let request: PermissionRequest
    var id: UInt64 { request.id }
}
