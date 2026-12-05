import SwiftUI

/// The whole window is tinted by the active space; the sidebar sits directly on that tint
/// and the page floats beside it as a single rounded surface.
struct BrowserWindow: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    /// With the sidebar hidden, it floats over the page while the pointer is at the left edge
    /// and slides away shortly after the pointer leaves it. Toggling it pins it open.
    @State private var isPeeking = false
    @State private var hidePeek: Task<Void, Never>?
    /// The pointer is over the peeking sidebar (as its hover last reported).
    @State private var isPointerOverPeek = false
    @State private var sidebarShortcut: Any?
    @State private var switcherMonitor: Any?
    /// Where a tab dragged over the page would land, for the split preview.
    @State private var pageDropZone: PageDropZone?
    @State private var window: NSWindow?
    /// The window went full screen because a video did, so it leaves full screen with it.
    @State private var enteredFullScreenForPage = false

    @AppStorage(PreferenceKey.sidebarSide) private var sidebarSide = SidebarSide.left
    @AppStorage(PreferenceKey.peeksAtEdge) private var peeksAtEdge = true
    @AppStorage(PreferenceKey.sidebarWidth) private var sidebarWidth = Double(Sidebar.standardWidth)
    /// The width while the edge is being dragged; saved to the preference when the drag ends,
    /// not on every frame.
    @State private var draggedSidebarWidth: Double?

    /// The page card's margin from the window, and its corners: small and square-ish, as in Arc.
    static let pageInset: CGFloat = 10
    static let pageCornerRadius: CGFloat = 6
    /// How far the peeking sidebar's card sits from the window's top, side and bottom edges.
    static let peekInset: CGFloat = 8
    /// Above the page when the sidebar is on the right: room for the traffic lights.
    static let titleStripHeight: CGFloat = 36

    private var sidebarEdge: Edge { sidebarSide == .right ? .trailing : .leading }

    /// The dragged width; at least the Library's while it shows.
    private var currentSidebarWidth: CGFloat {
        let width = Sidebar.clampedWidth(draggedSidebarWidth ?? sidebarWidth)
        return store.isLibraryOpen ? max(width, LibraryPanel.minWidth) : width
    }

    private var pinnedSidebar: some View {
        Sidebar()
            .frame(width: currentSidebarWidth)
            // Drag the edge next to the page to resize, as in Arc; double-click it to reset.
            .overlay(alignment: sidebarSide == .right ? .leading : .trailing) {
                // Inside the sidebar's edge: the page's own view would take the pointer past it.
                SidebarResizeHandle(width: sidebarWidth, growsRightward: sidebarSide != .right,
                                    onDrag: { draggedSidebarWidth = $0 },
                                    onEnd: { width in
                                        if let width { sidebarWidth = width }
                                        draggedSidebarWidth = nil
                                    })
            }
            .transition(.move(edge: sidebarEdge).combined(with: .opacity))
    }

    var body: some View {
        // The Create a Space form previews its theme on the whole window; a swipe between
        // spaces fades toward the next space's theme as it goes.
        let theme = store.draftTheme ?? store.selectedSpace?.resolvedTheme ?? SpaceTheme(tint: .graphite)
        let tint = theme.accent
        let isPageFullscreen = self.isPageFullscreen
        let onRight = sidebarSide == .right
        let showsSidebar = store.isSidebarVisible && !isPageFullscreen
        HStack(spacing: 0) {
            if showsSidebar && !onRight { pinnedSidebar }
            // The page keeps the same top edge whether or not the sidebar is shown.
            content
                .overlay { WindowTransientOverlays() }
                // With the sidebar hidden, the mini player floats over the page's corner.
                .overlay(alignment: onRight ? .bottomTrailing : .bottomLeading) {
                    if !showsSidebar && !isPageFullscreen {
                        MiniPlayer().frame(width: 244).padding(12)
                    }
                }
                .clipShape(.rect(cornerRadius: isPageFullscreen ? 0 : Self.pageCornerRadius))
                .cardShadow(cornerRadius: isPageFullscreen ? 0 : Self.pageCornerRadius, color: .black.opacity(isPageFullscreen ? 0 : 0.12), radius: 6, y: 1)
                // With the sidebar on the right, the traffic lights get a strip above the page.
                // Arc's page card sits 10pt in from the window and flush with the sidebar.
                .padding(.top, isPageFullscreen ? 0 : (onRight ? Self.titleStripHeight : Self.pageInset))
                .padding(.bottom, isPageFullscreen ? 0 : Self.pageInset)
                .padding(.leading, isPageFullscreen || (showsSidebar && !onRight) ? 0 : Self.pageInset)
                .padding(.trailing, isPageFullscreen || (showsSidebar && onRight) ? 0 : Self.pageInset)
            if showsSidebar && onRight { pinnedSidebar }
        }
        .allowsHitTesting(!store.showsWelcome)
        .overlay(alignment: onRight ? .trailing : .leading) {
            if !store.isSidebarVisible && peeksAtEdge && !isPageFullscreen { peekingSidebar(tint: tint) }
        }
        .background(WindowReader(window: $window))
        // Apple's Translation runs from a view; the window in front runs page translations.
        .background { if pool.activeStoreID == ObjectIdentifier(store) { TranslationHost() } }
        .onChange(of: isPageFullscreen) { _, fullscreen in setWindowFullScreen(fullscreen) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            // Leaving full screen from the green button or Mission Control takes the video out too.
            guard note.object as? NSWindow === window, pool.fullscreenTabID != nil else { return }
            enteredFullScreenForPage = false
            pool.exitFullscreen()
        }
        .onChange(of: store.selectedTab?.id) { if pool.findTabID != nil { pool.closeFind() } }
        .onChange(of: visibleTabIDs) { old, new in
            let left = old.subtracting(new)
            pool.tabsLeftScreen(left)
            // A page counts as used until it leaves the screen, not just when it was picked, so
            // one read for an hour isn't put to sleep the moment you switch spaces.
            store.markSeen(left)
        }
        .onChange(of: store.isSidebarVisible) { hidePeek?.cancel(); isPeeking = false; isPointerOverPeek = false }
        // While peeking, the card draws its own traffic lights (see CardTrafficLights). With the
        // sidebar on the right they stay above the page.
        .background(WindowButtons(isVisible: store.isSidebarVisible || onRight))
        // The Library's Spaces section covers the window.
        .overlay {
            if store.isLibraryOpen, store.librarySection == .spaces, !isPageFullscreen {
                LibrarySpacesWindow(theme: theme).transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: store.isLibraryOpen && store.librarySection == .spaces)
        .overlay {
            if store.showsWelcome { WelcomeView().transition(.opacity) }
        }
        .onAppear {
            // Once, in a browser nobody has used yet. Anyone else has seen all they need.
            let defaults = UserDefaults.standard
            let inProgress = defaults.object(forKey: PreferenceKey.welcomeStep) != nil
            if !store.isPrivate, Welcome.isFirstRun(seen: defaults.bool(forKey: PreferenceKey.hasSeenWelcome), isFirstLaunch: store.library.isFirstLaunch, inProgress: inProgress) {
                store.showsWelcome = true
                if store.library.isFirstLaunch { WelcomeCurtain.play() }
            } else if !store.isPrivate {
                defaults.set(true, forKey: PreferenceKey.hasSeenWelcome)
            }
        }
        .background { WindowBackground(theme: theme).ignoresSafeArea() }
        .preferredColorScheme(colorScheme(for: theme.appearance))
        // Each space has its own light or dark. SwiftUI never resets the window after a dark
        // space when the next one follows the system, so the window is told directly.
        .onChange(of: theme.appearance, initial: true) { applyAppearance(theme.appearance) }
        .onChange(of: window) { windowChanged(theme.appearance) }
        .ignoresSafeArea(.container, edges: .top)
        .animation(.smooth(duration: 0.35), value: store.selectedSpaceID)
        .task { await sleepIdleTabs() }
        .task { await pool.preloadPinnedPages(from: store) }
        .onChange(of: pool.memoryPressureEvents) {
            // macOS is short of memory: tabs sleep after a few minutes instead of half an hour.
            pool.sleepIdle(spaces: store.spaces, visible: visibleTabIDs, limits: pool.isMemoryCritical ? .critical : .pressure)
        }
        .onAppear { installSidebarShortcut(); MenuTracking.start() }
        .onAppear { Perf.reach(.windowShown) }
        .onAppear(perform: installTabSwitcher)
        .onDisappear {
            sidebarShortcut.map(NSEvent.removeMonitor); sidebarShortcut = nil
            switcherMonitor.map(NSEvent.removeMonitor); switcherMonitor = nil
        }
    }

    /// A page on screen is showing a video (or other element) full screen.
    private var isPageFullscreen: Bool {
        guard let id = pool.fullscreenTabID else { return false }
        return visibleTabIDs.contains(id)
    }

    /// The selected tab and the other panes of its split.
    private var visibleTabIDs: Set<BrowserTab.ID> {
        Set([store.selectedTab?.id].compactMap { $0 } + (store.split(containing: store.selectedTab?.id)?.tabIDs ?? []))
    }

    /// Full-screen video fills the screen, as in Chrome: the window goes full screen with it,
    /// and comes back out afterwards if it wasn't full screen before.
    private func setWindowFullScreen(_ fullscreen: Bool) {
        guard let window else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if fullscreen, !isFullScreen {
            enteredFullScreenForPage = true
            window.toggleFullScreen(nil)
        } else if !fullscreen, enteredFullScreenForPage {
            enteredFullScreenForPage = false
            if isFullScreen { window.toggleFullScreen(nil) }
        }
    }

    /// The window arrived: it takes the space's look, and the store remembers it so a link
    /// from another app can bring it forward.
    private func windowChanged(_ appearance: SpaceTheme.Appearance) {
        store.hostWindow = window
        applyAppearance(appearance)
    }

    private func applyAppearance(_ appearance: SpaceTheme.Appearance) {
        guard let window else { return }
        let named: NSAppearance? = switch appearance {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
        // After SwiftUI has applied its own scheme for this change.
        DispatchQueue.main.async { if window.appearance != named { window.appearance = named } }
    }

    private func colorScheme(for appearance: SpaceTheme.Appearance) -> ColorScheme? {
        switch appearance {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    /// A strip along the sidebar's edge; hovering it floats the sidebar over the page, which stays put.
    @ViewBuilder private func peekingSidebar(tint: Color) -> some View {
        if isPeeking {
            // A card inset from the window. The sidebar inside keeps its usual margins and width,
            // so everything sits as far from the card's edges as it does from the window's when
            // pinned; its traffic lights sit at the same spot relative to the card.
            Sidebar()
                .padding(.bottom, 4)
                .frame(width: currentSidebarWidth)
                .frame(maxHeight: .infinity)
                .background {
                    // Concentric with the ~17pt window corner at this inset.
                    Color.clear
                        .glassEffect(.regular.tint(tint.opacity(0.25)), in: .rect(cornerRadius: 17 - Self.peekInset))
                        .shadow(color: .black.opacity(0.25), radius: 16, x: 2, y: 4)
                }
                .overlay(alignment: .topLeading) {
                    // Where the system lights sit relative to the window, but relative to the card.
                    // On the right, the system's own stay above the page.
                    if sidebarSide == .left { CardTrafficLights().padding(.leading, 12).padding(.top, 13) }
                }
                .padding([.top, .bottom], Self.peekInset)
                .padding(sidebarEdge == .leading ? .leading : .trailing, Self.peekInset)
                .onHover(perform: peek)
                .transition(.move(edge: sidebarEdge).combined(with: .opacity))
        } else {
            Color.clear.frame(width: 8).frame(maxHeight: .infinity).contentShape(.rect)
                .onHover { hovering in if hovering { peek(true) } }
        }
    }

    private func peek(_ show: Bool) {
        hidePeek?.cancel()
        isPointerOverPeek = show
        if show {
            withAnimation(.sidebar) { isPeeking = true }
        } else {
            hidePeek = Task {
                // A menu, popover or sheet opened from the sidebar (Edit Space, the icon picker,
                // a profile menu…) takes the pointer off it, but hiding the sidebar would pull
                // the thing being used away with it. Wait until nothing is open, and stay quiet for
                // a moment so a menu item that opens a popover doesn't slip through between them.
                var quietChecks = 0
                while quietChecks < 2 {
                    try? await Task.sleep(for: .seconds(0.15))
                    guard !Task.isCancelled else { return }
                    quietChecks = isPeekHeldOpen ? 0 : quietChecks + 1
                }
                guard !isPointerOverPeek else { return }
                withAnimation(.sidebar) { isPeeking = false }
            }
        }
    }

    /// Something that belongs to the peeking sidebar is still open.
    private var isPeekHeldOpen: Bool {
        if store.isCreatingSpace || MenuTracking.isTracking { return true }
        guard let window else { return false }
        if window.attachedSheet != nil { return true }
        // Popovers (and popovers opened from them, such as the icon picker) are child windows.
        return NSApp.windows.contains { other in
            guard other !== window, other.isVisible else { return false }
            var parent = other.parent
            while let next = parent {
                if next === window { return true }
                parent = next.parent
            }
            return false
        }
    }

    /// ⌘S (Arc's shortcut) toggles the sidebar, and latency-sensitive popups (⌘T, ⌘L, ⌘F)
    /// dispatch directly on hardware keyDown without waiting for AppKit's menu-bar traversal.
    private func installSidebarShortcut() {
        guard sidebarShortcut == nil else { return }
        sidebarShortcut = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Every window installs one; each handles only its own keys.
            guard event.window === window, window?.attachedSheet == nil, !store.showsWelcome else { return event }
            // Escape takes a full-screen video back into the page, or closes a peek.
            if event.keyCode == 53, pool.fullscreenTabID != nil {
                pool.exitFullscreen()
                return nil
            }
            if event.keyCode == 53, let peek = store.peekTab, !store.isCommandBarOpen {
                pool.close(peek.id)
                store.peekTab = nil
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers == "s" {
                withAnimation(.sidebar) { store.isSidebarVisible.toggle() }
                return nil
            }
            // Only consult the cached shortcut map when a command/control/option modifier is down.
            guard !flags.isDisjoint(with: [.command, .control, .option]) else { return event }
            let shortcuts = ShortcutMap.cached(for: UserDefaults.standard.data(forKey: PreferenceKey.shortcuts) ?? Data())
            if let s = shortcuts.shortcut(for: .newTab), s.matches(event) {
                if !store.isCommandBarOpen { store.isCommandBarOpen = true }
                return nil
            }
            if let s = shortcuts.shortcut(for: .openLocation), s.matches(event) {
                if store.isSidebarVisible, store.selectedTab != nil, !store.isCreatingSpace,
                   UserDefaults.standard.bool(forKey: PreferenceKey.showsAddressPill) {
                    if store.isCommandBarOpen { store.isCommandBarOpen = false }
                    if !store.isEditingAddress { store.isEditingAddress = true }
                } else if !store.isCommandBarOpen {
                    store.isCommandBarOpen = true
                }
                return nil
            }
            if let s = shortcuts.shortcut(for: .find), s.matches(event) {
                if let id = store.selectedTab?.id { pool.openFind(in: id) }
                return nil
            }
            return event
        }
    }

    /// ⌃Tab, as in Arc and the app switcher: holding ⌃ and pressing Tab walks recently used
    /// pages; letting go of ⌃ opens the highlighted one, Esc keeps the current one.
    private func installTabSwitcher() {
        guard switcherMonitor == nil else { return }
        switcherMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard event.window === window, !store.showsWelcome else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.type == .flagsChanged {
                if store.tabSwitcher != nil, !flags.contains(.control) { store.commitTabSwitcher() }
                return event
            }
            if event.keyCode == 48, flags.contains(.control), !flags.contains(.command), !flags.contains(.option) {
                store.advanceTabSwitcher(backward: flags.contains(.shift))
                return nil
            }
            guard store.tabSwitcher != nil else { return event }
            switch event.keyCode {
            case 53: store.tabSwitcher = nil
            case 123, 126: store.tabSwitcher?.advance(backward: true)
            case 124, 125: store.tabSwitcher?.advance(backward: false)
            case 36, 76: store.commitTabSwitcher()
            case 13 where flags.contains(.control):
                // ⌃W closes the highlighted page and keeps the switcher open, as in Arc.
                guard var switcher = store.tabSwitcher else { break }
                let id = switcher.removeSelected()
                pool.close(id)
                store.closeTab(id)
                store.tabSwitcher = switcher.tabIDs.count > 1 ? switcher : nil
            default: break
            }
            return nil
        }
    }

    @ViewBuilder private var content: some View {
        if store.isLibraryOpen, store.librarySection == .notes {
            // The Library's Notes is a notes app: the list in the sidebar, the note here.
            if let id = store.libraryNoteID, let note = store.noteTab(id) {
                NoteView(tab: note)
            } else {
                LibraryNoteEmptyPage()
            }
        } else if let space = store.selectedSpace, let profile = store.profile(for: space), let tab = store.selectedTab {
            Group {
                if let id = pool.fullscreenTabID, visibleTabIDs.contains(id), let fullscreenTab = space.pageTab(id) {
                    // Only the full-screen pane, filling the window.
                    PageHost(tab: fullscreenTab, profile: profile)
                } else if let split = store.split(containing: tab.id) {
                    SplitPanes(split: split, space: space, profile: profile)
                } else {
                    PageHost(tab: tab, profile: profile)
                }
            }
            .overlay {
                GeometryReader { geo in
                    if let zone = pageDropZone, store.activeDrag != nil {
                        let rect = zone.rect(in: geo.size).insetBy(dx: 6, dy: 6)
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.accentColor.opacity(0.18))
                            .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 2)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                    }
                }
            }
            // Overlays live in dedicated subviews so find, zoom, permission, login, autofill and
            // loading-bar updates never re-evaluate BrowserWindow, Sidebar or PageHost.
            .overlay { PageOverlays(tabID: tab.id, visibleTabIDs: visibleTabIDs) }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { PageDropHandler.pageSize = $0 }
            .onDrop(of: [.utf8PlainText], delegate: PageDropHandler(store: store, zone: $pageDropZone))
            .animation(.snappy(duration: 0.2), value: pageDropZone)
            .onChange(of: store.dragSession.changes) { pageDropZone = nil }
        } else {
            NewTabPage()
        }
    }

    private func sleepIdleTabs() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            pool.sleepIdle(spaces: store.spaces, visible: visibleTabIDs, limits: .normal)
            for id in store.archiveIdleTabs(keeping: visibleTabIDs.union(pool.playingTabs)) { pool.close(id) }
        }
    }
}

/// Hosts the engine's view for one tab. The page itself lives in the PagePool, so it survives
/// switching tabs and spaces.
struct PageHost: View {
    let tab: BrowserTab
    let profile: Profile
    /// Called when the user clicks into the page. Web views swallow clicks, so this watches
    /// the window's mouse-downs instead.
    var onClick: (() -> Void)?
    @Environment(PagePool.self) private var pool
    @Environment(BrowserStore.self) private var store
    /// The Back or Forward arrow while two fingers swipe across the page.
    @State private var swipe: PageSwipeTracker.Swipe?

    var body: some View {
        if tab.isNote {
            NoteView(tab: tab)
                .simultaneousGesture(TapGesture().onEnded { onClick?() })
        } else {
            page
        }
    }

    private var page: some View {
        PageContainer(tab: tab, profile: profile, onClick: onClick, onSwipe: { swipe = $0 },
                      engineSwitches: pool.engineSwitches)
            .overlay {
                if let swipe { SwipeArrow(swipe: swipe) }
            }
            .overlay {
                if let article = pool.tools.readers[tab.id] {
                    ReaderView(tabID: tab.id, article: article, url: tab.url)
                        .transition(.opacity.combined(with: .scale(scale: 0.995)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: pool.tools.readers[tab.id] != nil)
            .overlay {
                if let outOfMemory = pool.crashedTabs[tab.id] {
                    CrashedPageView(tabID: tab.id, outOfMemory: outOfMemory)
                }
            }
            .overlay {
                if store.captureTabID == tab.id { CaptureOverlay(tabID: tab.id).transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.15), value: store.captureTabID == tab.id)
    }
}

private struct PageContainer: NSViewRepresentable {
    let tab: BrowserTab
    let profile: Profile
    var onClick: (() -> Void)?
    var onSwipe: (PageSwipeTracker.Swipe?) -> Void
    /// Changes when a page moves to another engine, so the new page's view is put in.
    let engineSwitches: Int
    @Environment(PagePool.self) private var pool
    @Environment(BrowserStore.self) private var store

    @MainActor
    final class Coordinator {
        var onClick: (() -> Void)?
        var monitor: Any?
        let swipes = PageSwipeTracker()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.white.cgColor
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak container] event in
            if let container, event.window === container.window,
               container.bounds.contains(container.convert(event.locationInWindow, from: nil)) {
                MainActor.assumeIsolated { coordinator.onClick?() }
            }
            return event
        }
        coordinator.swipes.container = container
        return container
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) {
        coordinator.monitor.map(NSEvent.removeMonitor)
        coordinator.swipes.stop()
        for subview in container.subviews {
            subview.isHidden = false
            subview.removeFromSuperview()
        }
    }

    private static let maxCachedSubviews = 12

    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.onClick = onClick
        let tabID = tab.id, pool = pool
        context.coordinator.swipes.page = { [weak pool] in pool?.existingPage(for: tabID) }
        context.coordinator.swipes.onChange = onSwipe
        let page = pool.page(for: tab, profile: profile)
        let isFrontWindow = pool.activeStoreID == ObjectIdentifier(store)
        if page.view.superview === container {
            var hidPrevious = false
            for subview in container.subviews where subview !== page.view {
                if !subview.isHidden {
                    subview.isHidden = true
                    hidPrevious = true
                }
            }
            if page.view.frame != container.bounds { page.view.frame = container.bounds }
            if page.view.isHidden { page.view.isHidden = false }
            if hidPrevious, let responder = container.window?.firstResponder as? NSView,
               container.subviews.contains(where: { $0 !== page.view && responder.isDescendant(of: $0) }) {
                container.window?.makeFirstResponder(page.view)
            }
            Perf.tabShown(tab.id)
            return
        }
        // A page can only be in one window. If another window shows it too, it stays there
        // until this window comes to the front.
        if let other = page.view.window, other !== container.window, other.isVisible, !isFrontWindow { return }
        // Hide existing page views instead of detaching them so Chromium keeps its CALayer
        // compositor bound and switching back to recent tabs is instantaneous.
        for subview in container.subviews where subview !== page.view {
            if !subview.isHidden { subview.isHidden = true }
        }
        if container.subviews.count >= Self.maxCachedSubviews {
            var excess = container.subviews.count - Self.maxCachedSubviews + 1
            for subview in container.subviews where subview.isHidden && excess > 0 {
                subview.isHidden = false
                subview.removeFromSuperview()
                excess -= 1
            }
        }
        page.view.frame = container.bounds
        page.view.autoresizingMask = [.width, .height]
        page.view.isHidden = false
        container.addSubview(page.view)
        if let responder = container.window?.firstResponder as? NSView,
           container.subviews.contains(where: { $0 !== page.view && responder.isDescendant(of: $0) }) {
            container.window?.makeFirstResponder(page.view)
        }
        Perf.tabShown(tab.id)
    }
}

/// Drops a sidebar tab or favorite onto the page: it opens as a split pane on that side of the
/// current page (or split).
private struct PageDropHandler: DropDelegate {
    let store: BrowserStore
    @Binding var zone: PageDropZone?

    func validateDrop(info: DropInfo) -> Bool { SidebarDrag.current?.canSplit == true }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // The drop target is the whole page area, so its size comes from the zone math below.
        zone = PageDropZone(location: info.location, in: PageDropHandler.pageSize)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { zone = nil }

    func performDrop(info: DropInfo) -> Bool {
        guard let zone, let target = store.selectedTab?.id else { return false }
        let store = store, zoneBinding = $zone
        let loading = SidebarDrag.load(from: info) { drag in
            zoneBinding.wrappedValue = nil
            withAnimation(.snappy(duration: 0.2)) {
                switch drag {
                case .tab(let id): store.addToSplit(id, beside: target, before: zone.isBefore, isVertical: zone.isVertical)
                case .favorite(let id):
                    guard let favorite = store.selectedSpace?.favorites.first(where: { $0.id == id }) else { return }
                    let tab = store.openTab(favorite.url, title: favorite.title)
                    store.addToSplit(tab.id, beside: target, before: zone.isBefore, isVertical: zone.isVertical)
                default: break
                }
            }
            SidebarDrag.finish(store: store)
        }
        if !loading { SidebarDrag.finish(store: store) }
        return loading
    }

    /// Updated by the page area's size reader.
    @MainActor static var pageSize = CGSize(width: 1, height: 1)
}

/// Transient overlays over the page card (Peek, Command Bar, ⌃Tab switcher, Toast), isolated
/// so opening or updating them never re-evaluates `BrowserWindow` or `Sidebar`.
private struct WindowTransientOverlays: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool

    var body: some View {
        ZStack {
            if let peek = store.peekTab, let space = store.selectedSpace, let profile = store.profile(for: space) {
                PeekCard(tab: peek, profile: profile)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.snappy(duration: 0.13), value: store.peekTab?.id)
        .overlay {
            if store.isCommandBarOpen {
                let seed = store.commandBarSeed
                let initialResults = Omnibox.results(for: seed, sources: .commandBar, store: store, pool: pool,
                                                     suggestions: [], suggestionsQuery: "")
                CommandBar(initialQuery: seed, initialResults: initialResults)
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            }
        }
        .animation(.easeOut(duration: 0.08), value: store.isCommandBarOpen)
        // The ⌃Tab switcher and toasts are centered over the page, not the window.
        .overlay {
            if let switcher = store.tabSwitcher, let space = store.selectedSpace {
                TabSwitcherView(switcher: switcher, space: space)
            }
        }
        .overlay(alignment: .top) {
            if let toast = store.toast {
                ToastView(toast: toast)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.16), value: store.toast)
    }
}

/// Per-page overlays (find bar, loading bar, notices, prompts, login & autofill cards),
/// isolated into their own subviews so updates never trigger `BrowserWindow.body`.
private struct PageOverlays: View {
    let tabID: BrowserTab.ID
    let visibleTabIDs: Set<BrowserTab.ID>

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topTrailing) { FindBarOverlay(visibleTabIDs: visibleTabIDs) }
            // A thin bar along the page's top edge while it loads.
            .overlay(alignment: .top) { PageLoadingBar(tabID: tabID) }
            .overlay(alignment: .top) { PageNoticesOverlay(visibleTabIDs: visibleTabIDs) }
            .overlay(alignment: .top) { PagePromptsOverlay(tabID: tabID, visibleTabIDs: visibleTabIDs) }
            .overlay { CertificateOverlay(tabID: tabID) }
            .overlay(alignment: .top) { FormPromptsOverlay(tabID: tabID) }
            .overlay(alignment: .bottom) { UnsupportedVideoOverlay(tabID: tabID) }
    }
}

private struct FindBarOverlay: View {
    let visibleTabIDs: Set<BrowserTab.ID>
    @Environment(PagePool.self) private var pool

    var body: some View {
        Group {
            if let id = pool.findTabID, visibleTabIDs.contains(id) {
                FindBar()
                    .padding(.top, 10)
                    .padding(.trailing, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.10), value: pool.findTabID)
    }
}

private struct PageNoticesOverlay: View {
    let visibleTabIDs: Set<BrowserTab.ID>
    @Environment(PagePool.self) private var pool

    var body: some View {
        ZStack(alignment: .top) {
            if let notice = pool.zoomNotice, visibleTabIDs.contains(notice.tabID) {
                Text(Zoom.percent(notice.factor))
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .padding(.horizontal, 14).frame(height: 30)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 14)
                    .transition(.opacity)
            }
            if let notice = pool.tools.notice, visibleTabIDs.contains(notice.tabID) {
                Text(notice.text)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 16).frame(height: 32)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: pool.zoomNotice?.count)
        .animation(.snappy(duration: 0.22), value: pool.tools.notice?.count)
    }
}

private struct PagePromptsOverlay: View {
    let tabID: BrowserTab.ID
    let visibleTabIDs: Set<BrowserTab.ID>
    @Environment(PagePool.self) private var pool

    var body: some View {
        ZStack(alignment: .top) {
            // Permission prompts for the pages on screen, one at a time.
            if let request = pool.permissionRequests.first(where: { visibleTabIDs.contains($0.tabID) }) {
                PermissionPromptCard(request: request)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(request.id)
            }
            if let request = pool.credentialRequests[tabID] {
                CredentialPromptCard(tabID: tabID, request: request)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(request.id)
            }
        }
        .animation(.snappy(duration: 0.2), value: pool.permissionRequests.map(\.id))
        .animation(.snappy(duration: 0.2), value: pool.credentialRequests[tabID]?.id)
    }
}

private struct CertificateOverlay: View {
    let tabID: BrowserTab.ID
    @Environment(PagePool.self) private var pool

    var body: some View {
        if let warning = pool.certificateWarnings[tabID] {
            CertificateWarningView(tabID: tabID, warning: warning).id(warning.id)
        }
    }
}

private struct FormPromptsOverlay: View {
    let tabID: BrowserTab.ID
    @Environment(PagePool.self) private var pool

    var body: some View {
        Group {
            if let login = pool.pendingLogins[tabID] {
                SavePasswordCard(tabID: tabID, login: login)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let pending = pool.pendingAutofill[tabID] {
                SaveAutofillCard(tabID: tabID, pending: pending)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if pool.loginForms.contains(tabID), case let logins = pool.savedLogins(for: tabID), !logins.isEmpty {
                FillPasswordCard(tabID: tabID, logins: logins)
                    .padding(.top, 14)
                    .id(tabID)
            } else if pool.autofillForms[tabID] != nil,
                      case let addresses = pool.addressChoices(for: tabID), case let cards = pool.cardChoices(for: tabID),
                      !addresses.isEmpty || !cards.isEmpty {
                FillAutofillCard(tabID: tabID, addresses: addresses, cards: cards)
                    .padding(.top, 14)
                    .id(tabID)
            }
        }
        .animation(.snappy(duration: 0.2), value: pool.pendingLogins[tabID])
        .animation(.snappy(duration: 0.2), value: pool.pendingAutofill[tabID])
    }
}

private struct UnsupportedVideoOverlay: View {
    let tabID: BrowserTab.ID
    @Environment(PagePool.self) private var pool

    var body: some View {
        let unsupported = pool.unsupportedVideoTabs.contains(tabID)
        Group {
            if unsupported {
                UnsupportedVideoCard(tabID: tabID)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: unsupported)
    }
}

/// The window's theme, fading toward the next space's during a swipe. Its own view so a swipe
/// redraws only the background, not the whole window, on every frame.
private struct WindowBackground: View {
    let theme: SpaceTheme
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let neighborTheme = store.draftTheme == nil
            ? store.neighborSpace(towardProgress: store.swipeProgress)?.resolvedTheme : nil
        ZStack {
            ThemeBackground(theme: theme)
            if let neighborTheme {
                // Primary ThemeBackground already provides WindowBlur; avoid a second full-window GPU blur pass.
                ThemeBackground(theme: neighborTheme, panel: true).opacity(Double(abs(store.swipeProgress)))
            }
        }
    }
}

/// A thin bar along the page's top edge that fills as the page loads, then fades. It reads only
/// its own tab's `TabIndicator`, so progress ticks in background tabs cause zero redraws.
private struct PageLoadingBar: View {
    let tabID: BrowserTab.ID
    @Environment(PagePool.self) private var pool
    /// The last progress seen, so the bar fades out full instead of snapping back.
    @State private var shown = 0.0

    var body: some View {
        let progress = pool.indicator(for: tabID).loadingProgress
        GeometryReader { geo in
            Capsule()
                .fill(Color.accentColor)
                .frame(width: max(24, geo.size.width * shown), height: 2.5)
        }
        .frame(height: 2.5)
        .opacity(progress == nil ? 0 : 1)
        .animation(.easeOut(duration: progress == nil ? 0.35 : 0.1), value: progress == nil)
        .onChange(of: progress, initial: true) { _, progress in
            if let progress {
                // A new load starts from the left; steps within one slide along.
                if progress < shown { shown = progress } else { withAnimation(.smooth(duration: 0.25)) { shown = progress } }
            } else {
                withAnimation(.smooth(duration: 0.2)) { shown = 1 }
            }
        }
        .allowsHitTesting(false)
    }
}

/// An invisible strip on the sidebar's edge by the page: dragging it resizes the sidebar, and a
/// double-click puts it back to the standard width. The pointer turns into a resize arrow over it.
private struct SidebarResizeHandle: View {
    let width: Double
    /// True when the sidebar is on the left, so dragging right makes it wider.
    let growsRightward: Bool
    /// The width as the edge follows the pointer.
    let onDrag: (Double) -> Void
    /// The drag is over: the width to keep (nil to keep the current one).
    let onEnd: (Double?) -> Void
    @State private var startWidth: Double?
    @State private var lastWidth: Double?
    @State private var isHovering = false

    var body: some View {
        Color.clear
            .frame(width: 7)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering { NSCursor.resizeLeftRight.push() } else if startWidth == nil { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startWidth ?? Double(Sidebar.clampedWidth(width))
                        if startWidth == nil { startWidth = start }
                        let delta = value.translation.width * (growsRightward ? 1 : -1)
                        let next = Double(Sidebar.clampedWidth(start + delta))
                        guard next != lastWidth else { return }
                        lastWidth = next
                        onDrag(next)
                    }
                    .onEnded { _ in
                        onEnd(lastWidth)
                        startWidth = nil
                        lastWidth = nil
                        if !isHovering { NSCursor.pop() }
                    }
            )
            // Alongside the drag, which would otherwise take the clicks.
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                withAnimation(.snappy(duration: 0.2)) { onEnd(Double(Sidebar.standardWidth)) }
            })
    }
}

/// Shows or hides the window's traffic lights and configures the unified-compact titlebar.
private struct WindowButtons: NSViewRepresentable {
    let isVisible: Bool

    final class HostView: NSView {
        var isVisible = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            // An empty unified-compact toolbar puts the system traffic lights at (12, 13)
            // (center y = 20pt), giving them proper breathing room inside macOS's rounded corner
            // and matching Arc's titlebar geometry.
            if window.toolbar == nil {
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                window.toolbarStyle = .unifiedCompact
                let toolbar = NSToolbar(identifier: "KiteBrowserToolbar")
                toolbar.allowsUserCustomization = false
                window.toolbar = toolbar
            }
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = !isVisible
            }
        }
    }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.isVisible = isVisible
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        let needsToolbar = view.window != nil && view.window?.toolbar == nil
        let needsToggle = view.isVisible != isVisible || (view.window != nil && view.window?.standardWindowButton(.closeButton)?.isHidden != !isVisible)
        view.isVisible = isVisible
        guard needsToolbar || needsToggle else { return }
        DispatchQueue.main.async { view.apply() }
    }
}

/// Traffic lights drawn inside the peeking sidebar's card, where the system ones can't go:
/// AppKit lays its buttons out again on resizes, focus changes and title bar updates, so moving
/// them doesn't stick (and they come apart). These match the system ones: 14pt, 23pt apart,
/// symbols on hover, grey when the window isn't active, and the same actions.
private struct CardTrafficLights: View {
    @Environment(\.controlActiveState) private var activeState
    @State private var window: NSWindow?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            light(Color(red: 1, green: 0.37, blue: 0.34), symbol: "xmark", help: "Close") { window?.performClose(nil) }
            light(Color(red: 1, green: 0.74, blue: 0.18), symbol: "minus", help: "Minimize") { window?.miniaturize(nil) }
            light(Color(red: 0.16, green: 0.78, blue: 0.25), symbol: "arrow.up.left.and.arrow.down.right", help: "Enter Full Screen") {
                window?.toggleFullScreen(nil)
            }
        }
        .onHover { hovering = $0 }
        .background(WindowReader(window: $window))
    }

    private func light(_ color: Color, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        let active = activeState != .inactive || hovering
        return Button(action: action) {
            Circle()
                .fill(active ? AnyShapeStyle(color.gradient) : AnyShapeStyle(Color.secondary.opacity(0.35)))
                .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                .overlay {
                    if hovering {
                        Image(systemName: symbol)
                            .font(.system(size: symbol.count > 6 ? 6.5 : 8, weight: .bold))
                            .foregroundStyle(.black.opacity(0.55))
                    }
                }
                .frame(width: 14, height: 14)
        }
        .buttonStyle(PressDarkens())
        .help(help)
    }

    private struct PressDarkens: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.brightness(configuration.isPressed ? -0.15 : 0)
        }
    }
}

/// Reports the window a view is in.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard window !== view.window else { return }
        DispatchQueue.main.async { if window !== view.window { window = view.window } }
    }
}

/// Whether a menu (a context menu, a pop-up menu, or the menu bar) is open in this app.
@MainActor enum MenuTracking {
    private(set) static var isTracking = false
    private static var observers: [Any] = []

    static func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { isTracking = true }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { isTracking = false }
            },
        ]
    }
}

/// The Library's Notes with nothing picked.
private struct LibraryNoteEmptyPage: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "note.text").font(.system(size: 34)).foregroundStyle(.tertiary)
            Text("Pick a note, or make a new one").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
