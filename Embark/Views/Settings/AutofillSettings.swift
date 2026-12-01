import AppKit
import SwiftUI

/// Settings ▸ Autofill: the addresses and cards saved in the Keychain for each profile. A card's
/// full number is shown, copied or filled only after Touch ID or the Mac's password.
struct AutofillSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @AppStorage(PreferenceKey.offersToSaveAddresses) private var offersToSaveAddresses = true
    @AppStorage(PreferenceKey.offersToSaveCards) private var offersToSaveCards = true
    @State private var profileID: Profile.ID?
    @State private var editingAddress: AutofillAddress?
    @State private var editingCard: CardDraft?
    @State private var notice: String?

    private var autofill: AutofillStore { pool.autofill }
    private var selectedProfileID: Profile.ID? { profileID ?? store.profiles.first?.id }

    var body: some View {
        SettingsPage(pane: .autofill) {
            if store.profiles.count > 1 {
                Picker("Profile", selection: Binding(get: { selectedProfileID }, set: { profileID = $0 })) {
                    ForEach(store.profiles) { profile in
                        Text(profile.name.isEmpty ? "Untitled" : profile.name).tag(Optional(profile.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .padding(.top, 22)
            }

            SettingsSection("Addresses") {
                let addresses = selectedProfileID.map { autofill.addresses(for: $0) } ?? []
                if addresses.isEmpty {
                    emptyRow("No saved addresses. Embark offers to save one after you fill in a form.")
                }
                ForEach(addresses) { address in addressRow(address) }
                HStack {
                    Button("Add Address…") {
                        if let selectedProfileID { editingAddress = AutofillAddress(profileID: selectedProfileID) }
                    }
                    Spacer()
                }
                .padding(.vertical, 10)
                .id("Addresses")
            }

            SettingsSection("Payment cards") {
                let cards = selectedProfileID.map { autofill.cards(for: $0) } ?? []
                if cards.isEmpty {
                    emptyRow("No saved cards. Embark offers to save one after you pay on a secure site.")
                }
                ForEach(cards) { card in cardRow(card) }
                HStack {
                    Button("Add Card…") {
                        if let selectedProfileID { editingCard = CardDraft(card: AutofillCard(profileID: selectedProfileID), number: "", isNew: true) }
                    }
                    if let notice { Text(notice).font(.system(size: 11)).foregroundStyle(.secondary) }
                    Spacer()
                    Label("Kept in your Mac’s Keychain", systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
                .id("Payment cards")
            }

            SettingsSection("Saving") {
                SettingToggle("Offer to save addresses",
                              detail: "After you send a form with an address, Embark asks whether to keep it.",
                              isOn: $offersToSaveAddresses)
                SettingToggle("Offer to save cards",
                              detail: "After you pay on a secure site, Embark asks whether to keep the card. The security code is never saved.",
                              isOn: $offersToSaveCards)
            }
        }
        .onAppear { autofill.reload() }
        .sheet(item: $editingAddress) { address in
            AddressSheet(address: address) { autofill.save($0) }
        }
        .sheet(item: $editingCard) { draft in
            CardSheet(draft: draft) { card, number in autofill.save(card, number: number) }
        }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.vertical, 12)
    }

    private func addressRow(_ address: AutofillAddress) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "house.fill").foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(address.summary.isEmpty ? "Address" : address.summary).font(.system(size: 13, weight: .medium))
                Text([address.detail, address.email, address.phone].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { editingAddress = address } label: { Image(systemName: "pencil") }
                .help("Edit")
            Button(role: .destructive) { autofill.delete(address) } label: { Image(systemName: "trash") }
                .help("Delete")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 9)
    }

    private func cardRow(_ card: AutofillCard) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "creditcard.fill").foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).font(.system(size: 13, weight: .medium))
                Text([card.cardholder, card.expiry.map { card.isExpired() ? "Expired \($0)" : "Expires \($0)" } ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(card.isExpired() ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                    .lineLimit(1)
            }
            Spacer()
            Button { Task { await copyNumber(card) } } label: { Image(systemName: "doc.on.doc") }
                .help("Copy Card Number")
            Button { Task { await edit(card) } } label: { Image(systemName: "pencil") }
                .help("Edit")
            Button(role: .destructive) { autofill.delete(card) } label: { Image(systemName: "trash") }
                .help("Delete")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 9)
    }

    private func edit(_ card: AutofillCard) async {
        guard await PasswordStore.authenticate(reason: "edit your card ending in \(card.last4)") else { return }
        editingCard = CardDraft(card: card, number: autofill.number(for: card) ?? "", isNew: false)
    }

    private func copyNumber(_ card: AutofillCard) async {
        guard await PasswordStore.authenticate(reason: "copy the number of your card ending in \(card.last4)"),
              let number = autofill.number(for: card) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(number, forType: .string)
        notice = "Copied the number of \(card.title)."
    }
}

/// A card being added or edited, with its number.
struct CardDraft: Identifiable {
    var card: AutofillCard
    var number: String
    var isNew: Bool
    var id: UUID { card.id }
}

/// Adds or edits an address.
private struct AddressSheet: View {
    @State var address: AutofillAddress
    let save: (AutofillAddress) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(address.isEmpty ? "Add Address" : "Edit Address").font(.system(size: 15, weight: .semibold))
            Form {
                TextField("Name", text: $address.name)
                TextField("Company", text: $address.organization)
                TextField("Street", text: $address.street, prompt: Text("One line per street line"), axis: .vertical)
                    .lineLimit(2...4)
                TextField("City", text: $address.city)
                HStack {
                    TextField("State or region", text: $address.state)
                    TextField("Postal code", text: $address.postalCode).frame(width: 110)
                }
                TextField("Country", text: $address.country)
                TextField("Phone", text: $address.phone)
                TextField("Email", text: $address.email)
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(address); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

/// Adds or edits a card. The security code isn't asked for: it's never saved.
private struct CardSheet: View {
    @State var draft: CardDraft
    let save: (AutofillCard, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var month = 0
    @State private var year = 0

    private var numberIsValid: Bool { CardNumber.isValid(draft.number) }
    /// The next 15 years, and the saved one if it's past.
    private var years: [Int] {
        let thisYear = Calendar(identifier: .gregorian).component(.year, from: .now)
        return Set([draft.card.expYear ?? thisYear] + Array(thisYear...(thisYear + 15))).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.isNew ? "Add Card" : "Edit Card").font(.system(size: 15, weight: .semibold))
            Form {
                TextField("Card number", text: $draft.number)
                    .font(.system(size: 13, design: .monospaced))
                TextField("Name on card", text: $draft.card.cardholder)
                HStack {
                    Picker("Expires", selection: $month) {
                        Text("Month").tag(0)
                        ForEach(1...12, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                    }
                    Picker("", selection: $year) {
                        Text("Year").tag(0)
                        ForEach(years, id: \.self) {
                            Text(String($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                }
                TextField("Nickname", text: $draft.card.nickname, prompt: Text("Optional"))
            }
            .formStyle(.columns)
            if !draft.number.isEmpty, !numberIsValid {
                Text("That doesn’t look like a card number.").font(.system(size: 11)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var card = draft.card
                    card.expMonth = month == 0 ? nil : month
                    card.expYear = year == 0 ? nil : year
                    save(card, CardNumber.digits(draft.number))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!numberIsValid)
            }
        }
        .padding(22)
        .frame(width: 400)
        .onAppear {
            month = draft.card.expMonth ?? 0
            year = draft.card.expYear ?? 0
        }
    }
}
