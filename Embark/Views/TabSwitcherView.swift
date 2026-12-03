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
        .animation(.snappy(duration: 0.16), value: switcher.index)
        .animation(.snappy(duration: 0.18), value: isShown)
        .task {
            // Held long enough to choose: show the tiles.
            try? await Task.sleep(for: .milliseconds(140))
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

/// "Copied URL" and the like: a small pill that drops in from the top of the window.
struct ToastView: View {
    let toast: Toast
    @Environment(BrowserStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol).font(.system(size: 12, weight: .semibold))
            Text(toast.message).font(.system(size: 13, weight: .medium))
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .allowsHitTesting(false)
        .task(id: toast.id) {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled, store.toast?.id == toast.id { store.toast = nil }
        }
    }
}
