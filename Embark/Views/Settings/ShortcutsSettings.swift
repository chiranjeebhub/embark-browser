import SwiftUI

/// Every keyboard shortcut, as in Arc's Settings ▸ Shortcuts: click one and press the keys
/// you'd rather use. A shortcut another command had moves over, leaving that one with none.
struct ShortcutsSettings: View {
    @AppStorage(PreferenceKey.shortcuts) private var data = Data()
    /// The command whose shortcut is being typed.
    @State private var recording: ShortcutCommand?
    /// What went wrong with the last keys pressed, or what they were taken from.
    @State private var note: (command: ShortcutCommand, text: String)?

    /// Shortcuts that stay as they are.
    private static let fixed: [(String, [String])] = [
        ("Recent tabs", ["⌃", "⇥"]), ("Go to tab 1–9", ["⌘", "1…9"]), ("Go to space 1–9", ["⌃", "1…9"]),
        ("Switch space", ["Two-finger swipe"]), ("Hide or show sidebar", ["⌘", "S"]),
        ("Open Little window in space", ["⌘", "O"]), ("Settings", ["⌘", ","]), ("Quit", ["⌘", "Q"]),
    ]

    var body: some View {
        let map = ShortcutMap(data: data)
        SettingsPage(pane: .shortcuts) {
            HStack {
                Text("Click a shortcut, then press the new keys. Delete removes it, Esc leaves it as it is.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("Reset All") {
                    recording = nil
                    note = nil
                    data = Data()
                }
                .disabled(map == ShortcutMap())
            }
            .padding(.bottom, 6)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 36, alignment: .top), GridItem(.flexible(), alignment: .top)],
                      alignment: .leading, spacing: 4) {
                ForEach(ShortcutCommand.Group.allCases) { group in
                    SettingsSection(group.rawValue) {
                        ForEach(group.commands) { command in row(command, in: map) }
                    }
                }
                SettingsSection("Always the same") {
                    ForEach(Self.fixed, id: \.0) { item in
                        HStack {
                            Text(item.0)
                            Spacer()
                            HStack(spacing: 3) { ForEach(item.1, id: \.self) { KeyCap(text: $0) } }
                        }
                        .frame(height: 32)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .id("Keyboard shortcuts")
        }
        .background {
            if let recording {
                ShortcutRecorder { result in record(result, for: recording) }
            }
        }
        .onDisappear { recording = nil }
    }

    private func row(_ command: ShortcutCommand, in map: ShortcutMap) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(command.title)
                Spacer()
                if map.isChanged(command), recording != command {
                    Button {
                        var map = map
                        map.reset(command)
                        data = map.data
                        note = nil
                    } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Back to \(command.defaultShortcut.keyCaps.joined())")
                }
                Button {
                    note = nil
                    recording = recording == command ? nil : command
                } label: {
                    HStack(spacing: 3) {
                        if recording == command {
                            Text("Press keys…").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.accentColor)
                        } else if let shortcut = map.shortcut(for: command) {
                            ForEach(shortcut.keyCaps, id: \.self) { KeyCap(text: $0) }
                        } else {
                            Text("None").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, minHeight: 26, alignment: .trailing)
                    .background {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color.accentColor.opacity(recording == command ? 0.8 : 0), lineWidth: 1.5)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Change shortcut")
            }
            .frame(height: 32)
            if let note, note.command == command {
                Text(note.text).font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 4)
            }
        }
    }

    private func record(_ result: ShortcutRecorder.Result, for command: ShortcutCommand) {
        var map = ShortcutMap(data: data)
        switch result {
        case .cancel:
            break
        case .clear:
            map.set(nil, for: command)
            data = map.data
        case .shortcut(let shortcut):
            if let problem = shortcut.problem {
                // Still listening: they can try other keys.
                note = (command, problem)
                return
            }
            let previous = map.set(shortcut, for: command)
            data = map.data
            note = previous.map { (command, "Taken from “\($0.title)”, which now has none.") }
        }
        recording = nil
    }
}

/// While a shortcut is being typed, reads key presses before the menus can act on them.
private struct ShortcutRecorder: NSViewRepresentable {
    enum Result: Sendable {
        case shortcut(Shortcut), clear, cancel
    }

    let onResult: (Result) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.onResult = onResult
        context.coordinator.start()
        return NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onResult = onResult
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        var onResult: ((Result) -> Void)?
        private var monitor: Any?

        func start() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Monitors run on the main thread.
                guard let result = Self.result(for: event) else { return event }
                MainActor.assumeIsolated { self?.onResult?(result) }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private nonisolated static let namedKeyCodes: [UInt16: String] = [
            123: "left", 124: "right", 125: "down", 126: "up", 36: "return", 49: "space", 48: "tab", 51: "delete", 53: "escape",
        ]

        private nonisolated static func result(for event: NSEvent) -> Result? {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var modifiers: Shortcut.Modifiers = []
            if flags.contains(.control) { modifiers.insert(.control) }
            if flags.contains(.option) { modifiers.insert(.option) }
            if flags.contains(.shift) { modifiers.insert(.shift) }
            if flags.contains(.command) { modifiers.insert(.command) }
            let named = namedKeyCodes[event.keyCode]
            if modifiers.isEmpty, named == "escape" { return .cancel }
            if modifiers.isEmpty, named == "delete" { return .clear }
            // The key as typed with nothing held, so ⇧= is "=" and not "+".
            guard let key = named ?? event.characters(byApplyingModifiers: [])?.lowercased(), key.count == 1 || named != nil,
                  key.unicodeScalars.allSatisfy({ !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
            return .shortcut(Shortcut(key, modifiers))
        }
    }
}

extension Shortcut {
    /// As a menu item's shortcut.
    var keyboardShortcut: KeyboardShortcut? {
        let named: [String: KeyEquivalent] = [
            "left": .leftArrow, "right": .rightArrow, "up": .upArrow, "down": .downArrow,
            "return": .return, "space": .space, "tab": .tab, "delete": .delete, "escape": .escape,
        ]
        guard let equivalent = named[key] ?? key.first.map({ KeyEquivalent($0) }) else { return nil }
        var eventModifiers: EventModifiers = []
        if modifiers.contains(.control) { eventModifiers.insert(.control) }
        if modifiers.contains(.option) { eventModifiers.insert(.option) }
        if modifiers.contains(.shift) { eventModifiers.insert(.shift) }
        if modifiers.contains(.command) { eventModifiers.insert(.command) }
        return KeyboardShortcut(equivalent, modifiers: eventModifiers)
    }

    /// Direct NSEvent match so latency-sensitive shortcuts (⌘T, ⌘L, ⌘F) can fire on keyDown
    /// without waiting for AppKit menu-bar traversal and highlight flashing.
    func matches(_ event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let flags = event.modifierFlags.intersection(relevant)
        var expected: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { expected.insert(.control) }
        if modifiers.contains(.option) { expected.insert(.option) }
        if modifiers.contains(.shift) { expected.insert(.shift) }
        if modifiers.contains(.command) { expected.insert(.command) }
        guard flags == expected else { return false }
        switch key {
        case "left": return event.keyCode == 123
        case "right": return event.keyCode == 124
        case "down": return event.keyCode == 125
        case "up": return event.keyCode == 126
        case "return": return event.keyCode == 36 || event.keyCode == 76
        case "space": return event.keyCode == 49
        case "tab": return event.keyCode == 48
        case "delete": return event.keyCode == 51
        case "escape": return event.keyCode == 53
        default:
            return event.charactersIgnoringModifiers?.lowercased() == key.lowercased()
        }
    }
}

/// One key, drawn like a key.
private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(0.12)).frame(height: 1).padding(.horizontal, 2)
            }
    }
}
