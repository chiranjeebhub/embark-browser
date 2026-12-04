import SwiftUI

/// File ▸ New Quick Note (⌃⇧N): a small window floating over the others, to jot something
/// down without leaving the page. It's an ordinary note, so it shows in the Library's Notes;
/// closed without a word in it, it's thrown away.
struct QuickNoteWindow: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var noteID: BrowserTab.ID?

    var body: some View {
        VStack(spacing: 0) {
            header
            if let id = noteID, let note = store.noteTab(id) {
                NoteView(tab: note)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 320, minHeight: 220)
        .background(.background)
        .ignoresSafeArea()
        .onAppear {
            if noteID.flatMap(store.noteTab) == nil { noteID = store.addNote() }
        }
        .onDisappear {
            if let noteID { store.discardEmptyNote(noteID) }
            noteID = nil
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            // Room for the traffic lights.
            Color.clear.frame(width: 64, height: 1)
            Text("Quick Note").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Spacer()
            if let id = noteID, let note = store.noteTab(id) {
                Button { store.togglePinnedNote(id) } label: {
                    Image(systemName: note.isPinnedNote == true ? "pin.fill" : "pin")
                }
                .help(note.isPinnedNote == true ? "Unpin Note" : "Pin Note")
                Button { openInLibrary(id) } label: { Image(systemName: "sidebar.left") }
                    .help("Open in the Library's Notes")
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    /// Shows the note in the front browser window's Library, beside the other notes.
    private func openInLibrary(_ id: BrowserTab.ID) {
        guard let browser = pool.store else { return }
        withAnimation(.snappy(duration: 0.2)) {
            browser.openLibrary(.notes)
            browser.libraryNoteID = id
        }
        dismissWindow(id: "quick-note")
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
}
