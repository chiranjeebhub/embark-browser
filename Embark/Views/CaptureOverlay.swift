import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The capture tool over a page: the page dims, a drag marks out the part to keep (a click
/// takes all of it), and the picture is copied and saved to Downloads, where the Library's
/// Media and Downloads list it. Esc, or ⇧⌘2 again, cancels.
struct CaptureOverlay: View {
    let tabID: BrowserTab.ID
    @Environment(BrowserStore.self) private var store
    @Environment(PagePool.self) private var pool
    @State private var drag: (start: CGPoint, end: CGPoint)?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let selection = drag.flatMap { Capture.selection(from: $0.start, to: $0.end, in: geo.size) }
            ZStack(alignment: .top) {
                // Everything but the selection is dimmed.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    if let selection { path.addRect(selection) }
                }
                .fill(.black.opacity(0.35), style: FillStyle(eoFill: true))
                if let selection {
                    Rectangle().strokeBorder(.white, lineWidth: 1.5)
                        .frame(width: selection.width, height: selection.height)
                        .position(x: selection.midX, y: selection.midY)
                    Text("\(Int(selection.width)) × \(Int(selection.height))")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(.black.opacity(0.65), in: .capsule)
                        .position(x: selection.midX, y: min(selection.maxY + 16, geo.size.height - 14))
                } else {
                    Label("Drag to capture an area, or click for the whole page. Esc cancels.", systemImage: "viewfinder")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14).frame(height: 34)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 14)
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag = ($0.startLocation, $0.location) }
                .onEnded { value in
                    finish(Capture.selection(from: value.startLocation, to: value.location, in: geo.size), viewSize: geo.size)
                })
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.escape) { store.captureTabID = nil; return .handled }
        .onAppear {
            focused = true
            NSCursor.crosshair.push()
        }
        .onDisappear { NSCursor.pop() }
    }

    private func finish(_ selection: CGRect?, viewSize: CGSize) {
        let store = store
        store.captureTabID = nil
        guard let page = pool.existingPage(for: tabID) else { return }
        page.captureVisiblePage { data in
            if let data, CaptureWriter.save(data, selection: selection, viewSize: viewSize) != nil {
                store.showToast("Capture copied and saved to Downloads", symbol: "camera.viewfinder")
            } else {
                store.showToast("Couldn't capture this page", symbol: "exclamationmark.triangle")
            }
        }
    }
}

/// Crops the page's picture to the selection, saves it as a PNG in Downloads and copies it.
@MainActor
enum CaptureWriter {
    static func save(_ png: Data, selection: CGRect?, viewSize: CGSize) -> URL? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let rect = Capture.pixelRect(selection: selection, viewSize: viewSize,
                                     imageSize: CGSize(width: image.width, height: image.height))
        guard let cropped = image.cropping(to: rect) else { return nil }
        let url = Download.destination(for: Capture.fileName(), in: PagePool.downloadsFolder)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cropped, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // The picture itself, so it pastes into pages and chats as an image.
        pasteboard.writeObjects([NSImage(cgImage: cropped, size: selection?.size ?? viewSize)])
        return url
    }
}
