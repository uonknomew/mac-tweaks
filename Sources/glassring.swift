// Glass Ring (part of Mac Tweaks): the Logi Actions Ring drawn in native Liquid Glass. Layout, icons and actions all come from
// Logi Plugin Service over its own local socket, exactly as Logi's ring gets them; only the drawing is ours.
import SwiftUI
import AppKit
import Carbon.HIToolbox

let DEVICE_TYPE = "Loupedeck72"
func ringLog(_ s: String) { mtlog("glass ring: " + s) }

// MARK: - Logi Plugin Service socket

/// Frame: u32 length, "LogiConn", version, 2 zero, channel, u32 payload length, header hash, JSON, payload hash.
final class LPS {
    let channel: String
    private var fd: Int32 = -1
    private var nextID = 1
    private var waiting: [Int: ([String: Any]?) -> Void] = [:]
    private let queue = DispatchQueue(label: "lps")
    var onEvent: ((String, [String: Any]) -> Void)?
    init(_ channel: String) { self.channel = channel }

    private static func hash(_ d: Data) -> UInt64 {
        var n: UInt64 = 3074457345618258791
        for b in d { n = (n &+ UInt64(b)) &* 3074457345618258799 }
        return n
    }
    private static func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    private func connectIfNeeded() -> Bool {
        if fd >= 0 { return true }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        let path = "/tmp/LogiPluginService"
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        var one: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(s); ringLog("cannot reach Logi Plugin Service"); return false }
        fd = s
        Thread.detachNewThread { [weak self] in self?.read(s) }
        return true
    }

    private func read(_ s: Int32) {
        var buf = Data(), chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = Darwin.read(s, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            while buf.count >= 16 {
                let b = buf.startIndex
                let e = 16 + Int(buf[b + 15])
                guard buf.count >= e + 12 else { break }
                let len = (0..<4).reduce(0) { $0 | Int(buf[b + e + $1]) << (8 * $1) }
                let start = e + 12
                guard buf.count >= start + len + 8 else { break }
                let payload = buf.subdata(in: b + start ..< b + start + len)
                buf = buf.subdata(in: b + start + len + 8 ..< buf.endIndex)
                guard let m = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { continue }
                DispatchQueue.main.async { self.deliver(m) }
            }
        }
        queue.async { if self.fd == s { close(s); self.fd = -1 } }
    }

    private func deliver(_ m: [String: Any]) {
        if m["messageType"] as? String == "Response", let id = m["id"] as? Int {
            waiting.removeValue(forKey: id)?(m["failed"] as? Bool == true ? nil : m)
        } else if m["messageType"] as? String == "Event", let name = m["name"] as? String {
            onEvent?(name, m["data"] as? [String: Any] ?? [:])
        }
    }

    /// Main thread only.
    func send(_ name: String, _ parameters: [String: Any]? = nil, _ done: (([String: Any]?) -> Void)? = nil) {
        nextID += 1
        let id = nextID
        var m: [String: Any] = ["id": id, "name": name, "messageType": "Request", "channelName": channel]
        if let parameters { m["parameters"] = parameters }
        if let done {
            waiting[id] = done
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.waiting.removeValue(forKey: id)?(nil) }
        }
        let body = try! JSONSerialization.data(withJSONObject: m)
        var head = Data("LogiConn".utf8); head.append(contentsOf: [1, 0, 0, UInt8(channel.utf8.count)]); head.append(Data(channel.utf8)); head.append(LPS.le(UInt32(body.count)))
        var frame = head; frame.append(LPS.le(LPS.hash(head))); frame.append(body); frame.append(LPS.le(LPS.hash(body)))
        var out = LPS.le(UInt32(frame.count)); out.append(frame)
        queue.async {
            guard self.connectIfNeeded() else { return }
            out.withUnsafeBytes { p in
                var off = 0
                while off < p.count { let n = write(self.fd, p.baseAddress! + off, p.count - off); if n <= 0 { close(self.fd); self.fd = -1; return }; off += n }
            }
        }
    }
}

// MARK: - Icons

struct Icon { let image: NSImage; let fills: Bool }

/// Logi's glyphs are white on a black square: turn brightness into transparency and crop to what is visible, so
/// each one sits exactly centred. Round app icons (clear corners) fill their bubble instead.
func icon(_ data: Data) -> Icon? {
    guard let src = NSBitmapImageRep(data: data)?.cgImage else { return nil }
    let w = src.width, h = src.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
    let corner = (2 * w + 2) * 4
    let blackSquare = px[corner + 3] > 250 && max(px[corner], px[corner + 1], px[corner + 2]) < 12
    if blackSquare {
        for i in stride(from: 0, to: px.count, by: 4) { px[i + 3] = max(px[i], px[i + 1], px[i + 2]) }
    }
    var x0 = w, y0 = h, x1 = -1, y1 = -1
    for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 24 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
    guard x1 >= 0, let all = ctx.makeImage(), let cut = all.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { return nil }
    let fills = !blackSquare && Double(x1 - x0) > Double(w) * 0.8
    return Icon(image: NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height)), fills: fills)
}

// MARK: - Ring data

struct Slot { let control: Int; let position: Int; let name: String; let icon: Icon?; let folder: Bool; var action = "" }
struct Page { var slots: [Slot] = []; var app = ""; var profileDir: URL?; var children: [String: [Slot]] = [:] }

/// Decoding means a pass over every pixel, so each icon is done once.
var iconCache: [String: Icon] = [:]
func cached(_ key: String, _ make: () -> Icon?) -> Icon? {
    if let i = iconCache[key] { return i }
    let i = make(); iconCache[key] = i; return i
}

/// The high-resolution icon you gave an action, if there is one.
func customIcon(_ dir: URL?, _ action: String) -> Icon? {
    guard let dir, let text = try? String(contentsOf: dir.appendingPathComponent("ActionIcons/\(action).ict"), encoding: .utf8),
          let r = text.range(of: "iVBOR[A-Za-z0-9+/=]+", options: .regularExpression), let d = Data(base64Encoded: String(text[r])) else { return nil }
    return icon(d)
}

final class Model {
    let config = LPS("configui")
    let radial = LPS("radial")
    var device = ""
    var page = Page()
    var changed: (() -> Void)?
    private var folderWait: (action: String, done: ([Slot]) -> Void)?

    init() {
        radial.onEvent = { [weak self] name, data in if name == "PageChanged" { self?.pageChanged(data) } }
    }

    /// Logi only sends page descriptions to clients that are connected, so say hello and stay on the line.
    func listen() { radial.send("Ping") }

    func refresh() {
        listen()
        config.send("GetServiceState", ["clientType": "logioptionsplus"]) { r in
            guard let state = r?["data"] as? [String: Any] else { return }
            let devices = state["connectedDevices"] as? [[String: Any]] ?? []
            self.device = devices.first { $0["name"] as? String == DEVICE_TYPE }?["deviceId"] as? String ?? self.device
            let key = DEVICE_TYPE.lowercased()
            let app = (state["currentApplications"] as? [String: String])?[key] ?? "@_defaultmac"
            let seen = (state["lastSeenApplicationProfiles"] as? [String: [String: Any]])?[key]
            self.config.send("GetApplicationProfileList", ["deviceType": "All"]) { r in
                let mine = (r?["data"] as? [[String: Any]] ?? []).filter { $0["deviceType"] as? String == DEVICE_TYPE && $0["applicationName"] as? String == app }
                let preferred = seen?["applicationName"] as? String == app ? seen?["profileName"] as? String : nil
                guard let profile = preferred ?? mine.first?["name"] as? String else { return }
                self.load(app, profile)
            }
        }
    }

    func load(_ app: String, _ profile: String) {
        config.send("GetInitialProfileData", ["deviceType": DEVICE_TYPE, "applicationName": app, "profileName": profile, "imageSize": "Width116"]) { r in
            guard let d = r?["data"] as? [String: Any], let controls = (d["firstPressPage"] as? [String: Any])?["controls"] as? [[String: Any]] else { return }
            let images = d["actionImages"] as? [String: String] ?? [:]
            let actions = ((d["profileActions"] as? [[String: Any]] ?? []) + (d["pluginActions"] as? [[String: Any]] ?? []))
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Logi/LogiPluginService/Applications/\(DEVICE_TYPE)/\(app)/Profiles/\(profile)")
            var page = Page(app: app, profileDir: dir)
            for c in controls {
                guard let id = c["id"] as? Int, id < 8, let name = c["pressAction"] as? String else { continue }
                let a = actions.first { $0["name"] as? String == name }
                let image = cached(profile + name) { customIcon(dir, name) ?? images[name].flatMap { Data(base64Encoded: $0) }.flatMap(icon) }
                page.slots.append(Slot(control: id, position: id, name: a?["displayName"] as? String ?? "", icon: image, folder: a?["groupName"] as? String == "Folders", action: name))
            }
            for slot in page.slots where slot.folder { if let nested = self.folders[slot.action] { page.children[slot.action] = self.slots(nested, page.profileDir) } }
            if self.page.app != page.app { ringLog("loaded \(page.app), \(page.slots.count) actions") }
            self.page = page
            self.changed?()
        }
    }

    func press(_ control: Int) {
        for event in ["Press", "Release"] { radial.send("ButtonEvent", ["deviceId": device, "controlId": control, "eventType": event]) }
        ringLog("pressed \(control) in \(page.app)")
    }

    /// Logi describes every folder's contents at once whenever a page changes; remember them per folder.
    private let cacheURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Mac Tweaks/ring-folders.json")
    private lazy var folders: [String: [[String: Any]]] = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [[String: Any]]] } ?? [:]

    private func slots(_ nested: [[String: Any]], _ profileDir: URL?) -> [Slot] {
        nested.prefix(9).enumerated().compactMap { i, n in
            guard let id = n["controlId"] as? Int, let a = n["pressActionAssignment"] as? [String: Any] else { return nil }
            let name = a["actionName"] as? String ?? ""
            let image = cached((profileDir?.lastPathComponent ?? "") + name) { customIcon(profileDir, name) ?? (a["image"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(icon) }
            return Slot(control: id, position: i, name: a["displayName"] as? String ?? "", icon: image, folder: false, action: name)
        }
    }

    /// Known folders open at once; an unknown one is pressed so Logi sends its contents.
    func open(folder: Slot, _ done: @escaping ([Slot]) -> Void) {
        if let nested = folders[folder.action] { done(slots(nested, page.profileDir)); return }
        folderWait = (folder.action, done)
        press(folder.control)
        // Logi stays silent if it already thinks this folder is open; opening another one makes it describe all of them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if self.folderWait?.action == folder.action, let other = self.page.slots.first(where: { $0.folder && $0.control != folder.control }) { self.press(other.control) }
        }
    }

    private func pageChanged(_ data: [String: Any]) {
        ringLog("page described, \((data["controlAssignments"] as? [[String: Any]] ?? []).filter { $0["nestedControlAssignments"] is [Any] }.count) folders")
        for c in data["controlAssignments"] as? [[String: Any]] ?? [] {
            guard let name = (c["pressActionAssignment"] as? [String: Any])?["actionName"] as? String,
                  let nested = c["nestedControlAssignments"] as? [[String: Any]] else { continue }
            // JSON nulls cannot be re-read as dictionaries, so drop them before saving.
            folders[name] = nested.map { $0.filter { !($0.value is NSNull) } }
        }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: folders) { try? d.write(to: cacheURL, options: .atomic) }
        if let w = folderWait, let nested = folders[w.action] { folderWait = nil; w.done(slots(nested, page.profileDir)) }
        refresh()
    }
}

// MARK: - Drawing

final class RingState: ObservableObject {
    @Published var slots: [Slot] = []
    @Published var open = false
    @Published var hot: Int? = nil          // slot on the main ring
    @Published var folder: Int? = nil       // folder whose contents are fanned out
    @Published var children: [Slot] = []
    @Published var fanned = false
    @Published var hotChild: Int? = nil
    var room = CGRect(x: -SIDE / 2, y: -SIDE / 2, width: SIDE, height: SIDE)   // screen space around the middle
}

let SIDE: CGFloat = 700, RADIUS: CGFloat = 88, BUBBLE: CGFloat = 54
let OUTER: CGFloat = 154, CHILD: CGFloat = 44, STEP = 18.5 * Double.pi / 180

func angle(of position: Int) -> Double { Double(position) / 8 * 2 * .pi - .pi / 2 }
/// Children sit on an arc centred on their folder.
func angle(child i: Int, of count: Int, folder: Int) -> Double { angle(of: folder) + (Double(i) - Double(count - 1) / 2) * STEP }

struct Bubble: View {
    let icon: Icon?
    let size: CGFloat
    let tint: Color
    var hot = false
    var body: some View {
        ZStack {
            if let icon {
                Image(nsImage: icon.image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: size * (icon.fills ? 0.86 : 0.46), height: size * (icon.fills ? 0.86 : 0.46))
            }
        }
        .frame(width: size, height: size)
        .overlay { if hot { Circle().fill(.white.opacity(0.16)).strokeBorder(.white.opacity(0.75), lineWidth: 1.5) } }
        .glassEffect(.clear.tint(tint), in: .circle)
    }
}

struct RingView: View {
    @ObservedObject var s: RingState

    func main(_ position: Int) -> some View {
        let slot = s.slots.first { $0.position == position }
        let hot = slot != nil && (s.hot == position || s.folder == position)
        let a = angle(of: position)
        return Bubble(icon: slot?.icon, size: slot == nil ? BUBBLE * 0.62 : (hot ? BUBBLE * 1.14 : BUBBLE),
                      tint: .black.opacity(slot == nil ? 0.12 : 0.26), hot: hot)
            .offset(x: s.open ? cos(a) * RADIUS : 0, y: s.open ? sin(a) * RADIUS : 0)
    }

    func child(_ i: Int, _ folder: Int) -> some View {
        let slot = s.children[i], hot = s.hotChild == i
        let a = s.fanned ? angle(child: i, of: s.children.count, folder: folder) : angle(of: folder)
        let r = s.fanned ? OUTER : RADIUS
        return Bubble(icon: slot.icon, size: hot ? CHILD * 1.16 : CHILD, tint: .black.opacity(0.26), hot: hot)
            .offset(x: cos(a) * r, y: sin(a) * r)
            .opacity(s.fanned ? 1 : 0)
    }

    var label: (String, Double, CGFloat)? {
        if let f = s.folder, let i = s.hotChild, i < s.children.count { return (s.children[i].name, angle(child: i, of: s.children.count, folder: f), OUTER) }
        if s.folder == nil, let h = s.hot, let slot = s.slots.first(where: { $0.position == h }) { return (slot.name, angle(of: h), RADIUS) }
        return nil
    }

    var body: some View {
        ZStack {
            GlassEffectContainer(spacing: 4) {
                ZStack {
                    ForEach(0..<8, id: \.self) { main($0) }
                    if let f = s.folder { ForEach(s.children.indices, id: \.self) { child($0, f) } }
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).glassEffect(.clear.tint(.black.opacity(0.26)), in: .circle)
                }
                .frame(width: SIDE, height: SIDE)
            }
            // Drawn last and placed just outside the bubble it names, where nothing else is.
            if let (name, a, r) = label, !name.isEmpty {
                let w = ceil((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width) + 20
                let edge = r + (r == OUTER ? CHILD : BUBBLE) * 0.58 + 7
                let x = cos(a) * (edge + w / 2 * abs(cos(a))), y = sin(a) * (edge + 11)
                Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                    .frame(width: w, height: 22)
                    .background(.black.opacity(0.78), in: .capsule)
                    .offset(x: min(max(x, s.room.minX + w / 2), s.room.maxX - w / 2), y: y)
                    .zIndex(10)
                    .transition(.identity)
                    .transaction { $0.animation = nil }
            }
        }
        .frame(width: SIDE, height: SIDE)
        .opacity(s.open ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }
}

/// An 8000 Hz mouse would otherwise make the view process every single move; hover is read once per frame instead.
final class RingPanel: NSPanel {
    var clicked: (() -> Void)?
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown: clicked?()      // taken here: SwiftUI's inner views can otherwise swallow it
        case .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate: return
        default: super.sendEvent(e)
        }
    }
}

final class ClickView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}

// MARK: - App

let ease = { (t: Double) in Animation.timingCurve(0.16, 0, 0, 1, duration: t) }

final class GlassRing: NSObject {
    static let shared = GlassRing()
    private static let hotKeySignature: OSType = 0x474C5247
    let model = Model()
    let state = RingState()
    var panel: NSPanel!
    var timer: Timer?
    var outside: Any?
    var escape: EventHotKeyRef?
    var centre = NSPoint.zero
    var shown = false
    var generation = 0
    private var started = false

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "glassRing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "glassRing"); if newValue { start() } else { hide() } }
    }

    func toggle() { shown ? hide() : show() }

    func start() {
        guard enabled, !started else { return }
        started = true
        panel = RingPanel(contentRect: NSRect(x: 0, y: 0, width: SIDE, height: SIDE), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = ClickView(rootView: RingView(s: state))
        (panel as! RingPanel).clicked = { [weak self] in ringLog("click"); self?.click() }
        panel.contentView = view
        model.changed = { [weak self] in guard let self, self.shown, self.state.folder == nil else { return }; self.state.slots = self.model.page.slots }

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.model.refresh() }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, ctx in
            var key = EventHotKeyID()
            guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == GlassRing.hotKeySignature else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<GlassRing>.fromOpaque(ctx!).takeUnretainedValue()
            DispatchQueue.main.async { me.hide() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        model.refresh()
        // Build the glass views once while invisible so the first real opening is not slow.
        state.slots = []; panel.ignoresMouseEvents = true; panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if !self.shown { self.panel.orderOut(nil) }; self.panel.ignoresMouseEvents = false }
        ringLog("started")
    }

    func show() {
        generation += 1
        shown = true
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main!).frame
        let margin = (model.page.slots.contains { $0.folder } ? OUTER + CHILD / 2 : RADIUS + BUBBLE / 2) + 36   // room for the name
        centre = NSPoint(x: min(max(mouse.x, screen.minX + margin), screen.maxX - margin), y: min(max(mouse.y, screen.minY + margin), screen.maxY - margin))
        panel.setFrameOrigin(NSPoint(x: centre.x - SIDE / 2, y: centre.y - SIDE / 2))
        let left = max(-SIDE / 2, screen.minX - centre.x + 4), right = min(SIDE / 2, screen.maxX - centre.x - 4)
        state.room = CGRect(x: left, y: -SIDE / 2, width: right - left, height: SIDE)
        state.slots = model.page.slots; collapse(); state.hot = nil
        panel.orderFrontRegardless()
        DispatchQueue.main.async { withAnimation(ease(0.24)) { self.state.open = true } }
        timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.hover() }
        RunLoop.main.add(timer!, forMode: .common)
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.hide() }
        RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: GlassRing.hotKeySignature, id: 99), GetApplicationEventTarget(), 0, &escape)
        ringLog("shown \(model.page.app) with \(state.slots.count) actions")
        // Pick up changes made since the last app switch once the opening animation is done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.model.refresh() }
    }

    func hide() {
        guard shown else { return }
        shown = false
        timer?.invalidate()
        if let o = outside { NSEvent.removeMonitor(o); outside = nil }
        if let e = escape { UnregisterEventHotKey(e); escape = nil }
        let g = generation
        withAnimation(ease(0.14)) { state.open = false; state.fanned = false; state.hot = nil; state.hotChild = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if g == self.generation { self.panel.orderOut(nil) } }
    }

    func collapse() {
        state.folder = nil; state.children = []; state.fanned = false; state.hotChild = nil
    }

    /// Hovering a folder fans its contents out beside it, as Logi's ring does.
    func fan(_ slot: Slot) {
        if state.folder == slot.position { return }
        let g = generation
        let present = { [weak self] (slots: [Slot]) in
            guard let self, self.shown, g == self.generation, self.state.hot == slot.position else { return }
            self.state.folder = slot.position; self.state.children = slots; self.state.fanned = false; self.state.hotChild = nil
            DispatchQueue.main.async { withAnimation(ease(0.16)) { self.state.fanned = true } }
        }
        if let ready = model.page.children[slot.action] { present(ready) }
        else { model.open(folder: slot) { [weak self] slots in self?.model.page.children[slot.action] = slots; present(slots) } }
    }

    /// What the cursor points at: by direction from the middle, like Logi's ring. Past the main ring an open
    /// folder's arc takes over.
    func target(at p: NSPoint) -> (main: Int?, child: Int?) {
        let dx = p.x - centre.x, dy = p.y - centre.y, d = hypot(dx, dy)
        guard d > 24 else { return (nil, nil) }
        let a = atan2(-dy, dx)                               // same sense as the drawing (y down)
        if let f = state.folder, !state.children.isEmpty, d > (RADIUS + OUTER) / 2 - 6, d < OUTER + CHILD + 12 {
            let n = state.children.count
            let away = atan2(sin(a - angle(of: f)), cos(a - angle(of: f)))
            let i = Int((away / STEP + Double(n - 1) / 2).rounded())
            if i >= 0 && i < n { return (f, i) }
        }
        guard d < RADIUS + BUBBLE else { return (nil, nil) }
        let turn = atan2(dx, dy) / (2 * .pi)                  // clockwise from straight up
        return (Int((turn * 8).rounded() + 8) % 8, nil)
    }

    func hover() {
        let t = target(at: NSEvent.mouseLocation)
        if let c = t.child {
            if c != state.hotChild { state.hotChild = c; state.hot = t.main }
            return
        }
        let slot = t.main.flatMap { i in state.slots.first { $0.position == i } }
        // Moving out between a folder and its arc must not close it; pointing at another bubble does.
        if slot == nil && state.folder != nil {
            if state.hotChild != nil { state.hotChild = nil }
            return
        }
        if slot?.position != state.hot || state.hotChild != nil {
            state.hot = slot?.position; state.hotChild = nil
        }
        if let slot {
            if slot.folder { fan(slot) } else if state.folder != nil { collapse() }
        }
    }

    func click() {
        hover()
        if let f = state.folder, let i = state.hotChild, i < state.children.count, state.folder == f {
            let slot = state.children[i]
            hide(); model.press(slot.control); return
        }
        if let h = state.hot, let slot = state.slots.first(where: { $0.position == h }) {
            if slot.folder { fan(slot) } else { hide(); model.press(slot.control) }
            return
        }
        hide()
    }
}
