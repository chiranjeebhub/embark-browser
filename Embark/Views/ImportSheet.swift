import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ General ▸ Import… (and onboarding): another browser's bookmarks become a folder
/// of unloaded tabs in a space.
struct ImportSheet: View {
    var onImported: ((Int) -> Void)?

    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.arc
    /// The other browser's profile folder, for Chrome, Brave and Edge.
    @State private var browserProfile = ""
    @State private var profiles: [(directory: String, name: String)] = []
    @State private var isBrowserInstalled = false
    @State private var spaceID: Space.ID?
    @State private var file: URL?
    @State private var result: Result<ImportedFolder, BookmarkImportError>?
    @State private var imported: Int?

    enum Source: String, CaseIterable, Identifiable {
        case arc, chrome, brave, edge, safari, file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .arc: "Arc"
            case .chrome: "Chrome"
            case .brave: "Brave"
            case .edge: "Edge"
            case .safari: "Safari"
            case .file: "File"
            }
        }

        var symbol: String {
            switch self {
            case .arc: "sparkle"
            case .chrome, .brave, .edge: "globe"
            case .safari: "safari"
            case .file: "doc.text"
            }
        }

        /// The browser's data folder in `~/Library`, if any.
        var dataFolder: URL? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let support = home.appending(path: "Library/Application Support")
            switch self {
            case .arc: return support.appending(path: "Arc")
            case .chrome: return support.appending(path: "Google/Chrome")
            case .brave: return support.appending(path: "BraveSoftware/Brave-Browser")
            case .edge: return support.appending(path: "Microsoft Edge")
            case .safari: return home.appending(path: "Library/Safari")
            case .file: return nil
            }
        }

        var isChromium: Bool {
            switch self {
            case .chrome, .brave, .edge: true
            case .arc, .safari, .file: false
            }
        }

        /// The file name to hint when the user picks it manually through an open panel.
        var bookmarkFileHint: String {
            switch self {
            case .arc: "StorableSidebar.json"
            case .chrome, .brave, .edge: "Default/Bookmarks"
            case .safari: "Bookmarks.plist"
            case .file: "exported HTML or Bookmarks"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import Bookmarks").font(.system(size: 15, weight: .bold))
                Text("Each bookmark folder becomes a sidebar folder. Pages stay unloaded until you open them.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(Source.allCases) { item in
                    Button { pick(item) } label: {
                        VStack(spacing: 7) {
                            Image(systemName: item.symbol).font(.system(size: 19))
                            Text(item.title).font(.system(size: 11.5))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 68)
                        .background(source == item ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06), in: .rect(cornerRadius: 11))
                        .overlay {
                            if source == item { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentColor, lineWidth: 2) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }

            sourceDetail

            HStack {
                Text("Add to space").foregroundStyle(.secondary)
                Spacer()
                Picker("Add to space", selection: $spaceID) {
                    ForEach(store.spaces) { Text($0.name).tag(Space.ID?.some($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            }

            preview

            HStack {
                Spacer()
                if let imported {
                    Label("Added \(imported) bookmarks", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.green)
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Import", action: importNow)
                        .keyboardShortcut(.defaultAction)
                        .disabled(bookmarks == nil || spaceID == nil)
                }
            }
        }
        .foregroundStyle(.primary)
        .padding(22)
        .frame(width: 540)
        .onAppear {
            spaceID = store.selectedSpaceID ?? store.spaces.first?.id
            let defaults = UserDefaults.standard
            let pending = defaults.string(forKey: PreferenceKey.pendingImportSource).flatMap(Source.init(rawValue:))
            defaults.removeObject(forKey: PreferenceKey.pendingImportSource)
            pick(pending ?? bestInitialSource())
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if case .failure(.needsFullDiskAccess)? = result {
                pick(source)
            }
        }
    }

    private var bookmarks: ImportedFolder? {
        if case .success(let folder)? = result, folder.bookmarkCount > 0 { return folder }
        return nil
    }

    @ViewBuilder private var sourceDetail: some View {
        if case .failure(.needsFullDiskAccess)? = result {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.fill").foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS keeps \(source.title)’s bookmarks private. In Privacy Settings, click + under Full Disk Access, add Kite, then quit and reopen Kite. Or choose \(source.title)’s \(source.bookmarkFileHint) file directly.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        Button("Choose File…") { chooseFile(startingAt: source.dataFolder) }
                            .buttonStyle(.link)
                        Button("Privacy Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                        .buttonStyle(.link)
                        Button("Quit & Reopen Kite") {
                            // macOS applies Full Disk Access only when Kite starts again.
                            UserDefaults.standard.set(source.rawValue, forKey: PreferenceKey.pendingImportSource)
                            AppRelauncher.relaunch()
                        }
                        .buttonStyle(.link)
                    }
                    .font(.system(size: 12))
                }
            }
            .padding(12)
            .background(.yellow.opacity(0.1), in: .rect(cornerRadius: 10))
        } else if source.isChromium {
            if !isBrowserInstalled {
                Text("\(source.title) isn’t set up on this Mac.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else if profiles.count > 1 {
                HStack {
                    Text("\(source.title) profile").foregroundStyle(.secondary)
                    Spacer()
                    Picker("\(source.title) profile", selection: $browserProfile) {
                        ForEach(profiles, id: \.directory) { Text($0.name).tag($0.directory) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: browserProfile) { load() }
                }
            }
        } else if source == .arc && !isBrowserInstalled {
            Text("Arc isn’t set up on this Mac.").font(.system(size: 12)).foregroundStyle(.secondary)
        } else if source == .file {
            HStack {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(file?.lastPathComponent ?? "No file chosen").lineLimit(1)
                Spacer()
                Button("Choose File…") { chooseFile(startingAt: nil) }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        if let bookmarks {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(bookmarks.bookmarkCount) bookmarks in \(bookmarks.folderCount) folders")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                ForEach(Array(previewRows(bookmarks).prefix(7).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 7) {
                        Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(row.name).lineLimit(1)
                        Spacer()
                        Text("\(row.count)").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .padding(.leading, CGFloat(row.level) * 18)
                    .frame(height: 22)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
        } else if case .failure(.needsFullDiskAccess)? = result {
            EmptyView()
        } else if case .failure(.unreadable)? = result {
            Text("Those bookmarks couldn’t be read.").font(.system(size: 12)).foregroundStyle(.secondary)
        } else if result != nil {
            Text("No bookmarks to import.").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// The top folders and the ones inside them.
    private func previewRows(_ root: ImportedFolder) -> [(name: String, count: Int, level: Int)] {
        root.folders.flatMap { folder in
            [(folder.name, folder.bookmarkCount, 0)] + folder.folders.map { ($0.name, $0.bookmarkCount, 1) }
        }
    }

    /// Picks the first installed browser whose bookmarks can be read right away, falling back
    /// to the first installed browser, or Chrome.
    private func bestInitialSource() -> Source {
        let browsers: [Source] = [.arc, .chrome, .brave, .edge, .safari]
        for candidate in browsers where canReadBookmarks(from: candidate) {
            return candidate
        }
        for candidate in browsers {
            if let folder = candidate.dataFolder, FileManager.default.fileExists(atPath: folder.path) {
                return candidate
            }
        }
        return .chrome
    }

    private func canReadBookmarks(from candidate: Source) -> Bool {
        guard let folder = candidate.dataFolder else { return false }
        switch candidate {
        case .arc:
            guard let data = try? Data(contentsOf: folder.appending(path: "StorableSidebar.json")),
                  let parsed = try? BookmarkImport.arc(data) else { return false }
            return parsed.bookmarkCount > 0
        case .chrome, .brave, .edge:
            guard let found = try? readChromiumProfiles(in: folder), let first = found.first,
                  let data = try? Data(contentsOf: folder.appending(path: first.directory).appending(path: "Bookmarks")),
                  let parsed = try? BookmarkImport.chromium(data, name: candidate.title) else { return false }
            return parsed.bookmarkCount > 0
        case .safari:
            guard let data = try? Data(contentsOf: folder.appending(path: "Bookmarks.plist")),
                  let parsed = try? BookmarkImport.safari(data) else { return false }
            return parsed.bookmarkCount > 0
        case .file:
            return false
        }
    }

    /// Reads Chromium profiles from `Local State`, falling back to `Default` if present.
    /// Rethrows permission errors so macOS App Data Protection is reported accurately.
    private func readChromiumProfiles(in folder: URL) throws -> [(directory: String, name: String)] {
        let localStateURL = folder.appending(path: "Local State")
        do {
            let data = try Data(contentsOf: localStateURL)
            let parsed = BookmarkImport.chromiumProfiles(localState: data)
            if !parsed.isEmpty { return parsed }
        } catch {
            if BookmarkImport.isPermissionError(error) { throw error }
        }
        // Fallback: single-profile install without a readable Local State cache.
        let defaultBookmarks = folder.appending(path: "Default/Bookmarks")
        do {
            _ = try Data(contentsOf: defaultBookmarks)
            return [("Default", "Default")]
        } catch {
            if BookmarkImport.isPermissionError(error) { throw error }
            return []
        }
    }

    private func pick(_ item: Source) {
        source = item
        result = nil
        imported = nil
        profiles = []
        browserProfile = ""
        isBrowserInstalled = item.dataFolder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false

        if item.isChromium, let folder = item.dataFolder {
            guard isBrowserInstalled else { return }
            do {
                profiles = try readChromiumProfiles(in: folder)
                browserProfile = profiles.first?.directory ?? ""
                if profiles.isEmpty {
                    isBrowserInstalled = false
                    return
                }
            } catch {
                if BookmarkImport.isPermissionError(error) {
                    result = .failure(.needsFullDiskAccess)
                    return
                }
                isBrowserInstalled = false
                return
            }
        }
        if item == .file, file == nil { return }
        load()
    }

    private func load() {
        imported = nil
        switch source {
        case .arc:
            guard let folder = source.dataFolder, isBrowserInstalled else { return }
            let sidebarURL = folder.appending(path: "StorableSidebar.json")
            do {
                let data = try Data(contentsOf: sidebarURL)
                result = Result { try BookmarkImport.arc(data) }.mapError { _ in .unreadable }
            } catch {
                if BookmarkImport.isPermissionError(error) {
                    result = .failure(.needsFullDiskAccess)
                } else {
                    isBrowserInstalled = false
                    result = nil
                }
            }
        case .chrome, .brave, .edge:
            guard let folder = source.dataFolder, !browserProfile.isEmpty else { return }
            let bookmarksURL = folder.appending(path: browserProfile).appending(path: "Bookmarks")
            do {
                let data = try Data(contentsOf: bookmarksURL)
                result = Result { try BookmarkImport.chromium(data, name: source.title) }.mapError { _ in .unreadable }
            } catch {
                if BookmarkImport.isPermissionError(error) {
                    result = .failure(.needsFullDiskAccess)
                } else {
                    result = .success(ImportedFolder(name: source.title))
                }
            }
        case .safari:
            guard let folder = source.dataFolder else { return }
            let url = folder.appending(path: "Bookmarks.plist")
            do {
                let data = try Data(contentsOf: url)
                result = Result { try BookmarkImport.safari(data) }.mapError { _ in .unreadable }
            } catch {
                result = BookmarkImport.isPermissionError(error) ? .failure(.needsFullDiskAccess) : .failure(.unreadable)
            }
        case .file:
            guard let file else { result = nil; return }
            let accessed = file.startAccessingSecurityScopedResource()
            defer { if accessed { file.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: file) else {
                result = .failure(.unreadable)
                return
            }
            result = Result { try BookmarkImport.anyFile(data, fallbackName: "Imported Bookmarks") }
                .mapError { _ in .unreadable }
        }
    }

    private func chooseFile(startingAt directory: URL?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        if let directory, FileManager.default.fileExists(atPath: directory.path) {
            panel.directoryURL = directory
            panel.message = "Choose \(source.title)’s \(source.bookmarkFileHint) file, or an exported HTML bookmarks file"
        } else {
            panel.allowedContentTypes = [.html, .json, .propertyList, .data]
            panel.message = "Choose an exported HTML bookmarks file, or a browser’s Bookmarks file"
        }
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            file = url
            source = .file
            load()
        }
        if let keyWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: keyWindow, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func importNow() {
        guard let bookmarks, let spaceID else { return }
        let count = store.importBookmarks(bookmarks, into: spaceID)
        imported = count
        if count > 0 { onImported?(count) }
    }
}
