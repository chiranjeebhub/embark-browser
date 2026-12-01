import Foundation
import Testing

/// Recognizing address and card fields, the values filled into them, and reading a sent form back.
struct AutofillTests {
    private let profile = UUID()

    private func field(_ id: String, ac: String = "", name: String = "", label: String = "", placeholder: String = "",
                       type: String = "text", tag: String = "input", max: Int = 0) -> AutofillFieldInfo {
        AutofillFieldInfo(id: id, autocomplete: ac, name: name, label: label, placeholder: placeholder, type: type, tag: tag, maxLength: max)
    }

    @Test func autocompleteAttributeWins() {
        #expect(AutofillField.classify(field("1", ac: "shipping address-line1", name: "email")) == .line1)
        #expect(AutofillField.classify(field("1", ac: "section-pay billing cc-number")) == .cardNumber)
        #expect(AutofillField.classify(field("1", ac: "one-time-code", name: "zip")) == nil)
        #expect(AutofillField.classify(field("1", ac: "off", name: "postal_code")) == .postalCode)
    }

    @Test func guessesFromNamesAndLabels() {
        #expect(AutofillField.classify(field("1", name: "billing[first_name]")) == .givenName)
        #expect(AutofillField.classify(field("1", label: "Last name")) == .familyName)
        #expect(AutofillField.classify(field("1", label: "Full name")) == .fullName)
        #expect(AutofillField.classify(field("1", name: "username")) == nil)
        #expect(AutofillField.classify(field("1", label: "Name on card")) == .cardName)
        #expect(AutofillField.classify(field("1", label: "Card number")) == .cardNumber)
        #expect(AutofillField.classify(field("1", placeholder: "MM / YY")) == .cardExpiry)
        #expect(AutofillField.classify(field("1", name: "exp-month", tag: "select")) == .cardExpMonth)
        #expect(AutofillField.classify(field("1", name: "cc_exp_year")) == .cardExpYear)
        #expect(AutofillField.classify(field("1", label: "Security code (CVV)")) == .cardSecurityCode)
        #expect(AutofillField.classify(field("1", label: "Apt, suite, etc.")) == .line2)
        #expect(AutofillField.classify(field("1", label: "Street address")) == .line1)
        #expect(AutofillField.classify(field("1", label: "Country/Region", tag: "select")) == .country)
        #expect(AutofillField.classify(field("1", label: "State", tag: "select")) == .state)
        #expect(AutofillField.classify(field("1", label: "ZIP code")) == .postalCode)
        #expect(AutofillField.classify(field("1", label: "Email address", type: "email")) == .email)
        #expect(AutofillField.classify(field("1", label: "Coupon code")) == nil)
        #expect(AutofillField.classify(field("1", name: "q", label: "Search")) == nil)
    }

    private var checkout: AutofillForm {
        AutofillForm([
            field("1", ac: "email", type: "email"),
            field("2", ac: "given-name"),
            field("3", ac: "family-name"),
            field("4", ac: "address-line1"),
            field("5", ac: "address-line2"),
            field("6", ac: "address-level2"),
            field("7", ac: "address-level1", tag: "select"),
            field("8", ac: "postal-code"),
            field("9", ac: "country", tag: "select"),
            field("10", ac: "cc-number"),
            field("11", ac: "cc-exp", placeholder: "MM / YY"),
            field("12", ac: "cc-csc"),
            field("13", name: "newsletter_opt_in_reason"),
        ])
    }

    @Test func recognizesAddressAndCardForms() {
        #expect(checkout.hasAddress)
        #expect(checkout.hasCard)
        let signUp = AutofillForm([field("1", type: "email"), field("2", label: "First name"), field("3", label: "Phone", type: "tel")])
        #expect(!signUp.hasAddress)
        #expect(signUp.isEmpty)
    }

    @Test func fillsAnAddress() {
        let address = AutofillAddress(profileID: profile, name: "Jane Q Appleseed", street: "1 Infinite Loop\nSuite 200",
                                      city: "Cupertino", state: "CA", postalCode: "95014", country: "United States",
                                      email: "jane@example.com")
        let values = checkout.values(for: address)
        #expect(values["1"] == ["jane@example.com"])
        #expect(values["2"] == ["Jane Q"])
        #expect(values["3"] == ["Appleseed"])
        #expect(values["4"] == ["1 Infinite Loop"])
        #expect(values["5"] == ["Suite 200"])
        #expect(values["7"] == ["CA", "California"])
        #expect(values["9"]?.contains("US") == true)
        #expect(values["10"] == nil)
        #expect(values["12"] == nil)
    }

    @Test func fillsOneAddressSectionAtATime() {
        let form = AutofillForm([
            AutofillFieldInfo(id: "1", autocomplete: "shipping address-line1", group: "shipping|0"),
            AutofillFieldInfo(id: "2", autocomplete: "shipping postal-code", group: "shipping|0"),
            AutofillFieldInfo(id: "3", autocomplete: "shipping address-level2", group: "shipping|0"),
            AutofillFieldInfo(id: "4", autocomplete: "billing address-line1", group: "billing|0"),
            AutofillFieldInfo(id: "5", autocomplete: "billing postal-code", group: "billing|0"),
        ])
        let address = AutofillAddress(profileID: profile, street: "1 Infinite Loop", city: "Cupertino", postalCode: "95014")
        #expect(Set(form.values(for: address).keys) == ["1", "2", "3"])
        #expect(Set(form.values(for: address, focused: "5").keys) == ["4", "5"])
        #expect(AutofillMessage.parse(#"{"kind":"af-focus","id":"5"}"#) == .focused("5"))
    }

    @Test func fillsACardButNeverTheSecurityCode() {
        let card = AutofillCard(profileID: profile, cardholder: "Jane Appleseed", last4: "4242", brand: .visa, expMonth: 4, expYear: 2029)
        let values = checkout.values(for: card, number: "4242 4242 4242 4242")
        #expect(values["10"] == ["4242424242424242"])
        #expect(values["11"] == ["04/29"])
        #expect(values["12"] == nil)
        #expect(values["4"] == nil)

        let split = AutofillForm([field("1", ac: "cc-number"), field("2", ac: "cc-exp-month", tag: "select"),
                                  field("3", ac: "cc-exp-year", tag: "select"), field("4", ac: "cc-exp-year", max: 2)])
        let splitValues = split.values(for: card, number: "4242424242424242")
        #expect(splitValues["2"]?.prefix(2) == ["04", "4"])
        #expect(splitValues["2"]?.contains("April") == true)
        #expect(splitValues["3"] == ["2029", "29"])
        #expect(splitValues["4"] == ["29"])
    }

    @Test func readsASentFormBack() {
        let values = ["1": "jane@example.com", "2": "Jane", "3": "Appleseed", "4": "1 Infinite Loop", "6": "Cupertino",
                      "7": "California", "8": "95014", "9": "United States", "10": "4242 4242 4242 4242", "11": "04 / 29", "12": "123"]
        let entered = checkout.entered(values, profileID: profile)
        #expect(entered.address?.name == "Jane Appleseed")
        #expect(entered.address?.street == "1 Infinite Loop")
        #expect(entered.address?.state == "California")
        #expect(entered.card?.number == "4242424242424242")
        #expect(entered.card?.card.last4 == "4242")
        #expect(entered.card?.card.brand == .visa)
        #expect(entered.card?.card.expMonth == 4)
        #expect(entered.card?.card.expYear == 2029)
        #expect(entered.card?.card.cardholder == "Jane Appleseed")

        let bad = checkout.entered(["10": "4242 4242 4242 4241", "4": "1 Loop"], profileID: profile)
        #expect(bad.card == nil)
        #expect(bad.address == nil)
    }

    @Test func cardNumbers() {
        #expect(CardNumber.isValid("4242 4242 4242 4242"))
        #expect(CardNumber.isValid("3782-822463-10005"))
        #expect(!CardNumber.isValid("4242 4242 4242 4241"))
        #expect(!CardNumber.isValid("1234"))
        #expect(!CardNumber.isValid("4242a4242424242424"))
        #expect(CardNumber.brand(of: "378282246310005") == .amex)
        #expect(CardNumber.brand(of: "5555555555554444") == .mastercard)
        #expect(CardNumber.brand(of: "2223003122003222") == .mastercard)
        #expect(CardNumber.brand(of: "6011111111111117") == .discover)
        #expect(CardNumber.formatted("378282246310005") == "3782 822463 10005")
        #expect(CardNumber.formatted("4242424242424242") == "4242 4242 4242 4242")
    }

    @Test func expiries() {
        func both(_ text: String) -> [Int]? { CardExpiry.combined(text).map { [$0.month, $0.year] } }
        #expect(both("04/29") == [4, 2029])
        #expect(both("4 / 2031") == [4, 2031])
        #expect(both("0429") == [4, 2029])
        #expect(both("13/29") == nil)
        #expect(CardExpiry.month("04 - April") == 4)
        #expect(CardExpiry.month("Sep") == 9)
        #expect(CardExpiry.year("2030") == 2030)
        #expect(CardExpiry.year("30") == 2030)

        let card = AutofillCard(profileID: profile, expMonth: 1, expYear: 2020)
        #expect(card.isExpired())
        #expect(card.expiry == "01/20")
    }

    @Test func addressesMatchBySamePlace() {
        let a = AutofillAddress(profileID: profile, name: "Jane", street: "1 Infinite Loop", postalCode: "95014")
        var b = AutofillAddress(profileID: profile, street: "1 infinite  loop\nSuite 2", postalCode: "95014", phone: "555")
        #expect(a.isSamePlace(as: b))
        b.postalCode = "95015"
        #expect(!a.isSamePlace(as: b))
        #expect(!AutofillAddress(profileID: profile).isSamePlace(as: AutofillAddress(profileID: profile)))
        let merged = a.merging(AutofillAddress(profileID: profile, phone: "555"))
        #expect(merged.name == "Jane" && merged.phone == "555")
    }

    @Test func regions() {
        #expect(Regions.stateNames("ny") == ["NY", "New York"])
        #expect(Regions.stateNames("Texas") == ["Texas", "TX"])
        #expect(Regions.countryNames("US").contains("United States"))
        #expect(Regions.countryNames("Germany").contains("DE"))
        #expect(Regions.countryNames("UK").contains("GB"))
    }

    @Test func messagesParse() {
        let fields = AutofillMessage.parse(#"{"kind":"af-fields","fields":[{"id":"3","ac":"postal-code","tag":"input","max":10}]}"#)
        #expect(fields == .fields([AutofillFieldInfo(id: "3", autocomplete: "postal-code", type: "", maxLength: 10)]))
        #expect(AutofillMessage.parse(#"{"kind":"af-submit","values":{"1":"x"}}"#) == .submitted(["1": "x"]))
        #expect(AutofillMessage.parse(#"{"kind":"form"}"#) == nil)
        #expect(LoginMessage.parse(#"{"kind":"af-submit","values":{}}"#) == nil)
    }

    @Test func fillCallIsSafeToRun() {
        let call = AutofillScript.fillCall(["1": ["a\"b</script>\u{2028}"], "x": ["y"]])
        #expect(!call.contains("\u{2028}"))
        #expect(call.contains(#"a\"b"#))
        #expect(call.hasPrefix("((values) =>"))
        #expect(AutofillScript.source(for: .webKit).contains("embarkLogin"))
        #expect(AutofillScript.source(for: .console).contains("embark-login:"))
    }
}
