import SwiftUI

struct Sidebar: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @State private var swipe = SpaceSwipeTracker()
    @State private var width: CGFloat = Sidebar.standardWidth
    /// The pointer is over the sidebar: Clear shows on the divider, as in Arc.
    /// Held in a tiny observable object so pointer entry/exit redraws only `TodayDivider`.
    @State private var hoverState = SidebarHoverState()

    /// Arc's sidebar width, which is also where a double-click on the edge puts it back.
    static let standardWidth: CGFloat = 270
    /// How far the sidebar can be dragged narrower or wider: Arc's range.
    static let widthRange: ClosedRange<CGFloat> = 165...500
    /// Below this, the address pill drops its buttons.
    static let compactWidth: CGFloat = 230

    static func clampedWidth(_ width: Double) -> CGFloat {
        min(max(CGFloat(width), widthRange.lowerBound), widthRange.upperBound)
    }

    var body: some View {
        Group {
            if store.isLibraryOpen {
                LibraryPanel().transition(.opacity)
            } else {
                tabsAndFavorites.transition(.opacity)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            swipe.frame = frame
            width = frame.width
        }
        .onAppear {
            swipe.store = store
            swipe.start()
        }
        .onDisappear { swipe.stop() }
    }

    private var tabsAndFavorites: some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationRow()
            Group {
                if store.isCreatingSpace {
                    CreateSpaceForm()
                } else if let space = store.selectedSpace {
                    swipeableContent(space)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            SidebarUpdateBanner()
            MiniPlayer()
                .padding(.bottom, 8)
            BottomBar()
        }
        // Same side margin as the traffic lights' left inset.
        .padding(.horizontal, Self.margin)
        .padding(.bottom, 3)
        .environment(\.sidebarIsCompact, width < Self.compactWidth)
        .environment(hoverState)
        .contentShape(.rect)
        .onHover { hoverState.isHovered = $0 }
        .overlayPreferenceValue(AddressPillBoundsKey.self) { anchor in
            if store.isEditingAddress, let anchor { addressEditor(at: anchor) }
        }
        .animation(.snappy(duration: 0.22), value: store.isCreatingSpace)
    }

    /// The space's content, and during a swipe the neighbor's beside it, both following the
    /// fingers. The neighbor is only built while a swipe shows it.
    private func swipeableContent(_ space: Space) -> some View {
        let progress = store.swipeProgress
        let neighbor = store.neighborSpace(towardProgress: progress)
        return ZStack(alignment: .topLeading) {
            SpaceContent(space: space)
                .offset(x: progress * width)
            if let neighbor {
                SpaceContent(space: neighbor)
                    .offset(x: (progress > 0 ? progress - 1 : progress + 1) * width)
                    .id(neighbor.id)
            }
        }
        // Clip at the sidebar's edges, not at its margins.
        .padding(.horizontal, Self.margin)
        .clipped()
        .padding(.horizontal, -Self.margin)
    }

    /// The address editor, open over the pill. A click anywhere else in the sidebar closes it.
    private func addressEditor(at anchor: Anchor<CGRect>) -> some View {
        GeometryReader { geo in
            let pill = geo[anchor]
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { store.isEditingAddress = false }
                AddressEditor(url: store.selectedTab?.url)
                    .frame(width: pill.width + 8)
                    .offset(x: pill.minX - 4, y: pill.minY - 4)
                    .id(store.selectedTab?.id)
            }
        }
        .transition(.opacity)
    }

    static let margin: CGFloat = 8
}

/// One space's address bar, favorites and tabs.
private struct SpaceContent: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @AppStorage(PreferenceKey.showsAddressPill) private var showsAddressPill = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsAddressPill {
                AddressPill(tab: space.pageTab(space.selectedTabID), profile: store.profile(for: space))
            }
            FavoritesGrid(favorites: space.favorites)
            TabList(space: space)
        }
        .padding(.top, 6)
    }
}

/// Tracks sidebar hover separately from SwiftUI's environment values so entering/leaving the
/// sidebar redraws only `TodayDivider` instead of the entire sidebar hierarchy.
@MainActor
@Observable
private final class SidebarHoverState {
    var isHovered = false
}

/// Compact Arc-style update pill shown above the sidebar footer only when Sparkle finds or
/// finishes downloading a newer version of Kite. Isolated into its own subview so updater state
/// never redraws the rest of the sidebar.
private struct SidebarUpdateBanner: View {
    @State private var updater = AppUpdater.shared

    var body: some View {
        if updater.shouldShowBanner {
            switch updater.status {
            case .ready(let version):
                pill(
                    title: "Restart to Update",
                    subtitle: "Kite \(version) is ready",
                    symbol: "arrow.triangle.2.circlepath.circle.fill",
                    version: version,
                    action: { updater.installNow() }
                )
            case .found(let version):
                pill(
                    title: "Update Available",
                    subtitle: "Install Kite \(version)",
                    symbol: "arrow.down.circle.fill",
                    version: version,
                    action: { updater.checkForUpdates() }
                )
            case .idle, .upToDate, .failed:
                EmptyView()
            }
        }
    }

    private func pill(title: String, subtitle: String, symbol: String, version: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.snappy(duration: 0.2)) { updater.dismissBanner(for: version) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .padding(.bottom, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Arc's hairline between pinned and today's tabs, inset from the sidebar's edges, with Clear
/// at its end to close today's tabs.
private struct TodayDivider: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(SidebarHoverState.self) private var sidebarHover
    @State private var hovering = false

    var body: some View {
        let sidebarIsHovered = sidebarHover.isHovered
        HStack(spacing: 8) {
            Rectangle().fill(.primary.opacity(0.15)).frame(height: 1)
            // Only while the pointer is over the sidebar; otherwise the line runs the full width.
            if sidebarIsHovered, !space.todayTabIDs.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        for id in store.clearToday() { pool.close(id) }
                    }
                } label: {
                    Label("Clear", systemImage: "arrow.down")
                        .labelStyle(ClearLabelStyle())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(hovering ? 0.75 : 0.4))
                        .fixedSize()
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Close today's tabs (⇧⌘K)")
                .transition(.opacity)
            }
        }
        .frame(height: TabListLayout.dividerHeight)
        .padding(.horizontal, 8)
        .animation(.easeOut(duration: 0.15), value: sidebarIsHovered)
    }

    private struct ClearLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 2) { configuration.icon; configuration.title }
        }
    }
}

extension EnvironmentValues {
    /// The sidebar has been dragged narrow, so controls make room for the page's name.
    @Entry var sidebarIsCompact = false
}

extension Animation {
    /// Showing and hiding the sidebar should feel instant.
    static let sidebar = Animation.snappy(duration: 0.11)
}

/// Plain SF Symbol buttons as in Arc: no background until hovered.
private struct SidebarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButton(configuration: configuration)
    }

    private struct IconButton: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary.opacity(isEnabled ? 0.7 : 0.3))
                .frame(width: SidebarIconButtonStyle.size, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.primary.opacity(isEnabled && hovering ? (configuration.isPressed ? 0.14 : 0.08) : 0))
                }
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }
    }

    /// Hit area width; glyphs sit about 5pt inside it.
    static let size: CGFloat = 26
}

private struct NavigationRow: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @AppStorage(PreferenceKey.sidebarSide) private var sidebarSide = SidebarSide.left

    @State private var reloadSpins = 0

    var body: some View {
        let selectedID = store.selectedTab?.id
        let page = pool.existingPage(for: selectedID)
        let indicator = selectedID.map { pool.indicator(for: $0) }
        let isLoading = indicator?.isLoading ?? false
        let canGoBack = indicator?.canGoBack ?? (page?.canGoBack ?? false)
        let canGoForward = indicator?.canGoForward ?? (page?.canGoForward ?? false)
        // Shares the title bar row with the traffic lights, on their center line (20pt).
        // In a narrow sidebar, the toggle and reload move into a "…" menu, as in Arc.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Button { toggleSidebar() } label: {
                    Image(systemName: sidebarSide == .left ? "sidebar.left" : "sidebar.right")
                }
                .help(store.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar")
                Spacer()
                backForward(page, canGoBack: canGoBack, canGoForward: canGoForward)
                if isLoading {
                    Button { page?.stopLoading() } label: { Image(systemName: "xmark") }
                        .help("Stop")
                } else {
                    Button { reloadSpins += 1; page?.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            // One turn per reload, as in Arc.
                            .symbolEffect(.rotate.byLayer, options: .speed(1.6), value: reloadSpins)
                    }
                    .disabled(page == nil)
                    .help("Reload")
                }
            }
            HStack(spacing: 2) {
                backForward(page, canGoBack: canGoBack, canGoForward: canGoForward)
                Menu {
                    Button(store.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar") { toggleSidebar() }
                    if isLoading {
                        Button("Stop") { page?.stopLoading() }
                    } else {
                        Button("Reload") { page?.reload() }.disabled(page == nil)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .help("More")
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(SidebarIconButtonStyle())
        .frame(height: 40)
        // The toggle's glyph starts ~11pt after the last traffic light (which ends at 72pt);
        // reload aligns cleanly above the address pill's rightmost icon, matching Arc.
        .padding(.leading, sidebarSide == .left ? 71 : 2)
        .padding(.trailing, 2)
    }

    private func toggleSidebar() {
        withAnimation(.sidebar) { store.isSidebarVisible.toggle() }
    }

    @ViewBuilder private func backForward(_ page: (any BrowserPage)?, canGoBack: Bool, canGoForward: Bool) -> some View {
        Button { page?.goBack() } label: { Image(systemName: "arrow.left") }
            .disabled(!canGoBack)
        Button { page?.goForward() } label: { Image(systemName: "arrow.right") }
            .disabled(!canGoForward)
    }
}

/// The current page's address, flat like Arc's: host only, with copy, extensions and page actions.
private struct AddressPill: View {
    /// The space's selected tab.
    let tab: BrowserTab?
    /// The space's profile, whose extensions the puzzle button shows.
    let profile: Profile?
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsPageInfo = false
    @State private var showsSiteSettings = false
    /// Share shows while the pointer is over the pill, so the site's name has
    /// room the rest of the time (as in Arc).
    @State private var isHovering = false
    @Environment(\.sidebarIsCompact) private var isCompact

    var body: some View {
        let url = tab?.url
        HStack(spacing: 2) {
            HStack(spacing: 7) {
                if let url {
                    Text(Self.displayHost(url)).lineLimit(1).truncationMode(.middle)
                } else {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text("Search or Enter URL…").lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .foregroundStyle(.primary.opacity(0.75))
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            // Opens the address editor over the pill (see AddressEditor), as in Arc.
            .onTapGesture { store.isEditingAddress = true }

            // Narrow, the pill shows only the site's name, as in Arc.
            if let tab, url != nil, !isCompact {
                PageActionButtons(tabID: tab.id)
            }
            // Copying the address is in the share menu (and ⇧⌘C), so it has no button of its own.
            if let url, isHovering, !isCompact {
                ShareButton(url: url)
                    .transition(.opacity)
            }
            if let profile, pool.supportsExtensions, !isCompact {
                ExtensionsButton(profile: profile)
            }
            if url != nil, !isCompact || isHovering {
                Button { showsPageInfo = true } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13))
                }
                .help("Page info")
                .popover(isPresented: $showsPageInfo, arrowEdge: .bottom) {
                    if let tab = store.selectedTab {
                        PageInfoPopover(tab: tab, isPresented: $showsPageInfo, showsSiteSettings: $showsSiteSettings)
                            .id(tab.id)
                    }
                }
                .sheet(isPresented: $showsSiteSettings) {
                    if let tab = store.selectedTab { SiteSettingsSheet(tab: tab) }
                }
            }
        }
        .buttonStyle(SidebarIconButtonStyle())
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(height: 36)
        .opacity(store.isEditingAddress ? 0 : 1)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.sidebarItem(colorScheme)))
        .background(ShareAnchor())
        .anchorPreference(key: AddressPillBoundsKey.self, value: .bounds) { $0 }
        .onHover { hovering in withAnimation(.snappy(duration: 0.18)) { isHovering = hovering } }
    }

    /// The site as people say it: "github.com", not "www.github.com".
    static func displayHost(_ url: URL) -> String {
        guard let host = url.host(), !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension Color {
    /// Behind the selected tab, as in Arc: nearly white on light themes (with a hairline
    /// shadow, see SelectedRowBackground), and a soft lift on dark ones.
    static func selectedRow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: 0.2) : .white.opacity(0.85)
    }

    /// Behind a row under the pointer.
    static func hoveredRow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: 0.15)
            : Color(.displayP3, red: 0.055, green: 0.059, blue: 0.063, opacity: 0.1)
    }

    /// The resting fill of the address pill and favorite tiles.
    static func sidebarItem(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.1) : .black.opacity(0.05)
    }
}

/// A favorite's tile: a flat rounded square, brighter when selected or under the pointer.
/// Shown where the favorites go while a space has none, as in Arc; the × puts it away for good.
private struct FavoritesHint: View {
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "star.circle.fill").font(.system(size: 20)).foregroundStyle(.primary.opacity(0.8))
            Text("Drag to add Favorites").font(.system(size: 13, weight: .semibold))
            Text("Favorites keep your most used sites and apps close")
                .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.7))
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.04))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.primary.opacity(0.6))
                    .frame(width: 24, height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Hide")
            .padding(4)
        }
    }
}

private struct FavoriteTileStyle: ButtonStyle {
    let isSelected: Bool
    /// The space's color, which rims the selected tile.
    let accent: Color
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.selectedRow(colorScheme) : hovering ? Color.hoveredRow(colorScheme) : Color.sidebarItem(colorScheme))
                    .shadow(color: .black.opacity(isSelected && colorScheme != .dark ? 0.12 : 0), radius: 1.5, y: 0.5)
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [accent.opacity(0.75), .white.opacity(0.7), accent.opacity(0.45)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

/// The selected row's highlight. It slides between rows as the selection moves, as in Arc.
struct SelectedRowBackground: View {
    let namespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.selectedRow(colorScheme))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.12), radius: 1.5, y: 0.5)
            .padding(.vertical, TabListLayout.highlightInset)
            .matchedGeometryEffect(id: "selected-tab", in: namespace)
    }
}

/// What a drag inside the sidebar carries. Sent as a plain string so no custom type needs
/// registering; anything else dropped on the sidebar is ignored.
enum SidebarDrag: Equatable {
    case tab(BrowserTab.ID)
    case favorite(Favorite.ID)
    case split(Split.ID)
    case folder(Folder.ID)

    /// The drag in progress, so drop targets can show its placeholder while hovering. Drops
    /// themselves trust only the dragged string, since this can be stale after a cancelled drag.
    @MainActor static var current: SidebarDrag?

    var token: String {
        switch self {
        case .tab(let id): "embark-tab:\(id.uuidString)"
        case .favorite(let id): "embark-favorite:\(id.uuidString)"
        case .split(let id): "embark-split:\(id.uuidString)"
        case .folder(let id): "embark-folder:\(id.uuidString)"
        }
    }

    /// Tabs and favorites can become split panes or favorites; splits and folders can't.
    var canSplit: Bool {
        switch self {
        case .tab, .favorite: true
        case .split, .folder: false
        }
    }

    init?(token: String) {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "embark-tab": self = .tab(id)
        case "embark-favorite": self = .favorite(id)
        case "embark-split": self = .split(id)
        case "embark-folder": self = .folder(id)
        default: return nil
        }
    }

    @MainActor func url(in space: Space) -> URL? {
        switch self {
        case .tab(let id): space.tabs.first { $0.id == id }?.url
        case .favorite(let id): space.favorites.first { $0.id == id }?.url
        case .split(let id):
            space.splits?.first { $0.id == id }.flatMap { split in space.tabs.first { $0.id == split.tabIDs.first }?.url }
        case .folder: nil
        }
    }

    /// Starts dragging this item; used with `.onDrag`. Pages stop taking drops until the drag
    /// ends, so it can land on the page area to make a split.
    @MainActor func itemProvider(pool: PagePool) -> NSItemProvider {
        Self.current = self
        // Starting resets anything left over from an earlier drag.
        pool.store?.dragSession.begin(token)
        pool.suspendPageDrops()
        // A folder name being edited would take the drag's text if it landed there.
        pool.store?.renamingFolderID = nil
        Self.watchForEnd(store: pool.store)
        return NSItemProvider(object: token as NSString)
    }

    /// Ends the drag: no more placeholders or highlights anywhere.
    @MainActor static func finish(store: BrowserStore?) {
        current = nil
        store?.dragSession.finish()
    }

    /// Clears the drag once the mouse is released, however the drag ended: dropped in the
    /// sidebar, elsewhere, or cancelled. Drop targets clear leftover placeholders on this.
    @MainActor private static func watchForEnd(store: BrowserStore?) {
        Task {
            while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(100)) }
            // Let a drop's own handling finish first.
            try? await Task.sleep(for: .milliseconds(300))
            finish(store: store)
        }
    }

    /// Removes drag tokens from text, in case one landed in a text field.
    static func strippingTokens(_ text: String) -> String {
        Folder.strippingDragTokens(text)
    }

    /// Reads the dragged string, then runs `apply` on the main actor with the item it names
    /// (nil for anything that isn't a sidebar item).
    static func load(from info: DropInfo, then apply: @escaping @MainActor (SidebarDrag?) -> Void) -> Bool {
        guard let provider = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        nonisolated(unsafe) let apply = apply
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            let token = (object as? NSString).map(String.init)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { apply(token.flatMap(SidebarDrag.init(token:))) }
            }
        }
        return true
    }
}

extension Animation {
    /// Items sliding aside for a drop placeholder.
    static let dropReflow = Animation.snappy(duration: 0.2)
}

/// Where a dragged item would land, drawn as an empty tile or row in its place.
private struct DropPlaceholder: View {
    let url: URL?
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.white.opacity(0.08))
            .strokeBorder(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .overlay { if let url { FaviconView(url: url, size: 22).opacity(0.35) } }
    }
}

/// Each space's own favorites. These are its pinned sites; there is no separate pinned list.
/// Drag a tab here to pin it, or a favorite out to the tab list to unpin it. While something
/// is dragged over the grid, a placeholder tile opens at the drop spot, as in Arc.
private struct FavoritesGrid: View {
    let favorites: [Favorite]
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    /// The placeholder's index among the tiles, while a drag hovers the grid.
    @State private var placeholder: Int?
    @State private var width: CGFloat = 0

    /// The narrowest a tile gets before a row loses a column: four fit at the standard width,
    /// fewer as the sidebar narrows, as in Arc.
    private static let minTileWidth: CGFloat = 52
    @AppStorage(PreferenceKey.hidesFavoritesHint) private var hidesHint = false

    /// One favorite fills the row, two share it, and so on up to what fits, as in Arc.
    private var columns: Int {
        FavoriteLayout.columns(forWidth: width, minTile: Self.minTileWidth, spacing: Self.spacing, count: slots.count)
    }
    private static let spacing: CGFloat = 8
    private static let tileHeight: CGFloat = 47

    private enum Slot: Identifiable {
        case favorite(Favorite), placeholder
        var id: String {
            switch self {
            case .favorite(let favorite): favorite.id.uuidString
            case .placeholder: "placeholder"
            }
        }
    }

    /// Favorites other than the one being dragged, which gives up its slot to the placeholder.
    private var staying: [Favorite] {
        favorites.filter { placeholder == nil || SidebarDrag.current != .favorite($0.id) }
    }

    private var slots: [Slot] {
        var slots = staying.map(Slot.favorite)
        if let placeholder, store.activeDrag != nil { slots.insert(.placeholder, at: min(placeholder, slots.count)) }
        return slots
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                  spacing: Self.spacing) {
            ForEach(slots) { slot in
                switch slot {
                case .favorite(let favorite): tile(favorite)
                case .placeholder:
                    DropPlaceholder(url: store.selectedSpace.flatMap { SidebarDrag.current?.url(in: $0) }, cornerRadius: 12)
                        .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
                }
            }
        }
        // With no favorites: Arc's hint card until it's dismissed, then just room to drop one.
        .frame(minHeight: favorites.isEmpty ? (showsHint ? 96 : store.activeDrag != nil ? Self.tileHeight : 0) : nil, alignment: .top)
        .overlay { if showsHint { FavoritesHint { withAnimation(.snappy(duration: 0.2)) { hidesHint = true } } } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDrop(of: [.utf8PlainText], delegate: DropHandler(grid: self))
        .onChange(of: store.dragSession.changes) { withAnimation(.dropReflow) { placeholder = nil } }
        .animation(.dropReflow, value: slots.map(\.id))
    }

    private var showsHint: Bool { favorites.isEmpty && placeholder == nil && !hidesHint }

    private func tile(_ favorite: Favorite) -> some View {
        // A favorite is its own tab: selecting it shows its own page and highlights the tile.
        let isSelected = favorite.tab.map { $0.id == store.selectedSpace?.selectedTabID } ?? false
        let isHighlighted = isSelected && !store.isCommandBarOpen
        return Button { store.selectFavorite(favorite.id) } label: {
            FaviconView(url: favorite.url, size: 18)
                .opacity(favorite.tab?.isUnloaded == true ? 0.5 : 1)
                .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
                .contentShape(.rect)
        }
        .buttonStyle(FavoriteTileStyle(isSelected: isHighlighted, accent: store.selectedSpace?.accent ?? .accentColor))
        .overlay(alignment: .topTrailing) {
            FavoriteBadgeOverlay(favorite: favorite)
        }
        // No card on hover; the name is still there for VoiceOver.
        .accessibilityLabel(favorite.tab?.displayTitle ?? favorite.title)
        .onDrag { SidebarDrag.favorite(favorite.id).itemProvider(pool: pool) }
        .contextMenu {
            Button("Remove from Favorites", role: .destructive) {
                if let page = store.removeFavorite(favorite.id) { pool.close(page) }
            }
        }
        .animation(.smooth(duration: 0.2), value: isSelected)
    }

    /// The insertion point nearest the pointer: between tiles, row by row.
    private func dropIndex(at point: CGPoint) -> Int {
        let columns = self.columns
        let tileWidth = (width - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let column = Int(((point.x + Self.spacing / 2) / (tileWidth + Self.spacing)).rounded())
        let row = Int(max(point.y, 0) / (Self.tileHeight + Self.spacing))
        return min(row * columns + min(max(column, 0), columns), staying.count)
    }

    private struct DropHandler: DropDelegate {
        let grid: FavoritesGrid

        func validateDrop(info: DropInfo) -> Bool { SidebarDrag.current?.canSplit == true }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let index = grid.dropIndex(at: info.location)
            if grid.placeholder != index { withAnimation(.dropReflow) { grid.placeholder = index } }
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) {
            withAnimation(.dropReflow) { grid.placeholder = nil }
        }

        func performDrop(info: DropInfo) -> Bool {
            let index = grid.placeholder ?? grid.staying.count
            let favorites = grid.favorites, store = grid.store, placeholder = grid.$placeholder
            let loading = SidebarDrag.load(from: info) { drag in
                // The placeholder turns into the real tile in the same animation, so nothing jumps.
                withAnimation(.dropReflow) {
                    placeholder.wrappedValue = nil
                    switch drag {
                    case .tab(let id): store.pinTab(id, at: index)
                    case .favorite(let id):
                        let from = favorites.firstIndex { $0.id == id } ?? index
                        store.moveFavorite(id, before: index >= from ? index + 1 : index)
                    case .split, .folder, nil: break
                    }
                }
                SidebarDrag.finish(store: store)
            }
            if !loading { SidebarDrag.finish(store: store) }
            return loading
        }
    }
}

/// Speaker or unread-count badge for one favorite tile, scoped so audio state updates only
/// redraw the single tile playing sound.
private struct FavoriteBadgeOverlay: View {
    let favorite: Favorite
    @Environment(PagePool.self) private var pool

    var body: some View {
        if let id = favorite.tab?.id, pool.indicator(for: id).showsSpeaker {
            TabSpeakerButton(tabID: id, size: 8)
                .glassEffect(.regular, in: .circle)
                .offset(x: 4, y: -4)
        } else if let title = favorite.tab?.title, let count = PageBadge.unreadCount(inTitle: title) {
            // Mail, chat and social apps put their unread count in the title.
            Text(PageBadge.label(count))
                .font(.system(size: 9, weight: .bold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                .background(Capsule().fill(Color.red))
                .offset(x: 4, y: -4)
                .allowsHitTesting(false)
                .transition(.scale.combined(with: .opacity))
        }
    }
}

/// The space's name, then its folders (Arc's pinned section), the divider, New Tab, and the
/// space's loose tabs, with each split as one row. Folders nest and
/// collapse like Arc's; a collapsed folder still shows the selected tab if it's inside.
/// Dragging a tab, favorite, split or folder over the list opens a row-height gap at the drop
/// spot, indented to the folder it would land in, and hovering a collapsed folder springs it
/// open. ⌘- or ⇧-click marks several tabs for the context menu.
private struct TabList: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Namespace private var selection
    /// The gap's index among the rows, while a drag hovers the list.
    @State private var gap: Int?
    /// Tabs marked with ⌘- or ⇧-click.
    @State private var marked: [BrowserTab.ID] = []
    /// The collapsed folder a drag is hovering, and when it started, to spring it open.
    @State private var springFolder: Folder.ID?
    /// The folder row a drag is over: dropping there puts the item into that folder, last.
    @State private var dropFolder: Folder.ID?

    private static let headerHeight = TabListLayout.rowHeight
    static let rowHeight = TabListLayout.rowHeight
    private static let spacing = TabListLayout.spacing

    /// How many of the rows sit above the divider: the folders and what's inside them. A gap
    /// right before the loose tabs opens below New Tab, unless a folder is being dragged.
    private func pinnedCount(in rows: [Row]) -> Int {
        let firstLoose = rows.firstIndex { row in
            switch row {
            case .tab(_, _, let container), .split(_, _, _, let container): container == nil
            default: false
            }
        } ?? rows.count
        if firstLoose > 0, case .gap(let depth) = rows[firstLoose - 1], depth == 0 {
            if case .folder = SidebarDrag.current { return firstLoose }
            return firstLoose - 1
        }
        return firstLoose
    }
    /// How far each folder level is indented: a child's icon starts 16pt right of its folder's, as in Arc.
    static let indent: CGFloat = 16

    private enum Row: Identifiable {
        case folder(Folder, depth: Int, tabCount: Int)
        case tab(BrowserTab, depth: Int, container: Folder.ID?)
        case split(Split, [BrowserTab], depth: Int, container: Folder.ID?)
        case gap(depth: Int)

        var id: String {
            switch self {
            case .folder(let folder, _, _): folder.id.uuidString
            case .tab(let tab, _, _): tab.id.uuidString
            case .split(let split, _, _, _): split.id.uuidString
            case .gap: "gap"
            }
        }

        var depth: Int {
            switch self {
            case .folder(_, let depth, _), .tab(_, let depth, _), .split(_, _, let depth, _), .gap(let depth): depth
            }
        }

        /// The folder the row sits in.
        var container: Folder.ID? {
            switch self {
            case .folder(let folder, _, _): folder.parentID
            case .tab(_, _, let container), .split(_, _, _, let container): container
            case .gap: nil
            }
        }

        var firstTabID: BrowserTab.ID? {
            switch self {
            case .tab(let tab, _, _): tab.id
            case .split(_, let tabs, _, _): tabs.first?.id
            default: nil
            }
        }
    }

    /// Rows other than the one being dragged, which gives up its place to the gap.
    /// Built from lookups made in one pass, so a space with thousands of imported bookmarks in
    /// hundreds of folders stays quick to lay out (this runs on every redraw and drag move).
    private var staying: [Row] {
        let dragged = gap == nil ? nil : SidebarDrag.current
        var rows: [Row] = []
        var shownSplits = Set<Split.ID>()
        let selectedID = space.selectedTabID

        var tabsByFolder: [Folder.ID?: [BrowserTab]] = [:]
        var tabsByID: [BrowserTab.ID: BrowserTab] = [:]
        tabsByID.reserveCapacity(space.tabs.count)
        for tab in space.tabs {
            tabsByFolder[tab.folderID, default: []].append(tab)
            tabsByID[tab.id] = tab
        }
        let allFolders = space.allFolders
        var foldersByParent: [Folder.ID?: [Folder]] = [:]
        var foldersByID: [Folder.ID: Folder] = [:]
        foldersByID.reserveCapacity(allFolders.count)
        for folder in allFolders {
            foldersByParent[folder.parentID, default: []].append(folder)
            foldersByID[folder.id] = folder
        }
        // Precompute recursive tab counts for every folder in one O(F + T) pass so FolderRow
        // doesn't rescan the folder tree and tab list on every redraw.
        var subtreeTabCount: [Folder.ID: Int] = [:]
        subtreeTabCount.reserveCapacity(allFolders.count)
        func countTabs(in folderID: Folder.ID) -> Int {
            if let cached = subtreeTabCount[folderID] { return cached }
            var total = tabsByFolder[folderID]?.count ?? 0
            for sub in foldersByParent[folderID] ?? [] { total += countTabs(in: sub.id) }
            subtreeTabCount[folderID] = total
            return total
        }
        var splitByTab: [BrowserTab.ID: Split] = [:]
        for split in space.splits ?? [] { for id in split.tabIDs where splitByTab[id] == nil { splitByTab[id] = split } }
        // The selected tab's folder and the folders around it, which keep it visible when collapsed.
        let selectedFolderID = selectedID.flatMap { tabsByID[$0]?.folderID }
        var selectedAncestors = Set<Folder.ID>()
        var current = selectedFolderID
        while let id = current, selectedAncestors.insert(id).inserted { current = foldersByID[id]?.parentID }

        func appendTabs(in container: Folder.ID?, depth: Int, only: BrowserTab.ID? = nil) {
            for tab in tabsByFolder[container] ?? [] where dragged != .tab(tab.id) {
                if let only, tab.id != only, splitByTab[only]?.tabIDs.contains(tab.id) != true { continue }
                if let split = splitByTab[tab.id] {
                    guard dragged != .split(split.id), shownSplits.insert(split.id).inserted else { continue }
                    rows.append(.split(split, split.tabIDs.compactMap { tabsByID[$0] }, depth: depth, container: container))
                } else {
                    rows.append(.tab(tab, depth: depth, container: container))
                }
            }
        }

        func appendFolder(_ folder: Folder, depth: Int) {
            guard dragged != .folder(folder.id) else { return }
            rows.append(.folder(folder, depth: depth, tabCount: countTabs(in: folder.id)))
            if folder.isExpanded {
                for sub in foldersByParent[folder.id] ?? [] { appendFolder(sub, depth: depth + 1) }
                appendTabs(in: folder.id, depth: depth + 1)
            } else if let selectedID, let folderID = selectedFolderID, selectedAncestors.contains(folder.id) {
                // Arc keeps the selected tab visible under its collapsed folder.
                appendTabs(in: folderID, depth: depth + 1, only: selectedID)
            }
        }

        for folder in foldersByParent[nil] ?? [] { appendFolder(folder, depth: 0) }
        appendTabs(in: nil, depth: 0)
        return rows
    }

    private func rowsWithGap(from staying: [Row]) -> [Row] {
        var rows = staying
        if let gap, store.activeDrag != nil {
            let index = min(gap, rows.count)
            rows.insert(.gap(depth: dropTarget(at: index, in: rows).depth), at: index)
        }
        return rows
    }

    private var rows: [Row] { rowsWithGap(from: staying) }

    var body: some View {
        let rows = rows
        let pinned = pinnedCount(in: rows)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Self.spacing) {
                // The space's name heads its pinned folders, as in Arc.
                HStack(spacing: 10) {
                    SpaceIconView(icon: space.icon, name: space.name, size: 14).frame(width: 18)
                    Text(space.name).lineLimit(1).fontWeight(.semibold)
                }
                .foregroundStyle(.primary.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                .padding(.horizontal, 9)

                ForEach(rows.prefix(pinned)) { row in
                    rowView(row).modifier(Indented(depth: row.depth))
                }

                TodayDivider(space: space)

                Button { store.isCommandBarOpen = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 18)
                        Text("New Tab")
                    }
                    .frame(maxWidth: .infinity, minHeight: Self.headerHeight, alignment: .leading)
                    .padding(.horizontal, 9)
                    // While the new tab bar is open, this row is the selected one, as in Arc.
                    .background { if store.isCommandBarOpen { SelectedRowBackground(namespace: selection) } }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary.opacity(store.isCommandBarOpen ? 0.75 : 0.5))

                ForEach(rows.dropFirst(pinned)) { row in
                    rowView(row).modifier(Indented(depth: row.depth))
                }
            }
            .font(.system(size: 13))
            // The highlight slides to the newly selected row.
            .animation(.snappy(duration: 0.12), value: space.selectedTabID)
            .animation(.easeOut(duration: 0.09), value: store.isCommandBarOpen)
            // Room below the last tab to drop at the end of the list.
            .padding(.bottom, 40)
            .contentShape(.rect)
            .onDrop(of: [.utf8PlainText], delegate: DropHandler(list: self))
        }
        .scrollIndicators(.never)
        .animation(.dropReflow, value: rows.map(\.id))
        .onChange(of: space.id) { marked = [] }
        .onChange(of: store.dragSession.changes) {
            withAnimation(.dropReflow) {
                gap = nil
                dropFolder = nil
                springFolder = nil
            }
        }
    }

    @ViewBuilder private func rowView(_ row: Row) -> some View {
        switch row {
        case .folder(let folder, let depth, let tabCount):
            FolderRow(folder: folder, depth: depth, tabCount: tabCount, isSpringTarget: springFolder == folder.id,
                      isDropTarget: dropFolder == folder.id && store.activeDrag != nil)
                .onDrag { SidebarDrag.folder(folder.id).itemProvider(pool: pool) }
        case .tab(let tab, _, _):
            TabRow(tab: tab, isSelected: tab.id == space.selectedTabID && !store.isCommandBarOpen, isMarked: marked.contains(tab.id),
                   markedTabs: marked.count >= 2 && marked.contains(tab.id) ? marked : [],
                   namespace: selection, onSelect: { select(tab.id) }, onMarkedUsed: { marked = [] })
                .onDrag { SidebarDrag.tab(tab.id).itemProvider(pool: pool) }
        case .split(let split, let tabs, _, _):
            SplitRow(split: split, tabs: tabs, isSelected: split.tabIDs.contains(space.selectedTabID ?? UUID()) && !store.isCommandBarOpen,
                     namespace: selection)
                .onDrag { SidebarDrag.split(split.id).itemProvider(pool: pool) }
        case .gap:
            DropPlaceholder(url: SidebarDrag.current?.url(in: space), cornerRadius: 10)
                .frame(height: Self.rowHeight)
        }
    }

    /// A plain click selects; ⌘-click toggles a mark and ⇧-click marks a range, starting
    /// from the selected tab.
    private func select(_ id: BrowserTab.ID) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        let order = staying.compactMap { row -> BrowserTab.ID? in if case .tab(let tab, _, _) = row { tab.id } else { nil } }
        if flags.contains(.command) {
            if marked.isEmpty, let current = space.selectedTabID, current != id, order.contains(current) { marked = [current] }
            if let i = marked.firstIndex(of: id) { marked.remove(at: i) } else { marked.append(id) }
        } else if flags.contains(.shift), let anchor = marked.last ?? space.selectedTabID,
                  let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            marked = Array(order[min(a, b)...max(a, b)])
        } else {
            marked = []
            store.selectTab(id)
        }
    }

    /// Where a drop before row `index` lands: right under an expanded folder's header it goes
    /// into that folder; otherwise into the folder of the row after it (the space's loose tabs
    /// at the end).
    private func dropTarget(at index: Int, in rows: [Row]) -> (folder: Folder.ID?, before: Row?, depth: Int) {
        if index > 0, case .folder(let folder, let depth, _) = rows[index - 1], folder.isExpanded {
            return (folder.id, rows.indices.contains(index) ? rows[index] : nil, depth + 1)
        }
        guard rows.indices.contains(index) else { return (nil, nil, 0) }
        let next = rows[index]
        return (next.container, next, next.depth)
    }

    /// The insertion point nearest the pointer, between rows.
    private func dropIndex(at point: CGPoint, in rows: [Row]) -> Int {
        let position = TabListLayout.rowPosition(atY: point.y, pinnedCount: pinnedCount(in: rows))
        return min(max(Int(position.rounded()), 0), rows.count)
    }

    /// The folder whose row's middle half is under the pointer.
    private func folderUnderPointer(_ point: CGPoint, in rows: [Row]) -> Folder? {
        let pitch = Self.rowHeight + Self.spacing
        let position = TabListLayout.rowPosition(atY: point.y, pinnedCount: pinnedCount(in: rows))
        let index = Int(floor(position))
        guard rows.indices.contains(index), case .folder(let folder, _, _) = rows[index] else { return nil }
        // Rows shift once a gap opens, so this is measured against the rows without one.
        let within = (position - CGFloat(index)) * pitch
        guard within > Self.rowHeight * 0.25, within < Self.rowHeight * 0.75 else { return nil }
        // A folder can't go into itself.
        if case .folder(let dragged) = SidebarDrag.current, space.folderAndDescendants(dragged).contains(folder.id) { return nil }
        return folder
    }

    /// The row under the pointer, for springing folders open.
    private func row(at point: CGPoint, in rows: [Row]) -> Row? {
        let index = Int(floor(TabListLayout.rowPosition(atY: point.y, pinnedCount: pinnedCount(in: rows))))
        return rows.indices.contains(index) ? rows[index] : nil
    }

    private struct DropHandler: DropDelegate {
        let list: TabList

        func validateDrop(info: DropInfo) -> Bool { SidebarDrag.current != nil }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            // Compute staying once per pointer move instead of three times.
            let staying = list.staying
            // Over the middle of a folder row, the drop goes into the folder: highlight it
            // instead of opening a gap.
            if let folder = list.folderUnderPointer(info.location, in: staying) {
                if list.dropFolder != folder.id || list.gap != nil {
                    withAnimation(.dropReflow) {
                        list.dropFolder = folder.id
                        list.gap = nil
                    }
                }
                springOpen(.folder(folder, depth: 0, tabCount: 0))
                return DropProposal(operation: .move)
            }
            list.dropFolder = nil
            let index = list.dropIndex(at: info.location, in: staying)
            if list.gap != index { withAnimation(.dropReflow) { list.gap = index } }
            springOpen(list.row(at: info.location, in: list.rowsWithGap(from: staying)))
            return DropProposal(operation: .move)
        }

        /// A collapsed folder hovered for half a second opens.
        private func springOpen(_ row: Row?) {
            guard case .folder(let folder, _, _) = row, !folder.isExpanded else { list.springFolder = nil; return }
            guard list.springFolder != folder.id else { return }
            list.springFolder = folder.id
            let store = list.store, spring = list.$springFolder
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // Not once the drag is over (or it dropped meanwhile).
                guard spring.wrappedValue == folder.id, store.activeDrag != nil else { return }
                withAnimation(.dropReflow) { store.setFolderExpanded(folder.id, true) }
            }
        }

        func dropExited(info: DropInfo) {
            list.springFolder = nil
            withAnimation(.dropReflow) {
                list.gap = nil
                list.dropFolder = nil
            }
        }

        func performDrop(info: DropInfo) -> Bool {
            let rows = list.staying
            let intoFolder = list.dropFolder
            var target = list.dropTarget(at: list.gap ?? rows.count, in: rows)
            if let intoFolder { target = (intoFolder, nil, 0) }
            list.dropFolder = nil
            let space = list.space, store = list.store, gap = list.$gap
            // The target is worked out; clear the gap and highlights now rather than after the
            // payload loads, so nothing can stay behind.
            list.springFolder = nil
            list.gap = nil
            // Tabs go before the row's first tab, or first among the folder's tabs when the
            // row is a subfolder (subfolders come before tabs).
            // Dropped on a folder row: last in that folder.
            let anchorTab: BrowserTab.ID? = intoFolder != nil ? nil : target.before?.firstTabID
                ?? (target.before == nil ? nil : space.tabs(in: target.folder).first?.id)
            let anchorFolder: Folder.ID? = if case .folder(let folder, _, _) = target.before { folder.id } else { nil }
            let loading = SidebarDrag.load(from: info) { drag in
                withAnimation(.dropReflow) {
                    gap.wrappedValue = nil
                    switch drag {
                    case .tab(let id): store.moveTabs([id], toFolder: target.folder, before: anchorTab)
                    case .split(let id):
                        if let split = space.splits?.first(where: { $0.id == id }) {
                            store.moveTabs(split.tabIDs, toFolder: target.folder, before: anchorTab)
                        }
                    case .folder(let id): store.moveFolder(id, to: target.folder, before: anchorFolder)
                    case .favorite(let id):
                        store.unpinFavorite(id, toFolder: target.folder, before: anchorTab)
                    case nil: break
                    }
                }
                SidebarDrag.finish(store: store)
            }
            if !loading { SidebarDrag.finish(store: store) }
            return loading
        }
    }
}

/// Indents a tab-list row by its folder depth, with a thin guide line per level.
private struct Indented: ViewModifier {
    let depth: Int

    func body(content: Content) -> some View {
        // Indented only, with no guide lines, as in Arc.
        content.padding(.leading, CGFloat(depth) * TabList.indent)
    }
}

/// A folder header: open or closed folder, its name (renamed in place), and a chevron on hover.
private struct FolderRow: View {
    let folder: Folder
    let depth: Int
    let tabCount: Int
    var isSpringTarget = false
    /// A drag over the row would drop into this folder.
    var isDropTarget = false
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var draftName = ""
    @State private var confirmsDelete = false
    /// The panel listing a closed folder's tabs, shown while the pointer rests on the row.
    @State private var showsPeek = false
    /// The pointer is over the panel itself.
    @State private var hoveringPeek = false
    @FocusState private var nameFocused: Bool

    private var isRenaming: Bool { store.renamingFolderID == folder.id }

    private struct PeekHover: Equatable {
        let row: Bool
        let panel: Bool
    }

    var body: some View {
        HStack(spacing: 10) {
            FolderGlyph(isOpen: folder.isExpanded)
                .foregroundStyle(.primary.opacity(0.9))
                // Dimmed while a drag hovering it is about to spring it open.
                .opacity(isSpringTarget ? 0.45 : 1)
            if isRenaming {
                TextField("Folder name", text: $draftName)
                    // Never keep a drag's payload if one is dropped into the field.
                    .onChange(of: draftName) {
                        let clean = SidebarDrag.strippingTokens(draftName)
                        if clean != draftName { draftName = clean }
                    }
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { store.renamingFolderID = nil }
                    .onAppear { draftName = folder.name }
                    // After a beat, so a closing popover (the + menu) has given the window back
                    // keyboard focus.
                    .task {
                        try? await Task.sleep(for: .milliseconds(150))
                        nameFocused = true
                    }
            } else {
                // Folder names are semibold, as in Arc.
                Text(folder.name).lineLimit(1).fontWeight(.semibold)
                    .onTapGesture(count: 2) { store.renamingFolderID = folder.id }
            }
            Spacer(minLength: 0)
            if hovering && !isRenaming {
                // A button of its own, so a click on the arrow always opens or closes the folder.
                Button { toggle() } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: TabList.rowHeight)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Color.hoveredRow(colorScheme) : .clear)
                    .padding(.vertical, TabListLayout.highlightInset)
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            showsPeek = false
            if !isRenaming { toggle() }
        }
        .onHover { hovering = $0 }
        .popover(isPresented: $showsPeek, arrowEdge: .trailing) {
            FolderPeekPanel(folder: folder, isPresented: $showsPeek)
                .onHover { hoveringPeek = $0 }
        }
        // Resting on a closed folder opens its panel; leaving both the row and the panel
        // closes it. Each change of where the pointer is restarts the wait.
        .task(id: PeekHover(row: hovering, panel: hoveringPeek)) {
            if hovering, !showsPeek {
                guard !folder.isExpanded, tabCount > 0, !isRenaming, store.activeDrag == nil else { return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled, !folder.isExpanded, store.activeDrag == nil { showsPeek = true }
            } else if showsPeek, !hovering, !hoveringPeek {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { showsPeek = false }
            }
        }
        .onChange(of: showsPeek) { if !showsPeek { hoveringPeek = false } }
        .focusable(!isRenaming)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { setExpanded(false); return .handled }
        .onKeyPress(.rightArrow) { setExpanded(true); return .handled }
        .contextMenu {
            Button("Search Folder…") { showsPeek = true }
                .disabled(tabCount == 0)
            Button("Rename") { store.renamingFolderID = folder.id }
            Button("New Subfolder") { store.addFolder(in: folder.id) }
                .disabled(depth + 1 >= Folder.maxDepth)
            Divider()
            MoveToSpaceMenu(item: .folder(folder.id)) { target in
                for id in store.moveFolder(folder.id, toSpace: target) { pool.close(id) }
            }
            Divider()
            Button("Expand All") { withAnimation(.folderToggle) { store.setFoldersExpanded(true, under: folder.id) } }
            Button("Collapse All") { withAnimation(.folderToggle) { store.setFoldersExpanded(false, under: folder.id) } }
            Divider()
            Button("Close All Tabs") {
                for id in store.unloadFolder(folder.id) { pool.close(id) }
            }
            .disabled(tabCount == 0)
            Button("Delete Folder…", role: .destructive) {
                if tabCount == 0 { store.deleteFolder(folder.id, closingTabs: false) } else { confirmsDelete = true }
            }
        }
        .confirmationDialog("Delete “\(folder.name)”?", isPresented: $confirmsDelete) {
            Button("Close \(tabCount == 1 ? "1 Tab" : "\(tabCount) Tabs")", role: .destructive) {
                for id in store.deleteFolder(folder.id, closingTabs: true) { pool.close(id) }
            }
            Button("Keep Tabs") { store.deleteFolder(folder.id, closingTabs: false) }
        } message: {
            Text("Its tabs can be closed, or kept by moving them out of the folder.")
        }
        .help(folder.name)
    }

    private func toggle() { setExpanded(!folder.isExpanded) }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.folderToggle) { store.setFolderExpanded(folder.id, expanded) }
    }

    private func commitRename() {
        store.renameFolder(folder.id, to: SidebarDrag.strippingTokens(draftName))
        store.renamingFolderID = nil
    }
}

/// Arc's folder icons: a closed folder outline, and an open one with its front flap tilted
/// forward. SF Symbols has no open folder, so that one is drawn to match `folder`'s box,
/// baseline and stroke.
struct FolderGlyph: View {
    let isOpen: Bool

    var body: some View {
        // A light outline over a shaded body, like Arc's folders.
        ZStack {
            ZStack {
                Image(systemName: "folder.fill").foregroundStyle(.black.opacity(0.28))
                Image(systemName: "folder")
            }
            .font(.system(size: 15, weight: .medium))
            .opacity(isOpen ? 0 : 1)
            .scaleEffect(isOpen ? 0.92 : 1)
            ZStack {
                OpenFolderShape().fill(.black.opacity(0.28))
                OpenFolderShape().stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 17.5, height: 14)
            .opacity(isOpen ? 1 : 0)
            .scaleEffect(isOpen ? 1 : 0.92)
        }
        .frame(width: 18, height: 16)
        .animation(.snappy(duration: 0.15), value: isOpen)
    }
}

/// An open folder: the back with its tab, and the front flap tipped forward.
private struct OpenFolderShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        // Back panel with the tab, ending where the flap covers it.
        path.move(to: p(0.06, 0.93))
        path.addLine(to: p(0.06, 0.16))
        path.addQuadCurve(to: p(0.13, 0.06), control: p(0.06, 0.06))
        path.addLine(to: p(0.36, 0.06))
        path.addLine(to: p(0.45, 0.19))
        path.addLine(to: p(0.84, 0.19))
        path.addQuadCurve(to: p(0.90, 0.26), control: p(0.90, 0.19))
        path.addLine(to: p(0.90, 0.40))
        // Front flap, tipped forward.
        path.move(to: p(0.06, 0.93))
        path.addLine(to: p(0.22, 0.47))
        path.addQuadCurve(to: p(0.28, 0.40), control: p(0.235, 0.40))
        path.addLine(to: p(0.94, 0.40))
        path.addQuadCurve(to: p(0.985, 0.47), control: p(1.0, 0.40))
        path.addLine(to: p(0.85, 0.89))
        path.addQuadCurve(to: p(0.79, 0.93), control: p(0.835, 0.93))
        path.closeSubpath()
        return path
    }
}

extension Animation {
    /// Folders opening and closing.
    static let folderToggle = Animation.spring(duration: 0.2)
}

private struct TabRow: View {
    let tab: BrowserTab
    let isSelected: Bool
    let isMarked: Bool
    /// The marked tabs, when this one is among two or more of them.
    let markedTabs: [BrowserTab.ID]
    let namespace: Namespace.ID
    let onSelect: () -> Void
    /// The marked tabs were used by a menu command.
    let onMarkedUsed: () -> Void
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    private var isRenaming: Bool { store.renamingTabID == tab.id }

    var body: some View {
        HStack(spacing: 10) {
            FaviconView(url: tab.url, size: 18)
            if isRenaming {
                SidebarNameField(placeholder: tab.title, text: $draftName, focused: $nameFocused,
                                 onCommit: { store.renameTab(tab.id, to: draftName); store.renamingTabID = nil },
                                 onCancel: { store.renamingTabID = nil })
                    .onAppear { draftName = tab.displayTitle }
            } else {
                Text(tab.displayTitle).lineLimit(1).fontWeight(isSelected ? .semibold : .regular)
                    // The weight changes at once while the highlight slides: animating it redrew
                    // the text of both rows in software on every frame of a tab switch.
                    .animation(nil, value: isSelected)
            }
            Spacer(minLength: 0)
            TabSpeakerSlot(tabID: tab.id)
            if hovering && tab.isUnloaded != true {
                Button { pool.close(tab.id); store.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
            }
        }
        // A folder tab whose page was closed stays, dimmed, until it's opened again.
        .opacity(tab.isUnloaded == true ? 0.5 : 1)
        .padding(.horizontal, 9)
        .frame(height: TabList.rowHeight)
        .background {
            if isSelected {
                SelectedRowBackground(namespace: namespace)
            } else if isMarked || hovering {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.hoveredRow(colorScheme))
                    .padding(.vertical, TabListLayout.highlightInset)
            }
        }
        .contentShape(.rect)
        // A double click names the tab, as in Arc. Read from the click itself, so a single
        // click selects at once instead of waiting to see if a second one follows.
        .onTapGesture {
            guard !isRenaming else { return }
            if NSApp.currentEvent?.clickCount == 2 { store.renamingTabID = tab.id } else { onSelect() }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if markedTabs.count >= 2 {
                Button("Open \(min(markedTabs.count, Split.maxPanes)) Tabs in Split View") {
                    store.makeSplit(markedTabs)
                    onMarkedUsed()
                }
                Button("New Folder with \(markedTabs.count) Tabs") {
                    store.addFolder(tabs: markedTabs)
                    onMarkedUsed()
                }
            } else if let current = store.selectedTab?.id, current != tab.id {
                Button("Add to Split View") { store.addToSplit(tab.id, beside: current) }
            }
            Menu("Add to Folder") {
                ForEach(folderChoices, id: \.folder.id) { choice in
                    Button(String(repeating: "    ", count: choice.depth) + choice.folder.name) {
                        store.moveTabs(markedTabs.count >= 2 ? markedTabs : [tab.id], toFolder: choice.folder.id)
                        onMarkedUsed()
                    }
                    .disabled(choice.folder.id == tab.folderID)
                }
                if !folderChoices.isEmpty { Divider() }
                Button("New Folder") {
                    store.addFolder(tabs: markedTabs.count >= 2 ? markedTabs : [tab.id])
                    onMarkedUsed()
                }
            }
            if tab.folderID != nil {
                Button("Remove from Folder") { store.moveTabs([tab.id], toFolder: nil) }
            }
            MoveToSpaceMenu(item: .tabs(markedTabs.count >= 2 ? markedTabs : [tab.id])) { target in
                let ids = markedTabs.count >= 2 ? markedTabs : [tab.id]
                for id in store.moveTabs(ids, toSpace: target) { pool.close(id) }
                onMarkedUsed()
            }
            Button("Add to Favorites") { store.addFavorite(from: tab) }
            Button("Rename…") { store.renamingTabID = tab.id }
            if tab.customTitle != nil {
                Button("Use Page Title") { store.renameTab(tab.id, to: "") }
            }
            Button("Copy URL") { copy(tab) }
            if pool.indicator(for: tab.id).showsSpeaker || pool.indicator(for: tab.id).isMuted {
                Button(pool.indicator(for: tab.id).isMuted ? "Unmute Tab" : "Mute Tab") { pool.toggleMuted(tab.id) }
            }
            Button("Share…") { PageSharing.share(tab.url) }
            Divider()
            Button("Close Tab") { pool.close(tab.id); store.closeTab(tab.id) }
        }
        .animation(.smooth(duration: 0.25), value: isSelected)
    }

    private func copy(_ tab: BrowserTab) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(LinkCleaner.clean(tab.url).absoluteString, forType: .string)
        store.showToast("Copied URL", symbol: "link")
    }

    /// Every folder in the space, depth first, for the Add to Folder menu.
    private var folderChoices: [(folder: Folder, depth: Int)] {
        store.selectedSpace?.folderOutline() ?? []
    }
}

/// The in-place name field for a tab or split row, styled like the row's own text.
private struct SidebarNameField: View {
    let placeholder: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onCommit: () -> Void
    let onCancel: () -> Void
    /// Set once Return or Esc ended the edit, so losing focus afterwards doesn't save again.
    @State private var isDone = false

    var body: some View {
        TextField(placeholder, text: $text)
            // Never keep a drag's payload if one is dropped into the field.
            .onChange(of: text) {
                let clean = SidebarDrag.strippingTokens(text)
                if clean != text { text = clean }
            }
            .textFieldStyle(.plain)
            .focused(focused)
            .onSubmit { isDone = true; onCommit() }
            .onExitCommand { isDone = true; onCancel() }
            // Clicking elsewhere keeps what was typed, as in Finder.
            .onChange(of: focused.wrappedValue) { _, isFocused in
                if !isFocused && !isDone { isDone = true; onCommit() }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                focused.wrappedValue = true
            }
    }
}

/// A split as one row: each pane's favicon and title side by side, split by thin lines.
private struct SplitRow: View {
    let split: Split
    let tabs: [BrowserTab]
    let isSelected: Bool
    let namespace: Namespace.ID
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.colorScheme) private var colorScheme
    @State private var draftName = ""
    @State private var showsIconPicker = false
    @FocusState private var nameFocused: Bool

    private var isRenaming: Bool { store.renamingSplitID == split.id }

    var body: some View {
        HStack(spacing: 0) {
            if isRenaming || split.name != nil {
                // A named split shows its icon (or its panes' favicons) and the name, as in Arc.
                HStack(spacing: 10) {
                    if let icon = split.icon {
                        SpaceIconView(icon: icon, name: split.name ?? "").frame(width: 18, height: 18)
                    } else {
                        HStack(spacing: -4) {
                            ForEach(tabs.prefix(3)) { FaviconView(url: $0.url, size: 14) }
                        }
                    }
                    if isRenaming {
                        SidebarNameField(placeholder: "Split name", text: $draftName, focused: $nameFocused,
                                         onCommit: { store.renameSplit(split.id, to: draftName); store.renamingSplitID = nil },
                                         onCancel: { store.renamingSplitID = nil })
                            .onAppear { draftName = split.name ?? "" }
                    } else {
                        Text(split.name ?? "").lineLimit(1).fontWeight(isSelected ? .semibold : .regular)
                            // The weight changes at once while the highlight slides: animating it redrew
                            // the text of both rows in software on every frame of a tab switch.
                            .animation(nil, value: isSelected)
                    }
                    Spacer(minLength: 0)
                    ForEach(tabs) { TabSpeakerSlot(tabID: $0.id, size: 9) }
                }
                .padding(.horizontal, 9)
            } else {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    if index > 0 {
                        Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 18)
                    }
                    HStack(spacing: 6) {
                        FaviconView(url: tab.url, size: 14)
                        Text(tab.displayTitle).lineLimit(1).fontWeight(isSelected ? .semibold : .regular)
                            // The weight changes at once while the highlight slides: animating it redrew
                            // the text of both rows in software on every frame of a tab switch.
                            .animation(nil, value: isSelected)
                        TabSpeakerSlot(tabID: tab.id, size: 9)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 2)
        .frame(height: TabList.rowHeight)
        .background {
            if isSelected { SelectedRowBackground(namespace: namespace) }
        }
        .contentShape(.rect)
        .onTapGesture {
            guard !isRenaming else { return }
            if NSApp.currentEvent?.clickCount == 2 { store.renamingSplitID = split.id; return }
            // Show the split, focused on the pane used last.
            if !isSelected, let pane = tabs.max(by: { $0.lastActive < $1.lastActive }) { store.selectTab(pane.id) }
        }
        .popover(isPresented: $showsIconPicker, arrowEdge: .trailing) {
            if let space = store.selectedSpace {
                IconPicker(icon: Binding(get: { store.selectedSpace?.splits?.first { $0.id == split.id }?.icon },
                                         set: { store.setSplitIcon($0, for: split.id) }),
                           name: split.name ?? "", accent: space.accent)
            }
        }
        .contextMenu {
            Button(split.name == nil ? "Name Split…" : "Rename Split…") { store.renamingSplitID = split.id }
            Button("Change Icon…") { showsIconPicker = true }
            if split.name != nil || split.icon != nil {
                Button("Show Tab Titles") { store.renameSplit(split.id, to: ""); store.setSplitIcon(nil, for: split.id) }
            }
            Divider()
            Button("Separate Tabs") { store.dissolveSplit(split.id) }
            Divider()
            Button("Close Split") {
                for tab in tabs { pool.close(tab.id); store.closeTab(tab.id) }
            }
        }
        .help(tabs.map(\.displayTitle).joined(separator: " · "))
        .animation(.smooth(duration: 0.25), value: isSelected)
    }
}

/// Downloads on the left, one glyph per space in the middle, and the + menu on the right.
/// Recently closed tabs live in the File menu and on the new tab page.
private struct BottomBar: View {
    @Environment(BrowserStore.self) private var store
    @State private var showsNewMenu = false
    private static let barHeight: CGFloat = 38
    /// The menu's right edge, in from the bar's (which runs 5pt past the sidebar's margin).
    private static let menuTrailingInset: CGFloat = 2
    /// The + button, in from the bar's right edge.
    private static let plusTrailingInset: CGFloat = 6
    /// The arrow's tip, in from the menu's right edge: over the + button's center.
    private static let arrowFromTrailing: CGFloat = plusTrailingInset + SidebarIconButtonStyle.size / 2 - menuTrailingInset

    var body: some View {
        // The spaces sit on the sidebar's center line whatever the buttons on either side
        // measure (the downloads button is wider while it shows progress).
        ZStack {
            HStack(spacing: 0) {
                DownloadsButton()
                    // In from the edge as far as + is on the other side, so the bar is balanced.
                    .padding(.leading, Self.plusTrailingInset)
                Spacer(minLength: 8)
                Button { withAnimation(.snappy(duration: 0.18)) { showsNewMenu.toggle() } } label: {
                    // An ✕ while the menu is open, as in Arc.
                    Image(systemName: showsNewMenu ? "xmark" : "plus")
                        .font(.system(size: showsNewMenu ? 14 : 16))
                        .contentTransition(.symbolEffect(.replace))
                        .background {
                            // The open menu's button sits on a soft tile, as in Arc.
                            if showsNewMenu {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(.primary.opacity(0.16))
                                    .frame(width: 28, height: 28)
                            }
                        }
                }
                .help(showsNewMenu ? "Close" : "New")
                // In from the sidebar's edge, so its tile (and the menu's arrow) clear it.
                .padding(.trailing, Self.plusTrailingInset)
            }
            // When the glyphs don't fit, the other spaces shrink to dots, as in Arc.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    // The active marker moves across during a swipe.
                    let progress = store.swipeProgress
                    let neighbor = store.neighborSpace(towardProgress: progress)?.id
                    ForEach(store.spaces) { space in
                        SpaceGlyph(space: space,
                                   activeAmount: space.id == store.selectedSpaceID ? 1 - abs(progress)
                                       : space.id == neighbor ? abs(progress) : 0)
                    }
                }
                HStack(spacing: 2) {
                    ForEach(store.spaces) { space in
                        if space.id == store.selectedSpaceID {
                            SpaceGlyph(space: space, activeAmount: 1)
                        } else {
                            Button { store.selectSpace(space.id) } label: {
                                Circle().fill(.primary.opacity(0.35)).frame(width: 4, height: 4)
                                    .frame(width: 10, height: 28)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help(space.name)
                        }
                    }
                }
            }
            .padding(.horizontal, 36)
        }
        .buttonStyle(SidebarIconButtonStyle())
        .frame(height: Self.barHeight)
        // The + menu rises from the button inside the sidebar, as in Arc, instead of a
        // popover centered on it that hangs over the page.
        .overlay(alignment: .bottomTrailing) {
            if showsNewMenu {
                NewMenu(isPresented: $showsNewMenu)
                    .padding(.bottom, MenuCallout.arrowHeight)
                    // Its own height, not the 38pt bar's the overlay offers it.
                    .fixedSize()
                    // White with dark text on any sidebar, as in Arc. Solid, so the arrow and
                    // the card read as one shape with no seam between them.
                    .environment(\.colorScheme, .light)
                    .background {
                        MenuCallout(arrowFromTrailing: Self.arrowFromTrailing)
                            .fill(.white)
                            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                            .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                    }
                    .dismissesOnOutsideClick { withAnimation(.snappy(duration: 0.15)) { showsNewMenu = false } }
                    .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
                    // A few points clear of the sidebar's edge, its arrow over the button.
                    .padding(.trailing, Self.menuTrailingInset)
                    .padding(.bottom, Self.barHeight + 1)
            }
        }
        // Line the outer glyphs up with the side margins.
        .padding(.horizontal, -5)
    }
}

/// A menu card with an arrow on its bottom edge pointing at the button it came from, drawn as
/// one shape. The corner by the arrow is tighter so the arrow can sit near it.
struct MenuCallout: Shape {
    static let arrowHeight: CGFloat = 8
    /// The arrow's tip, measured from the card's trailing edge.
    var arrowFromTrailing: CGFloat
    var cornerRadius: CGFloat = 12
    private let halfWidth: CGFloat = 8

    /// One outline, card and arrow together. (Two overlapping outlines drawn in opposite
    /// directions cancel where they overlap, leaving a hairline between card and arrow.)
    func path(in rect: CGRect) -> Path {
        let bottom = rect.maxY - Self.arrowHeight
        let tipX = min(max(rect.maxX - arrowFromTrailing, rect.minX + cornerRadius + halfWidth + 3),
                       rect.maxX - halfWidth - 6)
        // The corner next to the arrow only as round as the room beside the arrow allows.
        let near = max(min(cornerRadius, rect.maxX - (tipX + halfWidth + 3)), 3)
        let r = cornerRadius
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: bottom), radius: r)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottom), tangent2End: CGPoint(x: rect.minX, y: bottom), radius: near)
        // The arrow: soft shoulders into a slightly rounded tip.
        path.addLine(to: CGPoint(x: tipX + halfWidth + 3, y: bottom))
        path.addQuadCurve(to: CGPoint(x: tipX + 1.6, y: rect.maxY - 1.2), control: CGPoint(x: tipX + halfWidth - 1, y: bottom))
        path.addQuadCurve(to: CGPoint(x: tipX - 1.6, y: rect.maxY - 1.2), control: CGPoint(x: tipX, y: rect.maxY + 0.4))
        path.addQuadCurve(to: CGPoint(x: tipX - halfWidth - 3, y: bottom), control: CGPoint(x: tipX - halfWidth + 1, y: bottom))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottom), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: r)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
        path.closeSubpath()
        return path
    }
}

extension View {
    /// Closes a hand-made menu when the window is clicked anywhere else, Escape is pressed or the
    /// window stops being key. The click that closes it does nothing else, as with a real menu.
    func dismissesOnOutsideClick(_ dismiss: @escaping () -> Void) -> some View {
        modifier(OutsideClickDismissal(dismiss: dismiss))
    }
}

private struct OutsideClickDismissal: ViewModifier {
    let dismiss: () -> Void
    @State private var frame: CGRect = .zero
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?

    func body(content: Content) -> some View {
        content
            .background { GeometryReader { Color.clear.onChange(of: $0.frame(in: .global), initial: true) { _, new in frame = new } } }
            .onAppear { install() }
            .onDisappear { remove() }
    }

    private func install() {
        guard monitor == nil else { return }
        let window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                dismiss()
                return nil
            }
            guard let window, event.window === window, let content = window.contentView else {
                dismiss()
                return event
            }
            let point = event.locationInWindow
            let flipped = CGPoint(x: point.x, y: content.bounds.height - point.y)
            if frame.contains(flipped) { return event }
            dismiss()
            return nil
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { dismiss() }
        }
    }

    private func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        monitor = nil
        resignObserver = nil
    }
}

/// A space as a plain glyph: its symbol, or its first letter. The active one is highlighted.
private struct SpaceGlyph: View {
    let space: Space
    /// 1 for the active space; between 0 and 1 while a swipe moves to or from it.
    let activeAmount: CGFloat
    @Environment(BrowserStore.self) private var store
    @State private var hovering = false
    @State private var editing: SpaceEdit?
    @State private var confirmsDelete = false

    var body: some View {
        Button { store.selectSpace(space.id) } label: {
            ZStack {
                // Like Arc: the active space sits on a soft glass tile in full strength; the
                // others are dimmed. The theme color alone was too close to the sidebar's tint.
                RoundedRectangle(cornerRadius: 8)
                    .fill(.primary.opacity(0.16))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
                    .opacity(activeAmount)
                glyph.foregroundStyle(.primary.opacity(hovering ? 0.65 : 0.35)).opacity(1 - activeAmount)
                glyph.foregroundStyle(.primary).opacity(activeAmount)
            }
            .frame(width: 30, height: 28)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(space.name)
        .contextMenu { SpaceMenuItems(space: space, editing: $editing, confirmsDelete: $confirmsDelete) }
        .spaceEditing(space, editing: $editing, confirmsDelete: $confirmsDelete)
        .animation(.snappy(duration: 0.15), value: hovering)
    }

    private var glyph: some View {
        SpaceIconView(icon: space.icon, name: space.name, size: 15)
    }
}

/// "Move to": every space by its icon, the current one checked, then New Space…, as in Arc.
/// Moving into a space with another profile reloads the pages signed in as that profile.
private struct MoveToSpaceMenu: View {
    let item: BrowserStore.SpaceMove
    let move: (Space.ID) -> Void
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let current = store.selectedSpace?.id
        Menu("Move to") {
            Picker("Space", selection: Binding(get: { current }, set: { target in
                guard let target, target != current, let space = store.spaces.first(where: { $0.id == target }) else { return }
                withAnimation(.snappy(duration: 0.25)) { move(target) }
                store.showToast("Moved to \(space.name)", symbol: "arrow.right.square")
            })) {
                ForEach(store.spaces) { space in
                    Label { Text(space.name) } icon: { Image(nsImage: SpaceMenuIcon.image(for: space)) }
                        .tag(Space.ID?.some(space.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("New Space…") {
                store.pendingSpaceMove = item
                store.isCreatingSpace = true
            }
        }
    }
}

/// A space's icon drawn small for a menu. Line icons and letters follow the menu's text color;
/// emoji keep theirs.
@MainActor
enum SpaceMenuIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(for space: Space) -> NSImage {
        let key = (space.icon ?? "") + "|" + String(space.name.prefix(1))
        if let image = cache[key] { return image }
        let renderer = ImageRenderer(content: SpaceIconView(icon: space.icon, name: space.name, size: 13)
            .foregroundStyle(.black)
            .frame(width: 16, height: 16))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage()
        if case .text(let text) = SpaceIcon.kind(of: space.icon),
           text.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) {
            image.isTemplate = false
        } else {
            image.isTemplate = true
        }
        cache[key] = image
        return image
    }
}

/// The + menu: what you can create.
private struct NewMenu: View {
    @Binding var isPresented: Bool
    @Environment(BrowserStore.self) private var store

    var body: some View {
        // Roomy rows with bold icons, as in Arc's + menu; the shortcuts are whatever they're
        // set to in Settings.
        VStack(alignment: .leading, spacing: 2) {
            row("plus.square.on.square", "New Space", nil) { store.isCreatingSpace = true }
            row("folder", "New Folder", .newFolder) { store.addFolder() }
            Divider().padding(.vertical, 4).padding(.horizontal, 10)
            row("doc.text", "New Note", .newNote) { store.newNote() }
            Divider().padding(.vertical, 4).padding(.horizontal, 10)
            row("rectangle.split.2x1", "New Split", .newSplit) { store.startNewSplit() }
            row("plus.square", "New Tab", .newTab) { store.isCommandBarOpen = true }
        }
        .padding(6)
        .frame(width: 216)
    }

    @AppStorage(PreferenceKey.shortcuts) private var shortcutData = Data()

    private func row(_ icon: String, _ title: String, _ command: ShortcutCommand?, action: @escaping () -> Void) -> some View {
        let shortcut = command.flatMap { ShortcutMap(data: shortcutData).shortcut(for: $0) }?.keyCaps.joined(separator: " ")
        return MenuRow(icon: icon, title: title, shortcut: shortcut, isLarge: true) { run(action) }
    }

    private func run(_ action: () -> Void) {
        isPresented = false
        action()
    }
}

/// One row of a sidebar popover menu, highlighted on hover like a native menu item.
private struct MenuRow: View {
    let icon: String?
    var favicon: URL? = nil
    let title: String
    var shortcut: String? = nil
    /// The + menu's rows: taller, with a bold icon and a soft highlight instead of the accent.
    var isLarge = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            if isLarge { large } else { compact }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var compact: some View {
        HStack(spacing: 9) {
            if let favicon {
                FaviconView(url: favicon, size: 16)
            } else if let icon {
                Image(systemName: icon).frame(width: 18)
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 12)
            if let shortcut {
                Text(shortcut).foregroundStyle(highlighted ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(isEnabled ? 1 : 0.35)))
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(highlighted ? Color.accentColor : .clear))
        .contentShape(.rect)
    }

    private var large: some View {
        HStack(spacing: 11) {
            if let icon {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 22)
            }
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 12)
            if let shortcut {
                Text(shortcut).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.35))
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(highlighted ? 0.07 : 0)))
        .contentShape(.rect)
        .animation(.easeOut(duration: 0.1), value: highlighted)
    }

    private var highlighted: Bool { hovering && isEnabled }
}

/// Arc's folder panel: a search field, then the folder's tabs, most recently used first, each
/// with its icon, title and how long ago it was used. Click one, or press Return, to go to it.
private struct FolderPeekPanel: View {
    let folder: Folder
    @Binding var isPresented: Bool
    @Environment(BrowserStore.self) private var store
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        let tabs = store.selectedSpace.map { FolderPeek.tabs(in: $0, folder: folder.id, query: query) } ?? []
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                TextField("Search \(folder.name)…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($searchFocused)
                    .onSubmit { if tabs.indices.contains(highlighted) { open(tabs[highlighted]) } }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            Divider()
            if tabs.isEmpty {
                Text(query.isEmpty ? "No tabs in this folder" : "Nothing matches “\(query)”")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
            } else {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            FolderPeekRow(tab: tab, isHighlighted: index == highlighted)
                                .onHover { if $0 { highlighted = index } }
                                .onTapGesture { open(tab) }
                        }
                    }
                    .padding(5)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 330)
            }
        }
        .frame(width: 300)
        .onChange(of: query) { highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(tabs.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onAppear { searchFocused = true }
    }

    private func open(_ tab: BrowserTab) {
        isPresented = false
        store.selectTab(tab.id)
    }
}

private struct FolderPeekRow: View {
    let tab: BrowserTab
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 10) {
            FaviconView(url: tab.url, size: 18).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.displayTitle).font(.system(size: 13)).lineLimit(1)
                Text(FolderPeek.age(of: tab.lastActive)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(isHighlighted ? 0.1 : 0)))
        .contentShape(.rect)
    }
}

/// The site's own icon once a page has shown it, otherwise its first letter on a tile.
struct FaviconView: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        Group {
            if url == Note.url {
                Image(systemName: "note.text").resizable().scaledToFit().padding(size * 0.08).foregroundStyle(.primary.opacity(0.8))
            } else if let image = FaviconCache.shared.image(for: url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                // Until the site's own icon arrives: its first letter on a color of its own, so
                // sites without icons still look deliberate and tell apart at a glance.
                RoundedRectangle(cornerRadius: size * 0.25)
                    .fill(monogramColor.gradient)
                    .overlay {
                        Text(letter).font(.system(size: size * 0.6, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.25))
    }

    private var host: String { (url.host() ?? "").replacingOccurrences(of: "www.", with: "") }

    private var letter: String { host.first.map { String($0).uppercased() } ?? "" }

    /// The same color for a site every time (Swift's own hashes change between launches).
    private var monogramColor: Color {
        let hash = host.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.45, brightness: 0.78)
    }
}
