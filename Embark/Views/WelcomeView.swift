import SwiftUI

/// The first-run welcome. It takes over the window on a slow-moving field of Kite's blues:
/// a hello, then one thing per screen with a small picture of the browser beside it that
/// shows what's being talked about, in the colors being picked.
struct WelcomeView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PreferenceKey.shortcuts) private var shortcutData = Data()
    @State private var step = Welcome.Step.hello
    /// Going forward slides in from the right, going back from the left.
    @State private var forward = true
    @State private var isDefault = false
    @State private var defaultWatcher: Task<Void, Never>?
    @State private var showsImport = false
    @State private var importedCount = 0
    @State private var appeared = false
    /// The tour stop picked by hand; until then the tour moves on by itself.
    @State private var pickedStop: Int?
    @State private var tourStart = Date.now

    var body: some View {
        ZStack {
            WelcomeBackdrop(isAnimated: !reduceMotion)
                .ignoresSafeArea()
            Group {
                switch step {
                case .hello: hello
                case .ready: ready
                default: page
                }
            }
            .id(step)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .offset(x: forward ? 40 : -40)),
                removal: .opacity.combined(with: .offset(x: forward ? -40 : 40))))
            .padding(.horizontal, 56)
            .padding(.vertical, 40)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear {
            let defaults = UserDefaults.standard
            step = Welcome.resumeStep(saved: defaults.object(forKey: PreferenceKey.welcomeStep) as? Int)
            defaults.set(step.rawValue, forKey: PreferenceKey.welcomeStep)
            // Back from quitting to let Full Disk Access take effect: pick the import up again.
            if step == .bringOver, defaults.string(forKey: PreferenceKey.pendingImportSource) != nil {
                showsImport = true
            }
            checkDefault()
            withAnimation(.spring(duration: 0.9, bounce: 0.3).delay(0.15)) { appeared = true }
        }
        .onDisappear { defaultWatcher?.cancel(); defaultWatcher = nil }
        .onChange(of: step) { _, next in
            UserDefaults.standard.set(next.rawValue, forKey: PreferenceKey.welcomeStep)
            if next == .defaultBrowser { checkDefault() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkDefault() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in checkDefault() }
        .onExitCommand { if !showsImport { finish() } }
        .sheet(isPresented: $showsImport) {
            ImportSheet { count in
                withAnimation(.snappy(duration: 0.25)) { importedCount += count }
            }
        }
    }

    // MARK: Hello and send-off

    private var hello: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
                .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
                .scaleEffect(appeared ? 1 : 0.6)
                .rotationEffect(.degrees(appeared ? 0 : -14))
                .opacity(appeared ? 1 : 0)
            VStack(spacing: 10) {
                Text(step.detail)
                    .font(.system(size: 17, weight: .medium)).opacity(0.75)
                Text(step.title)
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 16)
            primaryButton("Get Started", symbol: "arrow.right") { go(to: .bringOver) }
                .padding(.top, 8)
                .opacity(appeared ? 1 : 0)
        }
    }

    private var ready: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
            VStack(spacing: 10) {
                Text(step.title).font(.system(size: 44, weight: .bold, design: .rounded))
                Text(step.detail).font(.system(size: 16)).opacity(0.8)
                    .multilineTextAlignment(.center).frame(maxWidth: 440)
            }
            keyCaps(for: .newTab, size: 22)
            primaryButton("Start Browsing", symbol: "arrow.right", action: finish)
                .padding(.top, 6)
            Button("Back") { go(to: .tour) }
                .buttonStyle(.plain).font(.system(size: 13)).opacity(0.65)
        }
    }

    // MARK: The steps in between

    private var page: some View {
        HStack(spacing: 48) {
            VStack(alignment: .leading, spacing: step == .look ? 14 : 18) {
                if let position = step.position {
                    Text("\(position.index) of \(position.count)")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(.white.opacity(0.16), in: .capsule)
                }
                Text(step.title)
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                Text(step.detail)
                    .font(.system(size: 15)).opacity(0.82)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                controls
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    primaryButton(step == .tour ? "Finish" : "Continue", symbol: "arrow.right") {
                        if let next = step.next { go(to: next) }
                    }
                    if let previous = step.previous {
                        Button("Back") { go(to: previous) }
                            .buttonStyle(.plain).font(.system(size: 13)).opacity(0.65)
                    }
                    Spacer()
                    Button("Skip", action: finish)
                        .buttonStyle(.plain).font(.system(size: 13)).opacity(0.55)
                }
            }
            .frame(width: 360, alignment: .leading)
            .frame(minHeight: 430, maxHeight: 520)

            preview
                .frame(maxWidth: 460, maxHeight: 340)
                .rotation3DEffect(.degrees(-6), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .shadow(color: .black.opacity(0.35), radius: 30, y: 18)
        }
        .frame(maxWidth: 900)
    }

    @ViewBuilder private var controls: some View {
        switch step {
        case .bringOver:
            actionRow(symbol: "bookmark.fill",
                      title: "Import bookmarks",
                      detail: importedCount > 0 ? "Imported \(importedCount) bookmarks" : "Arc, Chrome, Brave, Edge, Safari or a file") {
                if importedCount > 0 {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.95, blue: 0.6))
                        Button("More…") { showsImport = true }
                    }
                } else {
                    Button("Import…") { showsImport = true }
                }
            }
        case .defaultBrowser:
            actionRow(symbol: "globe", title: "Default browser", detail: isDefault ? "Links open in Kite" : "Not set yet") {
                if isDefault {
                    Label("Default", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.95, blue: 0.6))
                } else {
                    Button("Make Default", action: makeDefault)
                }
            }
        case .look:
            if let space = store.selectedSpace {
                ThemePicker(theme: Binding(get: { store.selectedSpace?.resolvedTheme ?? space.resolvedTheme },
                                           set: { theme in store.updateSpace(space.id) { $0.theme = theme } }),
                            padHeight: 108)
                    .padding(12)
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: 18, style: .continuous))
                    .foregroundStyle(.primary)
            }
        case .tour:
            TimelineView(.periodic(from: tourStart, by: 0.4)) { context in
                let current = currentStop(at: context.date)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(Welcome.tour.enumerated()), id: \.element.id) { index, stop in
                        tourRow(stop, isCurrent: index == current)
                            .onTapGesture { withAnimation(.snappy(duration: 0.25)) { pickedStop = index } }
                    }
                }
                .animation(.snappy(duration: 0.3), value: current)
            }
        default:
            EmptyView()
        }
    }

    /// The small browser on the right, showing what the step is about.
    @ViewBuilder private var preview: some View {
        let theme = store.selectedSpace?.resolvedTheme ?? ThemePreset.suggestions[0].theme
        switch step {
        case .tour:
            TimelineView(.periodic(from: tourStart, by: 0.4)) { context in
                let part = Welcome.tour[currentStop(at: context.date)].part
                MiniBrowser(theme: theme, highlight: part)
                    .animation(.snappy(duration: 0.35), value: part)
            }
        case .bringOver:
            MiniBrowser(theme: theme, highlight: .sidebar, badge: importedCount > 0 ? "checkmark" : "bookmark.fill")
        case .defaultBrowser:
            MiniBrowser(theme: theme, highlight: nil, badge: isDefault ? "checkmark" : "link")
        default:
            MiniBrowser(theme: theme, highlight: nil)
        }
    }

    private func currentStop(at date: Date) -> Int {
        pickedStop ?? (reduceMotion ? 0 : Welcome.stopIndex(elapsed: date.timeIntervalSince(tourStart)))
    }

    private func tourRow(_ stop: Welcome.Stop, isCurrent: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(stop.title).font(.system(size: 14, weight: .semibold))
                if isCurrent {
                    Text(stop.detail).font(.system(size: 12.5)).opacity(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let command = stop.command { keyCaps(for: command, size: 12) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(isCurrent ? 0.18 : 0.06), in: .rect(cornerRadius: 12, style: .continuous))
        .contentShape(.rect)
    }

    private func actionRow<Control: View>(symbol: String, title: String, detail: String,
                                          @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).opacity(0.75)
            }
            Spacer()
            control().buttonStyle(.glass)
        }
        .padding(.horizontal, 14)
        .frame(height: 62)
        .background(.white.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
    }

    /// A command's shortcut as it's set now, one cap per key.
    @ViewBuilder private func keyCaps(for command: ShortcutCommand, size: CGFloat) -> some View {
        if let shortcut = ShortcutMap(data: shortcutData).shortcut(for: command) {
            HStack(spacing: size * 0.3) {
                ForEach(shortcut.keyCaps, id: \.self) { cap in
                    Text(cap)
                        .font(.system(size: size, weight: .semibold))
                        .padding(.horizontal, size * 0.45)
                        .frame(minWidth: size * 1.9, minHeight: size * 1.9)
                        .background(.white.opacity(0.18), in: .rect(cornerRadius: size * 0.45, style: .continuous))
                }
            }
        }
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Image(systemName: symbol).font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(Color(red: 0.11, green: 0.2, blue: 0.62))
            .padding(.horizontal, 22)
            .frame(height: 42)
            .background(.white, in: .capsule)
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
    }

    private func go(to next: Welcome.Step) {
        forward = next.rawValue > step.rawValue
        if next == .tour {
            tourStart = .now
            pickedStop = nil
        }
        withAnimation(.snappy(duration: 0.35)) { step = next }
    }

    private func finish() {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: PreferenceKey.hasSeenWelcome)
        defaults.removeObject(forKey: PreferenceKey.welcomeStep)
        defaults.removeObject(forKey: PreferenceKey.pendingImportSource)
        withAnimation(.easeOut(duration: 0.4)) { store.showsWelcome = false }
    }

    private func checkDefault() {
        let current = DefaultBrowser.isDefault
        if isDefault != current {
            withAnimation(.snappy(duration: 0.25)) { isDefault = current }
        }
    }

    /// macOS asks the user to confirm, once for both schemes.
    private func makeDefault() {
        defaultWatcher?.cancel()
        defaultWatcher = DefaultBrowser.requestAndWatch { current in
            if isDefault != current {
                withAnimation(.snappy(duration: 0.25)) { isDefault = current }
            }
        }
    }
}

/// Checks and requests default web-browser status across macOS's out-of-process confirmation sheet.
@MainActor
enum DefaultBrowser {
    static var isDefault: Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else {
            return false
        }
        let handlerPath = handler.resolvingSymlinksInPath().standardizedFileURL.path
        let selfPath = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if handlerPath == selfPath { return true }
        if let id = Bundle.main.bundleIdentifier, Bundle(url: handler)?.bundleIdentifier == id {
            return true
        }
        return false
    }

    static func requestAndWatch(onChange: @escaping @MainActor (Bool) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            // Setting "http" shows macOS's single default-browser prompt and updates both http and https.
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http")
            if isDefault {
                onChange(true)
                return
            }
            // CoreServicesUIAgent returns before the user clicks "Use Kite" and often doesn't
            // re-activate the app afterwards, so poll briefly until LaunchServices updates.
            for _ in 0..<120 {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if isDefault {
                    onChange(true)
                    return
                }
            }
            onChange(isDefault)
        }
    }
}

/// Kite's blues, drifting slowly: a mesh of colors whose inner points wander. Drawn by the
/// GPU as one gradient, so it costs next to nothing; still when Reduce Motion is on.
struct WelcomeBackdrop: View {
    let isAnimated: Bool

    private static let colors: [Color] = [
        Color(red: 0.19, green: 0.18, blue: 0.51), Color(red: 0.15, green: 0.39, blue: 0.92), Color(red: 0.31, green: 0.27, blue: 0.9),
        Color(red: 0.11, green: 0.31, blue: 0.85), Color(red: 0.05, green: 0.65, blue: 0.91), Color(red: 0.15, green: 0.39, blue: 0.92),
        Color(red: 0.12, green: 0.25, blue: 0.69), Color(red: 0.18, green: 0.83, blue: 0.75), Color(red: 0.19, green: 0.18, blue: 0.51),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isAnimated)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
            MeshGradient(width: 3, height: 3, points: Self.points(at: isAnimated ? t : 0), colors: Self.colors)
        }
        .overlay { Grain.image.resizable(resizingMode: .tile).opacity(0.12).allowsHitTesting(false) }
    }

    /// The corners stay put; the edge points slide along their edges and the middle roams.
    private static func points(at t: Float) -> [SIMD2<Float>] {
        func wave(_ speed: Float, _ phase: Float) -> Float { sin(t * speed + phase) }
        return [
            [0, 0], [0.5 + 0.18 * wave(0.21, 0), 0], [1, 0],
            [0, 0.5 + 0.2 * wave(0.17, 1.3)], [0.5 + 0.22 * wave(0.13, 2.1), 0.5 + 0.2 * wave(0.19, 0.6)], [1, 0.5 + 0.2 * wave(0.15, 3.4)],
            [0, 1], [0.5 + 0.18 * wave(0.23, 4.2), 1], [1, 1],
        ]
    }
}

/// A small drawing of the browser in a space's colors: sidebar with favorites, folders and
/// tabs, the space switcher below, and a page. One part can be lit up, and a symbol can sit
/// on the page.
private struct MiniBrowser: View {
    let theme: SpaceTheme
    let highlight: Welcome.Part?
    var badge: String?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            pageArea
        }
        .padding(8)
        .background {
            ZStack {
                Rectangle().fill(.white.opacity(0.9))
                LinearGradient(colors: theme.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(0.35 + 0.5 * theme.intensity)
            }
        }
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1))
        .aspectRatio(1.38, contentMode: .fit)
        .foregroundStyle(.black)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 7, height: 7) }
            }
            .padding(.bottom, 2)
            RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.55)).frame(height: 18)
            HStack(spacing: 5) {
                ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.5)).frame(height: 24) }
            }
            ForEach(0..<5, id: \.self) { index in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.35)).frame(width: 10, height: 10)
                    Capsule().fill(.black.opacity(0.28)).frame(width: [62, 44, 70, 52, 38][index], height: 5)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(.white.opacity(index == 1 ? 0.7 : 0), in: .rect(cornerRadius: 6))
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(.black.opacity(index == 0 ? 0.55 : 0.22)).frame(width: 8, height: 8)
                }
            }
            .padding(5)
            .background(.white.opacity(highlight == .spaces ? 0.9 : 0), in: .capsule)
            .scaleEffect(highlight == .spaces ? 1.35 : 1, anchor: .leading)
            .frame(maxWidth: .infinity)
        }
        .padding(8)
        .frame(width: 132)
        .background(.white.opacity(highlight == .sidebar ? 0.4 : 0), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(highlight == .sidebar ? 0.95 : 0), lineWidth: 2)
        }
    }

    private var pageArea: some View {
        HStack(spacing: 6) {
            pageCard
            if highlight == .split { pageCard.transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
        .overlay {
            if highlight == .commandBar {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).opacity(0.5)
                    Capsule().fill(.black.opacity(0.3)).frame(width: 90, height: 6)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(width: 190, height: 38)
                .background(.white, in: .rect(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            } else if let badge {
                Image(systemName: badge)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 64, height: 64)
                    .background(.white, in: .circle)
                    .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(.leading, 6)
    }

    private var pageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 6).fill(theme.accent.opacity(0.25)).frame(height: 54)
            Capsule().fill(.black.opacity(0.22)).frame(width: 120, height: 7)
            ForEach(0..<4, id: \.self) { index in
                Capsule().fill(.black.opacity(0.1)).frame(maxWidth: [200, 170, 190, 110][index]).frame(height: 5)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white, in: .rect(cornerRadius: 8, style: .continuous))
    }
}
