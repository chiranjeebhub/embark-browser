import SwiftUI

/// A note, where a page would be: a plain sheet to type on. Its first line names the tab.
struct NoteView: View {
    let tab: BrowserTab
    @Environment(BrowserStore.self) private var store
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            TextEditor(text: Binding(get: { tab.note ?? "" }, set: { store.updateNote(tab.id, text: $0) }))
                .font(.system(size: 16))
                .lineSpacing(5)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .focused($focused)
                .frame(maxWidth: 720, minHeight: 420, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    if (tab.note ?? "").isEmpty {
                        Text("Start typing. The first line names this note.")
                            .font(.system(size: 16)).foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity)
        }
        .background(.background)
        .onAppear { if (tab.note ?? "").isEmpty { focused = true } }
    }
}
