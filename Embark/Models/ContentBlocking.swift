import Foundation

/// Blocking ads and trackers: where the list comes from and the rules for using it. The
/// Chromium engine does the blocking itself (CEFBridge), on the network thread.
///
/// The list is HaGeZi's Multi NORMAL (github.com/hagezi/dns-blocklists, GPL-3.0), which also
/// covers phishing, malware and scam domains and is built not to break sites. It's downloaded
/// at runtime and kept up to date, not shipped with Embark.
enum ContentBlocking {
    static let listURLs = [
        URL(string: "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/multi-onlydomains.txt")!,
        URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi-onlydomains.txt")!,
    ]

    /// How old the saved list may get before Embark fetches a new one.
    static let refreshInterval: TimeInterval = 3 * 24 * 60 * 60

    /// Whether downloaded text looks like a usable list (not an error page or a cut-off file).
    static func isValidList(_ text: String) -> Bool {
        var domains = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let entry = line.trimmingCharacters(in: .whitespaces)
            if entry.isEmpty || entry.hasPrefix("#") { continue }
            if entry.contains(" ") || entry.contains("<") || !entry.contains(".") { return false }
            domains += 1
        }
        return domains >= 1000
    }

    /// The site a host belongs to: "news.bbc.co.uk" -> "bbc.co.uk". The same heuristic as
    /// CEFBridge's, which decides what counts as the page's own site.
    static func site(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host.lowercased() }
        let keep = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3 ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// Whether a page on `pageHost` making a request to `host` has it blocked, given the list
    /// and the sites the user turned blocking off for. Mirrors CEFBridge's IsBlocked.
    static func blocks(_ host: String, from pageHost: String?, list: Set<String>, allowedSites: Set<String>) -> Bool {
        let host = host.lowercased()
        if let pageHost {
            let pageSite = site(of: pageHost)
            if site(of: host) == pageSite || allowedSites.contains(pageSite) { return false }
        }
        var rest = Substring(host)
        while !rest.isEmpty {
            if list.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { break }
            rest = rest[rest.index(after: dot)...]
        }
        return false
    }
}
