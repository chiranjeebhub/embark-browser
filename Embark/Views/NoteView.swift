import SwiftUI

/// A note, where a page would be: Markdown styled as it's typed, with "/" for formatting (see
/// `NoteEditor`). Its first line names the tab.
struct NoteView: View {
    let tab: BrowserTab
    @Environment(BrowserStore.self) private var store

    var body: some View {
        NoteEditor(text: Binding(get: { tab.note ?? "" }, set: { store.updateNote(tab.id, text: $0) }),
                   focusOnAppear: (tab.note ?? "").isEmpty)
            // A fresh editor per note, so undo never reaches into another note.
            .id(tab.id)
            .background(.background)
    }
}
