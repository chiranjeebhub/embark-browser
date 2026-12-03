import Foundation

/// The Library's sections, shown down its left rail.
enum LibrarySection: String, CaseIterable, Identifiable {
    case media, downloads, spaces, archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: "Media"
        case .downloads: "Downloads"
        case .spaces: "Spaces"
        case .archived: "Archived Tabs"
        }
    }

    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .downloads: "arrow.down.circle"
        case .spaces: "square.on.square"
        case .archived: "archivebox"
        }
    }

    var searchPrompt: String {
        switch self {
        case .media: "Search Media…"
        case .downloads: "Search Downloads…"
        case .spaces: "Search Spaces…"
        case .archived: "Search Archived Tabs…"
        }
    }
}

/// A file listed in the Library.
struct LibraryFile: Identifiable, Equatable, Sendable {
    let url: URL
    let modified: Date

    var id: URL { url }
    var name: String { url.lastPathComponent }
}

enum LibraryFiles {
    /// What Media shows: screenshots, pictures and recordings.
    static let mediaExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "mov", "mp4", "m4v",
    ]

    /// The newest files directly inside the folders, newest first. Hidden files, folders and
    /// unfinished downloads are left out; `extensions` narrows it to those kinds.
    static func recent(in folders: [URL], extensions: Set<String>? = nil, limit: Int = 200) -> [LibraryFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        var files: [LibraryFile] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard !unfinishedExtensions.contains(ext) else { continue }
                if let extensions, !extensions.contains(ext) { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                files.append(LibraryFile(url: url, modified: values.contentModificationDate ?? .distantPast))
            }
        }
        return Array(files.sorted { $0.modified > $1.modified }.prefix(limit))
    }

    private static let unfinishedExtensions: Set<String> = ["crdownload", "download", "part"]
}

/// The Library's date headings: Today, Yesterday, Earlier This Week, then by month.
enum LibraryGroups {
    static func title(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if date < now, calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "Earlier This Week" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMMM" : "MMMM yyyy"
        return formatter.string(from: date)
    }

    /// Items under their headings, keeping the order they came in (newest first).
    static func grouped<Item>(_ items: [Item], now: Date = .now, calendar: Calendar = .current,
                              date: (Item) -> Date) -> [(title: String, items: [Item])] {
        var groups: [(title: String, items: [Item])] = []
        for item in items {
            let title = title(for: date(item), now: now, calendar: calendar)
            if groups.last?.title == title {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append((title, [item]))
            }
        }
        return groups
    }

    /// Whether a name matches what's typed in the Library's search field.
    static func matches(_ name: String, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }
}
