import ImageIO
import SwiftUI

/// The Library takes the sidebar's place, as in Arc: a rail of sections on the left (Media,
/// Downloads, Spaces, Archived Tabs) and the chosen section's list beside it. The arrow at the
/// rail's foot goes back to the sidebar.
struct LibraryPanel: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(PreferenceKey.sidebarSide) private var sidebarSide = SidebarSide.left
    @State private var query = ""

    static let railWidth: CGFloat = 92
    /// The sidebar is at least this wide while the Library shows.
    static let minWidth: CGFloat = 360

    var body: some View {
        HStack(spacing: 0) {
            LibraryRail()
            Rectangle().fill(.primary.opacity(0.08)).frame(width: 1).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                SearchField(prompt: store.librarySection.searchPrompt, text: $query)
                Group {
                    switch store.librarySection {
                    case .notes: LibraryNotesList(query: query)
                    case .downloads: LibraryDownloadsList(query: query)
                    // Spaces takes over the window instead (see LibrarySpacesWindow).
                    case .spaces: Color.clear
                    case .archived: LibraryArchivedList(query: query)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
        .onChange(of: store.librarySection) { query = "" }
        .onExitCommand { withAnimation(.snappy(duration: 0.2)) { store.isLibraryOpen = false } }
    }

    fileprivate struct RailButton: View {
        let section: LibrarySection
        let isSelected: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VStack(spacing: 6) {
                    Image(systemName: section.symbol).font(.system(size: 19)).frame(height: 24)
                    Text(section.title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(.primary.opacity(isSelected ? 1 : 0.7))
                .frame(maxWidth: .infinity)
                .frame(height: 70)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? Color.hoveredRow(colorScheme) : hovering ? Color.sidebarItem(colorScheme) : .clear)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }

    private struct SearchField: View {
        let prompt: String
        @Binding var text: String
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(.primary.opacity(0.5))
                TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 13))
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.sidebarItem(colorScheme)))
        }
    }
}

/// The Library's sections down the window's edge, and the arrow back to the sidebar.
struct LibraryRail: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(PreferenceKey.sidebarSide) private var sidebarSide = SidebarSide.left

    var body: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            ForEach(LibrarySection.allCases) { section in
                LibraryPanel.RailButton(section: section, isSelected: store.librarySection == section) {
                    withAnimation(.snappy(duration: 0.2)) { store.librarySection = section }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { store.isLibraryOpen = false }
                } label: {
                    Image(systemName: "arrow.left").font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary.opacity(0.7))
                .help("Back to Tabs")
                Spacer()
            }
            .padding(.leading, 6)
            .padding(.bottom, 6)
        }
        // Room for the traffic lights above the sections.
        .padding(.top, sidebarSide == .left ? 44 : 8)
        .padding(.horizontal, 4)
        .frame(width: LibraryPanel.railWidth)
    }
}

// MARK: - Spaces

/// The Library's Spaces section fills the window, as in Arc: the rail, then every space as a
/// tall card in its own theme, listing its folders and tabs. Click a tab or a card's name to
/// go there; drag a card by its name or handle to reorder the spaces, and drag a tab to
/// another place in its card or onto another card to move it to that space.
struct LibrarySpacesWindow: View {
    let theme: SpaceTheme
    @Environment(BrowserStore.self) private var store
    @AppStorage(PreferenceKey.sidebarSide) private var sidebarSide = SidebarSide.left
    /// The card being dragged, where it started in the row, and how far the pointer has moved.
    @State private var dragging: (id: Space.ID, startIndex: Int, translation: CGSize)?
    @Environment(PagePool.self) private var pool
    /// The tab being dragged and where the pointer is on the board.
    @State private var tabDrag: (item: SpaceOutline.Item, location: CGPoint)?
    @State private var rows: [UUID: SpaceOutline.Row] = [:]
    @State private var cards: [Space.ID: CGRect] = [:]

    fileprivate static let board = "library-spaces-board"

    private static let cardWidth: CGFloat = 240
    private static let cardSpacing: CGFloat = 20

    var body: some View {
        HStack(spacing: 0) {
            if sidebarSide == .left { LibraryRail() }
            ScrollView(.horizontal) {
                HStack(spacing: Self.cardSpacing) {
                    ForEach(store.spaces) { space in
                        SpaceCard(space: space, isDragging: dragging?.id == space.id,
                                  draggedTab: tabDrag?.item.id,
                                  onDragChanged: { drag(space.id, by: $0) }, onDragEnded: endDrag,
                                  onTabDragChanged: { item, location in tabDrag = (item, location) },
                                  onTabDragEnded: endTabDrag)
                            .frame(width: Self.cardWidth)
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: BoardCardFrames.self,
                                                           value: [space.id: proxy.frame(in: .named(Self.board))])
                                }
                            }
                            .offset(offset(for: space.id))
                            .zIndex(dragging?.id == space.id ? 1 : 0)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 44)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.never)
            if sidebarSide == .right { LibraryRail() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(BoardRowFrames.self) { rows = $0 }
        .onPreferenceChange(BoardCardFrames.self) { cards = $0 }
        .overlay { tabDragOverlay }
        .coordinateSpace(.named(Self.board))
        .background { ThemeBackground(theme: theme).ignoresSafeArea() }
    }

    /// Where the dragged tab would land: in the card under the pointer, by the row it's over.
    private var tabDrop: SpaceOutline.Drop? {
        guard let tabDrag, let card = cards.first(where: { $0.value.contains(tabDrag.location) }),
              let space = store.spaces.first(where: { $0.id == card.key }) else { return nil }
        return SpaceOutline.drop(of: tabDrag.item.id, atY: tabDrag.location.y, rows: Array(rows.values), in: space)
    }

    /// The tab under the pointer as it's carried, and the mark where it will land: a line
    /// between rows, or the folder it goes into lit up.
    @ViewBuilder private var tabDragOverlay: some View {
        if let tabDrag {
            ZStack(alignment: .topLeading) {
                Color.clear
                if let drop = tabDrop, let card = cards[drop.space] {
                    if let lineY = drop.lineY {
                        Capsule().fill(.white.opacity(0.9))
                            .frame(width: max(card.width - 36, 0), height: 2)
                            .shadow(color: .black.opacity(0.3), radius: 1)
                            .position(x: card.midX, y: lineY)
                    } else if let folder = drop.folder, let frame = rows[folder]?.frame {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.8), lineWidth: 1.5)
                            .frame(width: frame.width, height: max(frame.height - 2 * TabListLayout.highlightInset, 0))
                            .position(x: frame.midX, y: frame.midY)
                    }
                }
                HStack(spacing: 8) {
                    if case .tab(let url, _) = tabDrag.item.kind { FaviconView(url: url, size: 18) }
                    Text(tabDrag.item.title).lineLimit(1).font(.system(size: 13))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .frame(width: 200, height: 35)
                .background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                .position(x: tabDrag.location.x + 80, y: tabDrag.location.y)
            }
            .allowsHitTesting(false)
        }
    }

    /// Drops the tab where the mark shows; let go anywhere else and it stays where it was.
    private func endTabDrag() {
        let drop = tabDrop, id = tabDrag?.item.id
        tabDrag = nil
        guard let drop, let id else { return }
        var changedProfile = false
        withAnimation(.snappy(duration: 0.25)) {
            changedProfile = store.moveTab(id, toSpace: drop.space, folder: drop.folder, before: drop.anchor)
        }
        // Its page was signed in as the old space's profile; it loads again as the new one.
        if changedProfile { pool.close(id) }
    }

    /// The dragged card stays under the pointer, up and down as well as across: its offset is
    /// the pointer's travel, less the slots it has already moved through.
    private func offset(for id: Space.ID) -> CGSize {
        guard let dragging, dragging.id == id, let index = store.spaces.firstIndex(where: { $0.id == id }) else { return .zero }
        let slots = CGFloat(index - dragging.startIndex) * (Self.cardWidth + Self.cardSpacing)
        return CGSize(width: dragging.translation.width - slots, height: dragging.translation.height)
    }

    /// Follows the pointer, and once the card is more than halfway over a neighbor, the two
    /// swap places so the others slide out of its way.
    private func drag(_ id: Space.ID, by translation: CGSize) {
        guard let index = store.spaces.firstIndex(where: { $0.id == id }) else { return }
        let startIndex = dragging?.id == id ? dragging?.startIndex ?? index : index
        dragging = (id, startIndex, translation)
        let target = SpaceOutline.dropIndex(start: startIndex, translation: translation.width,
                                            pitch: Self.cardWidth + Self.cardSpacing, count: store.spaces.count)
        if target != index {
            withAnimation(.snappy(duration: 0.25)) { store.moveSpace(id, to: store.spaces[target].id) }
        }
    }

    private func endDrag() {
        withAnimation(.snappy(duration: 0.25)) { dragging = nil }
    }
}

/// Where each row of every card is on the board, by the row's tab or folder (or, for the line
/// between folders and loose tabs, its space).
private struct BoardRowFrames: SwiftUI.PreferenceKey {
    static let defaultValue: [UUID: SpaceOutline.Row] = [:]
    static func reduce(value: inout [UUID: SpaceOutline.Row], nextValue: () -> [UUID: SpaceOutline.Row]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct BoardCardFrames: SwiftUI.PreferenceKey {
    static let defaultValue: [Space.ID: CGRect] = [:]
    static func reduce(value: inout [Space.ID: CGRect], nextValue: () -> [Space.ID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct SpaceCard: View {
    let space: Space
    /// The card is being dragged to a new place among the spaces.
    let isDragging: Bool
    /// The tab being dragged on the board, dimmed where it still sits.
    let draggedTab: BrowserTab.ID?
    /// How far the pointer has moved since the drag began.
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void
    /// A tab of this card is dragged: the tab, and where the pointer is on the board.
    let onTabDragChanged: (SpaceOutline.Item, CGPoint) -> Void
    let onTabDragEnded: () -> Void
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.colorScheme) private var systemScheme
    @State private var editing: SpaceEdit?
    @State private var confirmsDelete = false

    /// Dragging the card's name or its handle moves the card. Measured in the window, so the
    /// card moving under the pointer doesn't feed back into the drag.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { onDragChanged($0.translation) }
            .onEnded { _ in onDragEnded() }
    }

    private var scheme: ColorScheme {
        switch space.resolvedTheme.appearance {
        case .light: .light
        case .dark: .dark
        case .system: systemScheme
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(SpaceOutline.pinned(in: space)) { row(for: $0) }
                    Rectangle().fill(.primary.opacity(0.15)).frame(height: 1)
                        .padding(.horizontal, 6)
                        .frame(height: TabListLayout.dividerHeight)
                        .background { rowFrame(id: space.id, item: nil) }
                    ForEach(SpaceOutline.today(in: space)) { row(for: $0) }
                }
            }
            .scrollIndicators(.never)
            footer
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ThemeBackground(theme: space.resolvedTheme, panel: true) }
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(space.id == store.selectedSpaceID ? 0.35 : 0.08), lineWidth: 1)
        }
        // Lifted off the row while it's carried.
        .shadow(color: .black.opacity(isDragging ? 0.4 : 0.25), radius: isDragging ? 26 : 14, y: isDragging ? 14 : 6)
        .scaleEffect(isDragging ? 1.02 : 1)
        .animation(.snappy(duration: 0.18), value: isDragging)
        .environment(\.colorScheme, scheme)
        .contextMenu { SpaceMenuItems(space: space, editing: $editing, confirmsDelete: $confirmsDelete, showsManageSpaces: false) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            SpaceIconView(icon: space.icon, name: space.name, size: 14).frame(width: 18)
            Text(space.name).lineLimit(1).fontWeight(.semibold)
            Spacer(minLength: 0)
            Button { editing = .theme } label: {
                Image(systemName: "paintbrush.pointed.fill").font(.system(size: 12))
                    .frame(width: 24, height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Edit Theme Color")
        }
        .spaceEditing(space, editing: $editing, confirmsDelete: $confirmsDelete, arrowEdge: .bottom)
        .foregroundStyle(.primary.opacity(0.55))
        .padding(.horizontal, 9)
        .frame(height: TabListLayout.rowHeight)
        .contentShape(.rect)
        .onTapGesture { open(tab: nil) }
        .gesture(moveGesture)
    }

    private var footer: some View {
        HStack {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").font(.system(size: 13))
                .frame(width: 26, height: 26).contentShape(.rect)
                .gesture(moveGesture)
                .help("Drag to reorder")
            Spacer()
            Menu {
                Button("Open Space") { open(tab: nil) }
                Divider()
                SpaceMenuItems(space: space, editing: $editing, confirmsDelete: $confirmsDelete, showsManageSpaces: false)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14)).frame(width: 26, height: 26).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .foregroundStyle(.primary.opacity(0.6))
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    @ViewBuilder private func row(for item: SpaceOutline.Item) -> some View {
        HStack(spacing: 8) {
            switch item.kind {
            case .folder(let isOpen):
                FolderGlyph(isOpen: isOpen).foregroundStyle(.primary.opacity(0.9))
                Text(item.title).lineLimit(1).fontWeight(.semibold)
            case .tab(let url, let isUnloaded):
                FaviconView(url: url, size: 18).opacity(isUnloaded ? 0.5 : 1)
                Text(item.title).lineLimit(1).opacity(isUnloaded ? 0.5 : 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 9 + CGFloat(item.depth) * 16)
        .padding(.trailing, 9)
        .frame(height: TabListLayout.rowHeight)
        .modifier(BoardRowHover(isOn: item.tabID != nil))
        .opacity(draggedTab == item.id ? 0.35 : 1)
        .background { rowFrame(id: item.id, item: item) }
        .onTapGesture { if let id = item.tabID { open(tab: id) } }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(LibrarySpacesWindow.board))
            .onChanged { if item.tabID != nil { onTabDragChanged(item, $0.location) } }
            .onEnded { _ in if item.tabID != nil { onTabDragEnded() } })
    }

    /// Reports where a row is on the board, for working out where a dragged tab would land.
    private func rowFrame(id: UUID, item: SpaceOutline.Item?) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: BoardRowFrames.self, value: [
                id: SpaceOutline.Row(space: space.id, item: item, frame: proxy.frame(in: .named(LibrarySpacesWindow.board))),
            ])
        }
    }

    private func open(tab: BrowserTab.ID?) {
        withAnimation(.snappy(duration: 0.2)) {
            store.selectSpace(space.id)
            if let tab { store.selectTab(tab) }
            store.isLibraryOpen = false
        }
    }

    private struct BoardRowHover: ViewModifier {
        let isOn: Bool
        @Environment(\.colorScheme) private var colorScheme
        @State private var hovering = false

        func body(content: Content) -> some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isOn && hovering ? Color.hoveredRow(colorScheme) : .clear)
                        .padding(.vertical, TabListLayout.highlightInset)
                }
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Shared pieces

/// A date heading, then its rows.
private struct LibraryGroupedList<Item: Identifiable, Row: View>: View {
    let groups: [(title: String, items: [Item])]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(groups, id: \.title) { group in
                    Text(group.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.5))
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                    ForEach(group.items) { item in row(item) }
                }
            }
            .padding(.bottom, 20)
        }
        .scrollIndicators(.never)
    }
}

private struct LibraryEmpty: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.primary.opacity(0.45))
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6)).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A row's flat card, lighter under the pointer.
private struct LibraryRowBackground: ViewModifier {
    /// The row that's open: lit up like the rail's chosen section, with no outline.
    var isSelected = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(colorScheme == .dark ? 0.2 : 0.55)
                          : hovering ? Color.hoveredRow(colorScheme) : Color.sidebarItem(colorScheme))
                    .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 3, y: 1)
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

/// A file on disk: thumbnail, name and when it was changed. Click opens it, and it drags out
/// into a page or another app.
private struct LibraryFileRow: View {
    let file: LibraryFile

    var body: some View {
        HStack(spacing: 10) {
            FileThumbnail(url: file.url)
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Text(file.modified, format: .dateTime.day().month().hour().minute())
                    .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55))
            }
            Spacer(minLength: 0)
        }
        .modifier(LibraryRowBackground())
        .onTapGesture { NSWorkspace.shared.open(file.url) }
        .onDrag { NSItemProvider(contentsOf: file.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(file.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([file.url as NSURL])
            }
        }
    }
}

/// A small picture of the file, made off the main thread and cached in memory; the file's
/// icon until it's ready (and for kinds that have no picture).
private struct FileThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    @MainActor
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 250
        return cache
    }()

    var body: some View {
        let shown = image ?? Self.cache.object(forKey: url as NSURL)
        Group {
            if let shown {
                Image(nsImage: shown).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .task(id: url) {
            if let cached = Self.cache.object(forKey: url as NSURL) {
                image = cached
                return
            }
            let url = url
            let made = await Task.detached(priority: .utility) { Thumbnail.make(for: url, maxPixels: 132) }.value
            if let made {
                Self.cache.setObject(made.image, forKey: url as NSURL)
                image = made.image
            }
        }
    }

    /// NSImage isn't Sendable; this one is made once and only read afterwards.
    private struct Thumbnail: @unchecked Sendable {
        let image: NSImage

        static func make(for url: URL, maxPixels: Int) -> Thumbnail? {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return Thumbnail(image: NSImage(cgImage: cgImage, size: .zero))
        }
    }
}

/// Reads a folder listing off the main thread, again each time the Library section appears.
private func loadFiles(in folders: [URL], extensions: Set<String>? = nil) async -> [LibraryFile] {
    await Task.detached(priority: .userInitiated) { LibraryFiles.recent(in: folders, extensions: extensions) }.value
}

// MARK: - Sections

/// Every note in every space, last used first, like a notes app: click one and it opens on
/// the right, where the page would be, with the list staying here.
private struct LibraryNotesList: View {
    let query: String
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let notes = LibraryNotes.items(in: store.spaces, matching: query)
        VStack(alignment: .leading, spacing: 6) {
            Button(action: newNote) {
                Label("New Note", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .modifier(LibraryRowBackground())
            if notes.isEmpty {
                LibraryEmpty(symbol: "note.text", title: query.isEmpty ? "No Notes" : "No Matches",
                             detail: query.isEmpty ? "Notes you write in any space show up here. Make one with New Note or ⌃N."
                                                   : "No note mentions “\(query)”.")
            } else {
                LibraryGroupedList(groups: LibraryNotes.groups(notes)) { note in
                    LibraryNoteRow(note: note, isSelected: note.id == store.libraryNoteID)
                        .onTapGesture { store.libraryNoteID = note.id }
                        .contextMenu {
                            Button(note.tab.isPinnedNote == true ? "Unpin Note" : "Pin Note") {
                                withAnimation(.snappy(duration: 0.2)) { store.togglePinnedNote(note.id) }
                            }
                            Button("Show in Space") { showInSpace(note) }
                            Divider()
                            Button("Delete Note", role: .destructive) {
                                withAnimation(.snappy(duration: 0.2)) { store.deleteNote(note.id) }
                            }
                        }
                }
            }
        }
        // The newest note shows when the section opens, as in a notes app.
        .onAppear {
            if store.libraryNoteID.flatMap(store.noteTab) == nil { store.libraryNoteID = notes.first?.id }
        }
    }

    private func newNote() {
        withAnimation(.snappy(duration: 0.2)) { store.libraryNoteID = store.addNote() }
    }

    private func showInSpace(_ note: LibraryNotes.Item) {
        withAnimation(.snappy(duration: 0.2)) {
            store.selectSpace(note.spaceID)
            store.selectTab(note.id)
            store.isLibraryOpen = false
        }
    }
}

private struct LibraryNoteRow: View {
    let note: LibraryNotes.Item
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "note.text")
                .font(.system(size: 14))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(note.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if note.tab.isPinnedNote == true {
                        Spacer(minLength: 0)
                        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.5))
                    }
                }
                if !note.preview.isEmpty {
                    Text(note.preview).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.65)).lineLimit(2)
                }
                HStack(spacing: 5) {
                    SpaceIconView(icon: note.spaceIcon, name: note.spaceName, size: 10).frame(width: 12)
                    Text(note.spaceName)
                    Text("·")
                    Text(note.tab.lastActive, format: .relative(presentation: .named))
                }
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.5))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .modifier(LibraryRowBackground(isSelected: isSelected))
    }
}

/// Downloads in progress, then what's in the Downloads folder.
private struct LibraryDownloadsList: View {
    let query: String
    @Environment(PagePool.self) private var pool
    @State private var files: [LibraryFile] = []
    @State private var loaded = false

    var body: some View {
        let active = pool.activeDownloads
        let shown = files.filter { LibraryGroups.matches($0.name, query: query) }
        VStack(alignment: .leading, spacing: 4) {
            if !active.isEmpty {
                VStack(spacing: 2) { ForEach(active) { DownloadRow(download: $0) } }
            }
            if shown.isEmpty && active.isEmpty && loaded {
                LibraryEmpty(symbol: "arrow.down.circle", title: "No Downloads",
                             detail: query.isEmpty ? "Files you download show up here." : "Nothing matches “\(query)”.")
            } else {
                LibraryGroupedList(groups: LibraryGroups.grouped(shown) { $0.modified }) { LibraryFileRow(file: $0) }
            }
            Button("Show in Finder") { NSWorkspace.shared.open(PagePool.downloadsFolder) }
                .buttonStyle(.borderless).font(.system(size: 12))
                .padding(.bottom, 8)
        }
        // Listed again whenever a download starts or finishes.
        .task(id: "\(pool.downloadStartCount)-\(active.count)") {
            files = await loadFiles(in: [PagePool.downloadsFolder])
            loaded = true
        }
    }
}

/// The space's closed and archived tabs, newest first: click one to open it again.
private struct LibraryArchivedList: View {
    let query: String
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let closed = (store.selectedSpace?.recentlyClosed ?? []).reversed()
            .filter { LibraryGroups.matches($0.displayTitle, query: query) || LibraryGroups.matches($0.url.absoluteString, query: query) }
        if closed.isEmpty {
            LibraryEmpty(symbol: "archivebox", title: "No Archived Tabs",
                         detail: query.isEmpty ? "Tabs you close or clear in this space are kept here." : "Nothing matches “\(query)”.")
        } else {
            LibraryGroupedList(groups: LibraryGroups.grouped(Array(closed)) { $0.lastActive }) { tab in
                HStack(spacing: 10) {
                    FaviconView(url: tab.url, size: 18).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tab.displayTitle).font(.system(size: 13)).lineLimit(1)
                        Text(tab.url.host() ?? tab.url.absoluteString).font(.system(size: 11))
                            .foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .modifier(LibraryRowBackground())
                .onTapGesture {
                    withAnimation(.snappy(duration: 0.2)) {
                        store.reopenClosedTab(tab.id)
                        store.isLibraryOpen = false
                    }
                }
            }
        }
    }
}
