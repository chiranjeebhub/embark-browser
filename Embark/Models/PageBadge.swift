import Foundation

/// The unread count a web app puts in its title, such as "Inbox (3) - Mail" or "(12) X", shown
/// as a badge on its favorite.
enum PageBadge {
    static func unreadCount(inTitle title: String) -> Int? {
        // The first "(number)" in the title; web apps put it first or right after the folder.
        guard let open = title.firstIndex(of: "("),
              let close = title[open...].firstIndex(of: ")") else { return nil }
        let inside = title[title.index(after: open)..<close].replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        let digits = inside.hasSuffix("+") ? String(inside.dropLast()) : inside
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let count = Int(digits), count > 0 else { return nil }
        return count
    }

    /// "3", or "99+" for large counts so the badge stays small.
    static func label(_ count: Int) -> String { count > 99 ? "99+" : "\(count)" }
}
