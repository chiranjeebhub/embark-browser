import SwiftUI

/// Settings ▸ iCloud Sync: syncs Spaces, Profiles, Favorites, Folders and Bookmarks across Macs
/// using the user's Apple Account with zero extra sign-in.
struct SyncSettings: View {
    @Environment(BrowserStore.self) private var store
    @State private var sync = CloudSyncStore.shared

    var body: some View {
        SettingsPage(pane: .sync) {
            SettingsSection("Apple Account") {
                HStack(spacing: 14) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(LinearGradient(colors: SettingsPane.sync.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: .rect(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud Sync")
                            .font(.system(size: 13.5, weight: .semibold))
                        statusLine
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    if sync.status == .needsFolderPermission {
                        Button("Choose Folder…") { sync.chooseSyncFolder() }
                            .buttonStyle(.glassProminent)
                    } else if sync.isEnabled {
                        Button("Sync Now") { sync.syncNowShowingProgress() }
                            .disabled(sync.isSyncing)
                    }
                }
                .padding(.vertical, 13)

                SettingToggle("Sync with iCloud",
                              detail: "Automatically sync your Spaces, Favorites, Folders, Bookmarks, Notes and Themes across Macs signed into your Apple Account.",
                              isOn: $sync.isEnabled)
            }

            SettingsSection("What syncs") {
                summaryRow(symbol: "square.grid.2x2", title: "Spaces & Themes",
                           value: "\(publicSpaces.count) \(publicSpaces.count == 1 ? "space" : "spaces")")
                summaryRow(symbol: "star.fill", title: "Favorites",
                           value: "\(favoriteCount) pinned")
                summaryRow(symbol: "folder.fill", title: "Folders & Bookmarks",
                           value: "\(folderCount) \(folderCount == 1 ? "folder" : "folders"), \(bookmarkCount) \(bookmarkCount == 1 ? "bookmark" : "bookmarks")")
                summaryRow(symbol: "note.text", title: "Notes",
                           value: "\(noteCount) \(noteCount == 1 ? "note" : "notes")")
                if sync.transport != .none {
                    summaryRow(symbol: "icloud", title: "Storage", value: sync.transport.label)
                }
            }

            Text("Open “Today” tabs (other than notes), browsing history, cookies, and private windows stay private on this Mac.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
        }
        .onAppear { sync.start(library: store.library) }
    }

    private var publicSpaces: [Space] {
        let privateProfileIDs = Set(store.profiles.filter { $0.isPrivate == true }.map(\.id))
        return store.spaces.filter { !privateProfileIDs.contains($0.profileID) }
    }

    private var favoriteCount: Int { publicSpaces.reduce(0) { $0 + $1.favorites.count } }
    private var folderCount: Int { publicSpaces.reduce(0) { $0 + $1.allFolders.count } }
    private var noteCount: Int {
        publicSpaces.reduce(0) { $0 + $1.tabs.filter(\.isNote).count }
    }

    private var bookmarkCount: Int { publicSpaces.reduce(0) { $0 + $1.tabs.filter { $0.folderID != nil }.count } }

    private var statusSymbol: String {
        switch sync.status {
        case .disabled, .unavailable: "icloud.slash.fill"
        case .needsFolderPermission, .failed: "exclamationmark.icloud.fill"
        case .idle, .syncing, .synced: "icloud.fill"
        }
    }

    @ViewBuilder private var statusLine: some View {
        if sync.isSyncing {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Syncing with iCloud…")
            }
        } else {
            switch sync.status {
            case .disabled:
                Text("iCloud Sync is turned off on this Mac.")
            case .unavailable(let reason):
                Text(reason)
            case .needsFolderPermission:
                Text("Choose an iCloud Drive folder to turn on sync.")
            case .synced(let date):
                Text("Up to date · Last synced \(date.formatted(.relative(presentation: .named))).")
            case .failed(let message):
                Text("Couldn’t sync: \(message)")
            case .idle, .syncing:
                Text("Ready to sync.")
            }
        }
    }

    private func summaryRow(symbol: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 13))
            Spacer()
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
    }
}
