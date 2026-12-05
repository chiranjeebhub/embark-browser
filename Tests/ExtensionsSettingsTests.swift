import Foundation
import Testing

struct ExtensionsSettingsTests {
    @Test func chromePagesOpenKiteSettings() {
        func pane(_ s: String) -> SettingsPane? { SettingsPane.forChromeURL(URL(string: s)!) }
        #expect(pane("chrome://extensions") == .extensions)
        #expect(pane("chrome://extensions/?id=abc") == .extensions)
        #expect(pane("chrome://settings") == .general)
        #expect(pane("chrome://settings/passwords") == .passwords)
        #expect(pane("chrome://settings/autofill") == .autofill)
        #expect(pane("chrome://settings/privacy") == .privacy)
        #expect(pane("CHROME://Extensions") == .extensions)
        #expect(pane("chrome://version") == nil)
        #expect(pane("https://extensions.example.com") == nil)
    }

    @Test func flagsChromeOnlyFeatures() {
        let claude: [String: Any] = ["permissions": ["sidePanel", "tabs", "debugger", "tabGroups", "storage"]]
        #expect(ExtensionCatalog.limitations(of: claude) == ["Chrome's side panel", "controlling tabs through Chrome's debugger", "tab groups"])
        #expect(ExtensionCatalog.limitations(of: ["side_panel": ["default_path": "p.html"]]) == ["Chrome's side panel"])
        let adBlocker: [String: Any] = ["permissions": ["storage", "declarativeNetRequest", "tabs"]]
        #expect(ExtensionCatalog.limitations(of: adBlocker).isEmpty)
    }
}

