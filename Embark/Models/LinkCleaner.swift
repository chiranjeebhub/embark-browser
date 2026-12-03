import Foundation

/// Takes tracking parameters off a link before it's copied, so a shared link doesn't carry
/// where it was clicked from.
enum LinkCleaner {
    /// Parameters that only track, never change what the page shows.
    static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
        "ttclid", "li_fat_id", "igshid", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc",
        "__hsfp", "hsctatracking", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "rb_clickid",
        "s_cid", "_openstat", "spm", "ref_src", "ref_url", "si",
    ]

    /// Prefixes of tracking parameter names, such as utm_source.
    static let trackingPrefixes = ["utm_", "pk_", "mtm_", "itm_", "_ga"]

    /// The link without tracking parameters, and without Amazon's /ref=… path part, which
    /// only records the click.
    static func clean(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if let items = components.queryItems {
            let kept = items.filter { !isTracking($0.name, host: components.host) }
            if kept.count != items.count { components.queryItems = kept.isEmpty ? nil : kept }
        }
        if let host = components.host, isAmazon(host), let range = components.path.range(of: "/ref=") {
            components.path = String(components.path[..<range.lowerBound])
        }
        return components.url ?? url
    }

    static func isTracking(_ name: String, host: String?) -> Bool {
        let name = name.lowercased()
        if trackingNames.contains(name) { return !(name == "si" && !isShareHost(host)) }
        if name == "ref" || name == "ref_" { return host.map(isAmazon) ?? false }
        return trackingPrefixes.contains { name.hasPrefix($0) }
    }

    /// "si" is a share tracker on YouTube and Spotify; elsewhere it can mean something.
    private static func isShareHost(_ host: String?) -> Bool {
        guard let host else { return false }
        return ["youtube.com", "youtu.be", "spotify.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func isAmazon(_ host: String) -> Bool {
        host.split(separator: ".").contains("amazon")
    }

    /// "[Title](url)" for pasting into notes.
    static func markdownLink(title: String, url: URL) -> String {
        let escaped = title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[\(escaped)](\(clean(url).absoluteString))"
    }
}
