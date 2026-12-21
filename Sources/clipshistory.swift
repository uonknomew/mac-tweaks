import Cocoa

// Clipboard history: text, images, files. Watches the pasteboard; our own writes (pasting from the shelf) are
// tagged so they never come back in as a new entry — the history order only changes when you copy something.

struct Clip: Codable, Equatable {
    enum Kind: String, Codable { case text, image, files }
    var id = UUID()
    var kind: Kind
    var text: String?
    var imageFile: String?          // PNG in the store folder
    var paths: [String]?
    var sourceApp: String?          // bundle id
    var date = Date()
    var pinned: Bool?               // pinned clips are kept whatever the retention
}

final class History {
    static var readOnly = false          // --snapshot: never write, never watch the pasteboard
    static let ownType = NSPasteboard.PasteboardType("com.uonknomew.clips.own")
    let dir = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Clips")
    var items: [Clip] = []
    var onChange: (() -> Void)?
    private let reader = DispatchQueue(label: "com.uonknomew.mactweaks.clip-reader",qos:.utility)
    private var lastCount: Int?  // accessed only on reader
    private var polling = false
    private var epoch = UUID()
    private var watch: Timer?

    func watchCopies(_ on: Bool) {
        epoch = UUID()
        watch?.invalidate()
        watch = nil
        guard on, !History.readOnly else { return }
        reader.async { self.lastCount = NSPasteboard.general.changeCount }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.05
        watch = timer
    }
    let limit = 500
    /// how long unpinned clips are kept, in days (0 = forever)
    var keepDays: Int {
        get { UserDefaults.standard.object(forKey: "clipsKeepDays") as? Int ?? (UserDefaults(suiteName: "com.uonknomew.clips")?.object(forKey: "keepDays") as? Int ?? 30) }
        set { UserDefaults.standard.set(newValue, forKey: "clipsKeepDays"); prune() }
    }

    init() {
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("images"), withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: dir.appendingPathComponent("history.json")),
           let list = try? JSONDecoder().decode([Clip].self, from: d) { items = list }
        if History.readOnly { return }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.prune() }
        prune()
    }

    func prune() {
        guard keepDays > 0 else { return }
        let cut = Date().addingTimeInterval(-Double(keepDays) * 86400)
        let old = items.filter { $0.pinned != true && $0.date < cut }
        guard !old.isEmpty else { return }
        old.forEach { discard($0) }
        let ids = Set(old.map(\.id))
        items.removeAll { ids.contains($0.id) }
        save(); onChange?()
    }

    /// Edit a text clip in place (it keeps its spot in the history).
    func update(_ c: Clip, text: String) {
        guard let i = items.firstIndex(where: { $0.id == c.id }), items[i].text != text else { return }
        items[i].text = text
        save(); onChange?()
    }

    func togglePin(_ c: Clip) {
        guard let i = items.firstIndex(where: { $0.id == c.id }) else { return }
        items[i].pinned = items[i].pinned == true ? nil : true
        save(); onChange?()
    }

    func save() {
        if History.readOnly { return }
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: dir.appendingPathComponent("history.json"), options: .atomic) }
    }

    var filesDir: URL { dir.appendingPathComponent("files") }

    /// Files copied from Universal Clipboard (iPhone), AirDrop staging or other temp folders vanish seconds
    /// later, which left cards with a dead path and a blank icon. Those are copied into Clips' own store at
    /// copy time so the preview, paste and drag keep working.
    func durable(_ urls: [URL]) -> [URL] {
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        return urls.map { u in
            let p = u.resolvingSymlinksInPath().path
            let temporary = p.contains("/shared-pasteboard/") || p.contains("/TemporaryItems/") || p.hasPrefix(tmp)
                || p.hasPrefix("/private/var/folders/") || p.hasPrefix("/var/folders/")
            guard temporary, !p.hasPrefix(filesDir.path) else { return u }
            let dst = filesDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let out = dst.appendingPathComponent(u.lastPathComponent)
            do { try FileManager.default.copyItem(at: u, to: out); return out } catch { return u }
        }
    }

    /// Deletes everything a clip owns in the store (its PNG, or copies of temporary files).
    func discard(_ c: Clip) {
        if let u = imageURL(c) { try? FileManager.default.removeItem(at: u) }
        // only files/<uuid>/ folders that durable() made, never the store itself
        for p in c.paths ?? [] where URL(fileURLWithPath: p).deletingLastPathComponent().deletingLastPathComponent().path == filesDir.path {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: p).deletingLastPathComponent())
        }
    }

    static func isImage(_ path: String) -> Bool {
        ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    func imageURL(_ c: Clip) -> URL? { c.imageFile.map { dir.appendingPathComponent("images").appendingPathComponent($0) } }

    /// A real, nicely named file for dragging an image out: Finder, chats, browsers and upload fields want a file,
    /// not just picture data. Lives in the temp folder; macOS clears it.
    func dragFile(_ c: Clip) -> URL? {
        guard let src = imageURL(c) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Clips drag", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let ext = src.pathExtension.isEmpty ? "png" : src.pathExtension
        let dst = folder.appendingPathComponent("Clip \(f.string(from: c.date)).\(ext)")
        if !FileManager.default.fileExists(atPath: dst.path) { try? FileManager.default.copyItem(at: src, to: dst) }
        return FileManager.default.fileExists(atPath: dst.path) ? dst : nil
    }

    /// Apps mark copies that must not be kept: secrets (password managers), and short-lived or app-made ones.
    static func isPrivate(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        let marks: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                  "org.nspasteboard.AutoGeneratedType", "com.apple.is-sensitive"]
        return types.contains { marks.contains($0.rawValue) }
    }

    private func poll() {
        guard !polling, Clips.shared.enabled else { return }
        polling = true
        let token = epoch
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        reader.async {
            let item = autoreleasepool { self.readCopy(source) }
            DispatchQueue.main.async {
                self.polling = false
                guard let item else { return }
                guard token == self.epoch, Clips.shared.enabled else { self.discard(item); return }
                self.add(item)
            }
        }
    }

    // Universal Clipboard can block a types or data request for seconds. Keep
    // all reads on one worker and never enqueue a backlog while it is blocked.
    private func readCopy(_ source: String?) -> Clip? {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard let last = lastCount, count != last else { return nil }
        guard let types = pb.types, pb.changeCount == count else { return nil }
        lastCount = count
        guard !types.contains(History.ownType), !History.isPrivate(types) else { return nil }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty {
            guard pb.changeCount == count else { return nil }
            return Clip(kind:.files,paths:durable(urls).map(\.path),sourceApp:source)
        }
        if let text = pb.string(forType:.string), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            guard pb.changeCount == count else { return nil }
            return Clip(kind:.text,text:text,sourceApp:source)
        }
        if let png = NSImage(pasteboard:pb)?.pngData(), pb.changeCount == count {
            let name = UUID().uuidString + ".png"
            do { try png.write(to: dir.appendingPathComponent("images").appendingPathComponent(name)) }
            catch { return nil }
            return Clip(kind:.image,imageFile:name,sourceApp:source)
        }
        return nil
    }

    /// New copies go to the front; copying something already in the history moves it there instead of duplicating.
    func add(_ c: Clip) {
        if let i = items.firstIndex(where: { $0.same(as: c) }) {
            var old = items.remove(at: i); old.date = c.date; old.sourceApp = c.sourceApp ?? old.sourceApp
            if c.kind == .image, let f = c.imageFile { try? FileManager.default.removeItem(at: dir.appendingPathComponent("images").appendingPathComponent(f)) }
            items.insert(old, at: 0)
        } else {
            items.insert(c, at: 0)
        }
        while items.count > limit, let last = items.lastIndex(where: { $0.pinned != true }) { remove(items[last]) }
        save(); onChange?()
    }

    func remove(_ c: Clip) {
        discard(c)
        items.removeAll { $0.id == c.id }
        save(); onChange?()
    }

    func remove(_ list: [Clip]) {
        guard !list.isEmpty else { return }
        list.forEach { discard($0) }
        let ids = Set(list.map(\.id))
        items.removeAll { ids.contains($0.id) }
        save(); onChange?()
    }

    func clear() {
        epoch = UUID()
        items.filter { $0.pinned != true }.forEach { discard($0) }
        items.removeAll { $0.pinned != true }; save(); onChange?()
    }

    /// Put a clip on the pasteboard without it re-entering the history (so the order stays put).
    func write(_ c: Clip, to pb: NSPasteboard = .general) {
        pb.clearContents()
        let item = NSPasteboardItem()
        fill(item, c)
        item.setString("1", forType: History.ownType)
        pb.writeObjects([item])
        // The worker ignores ownType without reading our payload.
    }

    func fill(_ item: NSPasteboardItem, _ c: Clip) {
        switch c.kind {
        case .text: item.setString(c.text ?? "", forType: .string)
        case .image:
            if let u = imageURL(c), let d = try? Data(contentsOf: u) {
                item.setData(d, forType: .png)
                if let tiff = NSImage(data: d)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
            }
        case .files:
            if let p = c.paths?.first {
                item.setString(URL(fileURLWithPath: p).absoluteString, forType: .fileURL)
                if c.paths?.count == 1, History.isImage(p), let img = NSImage(contentsOfFile: p) {
                    if let png = img.pngData() { item.setData(png, forType: .png) }
                    if let tiff = img.tiffRepresentation { item.setData(tiff, forType: .tiff) }
                }
            }
        }
    }
}

extension Clip {
    func same(as o: Clip) -> Bool {
        guard kind == o.kind else { return false }
        switch kind {
        case .text: return text == o.text
        case .files: return paths == o.paths
        case .image: return false
        }
    }
}

extension NSImage {
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
