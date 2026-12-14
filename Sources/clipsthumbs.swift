import Cocoa
import ImageIO

/// Small cached thumbnails for image clips and cached app icons, so opening the shelf never decodes the
/// full-size screenshots (the history holds ~100 MB of them).
final class Thumbs {
    static let shared = Thumbs()
    private var cache: [String: NSImage] = [:]
    private var icons: [String: NSImage] = [:]
    private var waiting: [String: [(NSImage) -> Void]] = [:]
    private let q = DispatchQueue(label: "clips.thumbs", qos: .userInitiated, attributes: .concurrent)

    /// Calls back on the main thread: at once if cached, otherwise when the thumbnail is made.
    func image(_ url: URL, _ done: @escaping (NSImage) -> Void) {
        let k = url.path
        if let i = cache[k] { done(i); return }
        if waiting[k] != nil { waiting[k]!.append(done); return }
        waiting[k] = [done]
        q.async {
            let img = Thumbs.make(url)
            DispatchQueue.main.async {
                guard let img else { self.waiting[k] = nil; return }
                self.cache[k] = img
                self.waiting.removeValue(forKey: k)?.forEach { $0(img) }
            }
        }
    }

    func cached(_ url: URL) -> NSImage? { cache[url.path] }

    /// Make thumbnails for everything ahead of time (after launch / when a new image arrives).
    func warm(_ urls: [URL]) { for u in urls where cache[u.path] == nil { image(u) { _ in } } }

    static func make(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 360,
                                     kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
    }

    func appIcon(_ bundle: String) -> NSImage? {
        if let i = icons[bundle] { return i }
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: u.path); i.size = NSSize(width: 16, height: 16)
        icons[bundle] = i
        return i
    }
}
