import SwiftUI

@main
struct EmbarkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// For the History and Settings windows, which aren't tied to a browser window.
    @State private var store = BrowserStore(isWindow: false)
    @State private var pool = PagePool()

    init() {
        UserDefaults.standard.register(defaults: [
            PreferenceKey.showsAddressPill: true,
            PreferenceKey.peeksAtEdge: true,
            PreferenceKey.opensLinksInLittleWindow: true,
            PreferenceKey.blocksAdsAndTrackers: true,
            PreferenceKey.iCloudSyncEnabled: true,
        ])
    }

    var body: some Scene {
        WindowGroup(id: "browser") {
            // Links from other apps open in the browser window that was in front last.
            BrowserWindowRoot { store, openWindow in
                appDelegate.openWindow = openWindow
                appDelegate.store = store
            }
                .environment(pool)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        // Also when Embark is opened by clicking a link while it's closed: SwiftUI skips the
        // first window when the launch comes with a URL to open.
        .defaultLaunchBehavior(.presented)
        .commands {
            BrowserCommands(fallbackStore: store, pool: pool)
            UpdateCommands()
        }

        WindowGroup("Private Window", id: "private") {
            BrowserWindowRoot(isPrivate: true)
                .environment(pool)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)

        WindowGroup("Little Window", id: "little", for: LittleWindowItem.self) { $item in
            if let item {
                LittleWindow(item: item)
                    .environment(store)
                    .environment(pool)
                    .frame(minWidth: 480, minHeight: 360)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 640)

        // File ▸ New Quick Note: a small note that floats over every window.
        Window("Quick Note", id: "quick-note") {
            QuickNoteWindow()
                .environment(store)
                .environment(pool)
        }
        .windowStyle(.hiddenTitleBar)
        .windowLevel(.floating)
        .defaultSize(width: 440, height: 380)
        .defaultWindowPlacement { _, context in
            let screen = context.defaultDisplay.visibleRect
            return WindowPlacement(CGPoint(x: screen.maxX - 460, y: screen.minY + 60))
        }

        Window("History", id: "history") {
            HistoryView()
                .environment(store)
                .environment(pool)
        }
        .defaultSize(width: 640, height: 560)

        Settings {
            SettingsView()
                .environment(store)
                .environment(pool)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Links from other apps open here once the window is up; until then they wait.
    weak var store: BrowserStore? { didSet { openPendingURLs() } }
    /// For opening Little windows, which only SwiftUI can do.
    var openWindow: OpenWindowAction?
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Chromium locks its profile folders, so a second copy of Embark can't start it. Hand
        // over to the copy that's already running instead.
        if let running = Self.otherRunningInstance() {
            running.activate()
            exit(0)
        }
        // Links clicked in other apps while Embark is the default browser. Handled here rather
        // than by SwiftUI, which would open a new window for each.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
        #if ENGINE_CEF
        CEFEngine.clearDataBeforeLaunch()
        if !EMBCEFRuntime.start(withCacheRoot: CEFEngine.cacheRoot) {
            NSLog("Kite: Chromium failed to start")
        }
        EMBCEFRuntime.setBlocksThirdPartyCookies(UserDefaults.standard.bool(forKey: PreferenceKey.blocksThirdPartyCookies))
        ContentBlocker.shared.start()
        #endif
        // Pre-decode the active space's favicons off the main thread while the first window comes up.
        let library = BrowserLibrary.shared
        if let space = library.spaces.first(where: { $0.id == library.lastSelectedSpaceID }) ?? library.spaces.first {
            FaviconCache.shared.preload(urls: space.favorites.map(\.url) + space.tabs.prefix(30).map(\.url))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Perf.reach(.appReady)
        // Defer Sparkle & iCloud Sync startup off the launch critical path; both start on demand if opened sooner.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                CloudSyncStore.shared.start(library: BrowserLibrary.shared)
                AppUpdater.shared.start()
            }
        }
        // A link that launched Embark waits for a browser window, and SwiftUI opens none when
        // the launch comes with a link. Open it right away the way File ▸ New Window does,
        // rather than after the half-second check below (which made link launches ~0.5 s slower).
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.store == nil, !self.pendingURLs.isEmpty, !Self.hasBrowserWindow else { return }
                Self.performMenuItem(titled: "New Window", in: NSApp.mainMenu)
            }
        }
        // Any other launch that ends up without a window gets one too, so the link isn't left
        // waiting forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.store == nil, !Self.hasBrowserWindow else { return }
                Self.performMenuItem(titled: "New Window", in: NSApp.mainMenu)
            }
        }
    }

    /// A browser window SwiftUI has opened, even if it hasn't appeared yet.
    private static var hasBrowserWindow: Bool {
        NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("browser") == true }
    }

    @discardableResult
    private static func performMenuItem(titled title: String, in menu: NSMenu?) -> Bool {
        guard let menu else { return false }
        for (index, item) in menu.items.enumerated() {
            if item.title == title, item.isEnabled {
                menu.performActionForItem(at: index)
                return true
            }
            if performMenuItem(titled: title, in: item.submenu) { return true }
        }
        return false
    }

    /// Another Embark from the same bundle, e.g. launched from a second copy of the app.
    private static func otherRunningInstance() -> NSRunningApplication? {
        // With its own data folder (KITE_DATA_DIR) a copy shares no Chromium locks, so it can
        // run beside the usual one, e.g. to preview a build.
        let env = ProcessInfo.processInfo.environment
        if !(env["KITE_DATA_DIR"] ?? env["EMBARK_DATA_DIR"] ?? "").isEmpty { return nil }
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != me && !$0.isTerminated }
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        pendingURLs.append(url)
        openPendingURLs()
    }

    private func openPendingURLs() {
        guard let store, !pendingURLs.isEmpty else { return }
        store.isCreatingSpace = false
        let littleWindows = UserDefaults.standard.bool(forKey: PreferenceKey.opensLinksInLittleWindow)
        var openedInBrowserWindow = false
        for url in pendingURLs {
            // A space with that site as a favorite gets it; otherwise it opens in a Little
            // window, or in the front window's space when those are turned off.
            if let spaceID = LinkRouting.space(for: url, in: store.spaces) {
                store.selectSpace(spaceID)
                store.openTab(url)
                openedInBrowserWindow = true
            } else if littleWindows, let openWindow, let spaceID = store.selectedSpaceID {
                let tab = BrowserTab(title: url.host() ?? url.absoluteString, url: url)
                openWindow(id: "little", value: LittleWindowItem(tab: tab, spaceID: spaceID))
            } else {
                store.openTab(url)
                openedInBrowserWindow = true
            }
        }
        pendingURLs = []
        NSApp.activate()
        // Activating Kite alone leaves you on the current desktop. Bringing forward the window
        // the link opened in makes macOS switch to the desktop it's on. (A Little window opens
        // on the desktop you're on, as in Arc.)
        if openedInBrowserWindow, let window = store.hostWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    #if ENGINE_CEF
    private var isQuitting = false

    /// CEF must close every browser before it shuts down, so the first quit closes them and
    /// quits again once they are gone. If one never reports closing, quit anyway after a few
    /// seconds rather than leave the app impossible to quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard EMBCEFRuntime.hasOpenBrowsers, !isQuitting else { return .terminateNow }
        isQuitting = true
        EMBCEFRuntime.closeAllBrowsers { sender.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { sender.terminate(nil) }
        return .terminateCancel
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        #if ENGINE_CEF
        // CefShutdown stops the process on a check if a browser is still open.
        if !EMBCEFRuntime.hasOpenBrowsers { EMBCEFRuntime.shutdown() }
        #endif
    }
}

/// One browser window, with its own selected space, sidebar and command bar.
struct BrowserWindowRoot: View {
    @Environment(PagePool.self) private var pool
    @Environment(\.controlActiveState) private var activeState
    @State private var store: BrowserStore
    @Environment(\.openWindow) private var openWindow
    /// Called when the window comes to the front.
    private let onActivate: (BrowserStore, OpenWindowAction) -> Void

    init(isPrivate: Bool = false, onActivate: @escaping (BrowserStore, OpenWindowAction) -> Void = { _, _ in }) {
        _store = State(initialValue: isPrivate ? .privateWindow() : .forNewWindow())
        self.onActivate = onActivate
    }

    var body: some View {
        BrowserWindow()
            .environment(store)
            .focusedSceneValue(\.browserStore, store)
            .onAppear(perform: activate)
            .onChange(of: activeState) { if activeState == .key { activate() } }
            // Named after its space in the Window menu and Mission Control.
            .navigationTitle(store.isPrivate ? "Private Window" : store.selectedSpace?.name ?? "Kite")
            .onDisappear {
                // A private window's pages and in-memory data go with it.
                guard store.isPrivate else { return }
                for tab in store.spaces.flatMap({ $0.tabs + $0.favorites.compactMap(\.tab) }) { pool.close(tab.id) }
                for profile in store.profiles { pool.removeData(for: profile) }
            }
            .onChange(of: store.spaces.map(\.id)) {
                // Another window deleted this window's space.
                if store.selectedSpace == nil, let first = store.spaces.first { store.selectSpace(first.id) }
            }
    }
}

extension BrowserWindowRoot {
    private func activate() {
        pool.activate(store)
        onActivate(store, openWindow)
    }
}

extension FocusedValues {
    @Entry var browserStore: BrowserStore?
}

struct BrowserCommands: Commands {
    let fallbackStore: BrowserStore
    let pool: PagePool
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.browserStore) private var focusedStore
    /// The shortcuts changed in Settings ▸ Shortcuts; the menus follow them as they change.
    @AppStorage(PreferenceKey.shortcuts) private var shortcutData = Data()

    /// The browser window in front.
    private var store: BrowserStore { focusedStore ?? pool.store ?? fallbackStore }

    var body: some Commands {
        // Decoded once per menu update (and cached across identical bytes) instead of 35+ times.
        let shortcuts = ShortcutMap.cached(for: shortcutData)
        let key: (ShortcutCommand) -> KeyboardShortcut? = { shortcuts.shortcut(for: $0)?.keyboardShortcut }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "browser") }
                .keyboardShortcut(key(.newWindow))
            Button("New Private Window") { openWindow(id: "private") }
                .keyboardShortcut(key(.newPrivateWindow))
            Button("New Tab") { store.isCommandBarOpen = true }
                .keyboardShortcut(key(.newTab))
            Button("Open Location") {
                // Like Arc: edit the address in the sidebar when it's showing.
                if store.isSidebarVisible, store.selectedTab != nil, !store.isCreatingSpace,
                   UserDefaults.standard.bool(forKey: PreferenceKey.showsAddressPill) {
                    store.isEditingAddress = true
                } else {
                    store.isCommandBarOpen = true
                }
            }
                .keyboardShortcut(key(.openLocation))
            Button("New Note") { store.newNote() }
                .keyboardShortcut(key(.newNote))
            Button("New Quick Note") { openWindow(id: "quick-note") }
                .keyboardShortcut(key(.quickNote))
            Button("New Folder") { store.addFolder() }
                .keyboardShortcut(key(.newFolder))
            Button("Close Tab") {
                // In a Little, History or Settings window, ⌘W closes the window instead.
                if focusedStore == nil, let window = NSApp.keyWindow {
                    window.performClose(nil)
                } else if let id = store.selectedTab?.id {
                    pool.close(id)
                    store.closeTab(id)
                }
            }
            .keyboardShortcut(key(.closeTab))
            Button("Reopen Closed Tab") { store.reopenLastClosedTab() }
                .keyboardShortcut(key(.reopenClosedTab))
                .disabled(store.selectedSpace?.recentlyClosed?.isEmpty ?? true)
            Menu("Recently Closed") {
                ForEach((store.selectedSpace?.recentlyClosed ?? []).suffix(20).reversed()) { tab in
                    Button(tab.title.isEmpty ? (tab.url.host() ?? "Untitled") : tab.title) { store.reopenClosedTab(tab.id) }
                }
            }
            .disabled(store.selectedSpace?.recentlyClosed?.isEmpty ?? true)
            Divider()
            Button("Share…") { if let url = store.selectedTab?.url { PageSharing.share(url) } }
                .disabled(store.selectedTab == nil)
            Button("Print…") { selectedPage?.print() }
                .keyboardShortcut(key(.print))
                .disabled(selectedPage == nil)
            Button(store.captureTabID == nil ? "Capture…" : "Cancel Capture") { store.toggleCapture() }
                .keyboardShortcut(key(.capture))
                .disabled(selectedPage == nil)
        }
        CommandGroup(after: .toolbar) {
            // ⌘= rather than ⌘+, so it works without Shift, as in Chrome.
            Button("Zoom In") { pool.zoom(store.selectedTab?.id, Zoom.zoomedIn) }
                .keyboardShortcut(key(.zoomIn))
            Button("Zoom Out") { pool.zoom(store.selectedTab?.id, Zoom.zoomedOut) }
                .keyboardShortcut(key(.zoomOut))
            Button("Actual Size") { pool.zoom(store.selectedTab?.id) { _ in 1 } }
                .keyboardShortcut(key(.actualSize))
            Divider()
            Button(isReading ? "Exit Reader" : "Show Reader") { pool.tools.toggleReader(store.selectedTab?.id) }
                .keyboardShortcut(key(.reader))
                .disabled(selectedPage == nil)
            Button(isTranslated ? "Show Original" : "Translate Page") { pool.tools.toggleTranslation(store.selectedTab?.id) }
                .disabled(selectedPage == nil)
            Divider()
            Button("Developer Tools") { selectedPage?.showDevTools() }
                .keyboardShortcut(key(.developerTools))
                .disabled(selectedPage == nil)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") { if let id = store.selectedTab?.id { pool.openFind(in: id) } }
                .keyboardShortcut(key(.find))
            Button("Find Next") { findAgain(forward: true) }
                .keyboardShortcut(key(.findNext))
            Button("Find Previous") { findAgain(forward: false) }
                .keyboardShortcut(key(.findPrevious))
        }
        CommandMenu("Tab") {
            Button("Back") { pool.existingPage(for: store.selectedTab?.id)?.goBack() }
                .keyboardShortcut(key(.back))
            Button("Forward") { pool.existingPage(for: store.selectedTab?.id)?.goForward() }
                .keyboardShortcut(key(.forward))
            Button("Reload") { pool.existingPage(for: store.selectedTab?.id)?.reload() }
                .keyboardShortcut(key(.reload))
            Button("Stop") { selectedPage?.stopLoading() }
                .keyboardShortcut(key(.stop))
            Button("Copy URL") { store.copySelectedURL() }
                .keyboardShortcut(key(.copyURL))
            Button("Copy URL as Markdown") { store.copySelectedURL(markdown: true) }
                .keyboardShortcut(key(.copyMarkdownLink))
            Divider()
            Button("Clear Today") { for id in store.clearToday() { pool.close(id) } }
                .keyboardShortcut(key(.clearToday))
            Divider()
            // ⌃Tab opens the recent-tabs switcher (see BrowserWindow); these walk the list, as in Arc.
            Button("Next Tab") { store.selectTab(offset: 1) }
                .keyboardShortcut(key(.nextTab))
            Button("Previous Tab") { store.selectTab(offset: -1) }
                .keyboardShortcut(key(.previousTab))
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Last Tab" : "Tab \(number)") { store.selectTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Divider()
            Button("Add to Favorites") { if let tab = store.selectedTab { store.addFavorite(from: tab) } }
                .keyboardShortcut(key(.addToFavorites))
            Button("New Split") { store.startNewSplit() }
                .keyboardShortcut(key(.newSplit))
            Button("Previous Pane") { store.focusPane(offset: -1) }
                .keyboardShortcut(key(.previousPane))
            Button("Next Pane") { store.focusPane(offset: 1) }
                .keyboardShortcut(key(.nextPane))
        }
        CommandMenu("History") {
            Button("Show All History") { openWindow(id: "history") }
                .keyboardShortcut(key(.history))
        }
        CommandMenu("Spaces") {
            Button("Next Space") { store.selectSpace(offset: 1) }
                .keyboardShortcut(key(.nextSpace))
            Button("Previous Space") { store.selectSpace(offset: -1) }
                .keyboardShortcut(key(.previousSpace))
            Divider()
            ForEach(Array(store.spaces.prefix(9).enumerated()), id: \.element.id) { index, space in
                Button(space.name) { store.selectSpace(space.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .control)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to Kite…") { withAnimation(.snappy(duration: 0.25)) { store.showsWelcome = true } }
        }
        CommandGroup(after: .sidebar) {
            // ⌘S also toggles it; see BrowserWindow.
            Button("Toggle Sidebar") {
                withAnimation(.sidebar) { store.isSidebarVisible.toggle() }
            }
            .keyboardShortcut(key(.toggleSidebar))
            Button(store.isLibraryOpen ? "Close Library" : "Open Library") {
                withAnimation(.snappy(duration: 0.2)) {
                    if store.isLibraryOpen { store.isLibraryOpen = false } else { store.openLibrary() }
                }
            }
            .keyboardShortcut(key(.library))
            Button("View Downloads") {
                withAnimation(.snappy(duration: 0.2)) { store.openLibrary(.downloads) }
            }
            .keyboardShortcut(key(.downloads))
        }
    }

    private var selectedPage: BrowserPage? { pool.existingPage(for: store.selectedTab?.id) }
    private var isReading: Bool { store.selectedTab.map { pool.tools.readers[$0.id] != nil } ?? false }
    private var isTranslated: Bool { store.selectedTab.map { pool.tools.translations[$0.id] != nil } ?? false }

    /// ⌘G opens the find bar with the last search if it's closed.
    private func findAgain(forward: Bool) {
        guard let id = store.selectedTab?.id else { return }
        if pool.findTabID != id { pool.openFind(in: id) }
        guard !pool.lastFindText.isEmpty else { return }
        pool.find(pool.lastFindText, forward: forward, findNext: true)
    }
}
