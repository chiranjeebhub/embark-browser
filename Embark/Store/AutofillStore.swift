import Foundation
import Observation
import Security

extension PreferenceKey {
    static let offersToSaveAddresses = "offersToSaveAddresses"
    static let offersToSaveCards = "offersToSaveCards"
}

/// Saved addresses and cards, kept in the macOS Keychain as Embark items, so nothing about them
/// is written to disk in the clear. Each card's number is the item's secret data, read only
/// to fill or show it, after Touch ID (see `PagePool.fill(_:in:)`). The other details are the
/// item's attributes, so the lists load without unlocking anything.
@MainActor
@Observable
final class AutofillStore {
    private(set) var addresses: [AutofillAddress] = []
    private(set) var cards: [AutofillCard] = []
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var addressesByProfile: [Profile.ID: [AutofillAddress]] = [:]
    @ObservationIgnored private var cardsByProfile: [Profile.ID: [AutofillCard]] = [:]

    private nonisolated static let service = "Embark Autofill"
    private nonisolated static let addressPrefix = "address:"
    private nonisolated static let cardPrefix = "card:"

    var offersToSaveAddresses: Bool {
        UserDefaults.standard.object(forKey: PreferenceKey.offersToSaveAddresses) as? Bool ?? true
    }

    var offersToSaveCards: Bool {
        UserDefaults.standard.object(forKey: PreferenceKey.offersToSaveCards) as? Bool ?? true
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
    }

    /// Reads Keychain autofill metadata off the main thread shortly after launch so the first
    /// form never stalls on synchronous Keychain IPC.
    func preload() {
        guard !loaded else { return }
        Task { [weak self] in
            let loadedData = await Task.detached(priority: .utility) { Self.fetchFromKeychain() }.value
            guard let self, !self.loaded else { return }
            self.apply(addresses: loadedData.addresses, cards: loadedData.cards)
        }
    }

    func reload() {
        let fetched = Self.fetchFromKeychain()
        apply(addresses: fetched.addresses, cards: fetched.cards)
    }

    private nonisolated static func fetchFromKeychain() -> (addresses: [AutofillAddress], cards: [AutofillCard]) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return ([], []) }
        var addresses: [AutofillAddress] = []
        var cards: [AutofillCard] = []
        let decoder = JSONDecoder()
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let details = item[kSecAttrGeneric as String] as? Data else { continue }
            if account.hasPrefix(Self.addressPrefix), let address = try? decoder.decode(AutofillAddress.self, from: details) {
                addresses.append(address)
            } else if account.hasPrefix(Self.cardPrefix), let card = try? decoder.decode(AutofillCard.self, from: details) {
                cards.append(card)
            }
        }
        let sortedAddresses = addresses.sorted { $0.summary.localizedCaseInsensitiveCompare($1.summary) == .orderedAscending }
        let sortedCards = cards.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return (sortedAddresses, sortedCards)
    }

    private func apply(addresses sortedAddresses: [AutofillAddress], cards sortedCards: [AutofillCard]) {
        loaded = true
        var addrIndex: [Profile.ID: [AutofillAddress]] = [:]
        for address in sortedAddresses { addrIndex[address.profileID, default: []].append(address) }
        var cardIndex: [Profile.ID: [AutofillCard]] = [:]
        for card in sortedCards { cardIndex[card.profileID, default: []].append(card) }
        self.addresses = sortedAddresses
        self.cards = sortedCards
        self.addressesByProfile = addrIndex
        self.cardsByProfile = cardIndex
    }

    func addresses(for profileID: Profile.ID) -> [AutofillAddress] {
        loadIfNeeded()
        return addressesByProfile[profileID] ?? []
    }

    func cards(for profileID: Profile.ID) -> [AutofillCard] {
        loadIfNeeded()
        return cardsByProfile[profileID] ?? []
    }

    // MARK: Keychain

    private func itemQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    private func write(account: String, label: String, kind: String, details: Data, secret: Data?) -> Bool {
        let query = itemQuery(account: account)
        var changes: [String: Any] = [kSecAttrGeneric as String: details, kSecAttrLabel as String: label]
        if let secret { changes[kSecValueData as String] = secret }
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(changes) { $1 }
            item[kSecAttrDescription as String] = kind
            item[kSecAttrComment as String] = "Saved by Embark"
            if item[kSecValueData as String] == nil { item[kSecValueData as String] = Data() }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    // MARK: Addresses

    /// Adds the address, or replaces the saved one with the same id.
    @discardableResult
    func save(_ address: AutofillAddress) -> Bool {
        guard let details = try? JSONEncoder().encode(address) else { return false }
        let ok = write(account: Self.addressPrefix + address.id.uuidString, label: "Embark address: \(address.summary)",
                       kind: "Address", details: details, secret: nil)
        reload()
        return ok
    }

    func delete(_ address: AutofillAddress) {
        SecItemDelete(itemQuery(account: Self.addressPrefix + address.id.uuidString) as CFDictionary)
        reload()
    }

    /// The saved address a typed one matches, if any.
    func savedAddress(matching address: AutofillAddress) -> AutofillAddress? {
        addresses(for: address.profileID).first { $0.isSamePlace(as: address) }
    }

    // MARK: Cards

    /// Adds the card, or changes the saved one with the same id. `number` nil keeps its number.
    @discardableResult
    func save(_ card: AutofillCard, number: String?) -> Bool {
        var card = card
        if let number {
            let digits = CardNumber.digits(number)
            card.last4 = String(digits.suffix(4))
            card.brand = CardNumber.brand(of: digits)
        }
        guard let details = try? JSONEncoder().encode(card) else { return false }
        let ok = write(account: Self.cardPrefix + card.id.uuidString, label: "Embark card: \(card.title)", kind: "Payment card",
                       details: details, secret: number.map { Data(CardNumber.digits($0).utf8) })
        reload()
        return ok
    }

    func delete(_ card: AutofillCard) {
        SecItemDelete(itemQuery(account: Self.cardPrefix + card.id.uuidString) as CFDictionary)
        reload()
    }

    /// The card's full number. Callers ask for Touch ID first, unless it never leaves Embark
    /// (comparing a typed card with saved ones).
    func number(for card: AutofillCard) -> String? {
        var query = itemQuery(account: Self.cardPrefix + card.id.uuidString)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The saved card with this number, if any.
    func savedCard(number: String, profileID: Profile.ID) -> AutofillCard? {
        let digits = CardNumber.digits(number)
        return cards(for: profileID).first { $0.last4 == String(digits.suffix(4)) && self.number(for: $0) == digits }
    }

    /// Deletes a profile's addresses and cards along with the profile.
    func removeProfile(_ profileID: Profile.ID) {
        for address in addresses(for: profileID) {
            SecItemDelete(itemQuery(account: Self.addressPrefix + address.id.uuidString) as CFDictionary)
        }
        for card in cards(for: profileID) {
            SecItemDelete(itemQuery(account: Self.cardPrefix + card.id.uuidString) as CFDictionary)
        }
        reload()
    }
}
