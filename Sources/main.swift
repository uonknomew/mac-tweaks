import Cocoa
import ApplicationServices
import Network

// Mac Tweaks: (1) no Game Mode rocket in the menu bar, (2) Cmd+W / Cmd+Q act on the hovered window or app in
// Mission Control, the Cmd+Tab switcher and the Dock, (3) restarts the Dock when it wrongly reserves space, (4) streams
// Spotify's trackpad finger-down/lift phases to its Spicetify extension. Needs Accessibility. Kept running by its LaunchAgent.

let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/MacTweaks.log")
/// One open handle on a serial queue. Past 5 MB the log moves to MacTweaks.log.1 (one old copy), and a line that repeats
/// back to back is written once, followed by how many more times it came.
private let logQueue = DispatchQueue(label: "com.uonknomew.mactweaks.log")
private var logHandle: FileHandle?
private var logLast = "", logRepeats = 0
func mtlog(_ s: String) {
    let now = Date()
    logQueue.async {
        func write(_ text: String) {
            if logHandle == nil {
                if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
                logHandle = try? FileHandle(forWritingTo: logURL)
                logHandle?.seekToEndOfFile()
            }
            if let h = logHandle, h.offsetInFile > 5_000_000 {
                try? h.close(); logHandle = nil
                let old = logURL.appendingPathExtension("1")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: logURL, to: old)
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
                logHandle = try? FileHandle(forWritingTo: logURL)
            }
            logHandle?.write(text.data(using: .utf8)!)
        }
        if s == logLast { logRepeats += 1; return }
        if logRepeats > 0 { write("\(now) (last message repeated \(logRepeats) more times)\n"); logRepeats = 0 }
        logLast = s
        write("\(now) \(s)\n")
    }
}

// MARK: - No Game Mode rocket
// GamePolicyAgent puts a rocket in the menu bar whenever a "game" (Prism Launcher counts) is open and rewrites
// its own preferences, so the per-item hide switch never sticks. When its menu-bar item shows up, end the agent;
// launchd starts it again on demand and it gets ended again. Game Mode is off as a result, which is the point.
final class NoRocket {
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "noRocket") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "noRocket") }
    }
    func start() {
        // off the main thread: a slow accessibility answer here would freeze the switcher and every panel
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, self.enabled else { return }
            DispatchQueue.global(qos: .utility).async { self.check() }
        }
    }
    func check() {
        guard enabled else { return }
        for app in NSWorkspace.shared.runningApplications where app.executableURL?.lastPathComponent == "GamePolicyAgent" {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.2)
            var bar: CFTypeRef?, kids: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, "AXExtrasMenuBar" as CFString, &bar) == .success, let b = bar,
                  AXUIElementCopyAttributeValue(b as! AXUIElement, kAXChildrenAttribute as CFString, &kids) == .success,
                  let items = kids as? [AXUIElement], !items.isEmpty else { continue }
            kill(app.processIdentifier, SIGKILL)
            mtlog("no rocket: ended GamePolicyAgent \(app.processIdentifier)")
        }
    }
}


// MARK: - Cmd+W / Cmd+Q in Mission Control
// In macOS 27 Mission Control belongs to WindowManager; the window thumbnail under the pointer is an AXButton
// titled like the window, identified "<bundle id>.space.N", inside the "mc.display" group. While that is under
// the pointer, Cmd+W hides its app and Cmd+Q quits it instead of acting on the frontmost app.
func axAttr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}

final class MissionKeys {
    let sys = AXUIElementCreateSystemWide()

    /// Where ⌘Q/⌘W look up what is under the pointer: never the main thread, which may be busy just when it matters.
    private let lookup = DispatchQueue(label: "com.uonknomew.mactweaks.hover-target", qos: .userInteractive, attributes: .concurrent)

    func start() {
        InputHub.shared.watch(.session, order: 60, [.keyDown, .otherMouseDown, .otherMouseUp]) { [unowned self] type, event in
            (type == .keyDown ? handle(event) : middle(event)) ? nil : event
        }
    }

    enum Target: CustomStringConvertible {
        case window(bundle: String, title: String), app(NSRunningApplication), dockApp(NSRunningApplication), nothing
        // what goes into the log: which app, never the window title (titles carry people's names and message text)
        var description: String {
            switch self {
            case .window(let bundle, _): return "window of \(bundle)"
            case .app(let app): return "app \(app.bundleIdentifier ?? "?")"
            case .dockApp(let app): return "Dock icon of \(app.bundleIdentifier ?? "?")"
            case .nothing: return "nothing"
            }
        }
    }

    private var middleHeld = false          // input thread
    var switcherMiddle: ((CGPoint,Bool)->Bool)?
    /// Input thread, like `handle`.
    func middle(_ event:CGEvent)->Bool {
        guard event.getIntegerValueField(.mouseEventButtonNumber)==2 else { return false }
        if event.type == .otherMouseUp { defer { middleHeld=false }; return middleHeld }
        middleHeld=false
        guard Feature.on("hoverQuit"), !FrontApp.playing else { return false }
        let mods=event.flags.intersection([.maskCommand,.maskAlternate,.maskShift,.maskControl])
        guard mods.isEmpty || mods == .maskCommand else { return false }
        let quit = mods == .maskCommand
        let p=event.location
        middleHeld=InputHub.shared.ask(0.06) { [self] in
            if switcherMiddle?(p,quit) == true { return {} }
            // only the named targets (switcher, Mission Control, Dock): a middle click anywhere else belongs to the app,
            // where it opens links in new tabs, closes the tab you point at and pans 3D views
            guard let t=target(at:p) else { return nil }
            return { self.perform(t,quit ? 12:13) }
        }
        return middleHeld
    }

    func handle(_ ev: CGEvent) -> Bool {
        guard ev.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand,
              ev.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        let code = ev.getIntegerValueField(.keyboardEventKeycode), p = ev.location
        switch code {
        case 7, 8, 9: return ChatFileMove.shared.handle(ev)                  // X, C, V
        case 49:                                                             // Space
            InputHub.onMain { NativeSearchCenter.shared.opened() }
            return false
        case 12, 13:                                                         // Q, W
            guard Feature.on("hoverQuit"), !FrontApp.playing else { return false }
            // Asking the main thread let the key through to the app in front whenever it was late: wrong app quit.
            let found = Shared<Target?>(nil), done = DispatchSemaphore(value: 0)
            lookup.async { [self] in found.value = target(at: p); done.signal() }
            guard done.wait(timeout: .now() + 0.25) == .success, let t = found.value else { return false }
            InputHub.onMain { self.perform(t, code) }
            return true
        default: return false
        }
    }
    private func perform(_ t:Target,_ code:Int64) {
        mtlog("hover keys: \(code == 13 ? "⌘W" : "⌘Q") → \(t)")
        switch t {
        case .window(let bundle, _):
            if code == 13 {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.hide()
            } else { quit(bundle: bundle) }
        case .app(let app):
            if code == 13 { app.hide() }
            else { let ok = app.terminate(); mtlog("hover keys: quit \(app.localizedName ?? "?") → \(ok)"); if !ok { NSSound.beep() } }
        case .dockApp(let app):
            if code == 13 { closeWindows(of: app) }
            else { let ok = app.terminate(); mtlog("hover keys: quit \(app.localizedName ?? "?") from the Dock → \(ok)"); if !ok { NSSound.beep() } }
        case .nothing: break        // Mission Control open but nothing hovered: never let it hit the frontmost app
        }
    }

    /// Mission Control thumbnail (WindowManager, "<bundle>.space.N" button inside "mc.display") or
    /// Cmd+Tab switcher icon (Dock, button inside the AXProcessSwitcherList).
    func target(at p: CGPoint) -> Target? {
        guard var e = element(at: p) else { return nil }
        var pid: pid_t = 0; AXUIElementGetPid(e, &pid)
        let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        guard owner == "com.apple.WindowManager" || owner == "com.apple.dock" else { return nil }
        mtlog("hover keys: under cursor \(owner ?? "?") role=\(axAttr(e, "AXRole") as? String ?? "?") sub=\(axAttr(e, "AXSubrole") as? String ?? "?")")
        var button: AXUIElement?
        for _ in 0..<5 {
            let role = axAttr(e, "AXRole") as? String
            // Dock icon (an app's tile in the Dock itself)
            if owner == "com.apple.dock", role == "AXDockItem" {
                guard (axAttr(e, "AXSubrole") as? String) == "AXApplicationDockItem" else { return nil }
                let url = (axAttr(e, "AXURL") as? URL)?.standardizedFileURL
                let name = axAttr(e, "AXTitle") as? String
                let app = NSWorkspace.shared.runningApplications.first { url != nil && $0.bundleURL?.standardizedFileURL == url }
                    ?? NSWorkspace.shared.runningApplications.first { $0.localizedName == name }
                return app.map { .dockApp($0) } ?? .nothing
            }
            if role == "AXButton", button == nil { button = e }
            if owner == "com.apple.WindowManager", (axAttr(e, "AXIdentifier") as? String) == "mc.display" {
                guard let b = button, let id = axAttr(b, "AXIdentifier") as? String,
                      let r = id.range(of: ".space.", options: .backwards) else { return .nothing }
                return .window(bundle: String(id[..<r.lowerBound]), title: axAttr(b, "AXTitle") as? String ?? "")
            }
            if owner == "com.apple.dock", (axAttr(e, "AXSubrole") as? String) == "AXProcessSwitcherList" {
                guard let b = button, let name = axAttr(b, "AXTitle") as? String else { return .nothing }
                let apps = NSWorkspace.shared.runningApplications
                guard let app = apps.first(where: { $0.localizedName == name && $0.activationPolicy == .regular }) ?? apps.first(where: { $0.localizedName == name })
                else { mtlog("switcher keys: no running app named \(name)"); return .nothing }
                return .app(app)
            }
            guard let par = axAttr(e, "AXParent") else { return nil }
            e = par as! AXUIElement
        }
        return nil
    }

    /// Hit-testing one of this app's own windows runs AppKit on the calling thread, and the caller may not be the main
    /// one: over such a window only the two apps that can own a target are asked.
    private func element(at p: CGPoint) -> AXUIElement? {
        func hit(_ root: AXUIElement) -> AXUIElement? {
            var el: AXUIElement?
            return AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &el) == .success ? el : nil
        }
        let own = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == getpid(), (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
            return r.contains(p)
        }
        if !own { return hit(sys) }
        return ["com.apple.WindowManager", "com.apple.dock"].lazy.compactMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first.flatMap { hit(AXUIElementCreateApplication($0.processIdentifier)) }
        }.first
    }

    /// ⌘W on a Dock icon: press the close button of each of the app's windows (hide it only if it has none).
    func closeWindows(of app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.3)
        var closed = 0
        for window in axAttr(el, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            guard let raw = axAttr(window, kAXCloseButtonAttribute) else { continue }
            if AXUIElementPerformAction(raw as! AXUIElement, kAXPressAction as CFString) == .success { closed += 1 }
        }
        mtlog("hover keys: closed \(closed) window(s) of \(app.localizedName ?? "?") from the Dock")
        if closed == 0 { app.hide() }
    }

    func quit(bundle: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).forEach { $0.terminate() }
        mtlog("mission keys: quit \(bundle)")
    }
}


// MARK: - App

// MARK: - Dock reserve watchdog
// Sometimes the Dock keeps reserving its space although it is set to auto-hide, so windows (and "fill"/zoom) stop short
// of the screen edge as if the Dock were there. When that state holds for a few seconds, restart the Dock — which is
// exactly what clears it by hand.
final class DockWatch {
    var timer: Timer?
    var strikes = 0
    var lastFix = Date.distantPast

    func start() { timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in self?.tick() } }

    func reserved() -> Bool {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        guard (CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool) == true else { return false }
        let side = (CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String) ?? "bottom"
        for sc in NSScreen.screens {
            let f = sc.frame, v = sc.visibleFrame
            let gap: CGFloat
            switch side {
            case "left": gap = v.minX - f.minX
            case "right": gap = f.maxX - v.maxX
            default: gap = v.minY - f.minY
            }
            if gap > 12 { return true }
        }
        return false
    }

    func tick() {
        guard Feature.on("dockWatch") else { strikes = 0; return }
        if reserved() { strikes += 1 } else { strikes = 0; return }
        // must hold for ~4 s, and never more than one restart a minute
        guard strikes >= 3, Date().timeIntervalSince(lastFix) > 60 else { return }
        strikes = 0; lastFix = Date()
        mtlog("dockwatch: Dock reserving space while set to auto-hide → restarting Dock")
        let p = Process(); p.launchPath = "/usr/bin/killall"; p.arguments = ["Dock"]
        try? p.run()
    }
}

// MARK: - Trackpad phases for Spotify
// A web page can't tell "fingers resting" from "fingers lifted"; macOS can. For scroll events going to Spotify, send
// the phase changes (m = fingers down, b = began moving, e = lifted, c = cancelled) as server-sent events on
// 127.0.0.1:47821/phases, so the Spicetify row swipe acts only on a real release. POST /tick = a trackpad haptic.
// Answers only requests from Spotify's own page (Origin https://xpui.app.spotify.com); everything else gets 403.
final class ScrollPhases {
    var listener: NWListener?
    var clients: [NWConnection] = [] { didSet { heard.value = !clients.isEmpty } }
    private let heard = Shared(false)
    var spotifyPids: [pid_t: Bool] = [:]
    var lastPhase: Int64 = 0
    let beat = SpotifyBeat()
    let dockReport = DockReport()
    let cardClip = CardClip()

    func start() {
        startServer()
        // an active (pass-through) tap: covered by Accessibility, unlike a listen-only tap (Input Monitoring)
        _ = InputTap("scroll", at: .cgSessionEventTap, place: .tailAppendEventTap, mask: InputTap.mask([.scrollWheel])) { [unowned self] _, ev in
            let phase = ev.getIntegerValueField(.scrollWheelEventScrollPhase)
            guard phase != 0, phase != 2, heard.value, Feature.on("spotifyBridge") else { return ev }   // only phase changes, never the "changed" stream
            let pid = pid_t(ev.getIntegerValueField(.eventTargetUnixProcessID)), p = ev.location
            InputHub.onMain { self.handle(phase, pid, p) }
            return ev
        }
    }

    func isSpotify(_ pid: pid_t) -> Bool {
        if let v = spotifyPids[pid] { return v }
        let v = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.spotify.client"
        if spotifyPids.count > 64 { spotifyPids.removeAll() }
        spotifyPids[pid] = v
        return v
    }

    func handle(_ ph: Int64, _ target: pid_t, _ point: CGPoint) {
        guard ph != lastPhase else { return }
        // a lift must always reach the page that saw the fingers go down, so only filter the starts
        if (ph == 1 || ph == 128) {
            let pid = target == 0 ? ownerUnder(point) : target
            if !isSpotify(pid) { lastPhase = 0; return }
        }
        if (ph == 4 || ph == 8) && lastPhase == 0 { return }
        lastPhase = (ph == 4 || ph == 8) ? 0 : ph
        let code: String
        switch ph { case 1: code = "b"; case 4: code = "e"; case 8: code = "c"; case 128: code = "m"; default: return }
        send(code)
    }

    // the app whose window is under the pointer (CG coordinates, top-left origin)
    func ownerUnder(_ p: CGPoint) -> pid_t {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.contains(p),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            return pid
        }
        return 0
    }

    func send(_ code: String) {
        let data = "data: \(code)\n\n".data(using: .utf8)!
        for c in clients { c.send(content: data, completion: .contentProcessed { _ in }) }
    }

    func startServer() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 47821)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { mtlog("phases: listener failed"); return }
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { st in if case .failed(let e) = st { mtlog("phases: listener \(e)") } }
        l.start(queue: .main)
    }

    func accept(_ c: NWConnection) {
        c.stateUpdateHandler = { [weak self, weak c] st in
            switch st {
            case .failed, .cancelled: if let c = c { self?.clients.removeAll { $0 === c } }
            default: break
            }
        }
        c.start(queue: .main)
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            // headers only: a request body can never be read as a header (and may be binary: the finished lyric card)
            let end = data?.range(of: Data("\r\n\r\n".utf8))
            guard let self = self, let data = data, let head = String(data: end.map { data[..<$0.lowerBound] } ?? data, encoding: .utf8) else { c.cancel(); return }
            let lines = head.components(separatedBy: "\r\n")
            let line = lines.first ?? ""
            // Only Spotify's own page may use the bridge. A browser always names the page a request comes from in
            // Origin, and a website can't pretend to be Spotify's app page; the Host check stops DNS-rebinding tricks.
            func header(_ name: String) -> String? {
                for l in lines.dropFirst() {
                    guard let colon = l.firstIndex(of: ":") else { continue }
                    if l[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == name {
                        return l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                return nil
            }
            let origin = header("origin"), host = header("host")?.lowercased()
            guard origin == ScrollPhases.spotifyOrigin, host == "127.0.0.1:47821" || host == "localhost:47821" else {
                self.refused(origin: origin ?? "no origin", host: host ?? "no host")
                let deny = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                c.send(content: deny.data(using: .utf8)!, completion: .contentProcessed { _ in c.cancel() })
                return
            }
            let cors = "Access-Control-Allow-Origin: \(ScrollPhases.spotifyOrigin)\r\nVary: Origin\r\nAccess-Control-Allow-Private-Network: true\r\n"
            if line.hasPrefix("GET /phases") {
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\(cors)Connection: keep-alive\r\n\r\n: hi\n\n"
                c.send(content: head.data(using: .utf8)!, completion: .contentProcessed { _ in })
                self.clients.append(c)
                self.watchClose(c)
                return
            }
            if line.hasPrefix("GET /beat") {
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\(cors)Connection: keep-alive\r\n\r\n: hi\n\n"
                c.send(content: head.data(using: .utf8)!, completion: .contentProcessed { _ in })
                self.beat.add(c)
                self.watchBeatClose(c)
                return
            }
            if line.hasPrefix("GET /dock") {
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\(cors)Connection: keep-alive\r\n\r\n: hi\n\n"
                c.send(content: head.data(using: .utf8)!, completion: .contentProcessed { _ in })
                self.dockReport.add(c)
                self.watchDockClose(c)
                return
            }
            if self.cardClip.handle(line, header, body: end.map { Data(data[$0.upperBound...]) } ?? Data(), c, beat: self.beat, cors: cors) { return }
            if line.hasPrefix("POST /tick") {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            let resp = "HTTP/1.1 204 No Content\r\n\(cors)Access-Control-Allow-Methods: GET, POST\r\nAccess-Control-Allow-Headers: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            c.send(content: resp.data(using: .utf8)!, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    /// The page Spicetify extensions run in (Spotify's own app UI).
    static let spotifyOrigin = "https://xpui.app.spotify.com"
    var refusedLogged: Set<String> = []

    /// Logs each refused caller once, so a page hammering the port can't flood the log.
    func refused(origin: String, host: String) {
        let key = origin + " " + host
        guard refusedLogged.count < 32, refusedLogged.insert(key).inserted else { return }
        mtlog("phases: refused a request from \(origin) (host \(host))")
    }

    func watchDockClose(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
            if done || err != nil { c.cancel(); self?.dockReport.remove(c); return }
            self?.watchDockClose(c)
        }
    }

    func watchBeatClose(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
            if done || err != nil { c.cancel(); self?.beat.remove(c); return }
            self?.watchBeatClose(c)
        }
    }

    // the page never sends anything after its request; a read that ends means it went away
    func watchClose(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, err in
            if done || err != nil { c.cancel(); self?.clients.removeAll { $0 === c }; return }
            self?.watchClose(c)
        }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let sideChord = SideChord()
    let noRocket = NoRocket()
    let dockWatch = DockWatch()
    let mediaKeys = MediaKeyRouter()
    let dockEdges = NativeDockEdges()
    let missionKeys = MissionKeys()
    let microphone = MicrophoneControls()
    let appSwitcher = CursorAppSwitcher()
    let screenshotPlacement = ScreenshotPlacement()
    let nativeTabs = NativeTabs()
    var terminationSignal: DispatchSourceSignal?
    let scrollPhases = ScrollPhases()
    let downloadsSync = DownloadsSync()
    let discord = DiscordPresence()
    let altSignIn = AltSignIn()
    let janitor = AppJanitor()
    let airPodsGuard = AirPodsGuard()
    let mirror = PlaybackMirror()
    let iPhoneAudio = IPhoneAudio()
    let windowMotion = WindowMotion.shared
    let launcher = GlassLauncher()
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    var rows: [String: NSMenuItem] = [:]

    lazy var settings = SettingsWindow(app: self)

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        let open = NSMenuItem(title: "Mac Tweaks Settings…", action: #selector(openSettings), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        #if PERSONAL
        let wireless = NSMenuItem(title: "Wireless iPhone…", action: #selector(openWirelessPhone), keyEquivalent: "")
        wireless.target = self
        wireless.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        menu.addItem(wireless)
        #endif
        menu.addItem(.separator())
        let controls = NSMenuItem(title: "Microphone and Trackpad", action: nil, keyEquivalent: "")
        let controlMenu = NSMenu(title: "Microphone and Trackpad")
        controlMenu.delegate = microphone
        controls.submenu = controlMenu
        menu.addItem(controls)
        #if PERSONAL
        PalmZone.shared.addMenu(menu)
        #endif
        let edgeMenu = NSMenu(title: "Dock Edges by Display")
        edgeMenu.delegate = dockEdges
        let edgeItem = NSMenuItem(title: edgeMenu.title, action: nil, keyEquivalent: "")
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)
        menu.addItem(.separator())
        let ax = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ""); ax.target = self
        menu.addItem(ax); rows["ax"] = ax
        menu.addItem(NSMenuItem(title: "Quit Mac Tweaks", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Mac Tweaks")
        statusItem.menu = menu
        mtlog("launch: ax=\(AXIsProcessTrusted())")
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { NSApp.terminate(nil) }
        termination.resume()
        terminationSignal = termination
        // The default for every Accessibility call in this app. Set here and nowhere else: on the system-wide element it
        // is process-wide, and a feature that lowered it made other features' window calls time out.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        FrontApp.start()
        microphone.start()
        appSwitcher.onScreenshotKey = { [weak self] event in self?.screenshotPlacement.observeShortcut(event) }
        missionKeys.switcherMiddle = { [weak self] p,q in self?.appSwitcher.middleAt(p,quit:q) ?? false }
        appSwitcher.start()
        launcher.start()
        screenshotPlacement.start()
        dockEdges.start()
        askAccessibility(); Clips.shared.start(); RaycastShine.shared.start()
        // the chevron is Mac Tweaks' only menu-bar item while it is on
        MenuBarHider.shared.menu = menu
        MenuBarHider.shared.onRunning = { [weak self] on in self?.statusItem.isVisible = !on }
        MenuBarHider.shared.watchIdle()
        MenuBarHider.shared.start()
        NativeSearchCenter.shared.start()
        SafariMerge.shared.start()
        noRocket.start(); missionKeys.start(); nativeTabs.start(); dockWatch.start(); mediaKeys.start(); (Feature.on("spotifyBridge") ? scrollPhases.start() : ()); downloadsSync.start(); discord.start(); altSignIn.start(); janitor.start(); airPodsGuard.start(); iPhoneAudio.start(); LowSpace.shared.start(); mirror.start(); windowMotion.start(); GlassRing.shared.start(); sideChord.start()
        #if PERSONAL
        startPersonal()   // tweaks for one particular Mac, kept out of the public source (Personal/)
        #endif
        InputHub.shared.open()
        if let name = UserDefaults.standard.string(forKey: "reopenSettings") {
            UserDefaults.standard.removeObject(forKey: "reopenSettings")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.settings.show(page: SettingsPage.allCases.first { String(describing: $0) == name } ?? .general) }
        } else if !UserDefaults.standard.bool(forKey: "settingsWelcomed") {
            UserDefaults.standard.set(true, forKey: "settingsWelcomed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.settings.show() }
        }
    }


    func applicationWillTerminate(_ notification: Notification) {
        MenuBarHider.shared.idle.reveal()
        if MenuBarHider.shared.running { MenuBarHider.shared.restore() }
        mirror.stop()
        microphone.stop()
        dockEdges.stop()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rows["ax"]?.title = AXIsProcessTrusted() ? "✓ Accessibility allowed" : "⚠︎ Accessibility needed…"
        rows["ax"]?.isHidden = AXIsProcessTrusted()
    }

    /// The menu has no switches any more; kept so the settings window can ask for a refresh.
    func syncMenu() {}

    #if PERSONAL
    @objc func openWirelessPhone() {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mac Tweaks/Wireless iPhone/Wireless iPhone.app")
        NSWorkspace.shared.openApplication(at: path, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
        }
    }
    #endif

    @objc func openSettings() { settings.show() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show(); return false
    }

    func askAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        guard !AXIsProcessTrusted() else { return }
        // the event taps above were refused; once it is allowed, start over so they exist
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            mtlog("accessibility allowed: relaunching")
            relaunchMacTweaks()
        }
    }
}

/// Quits and opens again, running the normal quit cleanup first (when launchd runs us, it brings the app back).
/// An open Settings window comes back on `page`.
func relaunchMacTweaks(page: SettingsPage = .general) {
    if NSApp.windows.contains(where: { $0.isVisible && $0.title == "Mac Tweaks" }) { UserDefaults.standard.set(String(describing: page), forKey: "reopenSettings") }
    UserDefaults.standard.synchronize()
    if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.uonknomew.mactweaks" {
        NSApp.delegate?.applicationWillTerminate?(Notification(name: NSApplication.willTerminateNotification))
        exit(1)
    }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")     // opens the app again once this one is gone
    p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "\(getpid())", Bundle.main.bundlePath]
    do { try p.run() } catch { mtlog("relaunch: \(error.localizedDescription)"); return }
    NSApp.terminate(nil)
}

if CommandLine.arguments.contains("--check-keyboard-tweaks") {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.uonknomew.microphone-switch.capture-check"), object: nil,
        userInfo: nil, deliverImmediately: true
    )
    exit(0)
}

Feature.register()
let snapshotting = !Bundle.main.bundlePath.hasPrefix("/Applications/") && CommandLine.arguments.contains("--snapshot")
let app = snapshotting ? SnapshotApplication.shared : NSApplication.shared
if snapshotting, let i = CommandLine.arguments.firstIndex(of: "--snapshot") {
    app.setActivationPolicy(.prohibited)
    let dir = CommandLine.arguments[i + 1]
    let dark = CommandLine.arguments.contains("dark")
    DispatchQueue.main.async { settingsSnapshot(dir, dark: dark) }
    app.run()
}
if !Bundle.main.bundlePath.hasPrefix("/Applications/"), let i = CommandLine.arguments.firstIndex(of: "--clips-snapshot") {
    app.setActivationPolicy(.prohibited)
    let dir = CommandLine.arguments[i + 1]
    clipsSnapshot(dir)      // not inside a main-queue block: its run-loop turns must drain that queue
    exit(0)
}
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
