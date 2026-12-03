import SwiftUI

/// The first-run welcome, over the whole window: four short steps on a glass card.
struct WelcomeView: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(PreferenceKey.shortcuts) private var shortcutData = Data()
    @State private var step = Welcome.Step.hello
    @State private var isDefault = false
    @State private var showsImport = false

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25)).ignoresSafeArea()
                // Clicks don't fall through to the browser behind.
                .contentShape(.rect)
                .onTapGesture {}
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(step)
                    .transition(.opacity)
                footer
            }
            .padding(28)
            .frame(width: 540, height: 500)
            .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 40, y: 18)
        }
        .sheet(isPresented: $showsImport) { ImportSheet() }
        .onAppear(perform: checkDefault)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkDefault() }
        .onExitCommand(perform: finish)
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: 14) {
            switch step {
            case .hello:
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
                heading
            case .bringOver:
                heading
                VStack(spacing: 8) {
                    choice(symbol: "bookmark.fill", title: "Import bookmarks", detail: "From Chrome, Brave, Edge, Safari or a file.") {
                        Button("Import…") { showsImport = true }
                    }
                    choice(symbol: "globe", title: "Default browser", detail: "Links you click in other apps open in Embark.") {
                        if isDefault {
                            Label("Default", systemImage: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
                        } else {
                            Button("Make Default", action: makeDefault)
                        }
                    }
                }
                .padding(.top, 6)
            case .look:
                heading
                if let space = store.selectedSpace {
                    ThemePicker(theme: Binding(get: { store.selectedSpace?.resolvedTheme ?? space.resolvedTheme },
                                               set: { theme in store.updateSpace(space.id) { $0.theme = theme } }),
                                padHeight: 150)
                }
            case .keys:
                heading
                VStack(spacing: 2) {
                    let map = ShortcutMap(data: shortcutData)
                    ForEach(Welcome.keys, id: \.command) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.command.title).font(.system(size: 13, weight: .medium))
                                Text(item.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(map.shortcut(for: item.command)?.keyCaps.joined(separator: " ") ?? "")
                                .font(.system(size: 13, weight: .semibold)).monospaced()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    private var heading: some View {
        VStack(spacing: 8) {
            Text(step.title).font(.system(size: 26, weight: .bold))
            Text(step.detail)
                .font(.system(size: 13.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
        }
    }

    private func choice<Control: View>(symbol: String, title: String, detail: String,
                                       @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
    }

    private var footer: some View {
        HStack {
            if let previous = step.previous {
                Button("Back") { go(to: previous) }
            } else {
                Button("Skip", action: finish)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(Welcome.Step.allCases) { dot in
                    Circle().fill(.primary.opacity(dot == step ? 0.8 : 0.2)).frame(width: 6, height: 6)
                }
            }
            Spacer()
            if let next = step.next {
                Button("Continue") { go(to: next) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Start Browsing", action: finish)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func go(to step: Welcome.Step) {
        withAnimation(.snappy(duration: 0.22)) { self.step = step }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: PreferenceKey.hasSeenWelcome)
        withAnimation(.snappy(duration: 0.25)) { store.showsWelcome = false }
    }

    private func checkDefault() {
        let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        isDefault = handler?.resolvingSymlinksInPath().path == Bundle.main.bundleURL.resolvingSymlinksInPath().path
    }

    /// macOS asks the user to confirm, once for both schemes.
    private func makeDefault() {
        Task {
            for scheme in ["http", "https"] {
                try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
            }
            checkDefault()
        }
    }
}
