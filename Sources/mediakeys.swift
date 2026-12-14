import AppKit
import ApplicationServices

/// F8 / play-pause acts on the window under the cursor, not on whatever macOS thinks is "now playing".
/// Spotify and Music are driven directly; any other app is searched (through Accessibility) for its Play / Pause
/// button, which covers video players and web pages such as YouTube. If nothing is found the key goes through as usual.
final class MediaKeyRouter {
    private var tap: CFMachPort?
    private let work = DispatchQueue(label: "com.uonknomew.mactweaks.mediakeys")
    private static let systemDefined = CGEventType(rawValue: 14)!
    private var swallowedUp = false

    func start() {
        let mask = CGEventMask(1) << CGEventMask(MediaKeyRouter.systemDefined.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let router = Unmanaged<MediaKeyRouter>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = router.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return router.handle(event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            mtlog("media keys: tap unavailable")
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        mtlog("media keys: play/pause follows the cursor")
        // Ask for permission to drive Spotify / Music up front, so the prompt appears once, here, not mid-keypress.
        // Off the main thread: the check blocks until you answer the system prompt, and on main that froze
        // every other tweak (Dock edges, ⌘Tab, ⌘Space) while the prompt sat unanswered.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [weak self] in
            for bundle in ["com.spotify.client", "com.apple.Music"] where !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty {
                self?.canScript(bundle, ask: true)
            }
        }
    }

    private func handle(_ event: CGEvent) -> Bool {
        guard Feature.on("mediaKeys") else { return false }
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let flags = ns.data1 & 0x0000FFFF
        guard code == 16 else { return false }                       // NX_KEYTYPE_PLAY
        let down = ((flags & 0xFF00) >> 8) == 0xA
        if !down { defer { swallowedUp = false }; return swallowedUp }
        if flags & 0x1 != 0 { return false }                          // key repeat
        let point = event.location
        guard let (pid, bundle) = windowOwner(at: point) else { return false }
        let handled = toggle(pid: pid, bundle: bundle, at: point)
        mtlog("media keys: \(bundle) under the cursor → \(handled ? "toggled" : "no player found, key passed through")")
        swallowedUp = handled
        return handled
    }

    private func windowOwner(at point: CGPoint) -> (pid_t, String)? {
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point),
                  let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
            if bundle == "com.apple.dock" || bundle == "com.apple.WindowManager" { continue }
            return (pid, bundle)
        }
        return nil
    }

    private func toggle(pid: pid_t, bundle: String, at point: CGPoint) -> Bool {
        switch bundle {
        // Spotify/Music: press the player's own button first (needs no Automation permission); scripting is the fallback.
        case "com.spotify.client":
            if canScript(bundle, ask: false) { return script("tell application \"Spotify\" to playpause") }
            return pressPlayButton(pid: pid, at: point) || postPlayPause(to: pid)
        case "com.apple.Music":
            if canScript(bundle, ask: false) { return script("tell application \"Music\" to playpause") }
            return pressPlayButton(pid: pid, at: point) || postPlayPause(to: pid)
        default: return pressPlayButton(pid: pid, at: point)
        }
    }

    /// Whether Mac Tweaks may send Apple events to the app; with `ask` it raises the system's permission prompt.
    @discardableResult
    func canScript(_ bundle: String, ask: Bool) -> Bool {
        var address = AEAddressDesc()
        let id = Array(bundle.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), id, id.count, &address) == noErr else { return false }
        defer { AEDisposeDesc(&address) }
        let status = AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        if ask { mtlog("media keys: automation permission for \(bundle) → \(status)") }
        return status == noErr
    }

    /// The play/pause media key, posted straight to one app instead of to whatever is "now playing".
    private func postPlayPause(to pid: pid_t) -> Bool {
        for down in [true, false] {
            let flags = down ? 0xA00 : 0xB00
            let data1 = (16 << 16) | flags
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?.cgEvent?.postToPid(pid)
        }
        return true
    }

    private func script(_ source: String) -> Bool {
        work.async { var error: NSDictionary?; NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { mtlog("media keys: AppleScript failed \(error)") } }
        return true
    }

    /// Breadth-first search of the window under the cursor for a button named Play/Pause (YouTube: "Play (k)").
    private func pressPlayButton(pid: pid_t, at point: CGPoint) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        // Chromium/CEF apps (Spotify) only expose their tree once asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var root = hit else { return false }
        // Climb to the window (or the web area) so the player's controls are inside the searched tree.
        for _ in 0..<40 {
            let role = axAttr(root, "AXRole") as? String
            if role == "AXWebArea" || role == "AXWindow" { break }
            guard let parent = axAttr(root, "AXParent") else { break }
            root = parent as! AXUIElement
        }
        let deadline = Date().addingTimeInterval(0.35)
        var queue: [AXUIElement] = [root]
        var seen = 0
        while !queue.isEmpty, seen < 2500, Date() < deadline {
            let element = queue.removeFirst(); seen += 1
            if (axAttr(element, "AXRole") as? String) == "AXButton" {
                let label = [axAttr(element, "AXTitle"), axAttr(element, "AXDescription"), axAttr(element, "AXHelp")]
                    .compactMap { $0 as? String }.joined(separator: " ")
                if label.range(of: #"^\s*(play|pause)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                    || label.range(of: #"\b(play|pause) \(k\)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                    return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
                }
            }
            if let children = axAttr(element, "AXChildren") as? [AXUIElement] { queue.append(contentsOf: children) }
        }
        return false
    }
}
