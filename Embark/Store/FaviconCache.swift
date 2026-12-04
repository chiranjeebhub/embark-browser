import AppKit
import ImageIO
import Observation

/// Site icons as pages report them, kept on disk by host so favorites and tabs show them
/// before their pages load. Sites never visited show a letter instead: asking a web service
/// for icons would tell it every site in the sidebar.
///
/// Each site's icon is observed on its own, so an icon arriving redraws only the rows showing
/// that site. Icons are decoded and written off the main thread.
@MainActor
final class FaviconCache {
    static let shared = FaviconCache()

    @MainActor
    @Observable
    final class Icon {
        private(set) var image: NSImage?
        /// The PNG on disk, to skip writing the same icon again on every visit.
        @ObservationIgnored var png: Data?
        @ObservationIgnored var isRead = false

        func setImage(_ image: NSImage) { self.image = image }

        /// For the first read, made while a view is reading `image`: changing an observed
        /// value during a view update would redraw it again for nothing.
        func setImageWithoutNotifying(_ image: NSImage) { _image = image }
    }

    private var icons: [String: Icon] = [:]
    /// Known host files on disk, populated once in the background so missing icons never make
    /// failing `open()` syscalls on the main thread.
    private var knownHostsOnDisk: Set<String>?
    private let folder = BrowserStore.supportDirectory.appending(path: "Favicons", directoryHint: .isDirectory)

    init() {
        let folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task.detached(priority: .utility) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var hosts = Set<String>()
            hosts.reserveCapacity(names.count)
            for name in names where name.hasSuffix(".png") {
                hosts.insert(String(name.dropLast(4)))
            }
            await MainActor.run {
                FaviconCache.shared.mergeKnownHosts(hosts)
            }
        }
    }

    private func mergeKnownHosts(_ hosts: Set<String>) {
        if knownHostsOnDisk == nil {
            knownHostsOnDisk = hosts
        } else {
            knownHostsOnDisk?.formUnion(hosts)
        }
    }

    /// Pre-decodes a batch of site icons off the main thread (e.g. the active space at launch)
    /// so rows draw them from RAM without hitting disk on the first frame.
    func preload(urls: [URL]) {
        var hostsToLoad: [String] = []
        var seen = Set<String>()
        for url in urls {
            guard let host = Self.key(for: url), seen.insert(host).inserted else { continue }
            if let existing = icons[host], existing.isRead { continue }
            if let known = knownHostsOnDisk, !known.contains(host) { continue }
            hostsToLoad.append(host)
        }
        guard !hostsToLoad.isEmpty else { return }
        let folder = folder
        Task.detached(priority: .userInitiated) {
            var decoded: [(host: String, png: Data, cgImage: CGImage, size: CGSize)] = []
            for host in hostsToLoad {
                let file = folder.appending(path: "\(host).png")
                guard let png = try? Data(contentsOf: file),
                      let result = Self.decodeCGImage(png) else { continue }
                decoded.append((host, png, result.image, result.size))
            }
            guard !decoded.isEmpty else { return }
            let results = decoded
            await MainActor.run {
                let cache = FaviconCache.shared
                for item in results {
                    let icon = cache.icon(for: item.host)
                    guard icon.png == nil else { continue }
                    icon.isRead = true
                    icon.png = item.png
                    icon.setImage(NSImage(cgImage: item.cgImage, size: item.size))
                }
            }
        }
    }

    func image(for url: URL) -> NSImage? {
        guard let host = Self.key(for: url) else { return nil }
        let icon = icon(for: host)
        if !icon.isRead {
            icon.isRead = true
            // Skip disk I/O if we already know this host has no saved favicon.
            if let known = knownHostsOnDisk, !known.contains(host) { return nil }
            // Read once per site, while the row first draws, so it never flashes its letter.
            // The files are a few KB. Nothing observed changes here, so no other row redraws.
            if let png = try? Data(contentsOf: file(for: host)), let image = Self.decode(png) {
                icon.png = png
                icon.setImageWithoutNotifying(image)
            }
        }
        return icon.image
    }

    /// Saves a page's icon for its site. Decodes and writes off the main thread.
    /// Private windows don't call this.
    func store(_ png: Data, for url: URL) {
        guard let host = Self.key(for: url) else { return }
        let icon = icon(for: host)
        icon.isRead = true
        guard icon.png != png else { return }
        icon.png = png
        knownHostsOnDisk?.insert(host)
        let file = file(for: host)
        Task.detached(priority: .utility) {
            try? png.write(to: file, options: .atomic)
            guard let result = Self.decodeCGImage(png) else { return }
            await MainActor.run {
                guard icon.png == png else { return }
                icon.setImage(NSImage(cgImage: result.image, size: result.size))
            }
        }
    }

    /// Single-pass PNG decode into premultiplied sRGB bitmap format (no redundant NSImage decode).
    nonisolated private static func decodeCGImage(_ png: Data) -> (image: CGImage, size: CGSize)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let decoded = context.makeImage() else { return nil }
        var pointWidth = CGFloat(image.width)
        var pointHeight = CGFloat(image.height)
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let dpiX = props[kCGImagePropertyDPIWidth] as? CGFloat, dpiX > 0 { pointWidth = pointWidth * 72 / dpiX }
            if let dpiY = props[kCGImagePropertyDPIHeight] as? CGFloat, dpiY > 0 { pointHeight = pointHeight * 72 / dpiY }
        }
        return (decoded, CGSize(width: pointWidth, height: pointHeight))
    }

    /// Decodes a PNG once, into the bitmap format the screen draws (premultiplied sRGB), so
    /// rows don't decode and color-convert the icon again each time one is drawn, as they did
    /// on every space switch.
    nonisolated static func decode(_ png: Data) -> NSImage? {
        if let result = decodeCGImage(png) {
            return NSImage(cgImage: result.image, size: result.size)
        }
        return NSImage(data: png)
    }

    private func icon(for host: String) -> Icon {
        if let icon = icons[host] { return icon }
        let icon = Icon()
        icons[host] = icon
        return icon
    }

    private func file(for host: String) -> URL { folder.appending(path: "\(host).png") }

    /// "www.github.com" and "github.com" share an icon.
    private static func key(for url: URL) -> String? {
        guard var host = url.host()?.lowercased(), !host.isEmpty, !host.contains("/") else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}
