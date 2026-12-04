import WebKit

/// Development engine built on WKWebView. It needs no downloads, so the UI can be built and
/// tried right away while the Chromium engine is brought up. Each profile maps to its own
/// persistent WKWebsiteDataStore, so logins never mix between spaces.
@MainActor
final class WebKitEngine: BrowserEngine {
    private var stores: [Profile.ID: WKWebsiteDataStore] = [:]

    init() {
        // Settings ▸ Privacy ▸ Start every session signed out.
        if UserDefaults.standard.bool(forKey: PreferenceKey.signsOutAtLaunch) {
            let types = Self.types(for: [.cookies, .storage])
            Task { @MainActor in
                for id in await WKWebsiteDataStore.allDataStoreIdentifiers {
                    await WKWebsiteDataStore(forIdentifier: id).removeData(ofTypes: types, modifiedSince: .distantPast)
                }
            }
        }
    }

    func makePage(url: URL, profile: Profile) -> BrowserPage {
        if profile.isPrivate == true {
            let store = stores[profile.id] ?? .nonPersistent()
            stores[profile.id] = store
            return WebKitPage(url: url, store: store)
        }
        let store = stores[profile.id] ?? WKWebsiteDataStore(forIdentifier: profile.id)
        stores[profile.id] = store
        return WebKitPage(url: url, store: store)
    }

    func removeData(for profile: Profile) {
        stores[profile.id] = nil
        guard profile.isPrivate != true else { return }
        Task { try? await WKWebsiteDataStore.remove(forIdentifier: profile.id) }
    }

    func clearBrowsingData(_ data: BrowsingData, for profile: Profile, completion: @escaping @MainActor () -> Void) {
        let store = stores[profile.id] ?? WKWebsiteDataStore(forIdentifier: profile.id)
        store.removeData(ofTypes: Self.types(for: data), modifiedSince: .distantPast) { completion() }
    }

    private static func types(for data: BrowsingData) -> Set<String> {
        let cookies: Set = [WKWebsiteDataTypeCookies]
        let cache: Set = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        var types: Set<String> = []
        if data.contains(.cookies) { types.formUnion(cookies) }
        if data.contains(.cache) { types.formUnion(cache) }
        if data.contains(.storage) { types.formUnion(WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cookies).subtracting(cache)) }
        return types
    }
}

@MainActor
final class WebKitPage: NSObject, BrowserPage, WKNavigationDelegate, WKUIDelegate {
    private let webView: WKWebView
    private var observations: [NSKeyValueObservation] = []
    fileprivate let passkeys: PasskeyBroker
    weak var delegate: BrowserPageDelegate?
    /// `allowsBackForwardNavigationGestures`.
    var hasNativeSwipeNavigation: Bool { true }

    init(url: URL, store: WKWebsiteDataStore) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.preferences.isElementFullscreenEnabled = true
        // Streaming sites check for Safari before they play anything.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        // Notices sign-ins, for saved passwords. Private windows save none.
        let relay = LoginMessageRelay()
        if store.isPersistent {
            config.userContentController.addUserScript(Self.loginUserScript)
            config.userContentController.add(relay, name: "embarkLogin")
        }
        // Reports what the page plays, for the tab's speaker and the mini player.
        config.userContentController.addUserScript(Self.mediaUserScript)
        config.userContentController.add(relay, name: "embarkMedia")
        // Passkeys through macOS's passkey sheet, in every frame before the page's own scripts.
        let passkeyRelay = PasskeyMessageRelay()
        if let userScript = Self.passkeyUserScript {
            config.userContentController.addUserScript(userScript)
            config.userContentController.addScriptMessageHandler(passkeyRelay, contentWorld: .page, name: PasskeyBroker.webKitHandlerName)
        }
        webView = WKWebView(frame: .zero, configuration: config)
        passkeys = PasskeyBroker(view: webView)
        super.init()
        relay.page = self
        passkeyRelay.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        observations = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.reportLoading() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.reportLoading() } },
        ]
        webView.load(URLRequest(url: url))
    }

    var view: NSView { webView }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }
    func load(_ url: URL) { webView.load(URLRequest(url: url)) }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stopLoading() { webView.stopLoading() }
    var zoomFactor: Double {
        get { webView.pageZoom }
        set { webView.pageZoom = newValue }
    }
    func print() { webView.printOperation(with: .shared).runModal(for: webView.window ?? NSWindow(), delegate: nil, didRun: nil, contextInfo: nil) }

    func close() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "embarkLogin")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "embarkMedia")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: PasskeyBroker.webKitHandlerName, contentWorld: .page)
        passkeys.cancelAll()
        observations.removeAll()
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    /// Sign-ins for saved passwords, and address and card forms for autofill.
    private static let loginScript = LoginScript.source(for: .webKit) + "\n" + AutofillScript.source(for: .webKit)
    private static let loginUserScript = WKUserScript(source: loginScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    private static let mediaScript = MediaScript.source(for: .webKit)
    private static let mediaUserScript = WKUserScript(source: mediaScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    private static let passkeyUserScript: WKUserScript? = PasskeyBroker.webKitScript.map {
        WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    fileprivate func receivedLoginMessage(_ message: String) {
        delegate?.page(self, didPostLoginMessage: message)
    }

    func fillLogin(username: String, password: String) {
        webView.evaluateJavaScript(LoginScript.fillCall(username: username, password: password))
    }

    /// WebKit has no public switch to mute a page, so the media script mutes its elements,
    /// again on every page the tab loads.
    private var isAudioMuted = false

    fileprivate func receivedPasskeyMessage(_ message: String, frame: WKFrameInfo, reply: @escaping @MainActor (String) -> Void) {
        let origin = frame.securityOrigin
        let frameOrigin = WebAuthnOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
        passkeys.handle(message, frame: frameOrigin, top: WebAuthnOrigin(url: webView.url), reply: reply)
    }

    fileprivate func receivedMediaMessage(_ message: String) {
        delegate?.page(self, didPostMediaMessage: message)
    }

    func controlMedia(_ command: MediaCommand) {
        webView.evaluateJavaScript(MediaScript.call(command))
    }

    func setAudioMuted(_ muted: Bool) {
        isAudioMuted = muted
        controlMedia(muted ? .mute : .unmute)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isAudioMuted { controlMedia(.mute) }
    }

    func evaluate(_ script: String, completion: @escaping @MainActor (String?) -> Void) {
        // Its own content world, so the page's scripts can't see or change Embark's.
        webView.callAsyncJavaScript("return JSON.stringify(await (\(script)) ?? null)", in: nil, in: .defaultClient) { result in
            completion(try? result.get() as? String)
        }
    }

    func captureVisiblePage(completion: @escaping @MainActor (Data?) -> Void) {
        webView.takeSnapshot(with: nil) { image, _ in
            let png = image?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
            completion(png)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        delegate?.page(self, didCrashOutOfMemory: false)
    }

    private func reportLoading() {
        delegate?.page(self, didChangeLoading: webView.isLoading, progress: webView.estimatedProgress)
    }

    private func report() {
        delegate?.page(self, didChangeTitle: webView.title, url: webView.url)
    }

    // target=_blank and window.open become new tabs in the current space.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { delegate?.page(self, requestsNewTab: url) }
        return nil
    }
}

/// Hands the sign-in and media scripts' messages to the page without the content controller keeping the
/// page alive.
@MainActor
private final class LoginMessageRelay: NSObject, WKScriptMessageHandler {
    weak var page: WebKitPage?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? String else { return }
        let isMedia = message.name == "embarkMedia"
        MainActor.assumeIsolated {
            if isMedia { page?.receivedMediaMessage(body) } else { page?.receivedLoginMessage(body) }
        }
    }
}

/// Hands the passkey script's requests to the page and its answers back to the script.
@MainActor
private final class PasskeyMessageRelay: NSObject, WKScriptMessageHandlerWithReply {
    weak var page: WebKitPage?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? String, let page else {
            replyHandler(nil, "This page can't use passkeys.")
            return
        }
        // Only the tab's page itself; frames are left to WebKit, which knows their real origin.
        guard message.frameInfo.isMainFrame else {
            replyHandler(WebAuthnReply.fallback, nil)
            return
        }
        page.receivedPasskeyMessage(body, frame: message.frameInfo) { replyHandler($0, nil) }
    }
}
