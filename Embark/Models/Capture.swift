import Foundation

/// The capture tool (⇧⌘2): drag over the page for a picture of that part, or click for all of
/// what shows.
enum Capture {
    /// A drag shorter than this either way counts as a click: the whole page.
    static let minimumDrag: CGFloat = 8

    /// The area dragged out between two points, kept inside a page of `size`; nil for a click.
    static func selection(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: size)
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y)).intersection(bounds)
        guard !rect.isNull, rect.width >= minimumDrag, rect.height >= minimumDrag else { return nil }
        return rect
    }

    /// The pixels of the page's picture that a selection covers: the picture is `imageSize`
    /// pixels for a page `viewSize` points across. No selection is the whole picture.
    static func pixelRect(selection: CGRect?, viewSize: CGSize, imageSize: CGSize) -> CGRect {
        let whole = CGRect(origin: .zero, size: imageSize)
        guard let selection, viewSize.width > 0, viewSize.height > 0 else { return whole }
        let scaleX = imageSize.width / viewSize.width, scaleY = imageSize.height / viewSize.height
        let rect = CGRect(x: (selection.minX * scaleX).rounded(), y: (selection.minY * scaleY).rounded(),
                          width: (selection.width * scaleX).rounded(), height: (selection.height * scaleY).rounded())
            .intersection(whole)
        return rect.isNull || rect.isEmpty ? whole : rect
    }

    /// "Embark Capture 2026-12-03 at 19.20.33.png"
    static func fileName(at date: Date = .now, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Embark Capture \(formatter.string(from: date)).png"
    }
}
