import Foundation

// Address and card autofill: what's saved, how the page's form fields are recognized, and the
// values each field gets. The page script (AutofillScript) only lists the fields and fills the
// values it's given; everything that decides what a field is lives here, so it can be tested.

/// A postal address saved for autofill, with the contact details that usually go with it.
struct AutofillAddress: Codable, Identifiable, Hashable {
    var id = UUID()
    var profileID: Profile.ID
    var name = ""
    var organization = ""
    /// One line per street line.
    var street = ""
    var city = ""
    /// State, province or region, as typed.
    var state = ""
    var postalCode = ""
    /// Country name, as typed or picked.
    var country = ""
    var phone = ""
    var email = ""

    var streetLines: [String] {
        street.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// "Jane Appleseed, 1 Infinite Loop": what a menu shows.
    var summary: String {
        [name, streetLines.first ?? city].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The second line in lists: the rest of the address.
    var detail: String {
        [streetLines.dropFirst().joined(separator: ", "), city, [state, postalCode].filter { !$0.isEmpty }.joined(separator: " "), country]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var isEmpty: Bool {
        [name, organization, street, city, state, postalCode, country, phone, email].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The same place: same first street line and postal code, ignoring case and spacing.
    func isSamePlace(as other: AutofillAddress) -> Bool {
        func key(_ a: AutofillAddress) -> String {
            ((a.streetLines.first ?? "") + "|" + a.postalCode).lowercased().filter { $0.isLetter || $0.isNumber || $0 == "|" }
        }
        return key(self) == key(other) && key(self) != "|"
    }

    /// Fills the blanks in this address from `other`, for updating a saved one.
    func merging(_ other: AutofillAddress) -> AutofillAddress {
        var merged = self
        for path in [\AutofillAddress.name, \.organization, \.street, \.city, \.state, \.postalCode, \.country, \.phone, \.email]
        where !other[keyPath: path].isEmpty {
            merged[keyPath: path] = other[keyPath: path]
        }
        return merged
    }
}

/// A payment card saved for autofill. The number is kept apart, in the Keychain item's secret
/// data, and read only after Touch ID. The security code is never saved.
struct AutofillCard: Codable, Identifiable, Hashable {
    var id = UUID()
    var profileID: Profile.ID
    var cardholder = ""
    var last4 = ""
    var brand: CardBrand = .other
    var expMonth: Int?
    /// Four digits.
    var expYear: Int?
    /// What the person calls it, e.g. "Work card".
    var nickname = ""

    /// "Visa •••• 4242".
    var title: String {
        nickname.isEmpty ? "\(brand.title) •••• \(last4)" : "\(nickname) •••• \(last4)"
    }

    /// "Expires 04/27".
    var expiry: String? {
        guard let expMonth, let expYear else { return nil }
        return String(format: "%02d/%02d", expMonth, expYear % 100)
    }

    private static let gregorian = Calendar(identifier: .gregorian)

    func isExpired(now: Date = .now) -> Bool {
        guard let expMonth, let expYear else { return false }
        let today = Self.gregorian.dateComponents([.year, .month], from: now)
        return (expYear, expMonth) < (today.year ?? 0, today.month ?? 0)
    }
}

enum CardBrand: String, Codable, CaseIterable {
    case visa, mastercard, amex, discover, diners, jcb, unionPay, other

    var title: String {
        switch self {
        case .visa: "Visa"
        case .mastercard: "Mastercard"
        case .amex: "American Express"
        case .discover: "Discover"
        case .diners: "Diners Club"
        case .jcb: "JCB"
        case .unionPay: "UnionPay"
        case .other: "Card"
        }
    }
}

enum CardNumber {
    static func digits(_ text: String) -> String { text.filter(\.isASCII).filter(\.isNumber) }

    /// 12 to 19 digits that pass the Luhn check, as every card number does.
    static func isValid(_ text: String) -> Bool {
        let digits = digits(text)
        guard (12...19).contains(digits.count),
              text.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) else { return false }
        var sum = 0
        for (i, char) in digits.reversed().enumerated() {
            var d = char.wholeNumberValue ?? 0
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    static func brand(of text: String) -> CardBrand {
        let d = digits(text)
        func prefix(_ n: Int) -> Int { Int(d.prefix(n)) ?? -1 }
        if d.hasPrefix("4") { return .visa }
        if (51...55).contains(prefix(2)) || (2221...2720).contains(prefix(4)) { return .mastercard }
        if d.hasPrefix("34") || d.hasPrefix("37") { return .amex }
        if d.hasPrefix("6011") || d.hasPrefix("65") || (644...649).contains(prefix(3)) { return .discover }
        if (300...305).contains(prefix(3)) || d.hasPrefix("36") || d.hasPrefix("38") { return .diners }
        if (3528...3589).contains(prefix(4)) { return .jcb }
        if d.hasPrefix("62") { return .unionPay }
        return .other
    }

    /// "4242 4242 4242 4242", or Amex's 4-6-5.
    static func formatted(_ text: String) -> String {
        let d = Array(digits(text))
        let groups = brand(of: text) == .amex ? [4, 6, 5] : Array(repeating: 4, count: 5)
        var parts: [String] = []
        var i = 0
        for size in groups where i < d.count {
            parts.append(String(d[i..<min(i + size, d.count)]))
            i += size
        }
        if i < d.count { parts.append(String(d[i...])) }
        return parts.joined(separator: " ")
    }
}

/// Reads a card's expiry from what a page's fields held.
enum CardExpiry {
    static let monthNames = ["january", "february", "march", "april", "may", "june", "july",
                             "august", "september", "october", "november", "december"]

    /// "04", "4", "April", "Apr", "04 - April" → 4.
    static func month(_ text: String) -> Int? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        let leadingDigits = lower.prefix { $0.isNumber }
        if let n = Int(leadingDigits), (1...12).contains(n) { return n }
        if let i = monthNames.firstIndex(where: { lower.contains($0) || (lower.count >= 3 && $0.hasPrefix(lower)) }) {
            return i + 1
        }
        return nil
    }

    /// "2027" or "27" → 2027.
    static func year(_ text: String) -> Int? {
        let digits = text.filter(\.isNumber)
        guard let n = Int(digits) else { return nil }
        switch digits.count {
        case 2: return 2000 + n
        case 4 where (2000...2099).contains(n): return n
        default: return nil
        }
    }

    /// "04/27", "04 / 2027", "0427" → (4, 2027).
    static func combined(_ text: String) -> (month: Int, year: Int)? {
        let parts = text.split { !$0.isNumber }.map(String.init)
        if parts.count >= 2, let m = month(parts[0]), let y = year(parts[1]) { return (m, y) }
        let digits = text.filter(\.isNumber)
        if parts.count == 1, digits.count == 4 || digits.count == 6,
           let m = month(String(digits.prefix(2))), let y = year(String(digits.dropFirst(2))) {
            return (m, y)
        }
        return nil
    }
}

// MARK: - Fields

/// One form field, as the page script describes it.
struct AutofillFieldInfo: Decodable, Equatable {
    /// The script's tag for the element (its data-embark-af attribute).
    var id: String
    var autocomplete = ""
    var name = ""
    var elementID = ""
    var label = ""
    var placeholder = ""
    var type = ""
    var tag = "input"
    var maxLength = 0
    /// The part of the page the field is in: its autocomplete section ("shipping", "billing",
    /// "section-…") and its form. A checkout's shipping and billing addresses are filled apart.
    var group = ""

    enum CodingKeys: String, CodingKey {
        case id, autocomplete = "ac", name, elementID = "el", label, placeholder = "ph", type, tag, maxLength = "max", group = "g"
    }

    init(id: String, autocomplete: String = "", name: String = "", elementID: String = "", label: String = "",
         placeholder: String = "", type: String = "text", tag: String = "input", maxLength: Int = 0, group: String = "") {
        self.id = id
        self.autocomplete = autocomplete
        self.name = name
        self.elementID = elementID
        self.label = label
        self.placeholder = placeholder
        self.type = type
        self.tag = tag
        self.maxLength = maxLength
        self.group = group
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        autocomplete = try c.decodeIfPresent(String.self, forKey: .autocomplete) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        elementID = try c.decodeIfPresent(String.self, forKey: .elementID) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? "input"
        maxLength = try c.decodeIfPresent(Int.self, forKey: .maxLength) ?? 0
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
    }
}

/// What a form field asks for.
enum AutofillField: String, CaseIterable {
    case fullName, givenName, familyName, organization
    case street, line1, line2, city, state, postalCode, country, phone, email
    case cardName, cardNumber, cardExpiry, cardExpMonth, cardExpYear, cardSecurityCode

    var isCard: Bool { rawValue.hasPrefix("card") }

    /// Fields that, together, make a form an address form. Email and phone alone don't: those
    /// are on every sign-up and newsletter form.
    var isPostal: Bool { [.street, .line1, .line2, .city, .state, .postalCode, .country].contains(self) }

    /// What the field asks for: the `autocomplete` attribute when the site set one, otherwise a
    /// guess from its name, id, label and placeholder, as Chrome and Safari make.
    static func classify(_ info: AutofillFieldInfo) -> AutofillField? {
        if let field = fromAutocomplete(info.autocomplete) { return field }
        let tokens = info.autocomplete.lowercased().split(separator: " ")
        // The site said what the field is, and it's something else (a one-time code, a new password…).
        if let last = tokens.last, !["on", "off", "nope", "false", "no"].contains(last), !last.hasPrefix("section-") { return nil }
        if info.type == "email" { return .email }
        let text = [info.name, info.elementID, info.label, info.placeholder].joined(separator: " ")
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if info.type == "tel", !matches(text, range: range, regex: telExcludeRegex) { return .phone }
        if matches(text, range: range, regex: nonAutofillRegex) { return nil }
        for (field, regex) in compiledPatterns where matches(text, range: range, regex: regex) {
            if field == .fullName, matches(text, range: range, regex: fullNameExcludeRegex) { continue }
            return field
        }
        return nil
    }

    private static func compile(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let telExcludeRegex = compile(#"card|cc|cvc|cvv|zip|postal"#)
    private static let nonAutofillRegex = compile(#"search|coupon|promo|gift|voucher|captcha|user.?name|login|otp|one.?time|verification.?code|discount"#)
    private static let fullNameExcludeRegex = compile(#"user|company|business|card|first|last|given|family|middle|nick|display"#)

    /// In the order they're tried: card fields before names, since "name on card" is a name.
    private static let compiledPatterns: [(AutofillField, NSRegularExpression)] = [
        (.cardSecurityCode, compile(#"cvc|cvv|csc|security.?code|card.?verification|\bcid\b|\bcvn\b"#)),
        (.cardExpMonth, compile(#"(exp|card|cc).{0,16}(month|\bmm\b)"#)),
        (.cardExpYear, compile(#"(exp|card|cc).{0,16}(year|\byy)"#)),
        (.cardExpiry, compile(#"expir|exp.?date|\bexp\b|mm.?/.?yy|valid.?(thru|through)|card.?exp|cc.?exp"#)),
        (.cardName, compile(#"name.?on.?card|card.?holder|cardholder|cc.?name|card.?name|holder.?name|nameoncard"#)),
        (.cardNumber, compile(#"card.?number|card.?num|cardnum|cc.?num|ccnumber|credit.?card|debit.?card|card.?no\b|\bpan\b|acct.?num"#)),
        (.email, compile(#"e.?mail"#)),
        (.phone, compile(#"phone|mobile|\btel\b|telephone|\bcell"#)),
        (.organization, compile(#"company|organi[sz]ation|business.?name|\borg\b"#)),
        (.line2, compile(#"address.?(line)?.?2|addr.?2|\bapt\b|apartment|suite|\bunit\b|floor|address2|line.?2"#)),
        (.line1, compile(#"address.?(line)?.?1|addr.?1|address1|line.?1|street|\baddress\b|\baddr\b"#)),
        (.city, compile(#"city|town|locality|suburb|address.?level.?2"#)),
        (.postalCode, compile(#"zip|postal|post.?code|postcode|pin.?code|\bplz\b"#)),
        (.country, compile(#"country"#)),
        (.state, compile(#"state|province|region|county|prefecture|address.?level.?1"#)),
        (.givenName, compile(#"first.?name|given.?name|\bfname|forename|first\b"#)),
        (.familyName, compile(#"last.?name|family.?name|surname|\blname|last\b"#)),
        (.fullName, compile(#"full.?name|your.?name|\bname\b|^name"#)),
    ]

    private static func matches(_ text: String, range: NSRange, regex: NSRegularExpression) -> Bool {
        regex.firstMatch(in: text, range: range) != nil
    }

    /// The HTML autofill tokens (https://html.spec.whatwg.org/#autofill-field).
    private static func fromAutocomplete(_ value: String) -> AutofillField? {
        let tokens = value.lowercased().split(separator: " ")
        guard let token = tokens.last else { return nil }
        return switch token {
        case "name": .fullName
        case "given-name": .givenName
        case "family-name": .familyName
        case "organization": .organization
        case "street-address": .street
        case "address-line1": .line1
        case "address-line2": .line2
        case "address-level2": .city
        case "address-level1": .state
        case "postal-code": .postalCode
        case "country", "country-name": .country
        case "tel", "tel-national": .phone
        case "email": .email
        case "cc-name": .cardName
        case "cc-number": .cardNumber
        case "cc-exp": .cardExpiry
        case "cc-exp-month": .cardExpMonth
        case "cc-exp-year": .cardExpYear
        case "cc-csc": .cardSecurityCode
        default: nil
        }
    }
}

/// The fields a page shows, by the script's tag, and what each one asks for.
struct AutofillForm: Equatable {
    var fields: [String: AutofillField] = [:]
    var info: [String: AutofillFieldInfo] = [:]

    init(_ infos: [AutofillFieldInfo] = []) {
        for info in infos {
            guard let field = AutofillField.classify(info) else { continue }
            fields[info.id] = field
            self.info[info.id] = info
        }
    }

    /// A card number field.
    var hasCard: Bool { fields.values.contains(.cardNumber) }

    /// At least three kinds of address fields, one of them the street, city or postal code.
    var hasAddress: Bool {
        let kinds = Set(fields.values.filter { !$0.isCard && $0 != .email })
        return kinds.count >= 3 && kinds.contains { [.street, .line1, .city, .postalCode].contains($0) }
            && kinds.contains { $0.isPostal }
    }

    var isEmpty: Bool { !hasCard && !hasAddress }

    private func isSelect(_ id: String) -> Bool { info[id]?.tag == "select" }

    /// Values to fill from an address, by field tag. Each field gets the ways to write its
    /// value, best first: an input takes the first, a menu takes the first option that matches.
    /// The fields of one part of the page: the part of `focused` when it's a field of the kind
    /// being filled, otherwise the first such part on the page.
    func fields(in kind: (AutofillField) -> Bool, focused: String?) -> [(id: String, field: AutofillField)] {
        let matching = fields.filter { kind($0.value) }
        let group = focused.flatMap { matching[$0] != nil ? info[$0]?.group : nil }
            ?? matching.keys.min { (Int($0) ?? .max) < (Int($1) ?? .max) }.flatMap { info[$0]?.group }
        return matching.filter { info[$0.key]?.group == group }.map { ($0.key, $0.value) }
    }

    func values(for address: AutofillAddress, focused: String? = nil) -> [String: [String]] {
        let lines = address.streetLines
        let nameParts = address.name.split(separator: " ").map(String.init)
        var result: [String: [String]] = [:]
        for (id, field) in fields(in: { !$0.isCard }, focused: focused) {
            let value: [String] = switch field {
            case .fullName: [address.name]
            case .givenName: [nameParts.count > 1 ? nameParts.dropLast().joined(separator: " ") : address.name]
            case .familyName: [nameParts.count > 1 ? nameParts.last ?? "" : ""]
            case .organization: [address.organization]
            case .street: [info[id]?.tag == "textarea" ? lines.joined(separator: "\n") : lines.joined(separator: ", ")]
            case .line1: [lines.first ?? ""]
            case .line2: [lines.dropFirst().joined(separator: ", ")]
            case .city: [address.city]
            case .state: Regions.stateNames(address.state)
            case .postalCode: [address.postalCode]
            case .country: Regions.countryNames(address.country)
            case .phone: [address.phone]
            case .email: [address.email]
            default: []
            }
            if let first = value.first, !first.isEmpty { result[id] = value }
        }
        return result
    }

    /// Values to fill from a card and its number. The security code is left for the person.
    func values(for card: AutofillCard, number: String, focused: String? = nil) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (id, field) in fields(in: \.isCard, focused: focused) {
            let info = info[id]
            var value: [String] = []
            switch field {
            case .cardName: value = [card.cardholder]
            case .cardNumber: value = [CardNumber.digits(number)]
            case .cardExpiry:
                if let m = card.expMonth, let y = card.expYear {
                    let hint = ((info?.placeholder ?? "") + " " + (info?.label ?? "")).lowercased()
                    let long = hint.contains("yyyy") || (info?.maxLength ?? 0) >= 7
                    let slash = !(hint.contains("mmyy") || (info?.maxLength ?? 0) == 4)
                    value = [String(format: long ? "%02d%@%04d" : "%02d%@%02d", m, slash ? "/" : "", long ? y : y % 100)]
                }
            case .cardExpMonth:
                if let m = card.expMonth {
                    value = [String(format: "%02d", m), String(m), CardExpiry.monthNames[m - 1].capitalized,
                             String(CardExpiry.monthNames[m - 1].prefix(3)).capitalized]
                    if isSelect(id) == false, info?.maxLength == 1 { value = [String(m)] }
                }
            case .cardExpYear:
                if let y = card.expYear {
                    let hint = ((info?.placeholder ?? "") + " " + (info?.label ?? "")).lowercased()
                    let short = info?.maxLength == 2 || (hint.contains("yy") && !hint.contains("yyyy"))
                    value = short && !isSelect(id) ? [String(format: "%02d", y % 100)] : [String(y), String(format: "%02d", y % 100)]
                }
            default: break
            }
            if let first = value.first, !first.isEmpty { result[id] = value }
        }
        return result
    }

    /// What the person typed, read back as an address and a card when there's enough of one.
    /// `values` are the fields' contents by tag.
    func entered(_ values: [String: String], profileID: Profile.ID) -> (address: AutofillAddress?, card: (card: AutofillCard, number: String)?) {
        var address = AutofillAddress(profileID: profileID)
        var card = AutofillCard(profileID: profileID)
        var number = ""
        var given = "", family = "", line1 = "", line2 = "", street = ""
        var month: Int?, year: Int?
        for (id, raw) in values {
            guard let field = fields[id] else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch field {
            case .fullName: address.name = value
            case .givenName: given = value
            case .familyName: family = value
            case .organization: address.organization = value
            case .street: street = value
            case .line1: line1 = value
            case .line2: line2 = value
            case .city: address.city = value
            case .state: address.state = value
            case .postalCode: address.postalCode = value
            case .country: address.country = value
            case .phone: address.phone = value
            case .email: address.email = value
            case .cardName: card.cardholder = value
            case .cardNumber: number = value
            case .cardExpiry:
                if let both = CardExpiry.combined(value) { month = both.month; year = both.year }
            case .cardExpMonth: month = CardExpiry.month(value)
            case .cardExpYear: year = CardExpiry.year(value)
            case .cardSecurityCode: break
            }
        }
        if address.name.isEmpty { address.name = [given, family].filter { !$0.isEmpty }.joined(separator: " ") }
        address.street = street.isEmpty ? [line1, line2].filter { !$0.isEmpty }.joined(separator: "\n") : street

        let hasAddress = !address.streetLines.isEmpty && !(address.city.isEmpty && address.postalCode.isEmpty)
        var savedCard: (AutofillCard, String)?
        if CardNumber.isValid(number) {
            let digits = CardNumber.digits(number)
            card.last4 = String(digits.suffix(4))
            card.brand = CardNumber.brand(of: digits)
            card.expMonth = month
            card.expYear = year
            if card.cardholder.isEmpty { card.cardholder = address.name }
            savedCard = (card, digits)
        }
        return (hasAddress ? address : nil, savedCard)
    }
}

/// Ways to write a state or country, for menus that list codes or names.
enum Regions {
    static let usStates: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California", "CO": "Colorado",
        "CT": "Connecticut", "DE": "Delaware", "DC": "District of Columbia", "FL": "Florida", "GA": "Georgia",
        "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois", "IN": "Indiana", "IA": "Iowa", "KS": "Kansas",
        "KY": "Kentucky", "LA": "Louisiana", "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts",
        "MI": "Michigan", "MN": "Minnesota", "MS": "Mississippi", "MO": "Missouri", "MT": "Montana",
        "NE": "Nebraska", "NV": "Nevada", "NH": "New Hampshire", "NJ": "New Jersey", "NM": "New Mexico",
        "NY": "New York", "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma",
        "OR": "Oregon", "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina", "SD": "South Dakota",
        "TN": "Tennessee", "TX": "Texas", "UT": "Utah", "VT": "Vermont", "VA": "Virginia", "WA": "Washington",
        "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming", "PR": "Puerto Rico",
    ]

    /// "CA" → ["CA", "California"]; "California" → ["California", "CA"].
    static func stateNames(_ state: String) -> [String] {
        let trimmed = state.trimmingCharacters(in: .whitespaces)
        if let name = usStates[trimmed.uppercased()] { return [trimmed.uppercased(), name] }
        if let code = usStates.first(where: { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame })?.key {
            return [trimmed, code]
        }
        return [trimmed]
    }

    private static let englishLocale = Locale(identifier: "en_US")
    private static let regionByLowerName: [String: String] = {
        var map: [String: String] = [
            "usa": "US", "united states of america": "US", "u.s.a.": "US", "u.s.": "US",
            "uk": "GB", "great britain": "GB", "england": "GB",
        ]
        for region in Locale.Region.isoRegions {
            let id = region.identifier
            if let en = englishLocale.localizedString(forRegionCode: id) { map[en.lowercased()] = id }
            if let cur = Locale.current.localizedString(forRegionCode: id), map[cur.lowercased()] == nil { map[cur.lowercased()] = id }
        }
        return map
    }()

    /// "United States" → ["United States", "US", "USA", "United States of America"], and the
    /// same from a code.
    static func countryNames(_ country: String) -> [String] {
        let trimmed = country.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [""] }
        let lower = trimmed.lowercased()
        let code: String?
        if let mapped = regionByLowerName[lower] {
            code = mapped
        } else if trimmed.count == 2, englishLocale.localizedString(forRegionCode: trimmed.uppercased()) != nil {
            code = trimmed.uppercased()
        } else {
            code = nil
        }
        guard let code else { return [trimmed] }
        var names = [trimmed, code]
        if let name = englishLocale.localizedString(forRegionCode: code) { names.append(name) }
        if code == "US" { names += ["USA", "United States of America"] }
        if code == "GB" { names += ["UK", "Great Britain"] }
        var seen = Set<String>()
        return names.filter { seen.insert($0.lowercased()).inserted }
    }
}

// MARK: - Page script

/// What the autofill script reports, as JSON, over the sign-in script's channel.
enum AutofillMessage: Equatable {
    /// The form fields the page shows now.
    case fields([AutofillFieldInfo])
    /// A form was sent with these contents, by field tag.
    case submitted([String: String])
    /// The person clicked or tabbed into this field.
    case focused(String)

    static func parse(_ json: String) -> AutofillMessage? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["kind"] as? String else { return nil }
        switch kind {
        case "af-fields":
            struct Fields: Decodable { var fields: [AutofillFieldInfo] }
            return (try? JSONDecoder().decode(Fields.self, from: data)).map { .fields($0.fields) }
        case "af-focus":
            return (object["id"] as? String).map { .focused($0) }
        case "af-submit":
            guard let values = object["values"] as? [String: String] else { return nil }
            return .submitted(values)
        default:
            return nil
        }
    }
}

/// The script Embark puts next to the sign-in script, in the main frame of each page: it tags
/// the page's form fields, describes them to Embark, and reports what a sent form held. It
/// fills nothing by itself; `fillCall` does, when the person picks an address or card.
enum AutofillScript {
    static func source(for channel: LoginScript.Channel) -> String {
        let send = switch channel {
        case .console: "console.log(\(LoginScript.literal(LoginScript.consolePrefix)) + JSON.stringify(m))"
        case .webKit: "window.webkit.messageHandlers.embarkLogin.postMessage(JSON.stringify(m))"
        }
        return """
        (() => {
          if (window.__embarkAutofill) return;
          window.__embarkAutofill = true;
          const send = (m) => { try { \(send); } catch (e) {} };
          const skip = new Set(['hidden', 'password', 'submit', 'button', 'checkbox', 'radio', 'file', 'image', 'reset',
                                'search', 'range', 'color', 'date', 'datetime-local', 'time', 'week', 'select-multiple']);
          const visible = (el) => el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
          const clean = (t) => (t || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
          const labelOf = (el) => {
            let t = el.labels && el.labels.length ? [...el.labels].map((l) => l.textContent).join(' ') : '';
            if (!t) t = el.getAttribute('aria-label') || '';
            if (!t) {
              const by = el.getAttribute('aria-labelledby');
              if (by) t = by.split(/\\s+/).map((i) => (document.getElementById(i) || {}).textContent || '').join(' ');
            }
            return clean(t);
          };
          const groupOf = (el, formIndex) => {
            const ac = el.getAttribute('autocomplete');
            let section = '';
            if (ac) {
              section = ac.toLowerCase().split(/\\s+/)
                .filter((t) => t.startsWith('section-') || t === 'shipping' || t === 'billing').join(' ');
            }
            return section + '|' + (el.form ? (formIndex.get(el.form) ?? -1) : -1);
          };
          let next = 0, last = null, timer = 0, sent = '', focused = '';
          const scan = () => {
            timer = 0;
            // Read pass first: gather visible fields without mutating attributes to avoid layout thrashing.
            const raw = document.querySelectorAll('input, select, textarea');
            const found = [];
            for (const el of raw) {
              if (found.length >= 80) break;
              const type = (el.type || '').toLowerCase();
              if (skip.has(type) || el.disabled || !visible(el)) continue;
              found.push([el, type]);
            }
            const formIndex = new Map();
            const forms = document.forms;
            for (let i = 0; i < forms.length; i++) formIndex.set(forms[i], i);
            // Write pass: tag elements and build payload.
            const list = [];
            let key = '';
            for (let i = 0; i < found.length; i++) {
              const el = found[i][0], type = found[i][1];
              let id = el.dataset.embarkAf;
              if (!id) { id = String(++next); el.dataset.embarkAf = id; }
              key += (i ? ',' : '') + id;
              list.push({ id, ac: el.getAttribute('autocomplete') || '', name: el.name || '',
                          el: el.id || '', label: labelOf(el), ph: el.placeholder || '', type,
                          tag: el.tagName.toLowerCase(), max: el.maxLength > 0 ? el.maxLength : 0, g: groupOf(el, formIndex) });
            }
            if (key === last) return;
            last = key;
            send({ kind: 'af-fields', fields: list });
          };
          const later = () => { if (!timer) timer = setTimeout(scan, 500); };
          // Rescans only when form fields come or go: busy pages change their DOM constantly,
          // and a scan reads layout for every field.
          const fieldSelector = 'input, select, textarea';
          const isFieldTag = (tag) => tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA';
          const hasField = (node) => {
            if (node.nodeType !== 1) return false;
            if (isFieldTag(node.tagName)) return true;
            return node.childElementCount > 0 && node.querySelector(fieldSelector) !== null;
          };
          const changed = (records) => {
            if (timer) return;
            for (const r of records) {
              for (const n of r.addedNodes) { if (hasField(n)) { later(); return; } }
              for (const n of r.removedNodes) { if (hasField(n)) { later(); return; } }
            }
          };
          const capture = () => {
            if (next === 0) return;
            const values = {};
            for (const el of document.querySelectorAll('[data-embark-af]')) {
              const v = el.tagName === 'SELECT' ? ((el.selectedOptions[0] || {}).text || el.value) : el.value;
              if (v && v.trim()) values[el.dataset.embarkAf] = String(v).slice(0, 200);
            }
            const key = JSON.stringify(values);
            if (key === '{}' || key === sent) return;
            sent = key;
            send({ kind: 'af-submit', values });
          };
          document.addEventListener('focusin', (e) => {
            // A field that was hidden at the last scan (shown by a class or style change).
            if (e.target && isFieldTag(e.target.tagName) && !e.target.dataset.embarkAf) scan();
            const id = e.target && e.target.dataset && e.target.dataset.embarkAf;
            if (id && id !== focused) { focused = id; send({ kind: 'af-focus', id }); }
          }, true);
          document.addEventListener('submit', capture, true);
          document.addEventListener('click', (e) => {
            if (next > 0 && e.target.closest && e.target.closest('button, input[type=submit], [role=button]')) capture();
          }, true);
          document.addEventListener('keydown', (e) => {
            if (next > 0 && e.key === 'Enter' && e.target.tagName === 'INPUT') capture();
          }, true);
          new MutationObserver(changed).observe(document.documentElement, { childList: true, subtree: true });
          scan();
        })();
        """
    }

    /// Fills fields by tag. Self-contained, so it runs in any script world. Each value is a list
    /// of ways to write it: inputs take the first, menus the first option that matches.
    static func fillCall(_ values: [String: [String]]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return """
        ((values) => {
          let filled = 0;
          for (const [id, wants] of Object.entries(values)) {
            if (!/^[0-9]+$/.test(id)) continue;
            const el = document.querySelector('[data-embark-af="' + id + '"]');
            if (!el || el.disabled || el.readOnly) continue;
            if (el.tagName === 'SELECT') {
              const lower = wants.map((w) => String(w).toLowerCase().trim());
              const opts = [...el.options];
              const opt = opts.find((o) => lower.includes(o.value.toLowerCase().trim()) || lower.includes(o.text.toLowerCase().trim()))
                || opts.find((o) => lower.some((w) => w.length >= 3 && o.text.toLowerCase().includes(w)));
              if (!opt) continue;
              el.value = opt.value;
            } else {
              const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value').set;
              el.focus();
              setter.call(el, wants[0]);
              el.dispatchEvent(new Event('input', { bubbles: true }));
            }
            el.dispatchEvent(new Event('change', { bubbles: true }));
            el.blur();
            filled += 1;
          }
          return filled;
        })(\(json))
        """
    }
}

/// A sent form's address or card, waiting on the "Save?" answer.
enum PendingAutofill: Equatable {
    /// `isUpdate`: it adds details to an address saved already.
    case address(AutofillAddress, isUpdate: Bool)
    /// `isUpdate`: the card is saved already, with another expiry or name.
    case card(AutofillCard, number: String, isUpdate: Bool)
}
