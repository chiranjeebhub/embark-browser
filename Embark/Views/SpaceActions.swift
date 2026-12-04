import SwiftUI

/// What a space's menu opens next to it: one thing at a time, as in Arc.
enum SpaceEdit: String, Identifiable {
    case icon, rename, theme
    var id: String { rawValue }
}

/// A space's menu, the same in the sidebar's space glyphs and on Manage Spaces' cards (as a
/// right-click menu or behind the card's ⋯ button).
struct SpaceMenuItems: View {
    let space: Space
    @Binding var editing: SpaceEdit?
    @Binding var confirmsDelete: Bool
    /// Off on Manage Spaces itself.
    var showsManageSpaces = true
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Change Space Icon…") { editing = .icon }
        Button("Rename Space…") { editing = .rename }
        Button("Edit Theme Color…") { editing = .theme }
        Menu("Set Profile") {
            Picker("Profile", selection: Binding(get: { space.profileID }, set: { id in
                for page in store.setProfile(id, for: space.id) { pool.close(page) }
            })) {
                ForEach(store.profiles.filter { $0.isPrivate != true }) { profile in Text(profile.name).tag(profile.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Edit Profiles…") { openSettings(.profiles) }
        }
        Divider()
        Button("New Folder") {
            store.selectSpace(space.id)
            store.addFolder()
        }
        if showsManageSpaces {
            Divider()
            Button("Manage Spaces…") {
                withAnimation(.snappy(duration: 0.2)) {
                    store.librarySection = .spaces
                    store.isLibraryOpen = true
                }
            }
        }
        Divider()
        Button("Delete Space…", role: .destructive) { confirmsDelete = true }
            .disabled(store.spaces.count < 2)
    }
}

extension View {
    /// The popovers and the delete confirmation a space's menu opens.
    func spaceEditing(_ space: Space, editing: Binding<SpaceEdit?>, confirmsDelete: Binding<Bool>,
                      arrowEdge: Edge = .top) -> some View {
        modifier(SpaceEditing(space: space, editing: editing, confirmsDelete: confirmsDelete, arrowEdge: arrowEdge))
    }
}

private struct SpaceEditing: ViewModifier {
    let space: Space
    @Binding var editing: SpaceEdit?
    @Binding var confirmsDelete: Bool
    let arrowEdge: Edge
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool

    func body(content: Content) -> some View {
        content
            .popover(item: $editing, arrowEdge: arrowEdge) { edit in
                switch edit {
                case .icon:
                    IconPicker(icon: Binding(get: { store.spaces.first { $0.id == space.id }?.icon },
                                             set: { store.setIcon($0, for: space.id) }),
                               name: space.name, accent: space.accent)
                case .rename:
                    RenameSpacePopover(space: space) { editing = nil }
                case .theme:
                    ThemePicker(theme: Binding(get: { store.spaces.first { $0.id == space.id }?.resolvedTheme ?? space.resolvedTheme },
                                               set: { theme in store.updateSpace(space.id) { $0.theme = theme } }))
                        .padding(14)
                }
            }
            .confirmationDialog("Delete “\(space.name)”?", isPresented: $confirmsDelete) {
                if let profile = store.profileOnlyUsed(by: space) {
                    Button("Delete Space and “\(profile.name)” Profile", role: .destructive) {
                        let removed = store.deleteSpaceAndProfile(space.id)
                        for page in removed.pages { pool.close(page) }
                        if let profile = removed.profile { pool.removeData(for: profile) }
                    }
                    Button("Delete Space, Keep Profile") {
                        for page in store.deleteSpace(space.id) { pool.close(page) }
                    }
                } else {
                    Button("Delete Space", role: .destructive) {
                        for page in store.deleteSpace(space.id) { pool.close(page) }
                    }
                }
            } message: {
                if let profile = store.profileOnlyUsed(by: space) {
                    Text("Its tabs, folders and favorites are removed. No other space uses the “\(profile.name)” profile: delete it too to remove its logins, cookies and history.")
                } else {
                    Text("Its tabs, folders and favorites are removed. Its profile and logins stay.")
                }
            }
    }
}

/// Rename Space…: the name, saved on Return or when the popover closes.
private struct RenameSpacePopover: View {
    let space: Space
    let done: () -> Void
    @Environment(BrowserStore.self) private var store
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            SpaceIconView(icon: space.icon, name: name.isEmpty ? space.name : name, size: 15).frame(width: 20)
            TextField("Space name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .focused($focused)
                .onSubmit { save(); done() }
        }
        .padding(.horizontal, 14)
        .frame(width: 240, height: 44)
        .onAppear { name = space.name; focused = true }
        .onDisappear(perform: save)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != store.spaces.first(where: { $0.id == space.id })?.name else { return }
        store.updateSpace(space.id) { $0.name = trimmed }
    }
}
