import Foundation
import Testing

struct NoteMarkdownTests {
    @Test func classifiesLines() {
        let text = "# Title\n## Sub\n- item\n- [ ] task\n- [x] done\n3. third\n> quote\n---\n```\nlet a = 1\n```\nplain"
        let blocks = NoteMarkdown.lines(in: text).map(\.block)
        #expect(blocks == [.heading(1), .heading(2), .bullet, .todo(done: false), .todo(done: true), .numbered(3),
                           .quote, .divider, .fence, .code, .fence, .paragraph])
        let markers = NoteMarkdown.lines(in: text).prefix(7).map(\.markerLength)
        #expect(markers == [2, 3, 2, 6, 6, 3, 2])
    }

    @Test func lineRangesSkipLineBreaksAndKeepATrailingEmptyLine() {
        let lines = NoteMarkdown.lines(in: "ab\ncd\n")
        #expect(lines.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2), NSRange(location: 6, length: 0)])
        #expect(NoteMarkdown.lines(in: "").count == 1)
    }

    @Test func findsInlineStylesButNothingInsideCode() {
        let text = "a **b** *c* ~~d~~ `e **f**` [g](https://h.com)"
        let spans = NoteMarkdown.spans(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        #expect(Set(spans.map(\.style)) == [.bold, .italic, .strike, .code, .link])
        #expect(spans.filter { $0.style == .bold }.count == 1)
        let link = spans.first { $0.style == .link }!
        #expect((text as NSString).substring(with: link.marks[0]) == "[")
        #expect((text as NSString).substring(with: link.marks[1]) == "](https://h.com)")
    }

    @Test func listsContinueAndEndOnReturn() {
        #expect(NoteMarkdown.continuation(after: "- milk") == "- ")
        #expect(NoteMarkdown.continuation(after: "- [x] done") == "- [ ] ")
        #expect(NoteMarkdown.continuation(after: "9. nine") == "10. ")
        #expect(NoteMarkdown.continuation(after: "- ") == "")
        #expect(NoteMarkdown.continuation(after: "plain") == nil)
    }

    @Test func setsBlocksAndTogglesTodos() {
        #expect(NoteMarkdown.setting(.heading(2), on: "- groceries") == "## groceries")
        #expect(NoteMarkdown.setting(.paragraph, on: "> said") == "said")
        #expect(NoteMarkdown.toggledTodo("- [ ] call") == "- [x] call")
        #expect(NoteMarkdown.toggledTodo("- [X] call") == "- [ ] call")
        #expect(NoteMarkdown.toggledTodo("call") == nil)
    }

    @Test func titlesAndPreviewsLeaveMarksOut() {
        #expect(Note.title(for: "\n# **Trip** to `Goa`\n- [ ] book [flights](https://x.com)") == "Trip to Goa")
        #expect(LibraryNotes.preview(of: "# Trip\n- [ ] book [flights](https://x.com)") == "book flights")
    }

    @Test func slashCommandsFilterByTitleThenKeywords() {
        #expect(NoteCommand.matching("").count == NoteCommand.allCases.count)
        #expect(NoteCommand.matching("head").prefix(3) == [.heading1, .heading2, .heading3])
        #expect(NoteCommand.matching("todo").first == .todo)
        #expect(NoteCommand.matching("h2").first == .heading2)
        #expect(NoteCommand.matching("zzz").isEmpty)
    }
}
