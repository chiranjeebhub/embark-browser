import AppKit
import SwiftUI

/// A space's icon: one of Embark's icons, its emoji or letters, or the first letter of its name.
struct SpaceIconView: View {
    let icon: String?
    let name: String
    var size: CGFloat = 15

    var body: some View {
        switch SpaceIcon.kind(of: icon) {
        case .pack(let name):
            PackIcon(name: name, size: size)
        case .symbol(let symbol):
            Image(systemName: symbol).font(.system(size: size))
        case .text(let text):
            Text(text).font(.system(size: size * 0.95, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
        case .initial:
            Text(name.prefix(1).uppercased()).font(.system(size: size, weight: .bold))
        }
    }
}

/// An icon from Embark's set, sized like a symbol at `size` points and drawn in the foreground
/// style: duotone, its fill a soft tint of the line color.
struct PackIcon: View {
    let name: String
    var size: CGFloat = 15

    var body: some View {
        Image("SpaceIcons/\(name)")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            // The artwork leaves a margin around the glyph; this matches a symbol's visual size.
            .frame(width: size * 1.3, height: size * 1.3)
            .accessibilityHidden(true)
    }
}

/// A profile's round badge: its first letter on its color. nil draws "new profile".
struct ProfileBadge: View {
    let profile: Profile?
    var size: CGFloat = 20

    var body: some View {
        if let profile {
            Circle()
                .fill((profile.tint ?? .blue).color.gradient)
                .frame(width: size, height: size)
                .overlay {
                    Text(profile.name.prefix(1).uppercased())
                        .font(.system(size: size * 0.48, weight: .bold))
                        .foregroundStyle(.white)
                }
        } else {
            Circle()
                .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
                .frame(width: size, height: size)
                .overlay { Image(systemName: "plus").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.secondary) }
        }
    }
}

/// Picks a space's icon: one of Embark's icons (searchable, by section, with ones suggested by
/// the name), an emoji, or one or two letters. Changes apply as they're picked.
struct IconPicker: View {
    @Binding var icon: String?
    let name: String
    let accent: Color
    @State private var tab = Tab.icons
    @State private var search = ""
    @State private var typedEmoji = ""
    @State private var letters = ""

    enum Tab: String, CaseIterable {
        case icons = "Icons", emoji = "Emoji", letters = "Letters"
    }

    private let columns = Array(repeating: GridItem(.fixed(Self.cellSize), spacing: 4), count: 8)
    static let cellSize: CGFloat = 32

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .icons: icons
            case .emoji: emoji
            case .letters: lettersField
            }

            HStack(spacing: 10) {
                // The icon as the space will show it.
                SpaceIconView(icon: icon, name: name, size: 17)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(accent.gradient, in: .rect(cornerRadius: 9, style: .continuous))
                    .shadow(color: accent.opacity(0.35), radius: 4, y: 2)
                Text(name.isEmpty ? "Space" : name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button("Use First Letter") { icon = nil }
                    .controlSize(.small)
                    .disabled(icon == nil)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 318)
        // Solid enough that what's behind doesn't muddy the icons.
        .presentationBackground(.thickMaterial)
        .onAppear {
            switch SpaceIcon.kind(of: icon) {
            case .pack, .symbol: tab = .icons
            case .text(let text):
                let isEmoji = text.unicodeScalars.contains { $0.value > 0x7F && $0.properties.isEmoji }
                tab = isEmoji ? .emoji : .letters
                if !isEmoji { letters = text }
            case .initial: tab = .icons
            }
        }
    }

    @ViewBuilder private var icons: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search icons", text: $search).textFieldStyle(.plain)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 9, style: .continuous))

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                let query = search.trimmingCharacters(in: .whitespaces).lowercased()
                if query.isEmpty {
                    let suggested = SpaceIcon.suggestions(for: name).compactMap { value -> String? in
                        guard case .pack(let icon) = SpaceIcon.kind(of: value) else { return nil }
                        return icon
                    }
                    if !suggested.isEmpty {
                        section("Suggested for “\(name)”")
                        grid(suggested)
                    }
                    ForEach(SpaceIconPack.sections, id: \.title) { section in
                        self.section(section.title)
                        grid(section.icons.map(\.name))
                    }
                } else {
                    let words = query.split(separator: " ")
                    let matches = SpaceIconPack.all.filter { icon in words.allSatisfy { icon.keywords.contains($0) } }
                    if matches.isEmpty {
                        Text("No icons match “\(search)”").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    grid(matches.map(\.name))
                }
            }
        }
        .frame(height: 260)
    }

    private func grid(_ names: [String]) -> some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(names, id: \.self) { name in
                cell(selected: SpaceIcon.kind(of: icon) == .pack(name)) { icon = SpaceIcon.pack(name) } label: {
                    PackIcon(name: name, size: 15)
                }
                .help(name.replacingOccurrences(of: "-", with: " ").capitalized)
            }
        }
    }

    @ViewBuilder private var emoji: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(SpaceIcon.emoji, id: \.self) { emoji in
                let value = SpaceIcon.text(emoji)
                cell(selected: icon == value, tintsGlyph: false) { icon = value } label: { Text(emoji).font(.system(size: 19)) }
            }
        }
        HStack(spacing: 8) {
            TextField("Any other emoji", text: $typedEmoji)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let value = SpaceIcon.text(typedEmoji) { icon = value } }
            Button("Emoji & Symbols") { NSApp.orderFrontCharacterPalette(nil) }
                .controlSize(.small)
        }
        .font(.system(size: 12))
    }

    @ViewBuilder private var lettersField: some View {
        Text("One or two letters").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        TextField(String(name.prefix(1)).uppercased(), text: $letters)
            .textFieldStyle(.plain)
            .font(.system(size: 24, weight: .bold))
            .multilineTextAlignment(.center)
            .frame(height: 44)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
            .onChange(of: letters) { _, text in
                if text.count > 2 { letters = String(text.prefix(2)) }
                icon = SpaceIcon.text(letters)
            }
        Text("Leave it empty to use the first letter of the space's name.")
            .font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func cell(selected: Bool, tintsGlyph: Bool = true, action: @escaping () -> Void,
                      @ViewBuilder label: () -> some View) -> some View {
        IconCell(selected: selected, tintsGlyph: tintsGlyph, accent: accent, action: action, label: label())
    }
}

/// One choice in the picker: the glyph in the space's color with no box around it, a soft
/// tile under the pointer, and a filled tile with a white glyph once picked.
private struct IconCell<Label: View>: View {
    let selected: Bool
    let tintsGlyph: Bool
    let accent: Color
    let action: () -> Void
    let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .foregroundStyle(selected ? AnyShapeStyle(.white) : tintsGlyph ? AnyShapeStyle(accent) : AnyShapeStyle(.primary))
                .frame(width: IconPicker.cellSize, height: IconPicker.cellSize)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    if selected {
                        shape.fill(accent.gradient).shadow(color: accent.opacity(0.4), radius: 4, y: 2)
                    } else if hovering {
                        shape.fill(accent.opacity(0.14))
                    }
                }
                .scaleEffect(hovering && !selected ? 1.08 : 1)
                .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
        .animation(.snappy(duration: 0.2), value: selected)
    }
}
