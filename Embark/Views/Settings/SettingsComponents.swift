import SwiftUI

// The building blocks every Settings page is made of: a page with a large header, then
// sections, each a small label over a rounded card of rows divided by hairlines, as in System
// Settings.

extension EnvironmentValues {
    /// The title of a row picked from Settings search, lit up for a moment.
    @Entry var settingsHighlight: String? = nil
}

/// A Settings page: the pane's icon, title and subtitle at the top, then its sections.
struct SettingsPage<Content: View>: View {
    let pane: SettingsPane
    @ViewBuilder var content: Content
    @Environment(\.settingsHighlight) private var highlight

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsHeader(pane: pane)
                    content
                }
                .padding(.horizontal, 36)
                .padding(.top, 34)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The card already sits below the traffic lights; without this the scroll view also
            // insets for the title bar, leaving an empty band above the title.
            .ignoresSafeArea(.container, edges: .top)
            // The page is a card below the title bar, so no edge fade where the title bar is.
            .scrollEdgeEffectHidden(true, for: .top)
            .onAppear { scroll(proxy) }
            .onChange(of: highlight) { scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let highlight else { return }
        Task { withAnimation(.snappy) { proxy.scrollTo(highlight, anchor: .center) } }
    }
}

struct SettingsHeader: View {
    let pane: SettingsPane

    var body: some View {
        HStack(spacing: 16) {
            SettingsIconTile(pane: pane, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.title)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.3)
                Text(pane.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 8)
    }
}

/// A group of rows under a small label, on a rounded card, with a hairline between rows.
struct SettingsSection<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.leading, 4)
                    .padding(.bottom, 8)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row
                        if row.id != rows.last?.id { Divider().opacity(0.6) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(0.045))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.primary.opacity(0.07), lineWidth: 0.5)
                    }
            }
        }
        .padding(.top, 22)
    }
}

/// One setting: an optional leading view, a title with a line of detail, and its control.
struct SettingRow<Leading: View, Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var leading: Leading
    @ViewBuilder var control: Control
    @Environment(\.settingsHighlight) private var highlight

    init(_ title: String, detail: String? = nil,
         @ViewBuilder leading: () -> Leading = { EmptyView() },
         @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.leading = leading()
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 20)
            control
        }
        .padding(.vertical, 12)
        .background {
            if highlight == title {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.accentColor.opacity(0.14))
                    .padding(.horizontal, -10)
                    .padding(.vertical, 2)
                    .transition(.opacity)
            }
        }
        .id(title)
    }
}

/// A row whose control is a switch.
struct SettingToggle<Leading: View>: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    @ViewBuilder var leading: Leading

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>,
         @ViewBuilder leading: () -> Leading = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
        self.leading = leading()
    }

    var body: some View {
        SettingRow(title, detail: detail, leading: { leading }) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
