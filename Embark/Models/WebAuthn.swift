import Foundation

// Passkeys (WebAuthn) without the system calls: what the page script sends, which site a
// request may act for, and the parts of a new credential pages read back. The calls to
// AuthenticationServices are in Engine/Passkeys.swift.

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if base64.contains("=") || base64.contains(where: \.isWhitespace) { return nil }
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// A message from the page script (Resources/Passkeys/Passkeys.js), as JSON.
struct WebAuthnMessage: Decodable, Equatable {
    enum Operation: String, Decodable {
        /// navigator.credentials.create
        case create
        /// navigator.credentials.get
        case get
        /// The page aborted request `id`.
        case cancel
        /// isUserVerifyingPlatformAuthenticatorAvailable
        case available
    }

    var op: Operation
    var id: Int
    var create: CreationOptions?
    var get: RequestOptions?

    static func parse(_ json: String) -> WebAuthnMessage? {
        try? JSONDecoder().decode(WebAuthnMessage.self, from: Data(json.utf8))
    }

    /// A credential the site names, by id.
    struct Descriptor: Decodable, Equatable {
        var type: String
        var id: String
        var transports: [String]?
    }

    /// PublicKeyCredentialCreationOptions with buffers as base64url.
    struct CreationOptions: Decodable, Equatable {
        struct RelyingParty: Decodable, Equatable {
            var id: String?
            var name: String
        }

        struct User: Decodable, Equatable {
            var id: String
            var name: String
            var displayName: String
        }

        struct Parameter: Decodable, Equatable {
            var type: String
            var alg: Int
        }

        struct Selection: Decodable, Equatable {
            var authenticatorAttachment: String?
            var residentKey: String?
            var requireResidentKey: Bool?
            var userVerification: String?
        }

        struct Extensions: Decodable, Equatable {
            var credProps: Bool?
        }

        var rp: RelyingParty
        var user: User
        var challenge: String
        var pubKeyCredParams: [Parameter]
        var excludeCredentials: [Descriptor]?
        var authenticatorSelection: Selection?
        var attestation: String?
        var extensions: Extensions?

        /// The site wants a passkey on this Mac or the phone (not a security key) only.
        var wantsPlatformOnly: Bool { authenticatorSelection?.authenticatorAttachment == "platform" }
        /// The site wants a security key only.
        var wantsSecurityKeyOnly: Bool { authenticatorSelection?.authenticatorAttachment == "cross-platform" }

        /// The algorithms Apple's authenticators make: ES256 (-7) for both, and the site must allow it.
        var allowsES256: Bool { pubKeyCredParams.contains { $0.type == "public-key" && $0.alg == -7 } }

        var residentKey: String {
            if let key = authenticatorSelection?.residentKey { return key }
            return authenticatorSelection?.requireResidentKey == true ? "required" : "discouraged"
        }
    }

    /// PublicKeyCredentialRequestOptions with buffers as base64url.
    struct RequestOptions: Decodable, Equatable {
        struct Extensions: Decodable, Equatable {
            var appid: String?
        }

        var challenge: String
        var rpId: String?
        var allowCredentials: [Descriptor]?
        var userVerification: String?
        var extensions: Extensions?
    }
}

/// The web origin a request comes from. Passkeys work only on secure pages: https, or plain
/// http to this Mac while developing a site.
struct WebAuthnOrigin: Equatable {
    var scheme: String
    var host: String
    var port: Int?

    init?(scheme: String, host: String, port: Int?) {
        let scheme = scheme.lowercased(), host = host.lowercased()
        guard !host.isEmpty else { return nil }
        guard scheme == "https" || (scheme == "http" && Self.isLocal(host)) else { return nil }
        self.scheme = scheme
        self.host = host
        let defaultPort = scheme == "https" ? 443 : 80
        self.port = (port == nil || port == 0 || port == defaultPort) ? nil : port
    }

    init?(url: URL?) {
        guard let url, let scheme = url.scheme, let host = url.host(percentEncoded: false) else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    init?(_ text: String) { self.init(url: URL(string: text)) }

    /// As it appears in clientDataJSON: "https://example.com" or "https://example.com:8443".
    var serialized: String {
        let hostPart = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(scheme)://\(hostPart):\($0)" } ?? "\(scheme)://\(hostPart)"
    }

    /// The relying party ID a request may use: the page's host, or a registrable domain the host
    /// is part of (a page on login.example.com can use "example.com", never "com" or another
    /// site). Nil when the site asked for one it can't use.
    func relyingPartyID(requested: String?, suffixes: PublicSuffixList = .shared) -> String? {
        guard let requested = requested?.lowercased(), !requested.isEmpty, requested != host else { return host }
        guard !Self.isIPAddress(host), !Self.isIPAddress(requested),
              host.hasSuffix("." + requested),
              requested.contains("."),
              !requested.hasPrefix("."), !requested.hasSuffix("."),
              !suffixes.isPublicSuffix(requested) else { return nil }
        return requested
    }

    private static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    private static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}

/// The Public Suffix List: names under which anyone can have a site (com, co.uk, github.io), so
/// a relying party ID there would cover other people's sites. Read from
/// Resources/PublicSuffix/public_suffix_list.txt.
struct PublicSuffixList: Sendable {
    private var rules: Set<String> = []
    private var wildcards: Set<String> = []
    private var exceptions: Set<String> = []

    /// The list's text: one rule per line, "//" comments.
    init(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let rule = line.split(separator: " ").first.map { $0.lowercased() } ?? ""
            if rule.isEmpty || rule.hasPrefix("//") { continue }
            if rule.hasPrefix("!") { exceptions.insert(String(rule.dropFirst())) }
            else if rule.hasPrefix("*.") { wildcards.insert(String(rule.dropFirst(2))) }
            else { rules.insert(rule) }
        }
    }

    static let shared: PublicSuffixList = {
        guard let url = Bundle.main.url(forResource: "public_suffix_list", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            // Without the file, the suffixes most often shared.
            return PublicSuffixList("co.uk\norg.uk\nac.uk\ngov.uk\nco.jp\nco.in\ncom.au\ncom.br\ncom.ar\ngithub.io\npages.dev\nvercel.app\nnetlify.app\nherokuapp.com\nappspot.com\nblogspot.com")
        }
        return PublicSuffixList(text)
    }()

    /// Whether `domain` is a public suffix. Any single label is (the list's implicit "*" rule).
    func isPublicSuffix(_ domain: String) -> Bool {
        let domain = domain.lowercased()
        if exceptions.contains(domain) { return false }
        if rules.contains(domain) { return true }
        guard let dot = domain.firstIndex(of: ".") else { return true }
        return wildcards.contains(String(domain[domain.index(after: dot)...]))
    }
}

/// Enough CBOR (RFC 8949) to read attestation objects and COSE keys.
indirect enum CBOR: Hashable {
    case unsigned(UInt64)
    case negative(Int64)
    case bytes(Data)
    case text(String)
    case array([CBOR])
    case map([CBOR: CBOR])
    case bool(Bool)
    case null
    case float(Double)

    struct Reader {
        private let bytes: [UInt8]
        private(set) var offset: Int

        init(_ data: Data, offset: Int = 0) {
            bytes = [UInt8](data)
            self.offset = offset
        }

        enum Failure: Error { case truncated, unsupported }

        mutating func read(depth: Int = 0) throws -> CBOR {
            guard depth < 16 else { throw Failure.unsupported }
            let initial = try byte()
            let major = initial >> 5, info = initial & 0x1f
            switch major {
            case 0: return .unsigned(try argument(info))
            case 1:
                let value = try argument(info)
                guard value < UInt64(Int64.max) else { throw Failure.unsupported }
                return .negative(-1 - Int64(value))
            case 2: return .bytes(Data(try take(try length(info))))
            case 3:
                guard let text = String(bytes: try take(try length(info)), encoding: .utf8) else { throw Failure.unsupported }
                return .text(text)
            case 4:
                let count = try length(info)
                var items: [CBOR] = []
                for _ in 0..<count { items.append(try read(depth: depth + 1)) }
                return .array(items)
            case 5:
                let count = try length(info)
                var items: [CBOR: CBOR] = [:]
                for _ in 0..<count {
                    let key = try read(depth: depth + 1)
                    items[key] = try read(depth: depth + 1)
                }
                return .map(items)
            case 6:
                _ = try argument(info)
                return try read(depth: depth + 1)
            default:
                switch info {
                case 20: return .bool(false)
                case 21: return .bool(true)
                case 22, 23: return .null
                case 25: return .float(Self.half(UInt16(try argument(info))))
                case 26: return .float(Double(Float(bitPattern: UInt32(try argument(info)))))
                case 27: return .float(Double(bitPattern: try argument(info)))
                default: throw Failure.unsupported
                }
            }
        }

        /// IEEE 754 half precision (Float16 isn't available on Intel Macs).
        private static func half(_ bits: UInt16) -> Double {
            let sign: Double = bits & 0x8000 != 0 ? -1 : 1
            let exponent = Int(bits >> 10 & 0x1f), fraction = Double(bits & 0x3ff)
            switch exponent {
            case 0: return sign * fraction * pow(2, -24)
            case 31: return fraction == 0 ? sign * .infinity : .nan
            default: return sign * (1 + fraction / 1024) * pow(2, Double(exponent - 15))
            }
        }

        private mutating func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw Failure.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= bytes.count - offset else { throw Failure.truncated }
            defer { offset += count }
            return bytes[offset..<offset + count]
        }

        private mutating func argument(_ info: UInt8) throws -> UInt64 {
            switch info {
            case 0..<24: return UInt64(info)
            case 24: return UInt64(try byte())
            case 25, 26, 27:
                let size = 1 << Int(info - 24)
                return try take(size).reduce(0) { $0 << 8 | UInt64($1) }
            default: throw Failure.unsupported
            }
        }

        private mutating func length(_ info: UInt8) throws -> Int {
            let value = try argument(info)
            guard value <= UInt64(bytes.count) else { throw Failure.truncated }
            return Int(value)
        }
    }

    static func decode(_ data: Data) -> CBOR? {
        var reader = Reader(data)
        return try? reader.read()
    }

    subscript(key: CBOR) -> CBOR? {
        if case .map(let items) = self { return items[key] }
        return nil
    }

    var data: Data? { if case .bytes(let value) = self { return value }; return nil }

    var integer: Int? {
        switch self {
        case .unsigned(let value): return value <= UInt64(Int.max) ? Int(value) : nil
        case .negative(let value): return Int(value)
        default: return nil
        }
    }
}

/// What pages read from a new credential besides the attestation object itself:
/// getAuthenticatorData(), getPublicKey() and getPublicKeyAlgorithm().
struct WebAuthnAttestation: Equatable {
    var authenticatorData: Data
    var publicKeyAlgorithm: Int?
    /// The public key as a DER SubjectPublicKeyInfo, for the algorithms browsers convert.
    var publicKey: Data?

    init?(attestationObject: Data) {
        guard let authData = CBOR.decode(attestationObject)?[.text("authData")]?.data else { return nil }
        authenticatorData = authData
        let bytes = [UInt8](authData)
        // rpIdHash (32), flags (1), signCount (4), then attested credential data when flag AT is set:
        // AAGUID (16), credential id length (2), credential id, COSE key.
        guard bytes.count >= 37, bytes[32] & 0x40 != 0, bytes.count >= 55 else { return }
        let idLength = Int(bytes[53]) << 8 | Int(bytes[54])
        guard bytes.count > 55 + idLength else { return }
        var reader = CBOR.Reader(authData, offset: 55 + idLength)
        guard let key = try? reader.read() else { return }
        publicKeyAlgorithm = key[.unsigned(3)]?.integer
        publicKey = Self.subjectPublicKeyInfo(cose: key)
    }

    /// COSE key to SubjectPublicKeyInfo: P-256 (ES256) and Ed25519 (EdDSA).
    static func subjectPublicKeyInfo(cose key: CBOR) -> Data? {
        let kty = key[.unsigned(1)]?.integer, crv = key[.negative(-1)]?.integer
        let x = key[.negative(-2)]?.data, y = key[.negative(-3)]?.data
        if kty == 2, crv == 1, let x, let y, x.count == 32, y.count == 32 {
            // SEQUENCE { SEQUENCE { id-ecPublicKey, prime256v1 }, BIT STRING 04 || x || y }
            let prefix: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                                   0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04]
            return Data(prefix) + x + y
        }
        if kty == 1, crv == 6, let x, x.count == 32 {
            let prefix: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]
            return Data(prefix) + x
        }
        return nil
    }
}

/// The JSON the page script turns into a PublicKeyCredential, or into an error.
enum WebAuthnReply {
    /// Hand the request to the engine's own WebAuthn (a cross-origin frame, for one).
    static let fallback = #"{"fallback":true}"#

    static func error(_ name: String, _ message: String) -> String {
        json(["error": ["name": name, "message": message]])
    }

    static func value(_ value: Any) -> String { json(["value": value]) }

    static func registration(credentialID: Data, clientDataJSON: Data, attestationObject: Data,
                             attachment: String?, transports: [String], credProps: Bool, residentKey: Bool?) -> String {
        let attestation = WebAuthnAttestation(attestationObject: attestationObject)
        var response: [String: Any] = [
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "attestationObject": Base64URL.encode(attestationObject),
            "transports": transports,
        ]
        if let attestation {
            response["authenticatorData"] = Base64URL.encode(attestation.authenticatorData)
            if let key = attestation.publicKey { response["publicKey"] = Base64URL.encode(key) }
            if let algorithm = attestation.publicKeyAlgorithm { response["publicKeyAlgorithm"] = algorithm }
        }
        var extensions: [String: Any] = [:]
        if credProps { extensions["credProps"] = residentKey.map { ["rk": $0] } ?? [:] }
        return value(credential(id: credentialID, attachment: attachment, response: response, extensions: extensions))
    }

    static func assertion(credentialID: Data, clientDataJSON: Data, authenticatorData: Data, signature: Data,
                          userHandle: Data?, attachment: String?, usedAppID: Bool?) -> String {
        var response: [String: Any] = [
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "authenticatorData": Base64URL.encode(authenticatorData),
            "signature": Base64URL.encode(signature),
        ]
        if let userHandle, !userHandle.isEmpty { response["userHandle"] = Base64URL.encode(userHandle) }
        var extensions: [String: Any] = [:]
        if let usedAppID { extensions["appid"] = usedAppID }
        return value(credential(id: credentialID, attachment: attachment, response: response, extensions: extensions))
    }

    private static func credential(id: Data, attachment: String?, response: [String: Any], extensions: [String: Any]) -> [String: Any] {
        var credential: [String: Any] = [
            "id": Base64URL.encode(id),
            "rawId": Base64URL.encode(id),
            "type": "public-key",
            "response": response,
            "clientExtensionResults": extensions,
        ]
        credential["authenticatorAttachment"] = attachment ?? NSNull()
        return credential
    }

    private static func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
