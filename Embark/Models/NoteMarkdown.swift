import Foundation

/// Notes are Markdown text: what's typed is what's saved (and synced), and the editor styles it
/// as it's typed, keeping the marks visible but faint. This reads the text the editor styles:
/// what kind of line each line is, and the bold, italic, code and links inside it. Ranges are
/// UTF-16 (NSString) ranges, as the text view uses.
enum NoteMarkdown {
    enum Block: Equatable {
        case paragraph
        case heading(Int)
        case bullet
        case numbered(Int)
        case todo(done: Bool)
        case quote
        /// A ``` line opening or closing a code block.
        case fence
        /// A line inside a code block.
        case code
        case divider
    }

    struct Line: Equatable {
        /// The line, without its line break.
        var range: NSRange
        var block: Block
        /// The leading mark ("## ", "- [ ] ", "1. "), faded in the editor.
        var markerLength: Int
    }

    enum Inline: Equatable { case bold, italic, strike, code, link }

    struct Span: Equatable {
        var range: NSRange
        var style: Inline
        /// The marks around the text ("**", "`", the link's "[" and "](…)"), faded.
        var marks: [NSRange]
    }

    // MARK: Lines

    static func lines(in text: String) -> [Line] {
        let string = text as NSString
        var lines: [Line] = []
        var inFence = false
        var location = 0
        while location <= string.length {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            var content = range
            // Drop the line break.
            while content.length > 0 {
                let last = string.character(at: content.location + content.length - 1)
                guard last == 0x0A || last == 0x0D else { break }
                content.length -= 1
            }
            let line = string.substring(with: content)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                lines.append(Line(range: content, block: .fence, markerLength: content.length))
            } else if inFence {
                lines.append(Line(range: content, block: .code, markerLength: 0))
            } else {
                let (block, marker) = classify(line)
                lines.append(Line(range: content, block: block, markerLength: marker))
            }
            if range.length == 0 || NSMaxRange(range) >= string.length {
                // The last line; a text ending in a line break has an empty one after it.
                if NSMaxRange(range) == string.length, range.length > 0,
                   string.character(at: string.length - 1) == 0x0A {
                    lines.append(Line(range: NSRange(location: string.length, length: 0),
                                      block: inFence ? .code : .paragraph, markerLength: 0))
                }
                break
            }
            location = NSMaxRange(range)
        }
        return lines
    }

    /// A line's kind from its leading mark, and the mark's length.
    static func classify(_ line: String) -> (Block, Int) {
        let ns = line as NSString
        func match(_ pattern: String) -> NSTextCheckingResult? {
            (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
        }
        if let m = match(#"^(#{1,3}) "#) { return (.heading(m.range(at: 1).length), m.range.length) }
        if let m = match(#"^[-*] \[([ xX])\] "#) {
            return (.todo(done: ns.substring(with: m.range(at: 1)).lowercased() == "x"), m.range.length)
        }
        if let m = match(#"^[-*] "#) { return (.bullet, m.range.length) }
        if let m = match(#"^(\d{1,3})[.)] "#) { return (.numbered(Int(ns.substring(with: m.range(at: 1))) ?? 1), m.range.length) }
        if let m = match(#"^> "#) { return (.quote, m.range.length) }
        if match(#"^ {0,3}([-*_])( ?\1){2,} *$"#) != nil { return (.divider, ns.length) }
        return (.paragraph, 0)
    }

    // MARK: Inline

    private static let inlinePatterns: [(Inline, NSRegularExpression)] = [
        (.code, #"`([^`\n]+)`"#),
        (.bold, #"\*\*([^*\n]+)\*\*"#),
        (.bold, #"__([^_\n]+)__"#),
        (.strike, #"~~([^~\n]+)~~"#),
        (.italic, #"(?<![*\w])\*([^*\s][^*\n]*?)\*(?![*\w])"#),
        (.italic, #"(?<![_\w])_([^_\s][^_\n]*?)_(?![_\w])"#),
        (.link, #"\[([^\]\n]+)\]\(([^)\s]+)\)"#),
    ].compactMap { style, pattern in (try? NSRegularExpression(pattern: pattern)).map { (style, $0) } }

    /// Bold, italic, strikethrough, inline code and links in `range` of `text`. Nothing inside
    /// inline code is styled further.
    static func spans(in text: String, range: NSRange) -> [Span] {
        var spans: [Span] = []
        var code: [NSRange] = []
        for (style, regex) in inlinePatterns {
            for match in regex.matches(in: text, range: range) {
                let whole = match.range
                // Inline code is taken literally: nothing inside it is bold or a link.
                if style != .code, code.contains(where: { NSIntersectionRange($0, whole).length > 0 }) { continue }
                let inner = match.range(at: 1)
                var marks: [NSRange] = []
                if style == .link {
                    marks = [NSRange(location: whole.location, length: 1),
                             NSRange(location: NSMaxRange(inner), length: NSMaxRange(whole) - NSMaxRange(inner))]
                } else {
                    let mark = inner.location - whole.location
                    marks = [NSRange(location: whole.location, length: mark),
                             NSRange(location: NSMaxRange(inner), length: mark)]
                }
                spans.append(Span(range: whole, style: style, marks: marks))
                if style == .code { code.append(whole) }
            }
        }
        return spans
    }

    // MARK: Editing

    /// The line with its leading mark replaced by `block`'s.
    static func setting(_ block: Block, on line: String) -> String {
        let (_, marker) = classify(line)
        let body = (line as NSString).substring(from: marker)
        return prefix(for: block) + body
    }

    static func prefix(for block: Block) -> String {
        switch block {
        case .heading(let level): String(repeating: "#", count: max(1, min(level, 3))) + " "
        case .bullet: "- "
        case .numbered(let n): "\(n). "
        case .todo(let done): done ? "- [x] " : "- [ ] "
        case .quote: "> "
        case .paragraph, .fence, .code, .divider: ""
        }
    }

    /// What Return does on a list line: the next item's mark, or `""` to end the list when the
    /// item is empty. nil for a line that isn't a list item.
    static func continuation(after line: String) -> String? {
        let (block, marker) = classify(line)
        let isEmpty = (line as NSString).substring(from: marker).trimmingCharacters(in: .whitespaces).isEmpty
        switch block {
        case .bullet, .todo, .quote:
            return isEmpty ? "" : prefix(for: block == .todo(done: true) ? .todo(done: false) : block)
        case .numbered(let n):
            return isEmpty ? "" : prefix(for: .numbered(n + 1))
        default:
            return nil
        }
    }

    /// A to-do line checked or unchecked.
    static func toggledTodo(_ line: String) -> String? {
        guard case .todo(let done) = classify(line).0 else { return nil }
        return setting(.todo(done: !done), on: line)
    }

    /// The plain words of a line, its marks removed: a note's first line names it.
    static func plainText(_ line: String) -> String {
        let (block, marker) = classify(line)
        var text = block == .divider ? "" : (line as NSString).substring(from: marker)
        for (pattern, template) in [(#"\*\*([^*]+)\*\*"#, "$1"), (#"__([^_]+)__"#, "$1"), (#"~~([^~]+)~~"#, "$1"),
                                    (#"`([^`]+)`"#, "$1"), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
                                    (#"(?<![*\w])\*([^*]+)\*(?![*\w])"#, "$1")] {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

/// What "/" offers in a note, filtered by what's typed after it.
enum NoteCommand: String, CaseIterable, Identifiable {
    case text, heading1, heading2, heading3, bullets, numbers, todo, quote, code, divider
    case bold, italic, strikethrough, inlineCode, link

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text: "Text"
        case .heading1: "Heading 1"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .bullets: "Bulleted List"
        case .numbers: "Numbered List"
        case .todo: "To-do List"
        case .quote: "Quote"
        case .code: "Code Block"
        case .divider: "Divider"
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .inlineCode: "Inline Code"
        case .link: "Link"
        }
    }

    var detail: String {
        switch self {
        case .text: "Plain text"
        case .heading1: "Big section title"
        case .heading2: "Medium section title"
        case .heading3: "Small section title"
        case .bullets: "A simple list"
        case .numbers: "A list with numbers"
        case .todo: "Things to check off"
        case .quote: "Set apart a quote"
        case .code: "Monospaced block"
        case .divider: "A line between sections"
        case .bold: "**bold**"
        case .italic: "*italic*"
        case .strikethrough: "~~struck~~"
        case .inlineCode: "`code`"
        case .link: "[title](address)"
        }
    }

    var symbol: String {
        switch self {
        case .text: "textformat"
        case .heading1: "textformat.size.larger"
        case .heading2: "textformat.size"
        case .heading3: "textformat.size.smaller"
        case .bullets: "list.bullet"
        case .numbers: "list.number"
        case .todo: "checklist"
        case .quote: "text.quote"
        case .code: "curlybraces"
        case .divider: "minus"
        case .bold: "bold"
        case .italic: "italic"
        case .strikethrough: "strikethrough"
        case .inlineCode: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        }
    }

    private var keywords: String {
        switch self {
        case .text: "paragraph plain normal body"
        case .heading1: "h1 title heading large"
        case .heading2: "h2 subtitle heading"
        case .heading3: "h3 heading small"
        case .bullets: "ul unordered list bullet dash"
        case .numbers: "ol ordered list number"
        case .todo: "checkbox task check todo"
        case .quote: "blockquote citation"
        case .code: "pre snippet monospace fence"
        case .divider: "hr rule line separator"
        case .bold: "strong b"
        case .italic: "em emphasis i"
        case .strikethrough: "strike delete s"
        case .inlineCode: "mono tick"
        case .link: "url href web"
        }
    }

    /// The commands matching what's typed after "/", best first.
    static func matching(_ query: String) -> [NoteCommand] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return allCases }
        let starts = allCases.filter { $0.title.lowercased().hasPrefix(q) }
        let rest = allCases.filter { !starts.contains($0) && ($0.title.lowercased().contains(q) || $0.keywords.contains(q)) }
        return starts + rest
    }
}
