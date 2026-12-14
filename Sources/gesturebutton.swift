// Gesture button: a mouse button that types ⌘] (remapped in the mouse's own software). Hold it and move =
// up/down/left/right action, tap = its click action, like the gesture button in Logi Options+. Per-app sets live in
// ~/Library/Application Support/Mac Tweaks/gestures.json (defaults gestureConfigPath points elsewhere).
import AppKit
import Carbon
import CoreGraphics

// MARK: - model
enum GAction: Codable, Hashable {
    case none
    case keystroke(key: UInt16, flags: UInt64, label: String)
    case openApp(path: String)
    case openFolder(path: String)
    case missionControl, appExpose, showDesktop, launchpad
    case switchLanguage, desktopLeft, desktopRight
    case media(Int32)          // NX_KEYTYPE_*
    case actionsRing           // Logitech's own overlay; nothing to call outside Logi Options+

    var title: String {
        switch self {
        case .none: return "Do nothing"
        case .keystroke(_, _, let l): return l
        case .openApp(let p): return "Open " + FileManager.default.displayName(atPath: p).replacingOccurrences(of: ".app", with: "")
        case .openFolder(let p):
            return "Open " + (p.hasSuffix("com~apple~CloudDocs") ? "iCloud Drive" : FileManager.default.displayName(atPath: p))
        case .missionControl: return "Mission Control"
        case .appExpose: return "App Exposé"
        case .showDesktop: return "Show desktop"
        case .launchpad: return "Launchpad"
        case .switchLanguage: return "Switch input language"
        case .desktopLeft: return "Desktop on the left"
        case .desktopRight: return "Desktop on the right"
        case .media(let k): return GAction.mediaNames[k] ?? "Media key"
        case .actionsRing: return "Actions Ring (Logitech only)"
        }
    }
    var symbol: String {
        switch self {
        case .none: return "circle.slash"
        case .keystroke: return "command"
        case .openApp: return "app"
        case .openFolder: return "folder"
        case .missionControl: return "rectangle.3.group"
        case .appExpose: return "rectangle.stack"
        case .showDesktop: return "menubar.dock.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .switchLanguage: return "globe"
        case .desktopLeft: return "arrow.left.to.line"
        case .desktopRight: return "arrow.right.to.line"
        case .media(let k): return k == 16 ? "playpause" : k == 17 ? "forward" : k == 18 ? "backward" : k == 0 ? "speaker.plus" : k == 1 ? "speaker.minus" : "speaker.slash"
        case .actionsRing: return "circle.dashed"
        }
    }
    static let mediaNames: [Int32: String] = [16: "Play / Pause", 17: "Next track", 18: "Previous track",
                                              0: "Volume up", 1: "Volume down", 7: "Mute"]
}

enum GDir: String, Codable, CaseIterable { case up, down, left, right, click }

struct GestureSet: Codable, Equatable {
    var up: GAction, down: GAction, left: GAction, right: GAction, click: GAction
    subscript(d: GDir) -> GAction {
        get { switch d { case .up: up; case .down: down; case .left: left; case .right: right; case .click: click } }
        set { switch d { case .up: up = newValue; case .down: down = newValue; case .left: left = newValue
                         case .right: right = newValue; case .click: click = newValue } }
    }
}

struct AppProfile: Codable, Identifiable, Equatable {
    var id: String              // "default" or a bundle identifier
    var name: String
    var appPath: String?
    var gestures: GestureSet
}

struct GestureConfig: Codable, Equatable {
    var enabled = true
    var triggerKey: UInt16 = 110      // kVK_ContextualMenu, what HID usage 0x65 arrives as
    var threshold: Double = 40        // pointer travel (px) that turns a hold into a direction
    var freezeCursor = true           // Logi keeps the pointer still while the gesture button is held
    var profiles: [AppProfile]

    func profile(for bundle: String?) -> AppProfile {
        if let b = bundle, let p = profiles.first(where: { $0.id == b }) { return p }
        if let b = bundle, b.hasPrefix("com.adobe.PremierePro"), let p = profiles.first(where: { $0.id.hasPrefix("com.adobe.PremierePro") }) { return p }
        return profiles.first(where: { $0.id == "default" }) ?? profiles[0]
    }

    /// What a fresh install writes to gestures.json; edit that file to add per-app sets.
    static var starter: GestureConfig {
        let shot = GAction.openApp(path: "/System/Applications/Utilities/Screenshot.app")
        let forward = GAction.keystroke(key: 30, flags: CGEventFlags.maskCommand.rawValue, label: "Forward (⌘])")
        let base = GestureSet(up: shot, down: .showDesktop, left: .missionControl, right: .switchLanguage, click: forward)
        return GestureConfig(profiles: [AppProfile(id: "default", name: "All applications", appPath: nil, gestures: base)])
    }

    static let url: URL = {
        if let p = UserDefaults.standard.string(forKey: "gestureConfigPath") { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Mac Tweaks")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("gestures.json")
    }()
    /// Posted after gestures.json changes (an editor may post its own name too: defaults gestureChangedNote).
    static let changedNote = Notification.Name(UserDefaults.standard.string(forKey: "gestureChangedNote") ?? "com.uonknomew.mactweaks.gesturesChanged")
    static func load() -> GestureConfig {
        if let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(GestureConfig.self, from: d) { return c }
        let c = starter; c.save(); return c
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: GestureConfig.url, options: .atomic) }
        DistributedNotificationCenter.default().postNotificationName(GestureConfig.changedNote, object: nil, userInfo: nil, deliverImmediately: true)
    }
}

// MARK: - recogniser (pure; the tap callback only feeds it numbers)
struct Recognizer {
    enum Out: Equatable { case freeze, unfreeze, fire(GDir) }
    var triggerKey: UInt16 = 110
    var threshold: Double = 40
    private(set) var held = false
    private var fired = false
    private var dx = 0.0, dy = 0.0
    private(set) var downAt = 0.0

    /// returns (swallow, effects)
    mutating func key(code: UInt16, down: Bool, repeat isRepeat: Bool, at t: Double) -> (Bool, [Out]) {
        guard code == triggerKey else { return (false, []) }
        if down {
            if held || isRepeat { return (true, []) }
            held = true; fired = false; dx = 0; dy = 0; downAt = t
            return (true, [.freeze])
        }
        guard held else { return (true, []) }
        held = false
        return (true, fired ? [.unfreeze] : [.unfreeze, .fire(.click)])
    }
    mutating func move(dx mx: Double, dy my: Double) -> [Out] {
        guard held, !fired else { return [] }
        dx += mx; dy += my
        guard (dx * dx + dy * dy).squareRoot() >= threshold else { return [] }
        fired = true
        let d: GDir = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        return [.fire(d)]
    }
    /// the key-up never came (another tap ate it, or the agent was busy): treat as released without a click
    mutating func forceRelease() -> [Out] { guard held else { return [] }; held = false; fired = true; return [.unfreeze] }
    var travel: Double { (dx * dx + dy * dy).squareRoot() }
}

// MARK: - performing actions (main thread)
enum Perform {
    static func run(_ a: GAction) {
        switch a {
        case .none, .actionsRing: break
        case .keystroke(let k, let f, _): key(k, CGEventFlags(rawValue: f))
        case .openApp(let p):
            let c = NSWorkspace.OpenConfiguration(); c.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: c)
        case .openFolder(let p): NSWorkspace.shared.open(URL(fileURLWithPath: p, isDirectory: true))
        case .missionControl: dock("com.apple.expose.awake")
        case .appExpose: dock("com.apple.expose.front.awake")
        case .showDesktop: dock("com.apple.showdesktop.awake")
        case .launchpad: dock("com.apple.launchpad.toggle")
        case .switchLanguage: nextInputSource()
        case .desktopLeft: key(123, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .desktopRight: key(124, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .media(let k): media(k)
        }
    }
    static func key(_ code: UInt16, _ flags: CGEventFlags) {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: 0x0D155EA)   // SideChord ignores our own keys
            e.post(tap: .cghidEventTap)
        }
    }
    static func media(_ k: Int32) {
        for down in [true, false] {
            let data1 = Int((k << 16) | ((down ? 0xA : 0xB) << 8))
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                                        timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
    private typealias DockFn = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void
    private static let dockFn: DockFn? = {
        let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        guard let s = dlsym(h, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(s, to: DockFn.self)
    }()
    static func dock(_ n: String) {
        if let f = dockFn { f(n as CFString, nil); return }
        Log.write("CoreDockSendNotification missing; \(n) not sent")
    }
    static func nextInputSource() {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
                      kTISPropertyInputSourceIsSelectCapable as String: true] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], list.count > 1,
              let cur = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        func sid(_ s: TISInputSource) -> String {
            guard let p = TISGetInputSourceProperty(s, kTISPropertyInputSourceID) else { return "" }
            return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
        }
        let i = list.firstIndex(where: { sid($0) == sid(cur) }) ?? -1
        TISSelectInputSource(list[(i + 1) % list.count])
    }
}

enum Log {
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        return d.appendingPathComponent("MacTweaks-gestures.log")
    }()
    static func write(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let line = "\(f.string(from: Date())) \(s)\n"
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > 2_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }
}

// MARK: - the background agent
final class GestureAgent {
    static let shared = GestureAgent()
    var cfg = GestureConfig.load()
    var rec = Recognizer()
    var onMove: ((Double, Double) -> Void)?   // mouse4 zoom/rotate (sidechord.swift)
    var tap: CFMachPort?
    private var frozen = false
    private var watchdog: Timer?
    var dryRun = false                       // test harness: record effects instead of doing them
    var recorded: [String] = []
    var testFront: String? = nil

    func start() {
        Log.write("agent start pid \(getpid())")
        CGAssociateMouseAndMouseCursorPosition(1)      // never leave a frozen pointer behind from a crash
        apply()
        DistributedNotificationCenter.default().addObserver(forName: GestureConfig.changedNote, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.cfg = GestureConfig.load(); self.apply(); Log.write("config reloaded")
        }
        waitForTrust()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.heartbeat() }
    }
    private func apply() { cfg.triggerKey = 30; rec.triggerKey = 30; rec.threshold = cfg.threshold }   // front side button sends ⌘]
    func cancel() { effects(rec.forceRelease(), rec) }   // the press turned into the side-button chord

    private func waitForTrust() {
        if AXIsProcessTrusted() { makeTap(); return }
        Log.write("waiting for Accessibility permission (System Settings > Privacy & Security > Accessibility > Mac Tweaks)")
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            if AXIsProcessTrusted() { t.invalidate(); Log.write("Accessibility granted"); self?.makeTap() }
        }
    }

    private func makeTap() {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                callback: { _, type, e, _ in GestureAgent.shared.handle(type, e) }, userInfo: nil)
        guard let tap else { Log.write("tapCreate FAILED"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.write("tap enabled=\(CGEvent.tapIsEnabled(tap: tap)) trigger key \(cfg.triggerKey)")
    }

    /// The tap callback: a few comparisons, never any UI or file work (that hops to the next run-loop turn).
    func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { Log.write("tap was disabled (\(type == .tapDisabledByTimeout ? "timeout" : "user input")), re-enabled") }
            return Unmanaged.passUnretained(e)
        case .keyDown, .keyUp:
            guard cfg.enabled else { break }
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            guard code == rec.triggerKey else { break }
            let (swallow, outs) = rec.key(code: code, down: type == .keyDown,
                                          repeat: e.getIntegerValueField(.keyboardEventAutorepeat) != 0, at: CFAbsoluteTimeGetCurrent())
            if !outs.isEmpty { let r = rec; DispatchQueue.main.async { self.effects(outs, r) } }
            return swallow ? nil : Unmanaged.passUnretained(e)
        default:
            onMove?(Double(e.getIntegerValueField(.mouseEventDeltaX)), Double(e.getIntegerValueField(.mouseEventDeltaY)))
            guard rec.held else { break }
            let outs = rec.move(dx: Double(e.getIntegerValueField(.mouseEventDeltaX)), dy: Double(e.getIntegerValueField(.mouseEventDeltaY)))
            if !outs.isEmpty { let r = rec; DispatchQueue.main.async { self.effects(outs, r) } }
        }
        return Unmanaged.passUnretained(e)
    }

    private func effects(_ outs: [Recognizer.Out], _ r: Recognizer) {
        if dryRun {
            for o in outs {
                if case .fire(let d) = o { recorded.append("fire \(d.rawValue) -> \(cfg.profile(for: testFront).gestures[d].title)") }
                else { recorded.append("\(o)") }
            }
            return
        }
        for o in outs {
            switch o {
            case .freeze:
                if cfg.freezeCursor { CGAssociateMouseAndMouseCursorPosition(0); frozen = true }
                startWatchdog()
            case .unfreeze:
                if frozen { CGAssociateMouseAndMouseCursorPosition(1); frozen = false }
                watchdog?.invalidate()
            case .fire(let d):
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                let p = cfg.profile(for: front)
                let a = p.gestures[d]
                Perform.run(a)
                Log.write("gesture \(d.rawValue) in \(front ?? "?") [\(p.name)] -> \(a.title)  held \(Int((CFAbsoluteTimeGetCurrent() - r.downAt) * 1000)) ms travel \(Int(r.travel)) px")
            }
        }
    }

    /// If the key-up is lost, never leave the pointer frozen. The HID key state is trusted only once it has been
    /// seen DOWN during this hold (swallowed keys may not update it); otherwise a hold ends after 6 s at most.
    private var sawKeyDownState = false
    private func startWatchdog() {
        watchdog?.invalidate(); sawKeyDownState = false
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.rec.held else { self.watchdog?.invalidate(); return }
            let since = CFAbsoluteTimeGetCurrent() - self.rec.downAt
            let isDown = CGEventSource.keyState(.hidSystemState, key: self.rec.triggerKey)
            if isDown { self.sawKeyDownState = true }
            if (self.sawKeyDownState && !isDown && since > 0.4) || since > 6 {
                let outs = self.rec.forceRelease(); self.effects(outs, self.rec)
                Log.write("watchdog released the gesture (key state up, \(Int(since * 1000)) ms)")
            }
        }
    }

    private func heartbeat() {
        guard let tap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true); Log.write("heartbeat: tap was off, re-enabled") }
    }

    static func runIfAsked() {
        guard CommandLine.arguments.contains("--agent") else { return }
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        signal(SIGTERM) { _ in CGAssociateMouseAndMouseCursorPosition(1); exit(0) }
        GestureAgent.shared.start()
        app.run()
        exit(0)
    }
}
