import AppKit
import Observation

/// Everything the windows share: profiles, spaces, favorites and tabs. Saved to Application
/// Support as JSON.
@Observable
final class BrowserLibrary {
    nonisolated(unsafe) static let shared = BrowserLibrary()

    var profiles: [Profile] = [] { didSet { save() } }
    var spaces: [Space] = [] { didSet { save() } }
    /// The space shown last, which a new window or the next launch starts on.
    var lastSelectedSpaceID: Space.ID? { didSet { save() } }

    @ObservationIgnored private var isLoading = false
    /// Bumped by each change; a write waits briefly so a drag in the theme picker saves once.
    @ObservationIgnored private var saveGeneration = 0
    @ObservationIgnored private let fileURL = BrowserStore.supportDirectory.appending(path: "state.json")
    /// False for a private window's library, which is never written to disk.
    @ObservationIgnored private let persists: Bool

    init() {
        persists = true
        load()
        if spaces.isEmpty { seed() }
        nonisolated(unsafe) let library = self
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            library.writeNow(waiting: true)
        }
    }

    private struct Snapshot: Codable {
        var profiles: [Profile]
        var spaces: [Space]
        var selectedSpaceID: Space.ID?
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        isLoading = true
        profiles = snapshot.profiles
        // Profiles saved before badge colors get distinct ones.
        for i in profiles.indices where profiles[i].tint == nil {
            let used = Set(profiles.compactMap(\.tint))
            profiles[i].tint = SpaceTint.allCases.first { !used.contains($0) } ?? .blue
        }
        spaces = snapshot.spaces.map { space in
            var space = space
            space.cleanFolderNames()
            return space
        }
        lastSelectedSpaceID = snapshot.selectedSpaceID ?? snapshot.spaces.first?.id
        isLoading = false
    }

    /// A private window's own library: one space on a new private profile, in memory only.
    init(privateWindow: Void) {
        persists = false
        let profile = Profile(name: "Private", tint: .graphite, isPrivate: true)
        let theme = SpaceTheme(colors: [SpaceTint.graphite.themeColor], intensity: 0.12, appearance: .dark)
        let space = Space(name: "Private", theme: theme, icon: SpaceIcon.pack("venetian-mask"), profileID: profile.id)
        profiles = [profile]
        spaces = [space]
        lastSelectedSpaceID = space.id
    }

    private func save(notifySync: Bool = true) {
        guard persists, !isLoading else { return }
        saveGeneration += 1
        let generation = saveGeneration
        nonisolated(unsafe) let library = self
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard library.saveGeneration == generation else { return }
            library.writeNow()
        }
        if notifySync {
            Task { @MainActor in CloudSyncStore.shared.localLibraryChanged() }
        }
    }

    /// Applies merged profiles and spaces pulled from iCloud without triggering a push loop.
    @MainActor
    func applySynced(profiles nextProfiles: [Profile], spaces nextSpaces: [Space]) {
        guard persists else { return }
        isLoading = true
        profiles = nextProfiles
        spaces = nextSpaces
        if let selected = lastSelectedSpaceID, !spaces.contains(where: { $0.id == selected }) {
            lastSelectedSpaceID = spaces.first?.id
        } else if lastSelectedSpaceID == nil {
            lastSelectedSpaceID = spaces.first?.id
        }
        isLoading = false
        save(notifySync: false)
    }

    /// Encoding and writing happen off the main thread, in order, so a big library (imported
    /// bookmarks, archived tabs) doesn't stall the window.
    private static let writer = DispatchQueue(label: "dev.embark.library-writer", qos: .utility)

    private func writeNow(waiting: Bool = false) {
        nonisolated(unsafe) let snapshot = Snapshot(profiles: profiles, spaces: spaces, selectedSpaceID: lastSelectedSpaceID)
        let fileURL = fileURL
        let write: @Sendable () -> Void = {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
        if waiting { Self.writer.sync(execute: write) } else { Self.writer.async(execute: write) }
    }

    /// Nothing was saved yet when Embark opened: this is its first launch.
    private(set) var isFirstLaunch = false

    private func seed() {
        isFirstLaunch = true
        isLoading = true
        let personal = Profile(name: "Personal", tint: .purple)
        let work = Profile(name: "Work", tint: .blue)
        profiles = [personal, work]
        spaces = [
            Space(name: "Personal", theme: ThemePreset.suggestions[2].theme, icon: SpaceIcon.pack("house"), profileID: personal.id),
            Space(name: "Work", theme: ThemePreset.suggestions[0].theme, icon: SpaceIcon.pack("briefcase"), profileID: work.id),
        ]
        lastSelectedSpaceID = spaces.first?.id
        isLoading = false
        save()
    }
}
