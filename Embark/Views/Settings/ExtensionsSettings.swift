import AppKit
import SwiftUI

/// Settings ▸ Extensions: each profile's Chrome extensions, in place of chrome://extensions,
/// which Kite's engine doesn't have (Chromium in Kite's own window runs CEF's Alloy style,
/// without Chrome's built-in pages).
struct ExtensionsSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool

    var body: some View {
        SettingsPage(pane: .extensions) {
            if !pool.supportsExtensions {
                SettingsSection {
                    SettingRow("Extensions need the Chromium engine",
                               detail: "This build of Kite uses WebKit, which can't run Chrome extensions.") { EmptyView() }
                }
            } else {
                ForEach(store.profiles.filter { $0.isPrivate != true }) { profile in
                    profileSection(profile)
                }
                Text("Extensions that add to pages, like ad blockers, password managers and writing tools, work in Kite. Ones built on Chrome's own window, such as its side panel or tab groups, may not fully work yet; they're marked below.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func profileSection(_ profile: Profile) -> some View {
        let installed = pool.extensions(for: profile)
        let space = store.spaces(using: profile.id).first
        let pinned = profile.pinnedExtensionIDs ?? []
        return SettingsSection(profile.name.isEmpty ? "Profile" : profile.name) {
            ForEach(installed) { item in
                ExtensionSettingRow(item: item, isPinned: pinned.contains(item.id), canOpen: space != nil,
                                    open: { open($0, in: profile) },
                                    pin: { store.setExtension(item.id, pinned: !pinned.contains(item.id), in: profile.id) })
            }
            SettingRow("Add from Chrome Web Store",
                       detail: space.map { "Opens in \($0.name). Extensions you add there show up here." }
                           ?? "Give this profile a space first: extensions are added from one of its pages.") {
                Button("Open Web Store") { open(URL(string: "https://chromewebstore.google.com")!, in: profile) }
                    .disabled(space == nil)
            }
        }
    }

    /// Opens a page in the front browser window, in a space signed into `profile`, since an
    /// extension's pages belong to the profile it's installed in.
    private func open(_ url: URL, in profile: Profile) {
        let browser = pool.store ?? store
        guard let space = browser.spaces.first(where: { $0.profileID == profile.id }) else { return }
        browser.selectSpace(space.id)
        browser.openTab(url)
        NSApp.activate()
        browser.hostWindow?.makeKeyAndOrderFront(nil)
    }
}

private struct ExtensionSettingRow: View {
    let item: InstalledExtension
    let isPinned: Bool
    let canOpen: Bool
    let open: (URL) -> Void
    let pin: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !item.version.isEmpty {
                        Text(item.version).font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    if !item.isEnabled {
                        Text("Off").font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.secondary.opacity(0.15), in: .capsule)
                    }
                }
                if !item.summary.isEmpty {
                    Text(item.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
                if !item.limitations.isEmpty {
                    Label("May not fully work in Kite: it uses \(item.limitations.formatted()).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Button { pin() } label: { Image(systemName: isPinned ? "pin.fill" : "pin") }
                    .help(isPinned ? "Unpin from the extensions menu" : "Pin to the extensions menu")
                Menu {
                    if let options = item.optionsURL {
                        Button("Options") { open(options) }.disabled(!canOpen)
                    }
                    Button("View in Chrome Web Store") { open(item.webStoreURL) }.disabled(!canOpen)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 12)
        .id(item.name)
    }

    @ViewBuilder private var icon: some View {
        Group {
            if let file = item.iconFile, let image = NSImage(contentsOf: file) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "puzzlepiece.extension").font(.system(size: 18)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28)
        .opacity(item.isEnabled ? 1 : 0.5)
    }
}
