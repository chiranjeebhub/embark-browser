import Foundation
import Testing

/// Passkey requests from the page script, which sites a page may act for, and reading new credentials.
struct WebAuthnTests {
    @Test func base64URLRoundTrips() {
        let data = Data([0xfb, 0xff, 0x3e, 0x00, 0x01])
        #expect(Base64URL.encode(data) == "-_8-AAE")
        #expect(Base64URL.decode("-_8-AAE") == data)
        #expect(Base64URL.decode("") == Data())
        #expect(Base64URL.decode("a b") == nil)
        #expect(Base64URL.decode("AA==") == nil)
    }

    @Test func parsesCreationRequests() throws {
        let json = #"""
        {"op":"create","id":3,"create":{"rp":{"id":"github.com","name":"GitHub"},
         "user":{"id":"dXNlcg","name":"me","displayName":"Me"},"challenge":"Y2hhbGxlbmdl",
         "pubKeyCredParams":[{"type":"public-key","alg":-8},{"type":"public-key","alg":-7}],
         "excludeCredentials":[{"type":"public-key","id":"AQID","transports":["usb"]}],
         "authenticatorSelection":{"authenticatorAttachment":"platform","requireResidentKey":true},
         "extensions":{"credProps":true}}}
        """#
        let message = try #require(WebAuthnMessage.parse(json))
        #expect(message.op == .create)
        #expect(message.id == 3)
        let options = try #require(message.create)
        #expect(options.allowsES256)
        #expect(options.wantsPlatformOnly)
        #expect(!options.wantsSecurityKeyOnly)
        #expect(options.residentKey == "required")
        #expect(options.extensions?.credProps == true)
        #expect(options.excludeCredentials?.first?.transports == ["usb"])
    }

    @Test func parsesSignInRequestsAndOtherMessages() throws {
        let message = try #require(WebAuthnMessage.parse(
            #"{"op":"get","id":1,"get":{"challenge":"AA","rpId":"example.com","allowCredentials":[],"extensions":{"appid":"https://example.com/app"}}}"#))
        #expect(message.get?.rpId == "example.com")
        #expect(message.get?.extensions?.appid == "https://example.com/app")
        #expect(WebAuthnMessage.parse(#"{"op":"available","id":0}"#)?.op == .available)
        #expect(WebAuthnMessage.parse(#"{"op":"cancel","id":7}"#)?.id == 7)
        #expect(WebAuthnMessage.parse(#"{"op":"steal","id":1}"#) == nil)
        #expect(WebAuthnMessage.parse("nope") == nil)
    }

    @Test func originsAreSecurePagesOnly() {
        #expect(WebAuthnOrigin("https://GitHub.com/login")?.serialized == "https://github.com")
        #expect(WebAuthnOrigin("https://example.com:443/")?.serialized == "https://example.com")
        #expect(WebAuthnOrigin("https://example.com:8443/")?.serialized == "https://example.com:8443")
        #expect(WebAuthnOrigin("http://localhost:3000/")?.serialized == "http://localhost:3000")
        #expect(WebAuthnOrigin("http://example.com/") == nil)
        #expect(WebAuthnOrigin("file:///tmp/a.html") == nil)
        #expect(WebAuthnOrigin("about:blank") == nil)
        #expect(WebAuthnOrigin(scheme: "https", host: "example.com", port: 0)?.serialized == "https://example.com")
        #expect(WebAuthnOrigin("https://a.example.com") != WebAuthnOrigin("https://example.com"))
    }

    @Test func relyingPartyIDsStayWithinTheSite() throws {
        let origin = try #require(WebAuthnOrigin("https://login.accounts.example.co.uk"))
        #expect(origin.relyingPartyID(requested: nil) == "login.accounts.example.co.uk")
        #expect(origin.relyingPartyID(requested: "") == "login.accounts.example.co.uk")
        #expect(origin.relyingPartyID(requested: "example.co.uk") == "example.co.uk")
        #expect(origin.relyingPartyID(requested: "Accounts.Example.co.uk") == "accounts.example.co.uk")
        #expect(origin.relyingPartyID(requested: "co.uk") == nil)
        #expect(origin.relyingPartyID(requested: "uk") == nil)
        #expect(origin.relyingPartyID(requested: "ample.co.uk") == nil)
        #expect(origin.relyingPartyID(requested: "other.com") == nil)
        let github = try #require(WebAuthnOrigin("https://github.com"))
        #expect(github.relyingPartyID(requested: "github.com") == "github.com")
        #expect(github.relyingPartyID(requested: "gist.github.com") == nil)
        let pages = try #require(WebAuthnOrigin("https://me.github.io"))
        #expect(pages.relyingPartyID(requested: "github.io") == nil)
        let ip = try #require(WebAuthnOrigin("https://10.0.0.1"))
        #expect(ip.relyingPartyID(requested: "0.0.1") == nil)
        #expect(ip.relyingPartyID(requested: "10.0.0.1") == "10.0.0.1")
    }

    @Test func publicSuffixListRules() throws {
        let list = PublicSuffixList("// comment\ncom\nar\ncom.ar\n*.ck\n!www.ck\ngithub.io\n")
        #expect(list.isPublicSuffix("com.ar"))
        #expect(list.isPublicSuffix("COM.AR"))
        #expect(!list.isPublicSuffix("example.com.ar"))
        #expect(list.isPublicSuffix("anything.ck"))
        #expect(!list.isPublicSuffix("www.ck"))
        #expect(list.isPublicSuffix("io"))
        #expect(list.isPublicSuffix("github.io"))
        #expect(!list.isPublicSuffix("me.github.io"))
        let origin = try #require(WebAuthnOrigin("https://login.example.com.ar"))
        #expect(origin.relyingPartyID(requested: "com.ar", suffixes: list) == nil)
        #expect(origin.relyingPartyID(requested: "example.com.ar", suffixes: list) == "example.com.ar")
    }

    /// An attestation object like Apple's passkeys return: format "none", an ES256 key.
    private static func attestationObject() -> (object: Data, authData: Data, x: Data, y: Data) {
        let x = Data((0..<32).map { UInt8($0) }), y = Data((0..<32).map { UInt8(100 + $0) })
        var cose = Data([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]) + x
        cose += Data([0x22, 0x58, 0x20]) + y
        var authData = Data(repeating: 0xaa, count: 32) + Data([0x45, 0, 0, 0, 1]) + Data(repeating: 0, count: 16)
        authData += Data([0x00, 0x10]) + Data(repeating: 0x07, count: 16) + cose
        var object = Data([0xa3, 0x63]) + Data("fmt".utf8) + Data([0x64]) + Data("none".utf8)
        object += Data([0x67]) + Data("attStmt".utf8) + Data([0xa0])
        object += Data([0x68]) + Data("authData".utf8) + Data([0x58, UInt8(authData.count)]) + authData
        return (object, authData, x, y)
    }

    @Test func readsNewCredentials() throws {
        let sample = Self.attestationObject()
        let attestation = try #require(WebAuthnAttestation(attestationObject: sample.object))
        #expect(attestation.authenticatorData == sample.authData)
        #expect(attestation.publicKeyAlgorithm == -7)
        let key = try #require(attestation.publicKey)
        #expect(key.count == 91)
        #expect(key.prefix(4) == Data([0x30, 0x59, 0x30, 0x13]))
        #expect(key.suffix(64) == sample.x + sample.y)
        #expect(WebAuthnAttestation(attestationObject: Data([0xa0])) == nil)
        #expect(WebAuthnAttestation(attestationObject: Data([0x5f, 0xff])) == nil)
    }

    @Test func cborReadsWhatAuthenticatorsSend() {
        #expect(CBOR.decode(Data([0x18, 0x64])) == .unsigned(100))
        #expect(CBOR.decode(Data([0x38, 0x63])) == .negative(-100))
        #expect(CBOR.decode(Data([0x82, 0xf5, 0xf6])) == .array([.bool(true), .null]))
        #expect(CBOR.decode(Data([0xf9, 0x3c, 0x00])) == .float(1))
        #expect(CBOR.decode(Data([0x5a, 0xff, 0xff, 0xff, 0xff])) == nil)
        #expect(CBOR.decode(Data([0x9f])) == nil)
    }

    @Test func repliesAreWhatThePageScriptReads() throws {
        let sample = Self.attestationObject()
        let text = WebAuthnReply.registration(credentialID: Data([1, 2, 3]), clientDataJSON: Data("{}".utf8),
                                              attestationObject: sample.object, attachment: "platform",
                                              transports: ["hybrid", "internal"], credProps: true, residentKey: true)
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let value = try #require(reply["value"] as? [String: Any])
        #expect(value["id"] as? String == "AQID")
        #expect(value["authenticatorAttachment"] as? String == "platform")
        let response = try #require(value["response"] as? [String: Any])
        #expect(response["publicKeyAlgorithm"] as? Int == -7)
        #expect(response["authenticatorData"] as? String == Base64URL.encode(sample.authData))
        let extensions = try #require(value["clientExtensionResults"] as? [String: Any])
        #expect((extensions["credProps"] as? [String: Bool])?["rk"] == true)

        let assertion = WebAuthnReply.assertion(credentialID: Data([9]), clientDataJSON: Data(), authenticatorData: Data([1]),
                                                signature: Data([2]), userHandle: Data(), attachment: nil, usedAppID: nil)
        #expect(!assertion.contains("userHandle"))
        #expect(assertion.contains(#""authenticatorAttachment":null"#))
        #expect(WebAuthnReply.error("NotAllowedError", "No") == #"{"error":{"message":"No","name":"NotAllowedError"}}"#)
    }
}
