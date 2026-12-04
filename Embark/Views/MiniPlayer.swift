import SwiftUI

/// Arc's mini player: what a tab off screen is playing, at the bottom of the sidebar, with
/// play/pause and track controls. Clicking it goes back to the tab; closing it pauses.
struct MiniPlayer: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool

    var body: some View {
        let playing = current
        let call = currentCall
        ZStack {
            if let call {
                // A call left in another tab comes first: muting it is what matters most.
                CallCard(tab: call.tab, state: call.state, open: { open(call.tab.id, in: call.spaceID) })
                    .id(call.tab.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let playing {
                MiniPlayerCard(tab: playing.tab, state: playing.state, open: { open(playing.tab.id, in: playing.spaceID) })
                    .id(playing.tab.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.28), value: playing?.tab.id)
        .animation(.snappy(duration: 0.28), value: call?.tab.id)
    }

    /// A call in a tab that isn't on screen.
    private var currentCall: (tab: BrowserTab, spaceID: Space.ID, state: CallState)? {
        guard !pool.calls.isEmpty else { return nil }
        let onScreen = onScreenIDs
        for (id, state) in pool.calls where !onScreen.contains(id) {
            if let space = store.spaces.first(where: { $0.pageTab(id) != nil }), let tab = space.pageTab(id) {
                return (tab, space.id, state)
            }
        }
        return nil
    }

    private var onScreenIDs: Set<BrowserTab.ID> {
        var onScreen: Set<BrowserTab.ID> = []
        if let selected = store.selectedTab?.id {
            onScreen.insert(selected)
            onScreen.formUnion(store.split(containing: selected)?.tabIDs ?? [])
        }
        if let peek = store.peekTab?.id { onScreen.insert(peek) }
        return onScreen
    }

    /// Media in a tab that isn't on screen, with the tab and its space.
    private var current: (tab: BrowserTab, spaceID: Space.ID, state: MediaState)? {
        guard !pool.media.isEmpty else { return nil }
        let onScreen = onScreenIDs
        let offScreen = Set(store.spaces.flatMap(\.pageIDs)).subtracting(onScreen)
        guard let id = pool.miniPlayerTab(among: offScreen), let state = pool.media[id],
              let space = store.spaces.first(where: { $0.pageTab(id) != nil }),
              let tab = space.pageTab(id) else { return nil }
        return (tab, space.id, state)
    }

    private func open(_ id: BrowserTab.ID, in spaceID: Space.ID) {
        store.selectSpace(spaceID)
        store.selectTab(id)
    }
}

/// A call in another tab: its site, and buttons to turn the microphone and camera on or off
/// without going back to it. Clicking the card returns to the call.
private struct CallCard: View {
    let tab: BrowserTab
    let state: CallState
    let open: () -> Void
    @Environment(PagePool.self) private var pool

    var body: some View {
        HStack(spacing: 10) {
            FaviconView(url: tab.url, size: 20)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.displayTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("In a call").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            toggle(on: state.isMicOn, onSymbol: "mic.fill", offSymbol: "mic.slash.fill",
                   help: state.isMicOn ? "Mute Microphone" : "Unmute Microphone") {
                pool.controlMedia(tab.id, .toggleMicrophone)
            }
            if state.hasCamera {
                toggle(on: state.isCameraOn, onSymbol: "video.fill", offSymbol: "video.slash.fill",
                       help: state.isCameraOn ? "Turn Camera Off" : "Turn Camera On") {
                    pool.controlMedia(tab.id, .toggleCamera)
                }
            }
        }
        .padding(8)
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture(perform: open)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
        .help("Go to \(tab.displayTitle)")
    }

    /// Off shows red, like the call apps themselves.
    private func toggle(on: Bool, onSymbol: String, offSymbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: on ? onSymbol : offSymbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Color.primary : Color.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(on ? Color.primary.opacity(0.1) : Color.red))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(help)
        .animation(.snappy(duration: 0.18), value: on)
    }
}

private struct MiniPlayerCard: View {
    let tab: BrowserTab
    let state: MediaState
    let open: () -> Void
    @Environment(PagePool.self) private var pool
    @State private var hovering = false

    private var isMuted: Bool { pool.mutedTabs.contains(tab.id) }

    var body: some View {
        HStack(spacing: 10) {
            artwork
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing,
                                      isActive: state.isPlaying && !isMuted)
                        .opacity(state.isPlaying ? 1 : 0.5)
                    Text(subtitle).lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if state.canGoPrevious { control("backward.fill", help: "Previous") { pool.controlMedia(tab.id, .previous) } }
                control(state.isPlaying ? "pause.fill" : "play.fill", size: 15, help: state.isPlaying ? "Pause" : "Play") {
                    pool.controlMedia(tab.id, state.isPlaying ? .pause : .play)
                }
                .contentTransition(.symbolEffect(.replace))
                if state.canGoNext { control("forward.fill", help: "Next") { pool.controlMedia(tab.id, .next) } }
            }
        }
        .padding(8)
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture(perform: open)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
        .overlay(alignment: .topTrailing) {
            if hovering {
                HStack(spacing: 2) {
                    if state.hasVideo && state.canPictureInPicture {
                        corner("pip.enter", help: "Picture in Picture") { pool.controlMedia(tab.id, .pictureInPicture) }
                    }
                    corner(isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", help: isMuted ? "Unmute Tab" : "Mute Tab") {
                        pool.toggleMuted(tab.id)
                    }
                    corner("xmark", help: "Pause and Close") { pool.dismissMiniPlayer(tab.id) }
                }
                .padding(3)
                .glassEffect(.regular.interactive(), in: .capsule)
                .offset(x: 4, y: -14)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
            }
        }
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: hovering)
        .help("Go to \(tab.displayTitle)")
        .contextMenu {
            Button("Go to Tab", action: open)
            Button(isMuted ? "Unmute Tab" : "Mute Tab") { pool.toggleMuted(tab.id) }
            Divider()
            Button("Pause and Close Player") { pool.dismissMiniPlayer(tab.id) }
        }
    }

    private var title: String { state.title.isEmpty ? tab.displayTitle : state.title }

    private var subtitle: String {
        if !state.artist.isEmpty { return state.artist }
        let host = tab.url.host() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The track's artwork, or the site's icon on a soft tile.
    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.12))
            FaviconView(url: tab.url, size: 20)
            if let url = state.artwork {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color.clear
                }
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(.rect(cornerRadius: 8))
    }

    private func control(_ symbol: String, size: CGFloat = 12, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func corner(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 20, height: 20)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The speaker on a tab playing sound. Clicking it mutes or unmutes the tab.
/// Observes only its own tab's `TabIndicator` so audio updates never redraw other rows.
struct TabSpeakerButton: View {
    let tabID: BrowserTab.ID
    var size: CGFloat = 11
    @Environment(PagePool.self) private var pool

    /// Whether a tab shows the speaker: it plays sound, or it's muted with media in it.
    @MainActor static func shows(_ id: BrowserTab.ID, in pool: PagePool) -> Bool {
        pool.indicator(for: id).showsSpeaker
    }

    var body: some View {
        let indicator = pool.indicator(for: tabID)
        let muted = indicator.isMuted
        let playing = indicator.isPlayingAudio
        Button { pool.toggleMuted(tabID) } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: size, weight: .semibold))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, isActive: playing && !muted)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(muted ? .secondary : .primary)
                .frame(width: size + 9, height: size + 9)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(muted ? "Unmute Tab" : "Mute Tab")
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// Renders `TabSpeakerButton` only when this tab is playing or muted, scoping observation
/// so `TabRow` and `SplitRow` bodies don't re-evaluate on audio updates.
struct TabSpeakerSlot: View {
    let tabID: BrowserTab.ID
    var size: CGFloat = 11
    @Environment(PagePool.self) private var pool

    var body: some View {
        let shows = pool.indicator(for: tabID).showsSpeaker
        Group {
            if shows {
                TabSpeakerButton(tabID: tabID, size: size)
            }
        }
        .animation(.snappy(duration: 0.2), value: shows)
    }
}
