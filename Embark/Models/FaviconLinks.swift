import Foundation

/// Reads a page's HTML for the icons it links to.
enum FaviconLinks {
    /// The `href`s of `<link rel="icon">`-like tags, the declared size nearest 64px first.
    static func hrefs(in html: String) -> [String] {
        guard let tag = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: .caseInsensitive) else { return [] }
        func attribute(_ name: String, in text: String) -> String? {
            let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            for group in 1...3 {
                if let range = Range(match.range(at: group), in: text) { return String(text[range]) }
            }
            return nil
        }
        var found: [(href: String, size: Int)] = []
        for match in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let text = String(html[range])
            guard let rel = attribute("rel", in: text)?.lowercased(), rel.split(separator: " ").contains(where: { $0 == "icon" || $0 == "apple-touch-icon" }),
                  let href = attribute("href", in: text)?.trimmingCharacters(in: .whitespaces), !href.isEmpty,
                  !href.hasPrefix("data:") || href.hasPrefix("data:image/") else { continue }
            let size = attribute("sizes", in: text).flatMap { Int($0.lowercased().split(separator: "x").first ?? "") } ?? (rel.contains("apple") ? 180 : 32)
            found.append((href, size))
        }
        // The size nearest 64pt first: crisp at 2x, without a huge download.
        return found.sorted { abs($0.size - 64) < abs($1.size - 64) }.map(\.href)
    }
}
