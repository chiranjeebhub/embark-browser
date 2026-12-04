import AppKit
import SwiftUI

/// A note's editor: Markdown text styled as it's typed (see `NoteMarkdown`), with a "/" menu of
/// formatting, lists that carry on with Return, to-dos checked off with a click, and ⌘B / ⌘I.
struct NoteEditor: NSViewRepresentable {
    @Binding var text: String
    var focusOnAppear = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NoteTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.usesFindBar = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        textView.string = text
        NoteStyler.style(textView)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        context.coordinator.textView = textView
        // The editor fills the pane, so a click anywhere below a short note lands in it.
        scroll.contentView.postsFrameChangedNotifications = true
        context.coordinator.clipObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak textView, weak scroll] _ in
            MainActor.assumeIsolated {
                guard let textView, let scroll else { return }
                textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
                if textView.frame.height < scroll.contentSize.height {
                    textView.setFrameSize(NSSize(width: textView.frame.width, height: scroll.contentSize.height))
                }
            }
        }
        if focusOnAppear {
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView, textView.string != text, !textView.hasMarkedText() else { return }
        // Changed elsewhere: another window, or iCloud.
        let selection = textView.selectedRange()
        textView.string = text
        NoteStyler.style(textView)
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.closeMenu()
        if let observer = coordinator.clipObserver { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        weak var textView: NoteTextView?
        var clipObserver: NSObjectProtocol?
        /// Where the "/" that opened the menu is.
        private var slashLocation: Int?
        private let menu = SlashMenuModel()
        private var popover: NSPopover?

        init(_ parent: NoteEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            if !textView.hasMarkedText() { NoteStyler.style(textView) }
            noticeSlash()
            updateMenu()
        }

        func textViewDidChangeSelection(_ notification: Notification) { updateMenu() }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if popover != nil {
                switch selector {
                case #selector(NSResponder.moveDown(_:)): menu.move(1); return true
                case #selector(NSResponder.moveUp(_:)): menu.move(-1); return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    if let command = menu.selected { apply(command) }
                    return true
                case #selector(NSResponder.cancelOperation(_:)): closeMenu(); return true
                default: break
                }
            }
            if selector == #selector(NSResponder.insertNewline(_:)) { return continueList() }
            return false
        }

        // MARK: Slash menu

        /// A "/" just typed at the start of a line or after a space opens the menu.
        private func noticeSlash() {
            guard let textView, slashLocation == nil else { return }
            let caret = textView.selectedRange().location
            let string = textView.string as NSString
            guard caret > 0, string.character(at: caret - 1) == 0x2F else { return }
            if caret == 1 || [0x20, 0x0A, 0x09].contains(string.character(at: caret - 2)) {
                slashLocation = caret - 1
            }
        }

        /// Filters the menu by what's typed after "/", or closes it once the caret leaves.
        private func updateMenu() {
            guard let textView, let start = slashLocation else { return }
            let string = textView.string as NSString
            let caret = textView.selectedRange().location
            guard start < string.length, string.character(at: start) == 0x2F, caret > start, caret - start <= 24 else {
                closeMenu(); return
            }
            let query = string.substring(with: NSRange(location: start + 1, length: caret - start - 1))
            let matches = NoteCommand.matching(query)
            if query.contains("\n") || matches.isEmpty && (query.count > 2 || query.hasSuffix(" ")) {
                closeMenu(); return
            }
            menu.update(matches)
            showMenu(at: start)
        }

        private func showMenu(at location: Int) {
            guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y
            if popover == nil {
                let popover = NSPopover()
                popover.behavior = .applicationDefined
                popover.animates = false
                let host = NSHostingController(rootView: SlashMenuView(model: menu) { [weak self] in self?.apply($0) })
                host.sizingOptions = .preferredContentSize
                popover.contentViewController = host
                popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
                self.popover = popover
                // Typing carries on in the note.
                textView.window?.makeKey()
                textView.window?.makeFirstResponder(textView)
            } else {
                popover?.positioningRect = rect
            }
        }

        func closeMenu() {
            slashLocation = nil
            popover?.close()
            popover = nil
        }

        private func apply(_ command: NoteCommand) {
            guard let textView, let start = slashLocation else { return }
            let caret = textView.selectedRange().location
            closeMenu()
            // Take the "/query" out, then format.
            replace(NSRange(location: start, length: max(caret - start, 0)), with: "", in: textView)
            let string = textView.string as NSString
            let line = string.lineRange(for: NSRange(location: start, length: 0))
            var content = line
            if NSMaxRange(content) > content.location, string.character(at: NSMaxRange(content) - 1) == 0x0A { content.length -= 1 }
            let current = string.substring(with: content)
            let offset = start - content.location

            func setBlock(_ block: NoteMarkdown.Block) {
                let (_, oldMarker) = NoteMarkdown.classify(current)
                let updated = NoteMarkdown.setting(block, on: current)
                replace(content, with: updated, in: textView)
                let newMarker = (updated as NSString).length - ((current as NSString).length - oldMarker)
                let caretInBody = max(offset - oldMarker, 0)
                textView.setSelectedRange(NSRange(location: content.location + newMarker + caretInBody, length: 0))
            }
            func insert(_ text: String, select: NSRange) {
                replace(NSRange(location: start, length: 0), with: text, in: textView)
                textView.setSelectedRange(NSRange(location: start + select.location, length: select.length))
            }
            let atLineStart = current.trimmingCharacters(in: .whitespaces).isEmpty

            switch command {
            case .text: setBlock(.paragraph)
            case .heading1: setBlock(.heading(1))
            case .heading2: setBlock(.heading(2))
            case .heading3: setBlock(.heading(3))
            case .bullets: setBlock(.bullet)
            case .numbers: setBlock(.numbered(1))
            case .todo: setBlock(.todo(done: false))
            case .quote: setBlock(.quote)
            case .code:
                let lead = atLineStart ? "" : "\n"
                insert(lead + "```\n\n```", select: NSRange(location: (lead as NSString).length + 4, length: 0))
            case .divider:
                let lead = atLineStart ? "" : "\n"
                insert(lead + "---\n", select: NSRange(location: (lead as NSString).length + 4, length: 0))
            case .bold: insert("**bold**", select: NSRange(location: 2, length: 4))
            case .italic: insert("*italic*", select: NSRange(location: 1, length: 6))
            case .strikethrough: insert("~~text~~", select: NSRange(location: 2, length: 4))
            case .inlineCode: insert("`code`", select: NSRange(location: 1, length: 4))
            case .link: insert("[title](https://)", select: NSRange(location: 1, length: 5))
            }
        }

        // MARK: Editing

        /// Return on a list item starts the next one; on an empty one it ends the list.
        private func continueList() -> Bool {
            guard let textView else { return false }
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return false }
            let string = textView.string as NSString
            let line = string.lineRange(for: NSRange(location: selection.location, length: 0))
            var content = line
            if NSMaxRange(content) > content.location, string.character(at: NSMaxRange(content) - 1) == 0x0A { content.length -= 1 }
            let text = string.substring(with: content)
            if case .code = NoteMarkdown.lines(in: textView.string).first(where: { $0.range.location == content.location })?.block {
                return false
            }
            guard let next = NoteMarkdown.continuation(after: text) else { return false }
            if next.isEmpty {
                replace(content, with: "", in: textView)
                textView.setSelectedRange(NSRange(location: content.location, length: 0))
            } else {
                replace(selection, with: "\n" + next, in: textView)
                textView.setSelectedRange(NSRange(location: selection.location + 1 + (next as NSString).length, length: 0))
            }
            return true
        }

        /// ⌘B and ⌘I: the selection between marks, or empty marks with the caret inside.
        func wrapSelection(with mark: String) {
            guard let textView else { return }
            let selection = textView.selectedRange()
            let selected = (textView.string as NSString).substring(with: selection)
            replace(selection, with: mark + selected + mark, in: textView)
            let markLength = (mark as NSString).length
            textView.setSelectedRange(NSRange(location: selection.location + markLength, length: selection.length))
        }

        /// A click on a to-do's box checks it off. True when the click was on one.
        func toggleTodo(at index: Int) -> Bool {
            guard let textView else { return false }
            guard let line = NoteMarkdown.lines(in: textView.string).first(where: {
                $0.range.location <= index && index < $0.range.location + $0.markerLength
            }), case .todo = line.block else { return false }
            let text = (textView.string as NSString).substring(with: line.range)
            guard let toggled = NoteMarkdown.toggledTodo(text) else { return false }
            replace(line.range, with: toggled, in: textView)
            return true
        }

        /// An edit that can be undone, styled and saved like typing.
        private func replace(_ range: NSRange, with text: String, in textView: NSTextView) {
            guard textView.shouldChangeText(in: range, replacementString: text) else { return }
            textView.replaceCharacters(in: range, with: text)
            textView.didChangeText()
        }
    }
}

// MARK: - Text view

final class NoteTextView: NSTextView {
    weak var coordinator: NoteEditor.Coordinator?
    /// The text runs in a column this wide, centered, as a page's would.
    private let columnWidth: CGFloat = 720

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(36, (newSize.width - columnWidth) / 2)
        if textContainerInset.width != side { textContainerInset = NSSize(width: side, height: 44) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, window?.firstResponder === self {
            switch event.charactersIgnoringModifiers {
            case "b": coordinator?.wrapSelection(with: "**"); return true
            case "i": coordinator?.wrapSelection(with: "*"); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        if coordinator?.toggleTodo(at: index) == true { return }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 5), y: textContainerOrigin.y)
        ("Start typing, or press / for headings, lists, to-dos and more." as NSString)
            .draw(at: origin, withAttributes: [.font: NoteStyler.body, .foregroundColor: NSColor.tertiaryLabelColor])
    }
}

// MARK: - Styling

/// Styles a note's text from its Markdown: sizes for headings, faded marks, code in mono.
@MainActor
enum NoteStyler {
    static let body = NSFont.systemFont(ofSize: 15)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let codeBackground = NSColor.secondaryLabelColor.withAlphaComponent(0.1)

    static func style(_ textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let text = storage.string
        let full = NSRange(location: 0, length: storage.length)
        let base = paragraph()
        storage.beginEditing()
        storage.setAttributes([.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: base], range: full)

        for line in NoteMarkdown.lines(in: text) where line.range.length > 0 {
            let marker = NSRange(location: line.range.location, length: line.markerLength)
            let rest = NSRange(location: line.range.location + line.markerLength, length: line.range.length - line.markerLength)
            switch line.block {
            case .heading(let level):
                let size: CGFloat = [26, 21, 17][level - 1]
                storage.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: level == 1 ? .bold : .semibold),
                                       .paragraphStyle: paragraph(before: level == 1 ? 14 : 10)], range: line.range)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: marker)
            case .bullet, .numbered:
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(of: marker, in: storage)), range: line.range)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: marker)
            case .todo(let done):
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(of: marker, in: storage)), range: line.range)
                storage.addAttributes([.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand], range: marker)
                if done {
                    storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                           .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest)
                }
            case .quote:
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(of: marker, in: storage)), range: line.range)
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line.range)
                storage.addAttribute(.font, value: NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask), range: rest)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: marker)
            case .fence:
                storage.addAttributes([.font: mono, .foregroundColor: NSColor.tertiaryLabelColor], range: line.range)
            case .code:
                storage.addAttributes([.font: mono, .backgroundColor: codeBackground], range: line.range)
            case .divider:
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: line.range)
            case .paragraph:
                break
            }
            if line.block == .fence || line.block == .code { continue }
            for span in NoteMarkdown.spans(in: text, range: rest) { inline(span, in: storage) }
        }
        storage.endEditing()
        textView.typingAttributes = [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: base]
    }

    private static func inline(_ span: NoteMarkdown.Span, in storage: NSTextStorage) {
        switch span.style {
        case .bold, .italic:
            let trait: NSFontTraitMask = span.style == .bold ? .boldFontMask : .italicFontMask
            storage.enumerateAttribute(.font, in: span.range) { value, range, _ in
                let font = value as? NSFont ?? body
                storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: range)
            }
        case .strike:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
        case .code:
            storage.addAttributes([.font: mono, .backgroundColor: codeBackground], range: span.range)
        case .link:
            let string = storage.string as NSString
            let address = span.marks[1].length > 3
                ? string.substring(with: NSRange(location: span.marks[1].location + 2, length: span.marks[1].length - 3)) : ""
            if let url = URL(string: address), url.scheme != nil {
                storage.addAttribute(.link, value: url, range: NSRange(location: span.range.location + 1,
                                                                        length: span.marks[1].location - span.range.location - 1))
            }
        }
        for mark in span.marks { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: mark) }
    }

    private static func paragraph(before: CGFloat = 0, indent: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 6
        style.paragraphSpacingBefore = before
        style.headIndent = indent
        return style
    }

    /// How wide a line's mark is, so wrapped lines of a list item line up after it.
    private static func width(of range: NSRange, in storage: NSTextStorage) -> CGFloat {
        guard range.length > 0 else { return 0 }
        return storage.attributedSubstring(from: range).size().width
    }
}

// MARK: - Slash menu

@MainActor
@Observable
final class SlashMenuModel {
    private(set) var items: [NoteCommand] = NoteCommand.allCases
    private(set) var selectedIndex = 0

    var selected: NoteCommand? { items.indices.contains(selectedIndex) ? items[selectedIndex] : nil }

    func update(_ items: [NoteCommand]) {
        if items != self.items { self.items = items; selectedIndex = 0 }
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + items.count) % items.count
    }
}

private struct SlashMenuView: View {
    let model: SlashMenuModel
    let choose: (NoteCommand) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(model.items.enumerated()), id: \.element) { index, command in
                        HStack(spacing: 10) {
                            Image(systemName: command.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.07)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(command.title).font(.system(size: 13, weight: .medium))
                                Text(command.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(index == model.selectedIndex ? Color.accentColor.opacity(0.18) : .clear))
                        .contentShape(.rect)
                        .onTapGesture { choose(command) }
                        .id(command)
                    }
                }
                .padding(6)
            }
            .frame(width: 250, height: min(CGFloat(model.items.count) * 45 + 12, 330))
            .onChange(of: model.selectedIndex) {
                if let selected = model.selected { proxy.scrollTo(selected) }
            }
        }
    }
}
