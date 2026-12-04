import SwiftUI

/// The window behind the sidebar and page, painted with a space's theme. Like Arc's, it's
/// tinted glass: the desktop shows softly through, blurred, with the theme's colors over it.
/// A `panel` is a card lying on such a window (the Library's space cards): it tints what's
/// already behind it instead of blurring the desktop again.
struct ThemeBackground: View {
    let theme: SpaceTheme
    var panel = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Rectangle().fill(.background)
            } else if panel {
                Rectangle().fill(.background).opacity(Self.panelBase)
            } else {
                WindowBlur()
                Rectangle().fill(.background).opacity(Self.windowBase)
            }
            LinearGradient(colors: theme.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity((0.2 + 0.5 * theme.intensity) * (reduceTransparency ? 1 : Self.tintStrength))
            // A soft glow, drawn as a gradient: the same look as a heavily blurred circle, but
            // without a 100pt blur pass on every resize and space swipe.
            Circle()
                .fill(RadialGradient(stops: Self.glow.map { Gradient.Stop(color: theme.accent.opacity(0.3 * $0.opacity), location: $0.location) },
                                     center: .center, startRadius: 0, endRadius: 330))
                .frame(width: 660, height: 660)
                .offset(x: -420, y: -300)
            if theme.grain > 0 {
                Grain.image.resizable(resizingMode: .tile).opacity(theme.grain * 0.3)
            }
        }
    }

    /// How much of the plain window color lies over the blurred desktop.
    private static let windowBase = 0.3
    /// The same for a card, over the window's own tint.
    private static let panelBase = 0.3
    /// The theme's colors are a little clearer than on a solid window, so the blur reads.
    private static let tintStrength = 0.85

    /// The falloff of a 460pt circle blurred by 100pt, from its center out to where it fades.
    private static let glow: [(opacity: Double, location: Double)] = [
        (1, 0), (0.92, 0.3), (0.7, 0.5), (0.4, 0.66), (0.15, 0.82), (0.04, 0.92), (0, 1),
    ]
}

/// The desktop behind the window, blurred (what makes a sidebar see-through on macOS). It
/// stays see-through when the window isn't the front one, as Arc's does.
private struct WindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        // A space's own light or dark setting, not only the system's.
        view.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
    }
}

/// A tile of random light and dark specks, tiled over the window as film grain.
@MainActor
enum Grain {
    static let image: Image = {
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        // Fast SplitMix64 PRNG avoids 32,768 kernel arc4random calls on the main thread at startup.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<(size * size) {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z &>> 31)
            let alpha = UInt8(z % 71)
            // Premultiplied: a light or a dark speck at that opacity.
            let value = (z & 0x100) != 0 ? alpha : 0
            let base = i * 4
            pixels[base] = value
            pixels[base + 1] = value
            pixels[base + 2] = value
            pixels[base + 3] = alpha
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return Image(systemName: "circle") }
        return Image(decorative: image, scale: 2)
    }()
}

/// A theme's colors as a small gradient capsule.
struct ThemeSwatch: View {
    let theme: SpaceTheme

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: theme.colors.count == 1 ? theme.gradientColors : theme.colors.map { $0.color(intensity: theme.intensity) },
                                 startPoint: .leading, endPoint: .trailing))
            .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1))
    }
}

/// Arc's theme picker: a dotted pad to drag up to three colors around (hue across, light to
/// dark down), with light, dark or automatic above them and − + below; a row of ready-made
/// colors; then a wavy slider for grain and a dial for how strong the colors are. Edits apply
/// as they happen.
struct ThemePicker: View {
    @Binding var theme: SpaceTheme
    /// The color a drag moves, picked when it starts.
    @State private var dragging: Int?
    @State private var active = 0
    /// Which run of ready-made colors shows.
    @State private var presetPage = 0

    /// The pad is shorter where the picker shares a panel with other things.
    var padHeight: CGFloat = 250
    private static let presetsPerPage = 9

    var body: some View {
        VStack(spacing: 16) {
            pad.frame(height: padHeight)
            presets
            HStack(spacing: 18) {
                GrainSlider(value: $theme.grain, tint: theme.accent)
                    .frame(height: 44)
                    .help("Grain")
                IntensityDial(value: $theme.intensity, tint: theme.accent)
                    .frame(width: 58, height: 58)
                    .help("Intensity")
            }
            .padding(.horizontal, 6)
        }
        .frame(width: 300)
    }

    // MARK: Pad

    private var pad: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                // The space's own colors, faint, under a grid of dots.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: theme.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing).opacity(0.22))
                    .background(.primary.opacity(0.04), in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay {
                        ThemePadDotGrid()
                            .clipShape(.rect(cornerRadius: 14, style: .continuous))
                            .allowsHitTesting(false)
                    }

                if theme.colors.count > 1 {
                    Path { path in path.addLines(theme.colors.map { point(for: $0, in: size) }) }
                        .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                }
                ForEach(theme.colors.indices, id: \.self) { i in
                    let diameter: CGFloat = i == active ? 34 : 26
                    Circle()
                        .fill(theme.colors[i].color(intensity: max(theme.intensity, 0.25)))
                        .overlay(Circle().strokeBorder(.white, lineWidth: 3.5))
                        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                        .frame(width: diameter, height: diameter)
                        .position(point(for: theme.colors[i], in: size))
                        .animation(.snappy(duration: 0.15), value: active)
                }
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragging == nil { dragging = nearest(to: value.startLocation, in: size) ?? active }
                        guard let i = dragging, theme.colors.indices.contains(i) else { return }
                        active = i
                        theme.colors[i] = ThemeColor(hue: min(max(value.location.x / size.width, 0), 1),
                                                     depth: min(max(value.location.y / size.height, 0), 1))
                    }
                    .onEnded { _ in dragging = nil }
            )
            .overlay(alignment: .top) { appearancePicker.padding(.top, 12) }
            .overlay(alignment: .bottom) {
                HStack(spacing: 22) {
                    padButton("minus", help: "Remove a color") {
                        theme.removeLastColor()
                        active = min(active, theme.colors.count - 1)
                    }
                    .disabled(theme.colors.count <= 1)
                    padButton("plus", help: "Add a color") {
                        theme.addColor()
                        active = theme.colors.count - 1
                    }
                    .disabled(theme.colors.count >= SpaceTheme.maxColors)
                }
                .padding(.bottom, 10)
            }
        }
    }

    /// Automatic (follows the Mac), light or dark.
    private var appearancePicker: some View {
        HStack(spacing: 6) {
            ForEach([(SpaceTheme.Appearance.system, "sparkles", "Match the system"), (.light, "sun.max.fill", "Light"),
                     (.dark, "moon.stars.fill", "Dark")], id: \.0) { appearance, symbol, help in
                Button { withAnimation(.snappy(duration: 0.2)) { theme.appearance = appearance } } label: {
                    Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                        .frame(width: 30, height: 30)
                        .background(.primary.opacity(theme.appearance == appearance ? 0.12 : 0), in: .rect(cornerRadius: 8, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary.opacity(theme.appearance == appearance ? 0.85 : 0.55))
                .help(help)
            }
        }
    }

    private func padButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { action() } } label: {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .frame(width: 26, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.6))
        .help(help)
    }

    private func point(for color: ThemeColor, in size: CGSize) -> CGPoint {
        CGPoint(x: color.hue * size.width, y: color.depth * size.height)
    }

    /// The color under a click, if one is close enough to grab.
    private func nearest(to location: CGPoint, in size: CGSize) -> Int? {
        let distances = theme.colors.indices.map { i -> (Int, CGFloat) in
            let p = point(for: theme.colors[i], in: size)
            return (i, hypot(p.x - location.x, p.y - location.y))
        }
        guard let best = distances.min(by: { $0.1 < $1.1 }), best.1 < 26 else { return nil }
        return best.0
    }

    // MARK: Ready-made colors

    private var presetPages: [[ThemePreset]] {
        let all = ThemePreset.solids + ThemePreset.all
        return stride(from: 0, to: all.count, by: Self.presetsPerPage).map { Array(all[$0..<min($0 + Self.presetsPerPage, all.count)]) }
    }

    private var presets: some View {
        let pages = presetPages
        let page = min(presetPage, pages.count - 1)
        return HStack(spacing: 0) {
            pageButton("chevron.left") { presetPage = max(page - 1, 0) }.disabled(page == 0)
            HStack(spacing: 0) {
                ForEach(pages[page]) { preset in
                    Button { withAnimation(.snappy(duration: 0.25)) { apply(preset) } } label: {
                        Circle()
                            .fill(LinearGradient(colors: preset.theme.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if preset.theme.colors == theme.colors {
                                    Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5).padding(-3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                    .frame(maxWidth: .infinity)
                }
            }
            .id(page)
            .transition(.opacity)
            pageButton("chevron.right") { presetPage = min(page + 1, pages.count - 1) }.disabled(page >= pages.count - 1)
        }
    }

    private func pageButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { action() } } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.55))
    }

    private func apply(_ preset: ThemePreset) {
        theme.colors = preset.theme.colors
        theme.intensity = preset.theme.intensity
        active = 0
    }
}

/// Static dot grid rasterized once on the GPU so dragging colors on the pad doesn't redraw
/// ~1,500 ellipses on every frame.
private struct ThemePadDotGrid: View, Equatable {
    var body: some View {
        Canvas { context, canvas in
            let step: CGFloat = 7
            var dots = Path()
            for x in stride(from: step / 2, to: canvas.width, by: step) {
                for y in stride(from: step / 2, to: canvas.height, by: step) {
                    dots.addEllipse(in: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))
                }
            }
            context.fill(dots, with: .color(.primary.opacity(0.16)))
        }
        .drawingGroup()
    }
}

/// Grain, as Arc draws it: a wave along a track, with a tall white knob to drag.
private struct GrainSlider: View {
    @Binding var value: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 18
            let travel = max(geo.size.width - knob, 1)
            let x = knob / 2 + travel * min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.08)).frame(height: 14)
                wave(in: geo.size).stroke(.primary.opacity(0.18), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                wave(in: geo.size).stroke(.primary.opacity(0.5), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                Capsule().fill(.white)
                    .frame(width: knob, height: geo.size.height)
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    .offset(x: x - knob / 2)
            }
            .frame(height: geo.size.height)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = min(max((drag.location.x - knob / 2) / travel, 0), 1)
            })
        }
    }

    private func wave(in size: CGSize) -> Path {
        Path { path in
            let mid = size.height / 2, amplitude = size.height * 0.26, length: CGFloat = 26
            path.move(to: CGPoint(x: 4, y: mid))
            for x in stride(from: CGFloat(4), through: size.width - 4, by: 2) {
                path.addLine(to: CGPoint(x: x, y: mid - sin((x - 4) / length * 2 * .pi) * amplitude))
            }
        }
    }
}

/// How strong the colors are: a dial ringed with dots, turned by dragging around it.
private struct IntensityDial: View {
    @Binding var value: Double
    let tint: Color

    /// The dial turns through this much of a circle, starting at the top.
    private static let sweep = 300.0

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let ring = side / 2 - 3
            ZStack {
                ForEach(0..<20, id: \.self) { i in
                    let angle = Angle.degrees(Double(i) / 20 * 360 - 90)
                    Circle().fill(.primary.opacity(0.22)).frame(width: 3.5, height: 3.5)
                        .position(x: center.x + cos(angle.radians) * ring, y: center.y + sin(angle.radians) * ring)
                }
                Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 1)
                    .background(Circle().fill(.primary.opacity(0.04)))
                    .frame(width: side * 0.56, height: side * 0.56)
                let angle = Angle.degrees(min(max(value, 0), 1) * Self.sweep - 90)
                Capsule().fill(.white)
                    .frame(width: 6, height: 13)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .rotationEffect(angle + .degrees(90))
                    .position(x: center.x + cos(angle.radians) * ring, y: center.y + sin(angle.radians) * ring)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                value = ThemeDial.value(at: drag.location, center: center, sweep: Self.sweep, from: value)
            })
        }
    }
}
