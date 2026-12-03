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
            rail
            Rectangle().fill(.primary.opacity(0.08)).frame(width: 1).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                SearchField(prompt: store.librarySection.searchPrompt, text: $query)
                Group {
                    switch store.librarySection {
                    case .media: LibraryMediaList(query: query)
                    case .downloads: LibraryDownloadsList(query: query)
                    case .spaces: LibrarySpacesList(query: query)
                    case .archived: LibraryArchivedList(query: query)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
        .onChange(of: store.librarySection) { query = "" }
        .onExitCommand { close() }
    }

    private var rail: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            ForEach(LibrarySection.allCases) { section in
                RailButton(section: section, isSelected: store.librarySection == section) {
                    store.librarySection = section
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button(action: close) {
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
        .padding(.top, sidebarSide == .left ? 36 : 8)
        .padding(.horizontal, 4)
        .frame(width: Self.railWidth)
    }

    private func close() {
        withAnimation(.snappy(duration: 0.2)) { store.isLibraryOpen = false }
    }

    private struct RailButton: View {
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering ? Color.hoveredRow(colorScheme) : Color.sidebarItem(colorScheme))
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

/// A small picture of the file, made off the main thread; the file's icon until it's ready
/// (and for kinds that have no picture).
private struct FileThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .task(id: url) {
            let url = url
            let made = await Task.detached(priority: .utility) { Thumbnail.make(for: url, maxPixels: 132) }.value
            image = made?.image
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

/// Screenshots, pictures and recordings from Desktop and Downloads. Off until asked for, since
/// macOS asks before an app may read those folders.
private struct LibraryMediaList: View {
    let query: String
    @AppStorage(PreferenceKey.showsLibraryMedia) private var showsMedia = false
    @State private var files: [LibraryFile] = []
    @State private var loaded = false

    var body: some View {
        if !showsMedia {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                Text("Your Media in the Library").font(.system(size: 14, weight: .semibold))
                Text("Grab screenshots, images and videos from your Desktop and Downloads without leaving Embark.")
                    .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(.primary.opacity(0.75))
                Button { showsMedia = true } label: {
                    Text("Show Media").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.borderedProminent)
                Label("Media never leaves your computer.", systemImage: "lock.shield")
                    .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55))
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.primary.opacity(0.08)))
            .padding(.top, 40)
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            let shown = files.filter { LibraryGroups.matches($0.name, query: query) }
            Group {
                if shown.isEmpty && loaded {
                    LibraryEmpty(symbol: "photo.on.rectangle.angled", title: "No Media",
                                 detail: query.isEmpty ? "Screenshots and pictures on your Desktop and in Downloads show up here." : "Nothing matches “\(query)”.")
                } else {
                    LibraryGroupedList(groups: LibraryGroups.grouped(shown) { $0.modified }) { LibraryFileRow(file: $0) }
                }
            }
            .task {
                let home = FileManager.default.homeDirectoryForCurrentUser
                files = await loadFiles(in: [home.appending(path: "Desktop"), PagePool.downloadsFolder],
                                        extensions: LibraryFiles.mediaExtensions)
                loaded = true
            }
        }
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

/// Every space: click one to go to it.
private struct LibrarySpacesList: View {
    let query: String
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let spaces = store.spaces.filter { LibraryGroups.matches($0.name, query: query) }
        ScrollView {
            VStack(spacing: 4) {
                ForEach(spaces) { space in
                    HStack(spacing: 10) {
                        SpaceIconView(icon: space.icon, name: space.name, size: 16).frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(space.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(Self.summary(space)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55))
                        }
                        Spacer(minLength: 0)
                        if space.id == store.selectedSpaceID {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.primary.opacity(0.6))
                        }
                    }
                    .modifier(LibraryRowBackground())
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.2)) {
                            store.selectSpace(space.id)
                            store.isLibraryOpen = false
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.never)
    }

    private static func summary(_ space: Space) -> String {
        let tabs = space.tabs.count
        let favorites = space.favorites.count
        return "\(tabs) tab\(tabs == 1 ? "" : "s"), \(favorites) favorite\(favorites == 1 ? "" : "s")"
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
