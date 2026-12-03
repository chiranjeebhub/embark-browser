import AppKit
import AuthenticationServices
import Security

/// Passkeys for one tab, through macOS: the page script (Resources/Passkeys/Passkeys.js) hands
/// navigator.credentials requests here and Apple's passkey sheet does the rest, with passkeys
/// from iCloud Keychain or a passwords app, a phone nearby, or a security key.
///
/// macOS lets a browser ask for any site's passkeys only when Apple has given it the
/// com.apple.developer.web-browser.public-key-credential entitlement. Without it the page
/// script isn't added and the engine's own WebAuthn runs, as before.
@MainActor
final class PasskeyBroker {
    static let entitlement = "com.apple.developer.web-browser.public-key-credential"

    /// Whether pages get the script. EMBARK_PASSKEYS=1 turns it on without the entitlement, to
    /// try the page side (macOS then refuses the requests themselves); 0 turns it off.
    static let isEnabled: Bool = {
        switch ProcessInfo.processInfo.environment["EMBARK_PASSKEYS"] {
        case "1": return true
        case "0": return false
        default: return hasEntitlement
        }
    }()

    static let hasEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) else { return false }
        return (value as? Bool) == true
    }()

    /// The page script as a function expression, called with the engine's `send`. Nil when
    /// passkeys go through the engine.
    static let pageScript: String? = {
        guard isEnabled,
              let url = Bundle.main.url(forResource: "Passkeys", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return source
    }()

    /// For WKWebView: the page script wired to the "embarkPasskeys" message handler.
    static let webKitScript: String? = pageScript.map { source in
        """
        (
        \(source)
        )((() => {
          const handler = window.webkit?.messageHandlers?.embarkPasskeys;
          if (!handler) return () => {};
          const post = handler.postMessage.bind(handler);
          return (json, reply) => post(json).then(reply, (e) =>
            reply(JSON.stringify({ error: { name: 'NotAllowedError', message: String(e && e.message || e) } })));
        })());
        """
    }

    static let webKitHandlerName = "embarkPasskeys"

    /// The view the tab draws in; the passkey sheet attaches to its window.
    weak var view: NSView?
    private var active: (id: Int, request: PasskeyRequest)?

    init(view: NSView?) {
        self.view = view
    }

    /// Answers one message from the page script. `frame` is the origin of the frame that sent
    /// it, `top` the tab's page; both come from the engine, never from the page.
    func handle(_ json: String, frame: WebAuthnOrigin?, top: WebAuthnOrigin?, reply: @escaping @MainActor (String) -> Void) {
        guard let message = WebAuthnMessage.parse(json) else {
            reply(WebAuthnReply.error("NotSupportedError", "The request couldn't be read."))
            return
        }
        switch message.op {
        case .available:
            reply(Self.isEnabled ? WebAuthnReply.value(Self.platformState != .denied) : WebAuthnReply.fallback)
        case .cancel:
            if let active, active.id == message.id { active.request.cancel() }
            reply(WebAuthnReply.value(true))
        case .create, .get:
            start(message, frame: frame, top: top, reply: reply)
        }
    }

    /// Ends a request still open, when the tab closes.
    func cancelAll() {
        active?.request.cancel()
        active = nil
    }

    private func start(_ message: WebAuthnMessage, frame: WebAuthnOrigin?, top: WebAuthnOrigin?,
                       reply: @escaping @MainActor (String) -> Void) {
        guard Self.isEnabled else { reply(WebAuthnReply.fallback); return }
        guard let frame, let top else {
            reply(WebAuthnReply.error("NotAllowedError", "Passkeys need a secure (https) page."))
            return
        }
        // Frames from another site may use passkeys only if the page allows it, which the
        // engine checks; Embark doesn't see the page's permissions policy. (The engines send
        // only main-frame requests here.)
        guard frame == top else { reply(WebAuthnReply.fallback); return }
        guard active == nil else {
            reply(WebAuthnReply.error("NotAllowedError", "Another passkey request is already open."))
            return
        }
        guard let window = view?.window, window.isVisible, window.isKeyWindow, NSApp.isActive,
              view?.isHiddenOrHasHiddenAncestor == false else {
            reply(WebAuthnReply.error("NotAllowedError", "The page doesn't have focus."))
            return
        }

        let built: Result<PasskeyRequest.Kind, PasskeyFailure>
        if let options = message.create {
            built = Self.registration(options, origin: frame)
        } else if let options = message.get {
            built = Self.assertion(options, origin: frame)
        } else {
            built = .failure(PasskeyFailure("TypeError", "The request has no options."))
        }
        let kind: PasskeyRequest.Kind
        switch built {
        case .success(let value): kind = value
        case .failure(let failure):
            reply(WebAuthnReply.error(failure.name, failure.message))
            return
        }

        let id = message.id
        let request = PasskeyRequest(kind: kind, window: window) { [weak self] result in
            if self?.active?.id == id { self?.active = nil }
            reply(result)
        }
        active = (id, request)
        if Self.platformState == .notDetermined {
            // macOS asks once whether Embark may use passkeys, then the sheet shows.
            ASAuthorizationWebBrowserPublicKeyCredentialManager().requestAuthorizationForPublicKeyCredentials { _ in
                Task { @MainActor in request.perform() }
            }
        } else {
            request.perform()
        }
    }

    static var platformState: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState {
        ASAuthorizationWebBrowserPublicKeyCredentialManager().authorizationStateForPlatformCredentials
    }

    // MARK: Building requests

    private static func registration(_ options: WebAuthnMessage.CreationOptions,
                                     origin: WebAuthnOrigin) -> Result<PasskeyRequest.Kind, PasskeyFailure> {
        guard let rpID = origin.relyingPartyID(requested: options.rp.id) else {
            return .failure(PasskeyFailure("SecurityError", "This site can't use passkeys for \(options.rp.id ?? "")."))
        }
        guard let challenge = Base64URL.decode(options.challenge),
              let userID = Base64URL.decode(options.user.id), (1...64).contains(userID.count) else {
            return .failure(PasskeyFailure("TypeError", "The request is malformed."))
        }
        guard options.allowsES256 else {
            return .failure(PasskeyFailure("NotSupportedError", "This site doesn't accept the kind of key macOS makes."))
        }
        let clientData = ASPublicKeyCredentialClientData(challenge: challenge, origin: origin.serialized)
        let excluded = (options.excludeCredentials ?? []).filter { $0.type == "public-key" }
        let verification = ASAuthorizationPublicKeyCredentialUserVerificationPreference(
            rawValue: options.authenticatorSelection?.userVerification ?? "preferred")
        let attestation = ASAuthorizationPublicKeyCredentialAttestationKind(rawValue: options.attestation ?? "none")
        var requests: [ASAuthorizationRequest] = []

        if !options.wantsSecurityKeyOnly {
            let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
            let request = provider.createCredentialRegistrationRequest(clientData: clientData, name: options.user.name, userID: userID)
            if !options.user.displayName.isEmpty { request.displayName = options.user.displayName }
            request.userVerificationPreference = verification
            request.attestationPreference = attestation
            request.excludedCredentials = excluded.compactMap { Base64URL.decode($0.id) }
                .map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
            request.shouldShowHybridTransport = true
            requests.append(request)
        }
        if !options.wantsPlatformOnly {
            let provider = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
            let request = provider.createCredentialRegistrationRequest(
                clientData: clientData, displayName: options.user.displayName, name: options.user.name, userID: userID)
            request.credentialParameters = [ASAuthorizationPublicKeyCredentialParameters(algorithm: .ES256)]
            request.userVerificationPreference = verification
            request.attestationPreference = attestation
            request.residentKeyPreference = ASAuthorizationPublicKeyCredentialResidentKeyPreference(rawValue: options.residentKey)
            request.excludedCredentials = excluded.compactMap(securityKeyDescriptor)
            requests.append(request)
        }
        return .success(.registration(requests, credProps: options.extensions?.credProps == true))
    }

    private static func assertion(_ options: WebAuthnMessage.RequestOptions,
                                  origin: WebAuthnOrigin) -> Result<PasskeyRequest.Kind, PasskeyFailure> {
        guard let rpID = origin.relyingPartyID(requested: options.rpId) else {
            return .failure(PasskeyFailure("SecurityError", "This site can't use passkeys for \(options.rpId ?? "")."))
        }
        guard let challenge = Base64URL.decode(options.challenge) else {
            return .failure(PasskeyFailure("TypeError", "The request is malformed."))
        }
        let clientData = ASPublicKeyCredentialClientData(challenge: challenge, origin: origin.serialized)
        let allowed = (options.allowCredentials ?? []).filter { $0.type == "public-key" }
        let verification = ASAuthorizationPublicKeyCredentialUserVerificationPreference(
            rawValue: options.userVerification ?? "preferred")

        let platform = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
            .createCredentialAssertionRequest(clientData: clientData)
        platform.allowedCredentials = allowed.compactMap { Base64URL.decode($0.id) }
            .map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        platform.userVerificationPreference = verification
        platform.shouldShowHybridTransport = true

        let securityKey = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
            .createCredentialAssertionRequest(clientData: clientData)
        securityKey.allowedCredentials = allowed.compactMap(securityKeyDescriptor)
        securityKey.userVerificationPreference = verification
        // Sign-ins registered with the older FIDO U2F API name the site by an AppID URL.
        var usesAppID = false
        if let appID = options.extensions?.appid, let appOrigin = WebAuthnOrigin(appID), appOrigin.scheme == "https",
           appOrigin.host == origin.host || origin.relyingPartyID(requested: appOrigin.host) != nil
           || appOrigin.relyingPartyID(requested: rpID) != nil {
            securityKey.appID = appID
            usesAppID = true
        }
        return .success(.assertion([platform, securityKey], reportsAppID: usesAppID))
    }

    private static func securityKeyDescriptor(_ descriptor: WebAuthnMessage.Descriptor)
        -> ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor? {
        guard let id = Base64URL.decode(descriptor.id) else { return nil }
        let known: [String: ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor.Transport] =
            ["usb": .usb, "nfc": .nfc, "ble": .bluetooth]
        var transports = (descriptor.transports ?? []).compactMap { known[$0] }
        if transports.isEmpty { transports = [.usb, .nfc, .bluetooth] }
        return ASAuthorizationSecurityKeyPublicKeyCredentialDescriptor(credentialID: id, transports: transports)
    }
}

struct PasskeyFailure: Error {
    var name: String
    var message: String
    init(_ name: String, _ message: String) {
        self.name = name
        self.message = message
    }
}

/// One run of Apple's passkey sheet. Called back on the main thread.
final class PasskeyRequest: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding,
    @unchecked Sendable {
    enum Kind {
        case registration([ASAuthorizationRequest], credProps: Bool)
        case assertion([ASAuthorizationRequest], reportsAppID: Bool)
    }

    private let kind: Kind
    nonisolated(unsafe) private let window: NSWindow
    nonisolated(unsafe) private var controller: ASAuthorizationController?
    nonisolated(unsafe) private var completion: (@MainActor (String) -> Void)?

    @MainActor
    init(kind: Kind, window: NSWindow, completion: @escaping @MainActor (String) -> Void) {
        self.kind = kind
        self.window = window
        self.completion = completion
    }

    @MainActor
    func perform() {
        guard completion != nil else { return }
        let requests: [ASAuthorizationRequest]
        switch kind {
        case .registration(let list, _), .assertion(let list, _): requests = list
        }
        let controller = ASAuthorizationController(authorizationRequests: requests)
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests()
    }

    @MainActor
    func cancel() {
        if let controller { controller.cancel() } else { finish(WebAuthnReply.error("AbortError", "The request was canceled.")) }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let reply = Self.reply(for: authorization.credential, kind: kind)
        MainActor.assumeIsolated { finish(reply) }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let nsError = error as NSError
        let reply: String
        if nsError.domain == ASAuthorizationError.errorDomain,
           nsError.code == ASAuthorizationError.Code.matchedExcludedCredential.rawValue {
            reply = WebAuthnReply.error("InvalidStateError", "You already have a passkey for this site.")
        } else if nsError.domain == ASAuthorizationError.errorDomain, nsError.code == ASAuthorizationError.Code.canceled.rawValue {
            reply = WebAuthnReply.error("NotAllowedError", "The request was canceled.")
        } else {
            reply = WebAuthnReply.error("NotAllowedError", nsError.localizedDescription)
        }
        MainActor.assumeIsolated { finish(reply) }
    }

    @MainActor
    private func finish(_ reply: String) {
        controller = nil
        guard let completion else { return }
        self.completion = nil
        completion(reply)
    }

    private static func reply(for credential: ASAuthorizationCredential, kind: Kind) -> String {
        let credProps: Bool, reportsAppID: Bool
        switch kind {
        case .registration(_, let props): credProps = props; reportsAppID = false
        case .assertion(_, let appID): credProps = false; reportsAppID = appID
        }
        switch credential {
        case let c as ASAuthorizationPlatformPublicKeyCredentialRegistration:
            guard let attestation = c.rawAttestationObject else { break }
            return WebAuthnReply.registration(
                credentialID: c.credentialID, clientDataJSON: c.rawClientDataJSON, attestationObject: attestation,
                attachment: attachment(c.attachment), transports: ["hybrid", "internal"],
                credProps: credProps, residentKey: true)
        case let c as ASAuthorizationSecurityKeyPublicKeyCredentialRegistration:
            guard let attestation = c.rawAttestationObject else { break }
            return WebAuthnReply.registration(
                credentialID: c.credentialID, clientDataJSON: c.rawClientDataJSON, attestationObject: attestation,
                attachment: "cross-platform", transports: c.transports.map(\.rawValue).sorted(),
                credProps: credProps, residentKey: nil)
        case let c as ASAuthorizationPlatformPublicKeyCredentialAssertion:
            return WebAuthnReply.assertion(
                credentialID: c.credentialID, clientDataJSON: c.rawClientDataJSON, authenticatorData: c.rawAuthenticatorData,
                signature: c.signature, userHandle: c.userID, attachment: attachment(c.attachment),
                usedAppID: reportsAppID ? false : nil)
        case let c as ASAuthorizationSecurityKeyPublicKeyCredentialAssertion:
            return WebAuthnReply.assertion(
                credentialID: c.credentialID, clientDataJSON: c.rawClientDataJSON, authenticatorData: c.rawAuthenticatorData,
                signature: c.signature, userHandle: c.userID, attachment: "cross-platform",
                usedAppID: reportsAppID ? c.appID : nil)
        default:
            break
        }
        return WebAuthnReply.error("NotAllowedError", "macOS returned no passkey.")
    }

    private static func attachment(_ value: ASAuthorizationPublicKeyCredentialAttachment) -> String {
        value == .crossPlatform ? "cross-platform" : "platform"
    }
}
