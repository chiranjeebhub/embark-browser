import SwiftUI

/// The ⌃Tab switcher: recently used pages in a row of tiles over the window, the highlighted
/// one tinted with the space's color. A quick ⌃Tab flips pages without it ever showing.
struct TabSwitcherView: View {
    let switcher: TabSwitcher
    let space: Space
    @Environment(BrowserStore.self) private var store
    @State private var isShown = false

    var body: some View {
        ZStack {
            if isShown {
                HStack(spacing: 6) {
                    ForEach(Array(switcher.tabIDs.enumerated()), id: \.element) { index, id in
                        if let tab = space.pageTab(id) {
                            tile(tab, isHighlighted: index == switcher.index)
                                .onTapGesture {
                                    store.tabSwitcher?.index = index
                                    store.commitTabSwitcher()
                                }
                        }
                    }
                }
                .padding(10)
                .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
                .padding(40)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.09), value: switcher.index)
        .animation(.easeOut(duration: 0.10), value: isShown)
        .task {
            // Held long enough to choose: show the tiles.
            try? await Task.sleep(for: .milliseconds(85))
            isShown = true
        }
    }

    private func tile(_ tab: BrowserTab, isHighlighted: Bool) -> some View {
        VStack(spacing: 8) {
            FaviconView(url: tab.url, size: 28)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.06)))
            Text(tab.displayTitle)
                .font(.system(size: 11, weight: isHighlighted ? .semibold : .regular))
                .animation(nil, value: isHighlighted)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 28, alignment: .top)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .frame(width: 112)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(space.accent.opacity(0.28))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(space.accent.opacity(0.55), lineWidth: 1))
            }
        }
        .contentShape(.rect)
    }
}

/// "Copied Current URL" and the like: a bright blue pill that drops in from the top of the
/// window, as in Arc.
struct ToastView: View {
    let toast: Toast
    @Environment(BrowserStore.self) private var store

    /// Arc's toast blue.
    static let fill = Color(red: 0.059, green: 0.090, blue: 0.910)

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol).font(.system(size: 12, weight: .semibold))
            Text(toast.message).font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(Capsule().fill(Self.fill))
        .shadow(color: Self.fill.opacity(0.35), radius: 14, y: 6)
        .allowsHitTesting(false)
        .task(id: toast.id) {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled, store.toast?.id == toast.id { store.toast = nil }
        }
    }
}
