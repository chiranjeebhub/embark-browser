import SwiftUI

/// After a form with an address or card is sent: offers to keep it for next time.
struct SaveAutofillCard: View {
    let tabID: BrowserTab.ID
    let pending: PendingAutofill
    @Environment(PagePool.self) private var pool

    private var isUpdate: Bool {
        switch pending {
        case .address(_, let isUpdate), .card(_, _, let isUpdate): isUpdate
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Not Now") { pool.answerSaveAutofill(for: tabID, save: false) }
                .keyboardShortcut(.cancelAction)
            Button(isUpdate ? "Update" : "Save") { pool.answerSaveAutofill(for: tabID, save: true) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
    }

    private var symbol: String {
        if case .card = pending { "creditcard.fill" } else { "house.fill" }
    }

    private var title: String {
        switch pending {
        case .address: isUpdate ? "Update saved address?" : "Save address?"
        case .card(let card, _, _): isUpdate ? "Update your \(card.brand.title) card?" : "Save this \(card.brand.title) card?"
        }
    }

    private var detail: String {
        switch pending {
        case .address(let address, _):
            return [address.summary, address.detail].filter { !$0.isEmpty }.joined(separator: " · ")
        case .card(let card, _, _):
            let parts = ["•••• \(card.last4)", card.expiry.map { "Expires \($0)" } ?? "", card.cardholder]
            return parts.filter { !$0.isEmpty }.joined(separator: " · ") + " · Kept in your Keychain"
        }
    }
}

/// On a page with an address or card form and saved ones: fills one in with a click. Nothing
/// is filled until it's picked, and a card asks for Touch ID first.
struct FillAutofillCard: View {
    let tabID: BrowserTab.ID
    let addresses: [AutofillAddress]
    let cards: [AutofillCard]
    @Environment(PagePool.self) private var pool
    @State private var isDismissed = false

    var body: some View {
        if !isDismissed {
            HStack(spacing: 12) {
                if !cards.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "creditcard.fill").foregroundStyle(.tint)
                        if cards.count == 1, let card = cards.first {
                            Button { fill(card) } label: { Text("Fill **\(card.title)**") }
                                .buttonStyle(.plain)
                        } else {
                            Menu("Fill a saved card") {
                                ForEach(cards) { card in
                                    Button { fill(card) } label: {
                                        Text(card.isExpired() ? "\(card.title) (expired)" : card.title)
                                    }
                                }
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                }
                if !addresses.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "house.fill").foregroundStyle(.tint)
                        if addresses.count == 1, let address = addresses.first {
                            Button { fill(address) } label: { Text("Fill **\(address.summary)**").lineLimit(1) }
                                .buttonStyle(.plain)
                        } else {
                            Menu("Fill a saved address") {
                                ForEach(addresses) { address in
                                    Button(address.summary) { fill(address) }
                                }
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                }
                Button { isDismissed = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Hide")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .glassEffect(.regular, in: .capsule)
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func fill(_ address: AutofillAddress) {
        pool.fill(address, in: tabID)
    }

    private func fill(_ card: AutofillCard) {
        Task { await pool.fill(card, in: tabID) }
    }
}
