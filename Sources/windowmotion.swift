import Cocoa
import ApplicationServices
import QuartzCore

// MARK: - Animated window snapping
// Rectangle Pro moves windows in one jump. Mac Tweaks takes over the shortcuts that are bound in Rectangle Pro (read live
// from its preferences, so changing a shortcut there carries over) and performs the same action itself, gliding the window
// there over ~0.28 s with a fast-in, slow-out curve (no overshoot). Other apps' windows can only be moved through
// Accessibility, so the frame is stepped about 120 times a second on a background queue; time drives the curve, so a slow
// app drops frames but still lands on time. Reduce Motion = instant. Maximize on an already maximized window restores it,
// and dragging a window Mac Tweaks placed shrinks it back to its earlier size under the pointer (Rectangle's "unsnap").
// With the feature off, the keys pass straight through to Rectangle Pro.

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum SnapAction: String, CaseIterable {
    case maximize, almostMaximize, maximizeHeight, center, restore
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, centerTwoThirds, lastTwoThirds
    case larger, smaller, nextDisplay, previousDisplay
}

/// One window being animated. All AX calls for it happen on the motion queue.
private final class Flight {
    let window: AXUIElement
    let app: AXUIElement
    let id: CGWindowID
    var start: CGRect
    var target: CGRect
    var elapsed: CFTimeInterval = 0     // virtual time: a stalled app slows the clock instead of making the window jump
    var lastTick: CFTimeInterval = 0
    var duration: CFTimeInterval
    var last: CGRect
    var sizeOnly: Bool          // unsnap during a drag: the drag owns y, we own size and x
    var cursorFraction: CGFloat = 0.5
    var enhancedWasOn = false
    var done: ((CGRect) -> Void)?
    init(window: AXUIElement, app: AXUIElement, id: CGWindowID, start: CGRect, target: CGRect, duration: CFTimeInterval, sizeOnly: Bool) {
        self.window = window; self.app = app; self.id = id; self.start = start; self.target = target
        self.duration = duration; self.last = start; self.sizeOnly = sizeOnly
    }
}

final class WindowMotion {
    static let shared = WindowMotion()
    static let key = "WindowMotionEnabled"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }
    var status = "starting"

    static let duration: CFTimeInterval = 0.28
    private let queue = DispatchQueue(label: "mactweaks.windowmotion", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var flights: [CGWindowID: Flight] = [:]          // motion queue only

    /// where each window was before Mac Tweaks placed it, and where it placed it (main thread only)
    private var memory: [CGWindowID: (restore: CGRect, placed: CGRect)] = [:]
    private var maximized: Set<CGWindowID> = []               // windows whose last action was maximize (main thread only)
    private var bindings: [UInt64: SnapAction] = [:]          // (keyCode << 32 | modifier flags) → action
    private var bindingsStamp = ""
    private var keyTap: CFMachPort?
    private var mouseTap: CFMachPort?
    private var dragChecked = false

    // MARK: start

    func start() {
        reloadBindings()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.reloadBindings() }
        installKeyTap()
        installMouseTap()
    }

    /// Rectangle Pro keeps each shortcut as { keyCode, modifierFlags } under the action's name.
    func reloadBindings() {
        guard let prefs = UserDefaults(suiteName: "com.knollsoft.Hookshot") else { return }
        var map: [UInt64: SnapAction] = [:]
        for action in SnapAction.allCases {
            guard let d = prefs.dictionary(forKey: action.rawValue),
                  let code = (d["keyCode"] as? NSNumber)?.uint64Value,
                  let flags = (d["modifierFlags"] as? NSNumber)?.uint64Value else { continue }
            map[code << 32 | (flags & Self.modMask)] = action
        }
        let stamp = map.map { "\($0.value.rawValue)=\($0.key)" }.sorted().joined(separator: ",")
        if stamp != bindingsStamp {
            bindingsStamp = stamp; bindings = map
            mtlog("window motion: shortcuts from Rectangle Pro: \(map.values.map(\.rawValue).sorted().joined(separator: ", "))")
        }
        let names = map.values.map(\.rawValue).sorted()
        status = names.isEmpty ? "no Rectangle Pro shortcuts found" : "animating " + names.joined(separator: ", ")
    }

    // shift | control | option | command, the same bits in NSEvent.ModifierFlags and CGEventFlags
    private static let modMask: UInt64 = 0x1E0000

    private func installKeyTap() {
        let mask: CGEventMask = 1 << CGEventType.keyDown.rawValue
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, ev, ctx in
            let wm = Unmanaged<WindowMotion>.fromOpaque(ctx!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                mtlog("window motion: key tap re-enabled after \(type == .tapDisabledByTimeout ? "timeout" : "user input")")
                if let t = wm.keyTap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(ev)
            }
            return wm.handleKey(ev) ? nil : Unmanaged.passUnretained(ev)
        }, userInfo: me) else { mtlog("window motion: key tapCreate failed"); status = "needs Accessibility"; return }
        keyTap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    /// true = swallowed. Kept to a dictionary lookup: the work happens on the next run-loop turn.
    private func handleKey(_ ev: CGEvent) -> Bool {
        guard enabled, !bindings.isEmpty else { return false }
        let code = UInt64(ev.getIntegerValueField(.keyboardEventKeycode))
        let flags = ev.flags.rawValue & Self.modMask
        guard let action = bindings[code << 32 | flags] else { return false }
        if ev.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
        DispatchQueue.main.async { [weak self] in self?.perform(action) }
        return true
    }

    // MARK: actions

    func perform(_ action: SnapAction) {
        guard let (window, app, pid) = focusedWindow() else { mtlog("window motion: \(action.rawValue): no focused window"); return }
        perform(action, window: window, app: app, pid: pid)
    }

    func perform(_ action: SnapAction, window: AXUIElement, app: AXUIElement, pid: pid_t) {
        guard pid != getpid() else { return }        // our own panels: AX calls would wait on our own main thread
        var id: CGWindowID = 0
        _ = _AXUIElementGetWindow(window, &id)
        if bool(window, "AXFullScreen") { return }
        if memory.count > 300 { memory.removeAll() }
        let current = (glides[id]?.target) ?? queue.sync { flights[id]?.target } ?? frame(of: window)
        guard let now = current, now.width > 0 else { return }
        // where the window really is right now (mid-flight it is between start and target)
        let live = glides[id]?.current() ?? queue.sync { flights[id]?.last } ?? now
        guard let screens = Self.axScreens(), let screen = Self.screen(for: now, in: screens) else { return }
        let area = screen.visible
        let resizable = settable(window, kAXSizeAttribute)

        var target: CGRect
        let record = memory[id]
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3 }

        switch action {
        case .restore:
            guard let r = record else { return }
            target = r.restore
        case .maximize:
            // second press restores (also when the app stopped short of the full screen, e.g. a maximum size)
            if let r = record, near(now, area) || (maximized.contains(id) && near(now, r.placed)) { target = r.restore }
            else { target = area }
        case .almostMaximize:
            target = area.insetBy(dx: area.width * 0.05, dy: area.height * 0.05)
        case .maximizeHeight:
            target = CGRect(x: now.minX, y: area.minY, width: now.width, height: area.height)
        case .center:
            target = CGRect(x: area.midX - now.width / 2, y: area.midY - now.height / 2, width: now.width, height: now.height)
        case .leftHalf, .rightHalf:
            // repeated presses cycle 1/2 → 2/3 → 1/3 like Rectangle
            let fractions: [CGFloat] = [1/2, 2/3, 1/3]
            func rect(_ f: CGFloat) -> CGRect {
                let w = (area.width * f).rounded()
                return CGRect(x: action == .leftHalf ? area.minX : area.maxX - w, y: area.minY, width: w, height: area.height)
            }
            let i = fractions.firstIndex { near(now, rect($0)) }.map { ($0 + 1) % fractions.count } ?? 0
            target = rect(fractions[i])
        case .topHalf:
            target = CGRect(x: area.minX, y: area.minY, width: area.width, height: (area.height / 2).rounded())
        case .bottomHalf:
            let h = (area.height / 2).rounded()
            target = CGRect(x: area.minX, y: area.maxY - h, width: area.width, height: h)
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let w = (area.width / 2).rounded(), h = (area.height / 2).rounded()
            let x = (action == .topLeft || action == .bottomLeft) ? area.minX : area.maxX - w
            let y = (action == .topLeft || action == .topRight) ? area.minY : area.maxY - h
            target = CGRect(x: x, y: y, width: w, height: h)
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .centerTwoThirds, .lastTwoThirds:
            let landscape = area.width >= area.height
            let len = landscape ? area.width : area.height
            let (from, size): (CGFloat, CGFloat) = {
                switch action {
                case .firstThird: return (0, 1/3)
                case .centerThird: return (1/3, 1/3)
                case .lastThird: return (2/3, 1/3)
                case .firstTwoThirds: return (0, 2/3)
                case .centerTwoThirds: return (1/6, 2/3)
                default: return (1/3, 2/3)
                }
            }()
            let a = (len * from).rounded(), l = (len * size).rounded()
            target = landscape ? CGRect(x: area.minX + a, y: area.minY, width: l, height: area.height)
                               : CGRect(x: area.minX, y: area.minY + a, width: area.width, height: l)
        case .larger, .smaller:
            let d: CGFloat = action == .larger ? 30 : -30
            var r = now.insetBy(dx: -d, dy: -d)
            r = r.intersection(area)
            if r.width < 200 || r.height < 120 { return }
            target = r
        case .nextDisplay, .previousDisplay:
            guard screens.count > 1, let i = screens.firstIndex(where: { $0.visible == area }) else { return }
            let next = screens[(i + (action == .nextDisplay ? 1 : screens.count - 1)) % screens.count].visible
            let fx = (now.minX - area.minX) / area.width, fy = (now.minY - area.minY) / area.height
            let w = min(now.width, next.width), h = min(now.height, next.height)
            target = CGRect(x: next.minX + fx * next.width, y: next.minY + fy * next.height, width: w, height: h)
            target.origin.x = min(max(target.minX, next.minX), next.maxX - w)
            target.origin.y = min(max(target.minY, next.minY), next.maxY - h)
        }
        if !resizable { target = CGRect(x: target.midX - now.width / 2, y: target.midY - now.height / 2, width: now.width, height: now.height) }
        target = target.integral

        // remember the size from before the first snap; a window the user moved since then starts a new memory
        if action == .restore || (action == .maximize && target == record?.restore) {
            memory[id] = nil
        } else if record == nil && target.size == now.size {
            // a pure move (center) changes no size: nothing to restore or unsnap later
        } else if record == nil || !near(now, record!.placed) {
            memory[id] = (restore: now, placed: target)
        } else {
            memory[id] = (restore: record!.restore, placed: target)
        }
        if action == .maximize && target == area { maximized.insert(id) } else { maximized.remove(id) }
        let isMemoryStep = memory[id] != nil
        glide(window: window, app: app, pid: pid, id: id, from: live, to: target) { [weak self] landed in
            DispatchQueue.main.async {
                guard let self, isMemoryStep, var m = self.memory[id] else { return }
                m.placed = landed; self.memory[id] = m
            }
        }
        mtlog("window motion: \(action.rawValue) pid \(pid) window \(id) \(Self.str(now)) → \(Self.str(target))")
    }

    // MARK: unsnap on drag

    private func installMouseTap() {
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, ev, ctx in
            let wm = Unmanaged<WindowMotion>.fromOpaque(ctx!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = wm.mouseTap { CGEvent.tapEnable(tap: t, enable: true) }; return Unmanaged.passUnretained(ev) }
            if type == .leftMouseDown { wm.dragChecked = false }
            else if type == .leftMouseDragged, !wm.dragChecked, !wm.memory.isEmpty, wm.enabled {
                wm.dragChecked = true
                let p = ev.location
                // let the drag move the window a little first, then look
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wm.checkUnsnap(cursor: p) }
            }
            return Unmanaged.passUnretained(ev)
        }, userInfo: me) else { mtlog("window motion: mouse tapCreate failed"); return }
        mouseTap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    private func checkUnsnap(cursor: CGPoint) {
        guard NSEvent.pressedMouseButtons & 1 == 1, let (window, app, pid) = focusedWindow(), pid != getpid() else { return }
        var id: CGWindowID = 0
        _ = _AXUIElementGetWindow(window, &id)
        guard let m = memory[id], let now = frame(of: window), queue.sync(execute: { flights[id] }) == nil else { return }
        let sameSize = abs(now.width - m.placed.width) < 3 && abs(now.height - m.placed.height) < 3
        guard abs(m.restore.width - now.width) >= 3 || abs(m.restore.height - now.height) >= 3 else { memory[id] = nil; return }
        let moved = abs(now.minX - m.placed.minX) >= 2 || abs(now.minY - m.placed.minY) >= 2
        guard sameSize, moved, now.contains(cursor) else { return }
        memory[id] = nil
        let target = CGRect(x: now.minX, y: now.minY, width: m.restore.width, height: m.restore.height)
        let fraction = max(0, min(1, (cursor.x - now.minX) / now.width))
        mtlog("window motion: unsnap window \(id) → \(Int(target.width))×\(Int(target.height))")
        animate(window: window, app: app, id: id, from: now, to: target, sizeOnly: true, cursorFraction: fraction, done: nil)
    }

    // MARK: animation

    private func animate(window: AXUIElement, app: AXUIElement, id: CGWindowID, from: CGRect, to: CGRect, sizeOnly: Bool, cursorFraction: CGFloat = 0.5, done: ((CGRect) -> Void)?) {
        AXUIElementSetMessagingTimeout(window, 0.25)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        queue.async { [self] in
            let f: Flight
            if let existing = flights[id] {
                // a new action mid-flight: continue from where the window is now, keep the curve's speed feel by restarting it
                f = existing
                f.start = existing.last; f.target = to; f.elapsed = 0; f.lastTick = 0; f.sizeOnly = sizeOnly; f.done = done
            } else {
                f = Flight(window: window, app: app, id: id, start: from, target: to, duration: Self.duration, sizeOnly: sizeOnly)
                f.done = done
                // Chrome/Electron animate and slow every resize while an assistive app is "enhanced"; switch it off for the flight
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &v) == .success, (v as? Bool) == true {
                    f.enhancedWasOn = true
                    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
                }
                flights[id] = f
            }
            f.cursorFraction = cursorFraction
            if sizeOnly { f.duration = 0.18 }            // unsnap happens under a drag: keep it short
            if reduce { f.duration = 0 }
            startTimerIfNeeded()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 120), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    /// fast in, slow out: exponential ease that reaches 99 % at three quarters of the time; no overshoot
    static func ease(_ t: Double) -> Double {
        guard t < 1 else { return 1 }
        let k = 6.0
        return (1 - exp(-k * t)) / (1 - exp(-k))
    }

    private func tick() {
        let now = CACurrentMediaTime()
        for (id, f) in flights {
            // never step more than one 60 Hz frame of the curve at once; the first tick counts as one frame
            f.elapsed += f.lastTick == 0 ? 1.0 / 120 : min(now - f.lastTick, 1.0 / 60)
            f.lastTick = now
            let t = f.duration <= 0 ? 1 : min(1, f.elapsed / f.duration)
            let p = CGFloat(Self.ease(t))
            var r = CGRect(x: f.start.minX + (f.target.minX - f.start.minX) * p,
                           y: f.start.minY + (f.target.minY - f.start.minY) * p,
                           width: f.start.width + (f.target.width - f.start.width) * p,
                           height: f.start.height + (f.target.height - f.start.height) * p)
            r = CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
            if t >= 1 {
                land(f)
                flights[id] = nil
                continue
            }
            if r == f.last { continue }
            if f.sizeOnly {
                let pos = frame(of: f.window)?.origin ?? f.last.origin           // the drag owns where the window is
                let cursorX = CGEvent(source: nil)?.location.x ?? (pos.x + f.last.width * f.cursorFraction)
                let x = (cursorX - f.cursorFraction * r.width).rounded()
                setSize(f.window, r.size)
                setPosition(f.window, CGPoint(x: x, y: pos.y))
                f.last = CGRect(x: x, y: pos.y, width: r.width, height: r.height)
                continue
            }
            let moving = r.origin != f.last.origin, sizing = r.size != f.last.size
            if r.width > f.last.width || r.height > f.last.height {      // growing: move first; shrinking: size first
                if moving { setPosition(f.window, r.origin) }
                if sizing { setSize(f.window, r.size) }
            } else {
                if sizing { setSize(f.window, r.size) }
                if moving { setPosition(f.window, r.origin) }
            }
            f.last = r
        }
        if flights.isEmpty { timer?.cancel(); timer = nil }
    }

    /// last step the way Rectangle does it (size, position, size again), so screen-edge clamping can't leave it off target
    private func land(_ f: Flight) {
        if f.sizeOnly {
            setSize(f.window, f.target.size)
            if let pos = frame(of: f.window)?.origin {
                let cursorX = CGEvent(source: nil)?.location.x ?? (pos.x + f.last.width * f.cursorFraction)
                setPosition(f.window, CGPoint(x: (cursorX - f.cursorFraction * f.target.width).rounded(), y: pos.y))
            }
        } else {
            setSize(f.window, f.target.size)
            setPosition(f.window, f.target.origin)
            setSize(f.window, f.target.size)
            for _ in 0..<8 {
                guard let r = frame(of: f.window), abs(r.width - f.target.width) >= 3 || abs(r.height - f.target.height) >= 3 ||
                      abs(r.minX - f.target.minX) >= 3 || abs(r.minY - f.target.minY) >= 3 else { break }
                usleep(25_000)
                setPosition(f.window, f.target.origin); setSize(f.window, f.target.size); setPosition(f.window, f.target.origin)
            }
            if let r = frame(of: f.window), !SnapFit.same(r.size, f.target.size),
               let area = Self.axScreens().flatMap({ Self.screen(for: f.target, in: $0)?.visible }) {
                setPosition(f.window, SnapFit.placed(r.size, in: f.target, area: area).origin)
            }
        }
        if f.enhancedWasOn { AXUIElementSetAttributeValue(f.app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        let landed = frame(of: f.window) ?? f.target
        f.done?(landed)
    }

    // MARK: snapshot glide
    // Stepping another app's window through Accessibility makes it re-lay itself out every frame, which jitters in most apps.
    // Instead: a picture of the window glides on a Core Animation layer over a frozen picture of what is behind it, while the
    // real window is moved once underneath. When it has landed, the cover fades and the real window is already there.
    // (Same trick as the ⌘Tab pop-out; needs Screen Recording, which Mac Tweaks has. Without it, the AX stepping is used.)

    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowImage: WindowImageFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: WindowImageFn.self)
    }()
    private typealias ArrayImageFn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    private static let arrayImage: ArrayImageFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImageFromArray") else { return nil }
        return unsafeBitCast(f, to: ArrayImageFn.self)
    }()
    static var timing = false
    static let glideDuration: CFTimeInterval = 0.3
    private static let curve = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)   // fast in, long soft settle, no overshoot

    final class Glide {
        let token = UUID()
        var target: CGRect
        var panels: [(panel: NSPanel, screen: CGRect, front: CALayer)] = []
        var launched: CFTimeInterval?       // when the picture started moving
        var aim: CGRect                     // where it is heading (AX coordinates)
        init(target: CGRect, from: CGRect) { self.target = target; aim = from }
        /// send the picture from wherever it is now towards `r`
        func move(to r: CGRect) {
            guard launched == nil || r != aim else { return }
            aim = r; target = r
            if launched == nil { launched = CACurrentMediaTime() }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for p in panels {
                let l = p.front, was = l.presentation() ?? l
                let origin = CGPoint(x: r.minX - p.screen.minX, y: (top - r.maxY) - p.screen.minY)
                let bounds = CGRect(origin: .zero, size: r.size)
                let path = WindowMotion.shadow(r.size)
                for (key, from, to) in [("position", NSValue(point: was.position) as Any, NSValue(point: origin) as Any),
                                        ("bounds", NSValue(rect: was.bounds), NSValue(rect: bounds)),
                                        ("shadowPath", was.shadowPath ?? path, path)] {
                    let anim = CABasicAnimation(keyPath: key)
                    anim.fromValue = from; anim.toValue = to
                    anim.duration = WindowMotion.glideDuration; anim.timingFunction = WindowMotion.curve
                    l.add(anim, forKey: key)
                }
                l.position = origin; l.bounds = bounds; l.shadowPath = path
            }
            CATransaction.commit()
            CATransaction.flush()
        }
        /// where the picture is on screen right now (AX coordinates)
        func current() -> CGRect? {
            guard let p = panels.first, let l = p.front.presentation() ?? Optional(p.front) else { return nil }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let f = l.frame
            return CGRect(x: f.minX + p.screen.minX, y: top - (f.minY + p.screen.minY) - f.height, width: f.width, height: f.height)
        }
        func close() { for p in panels { p.panel.orderOut(nil); WindowMotion.shared.pool.append(p.panel) }; panels = [] }
    }
    private var glides: [CGWindowID: Glide] = [:]      // main thread only
    private var limits: [CGWindowID: CGSize] = [:]     // largest size a window has accepted, once it refused more (motion queue)
    private static func shadow(_ size: CGSize) -> CGPath { CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 14, cornerHeight: 14, transform: nil) }
    fileprivate var pool: [NSPanel] = []
    private var captureOK = (checked: -100.0, ok: false)
    /// Screen Recording permission; the check costs ~20 ms, so it is cached for a minute
    private func canCapture() -> Bool {
        let now = CACurrentMediaTime()
        if now - captureOK.checked > 60 { captureOK = (now, CGPreflightScreenCaptureAccess()) }
        return captureOK.ok
    }                // cover windows kept for reuse (creating them is slow)

    private func takePanel(old: Glide?) -> NSPanel {
        if let p = pool.popLast() { return p }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.ignoresMouseEvents = true
        panel.level = .popUpMenu; panel.isReleasedWhenClosed = false; panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10)); root.wantsLayer = true
        root.layer?.masksToBounds = true
        panel.contentView = root
        return panel
    }

    /// Called from the ⌘Tab switcher (any thread) when a click carries a window to another display.
    func glideFromSwitcher(window: AXUIElement, pid: pid_t, to target: CGRect) {
        DispatchQueue.main.async { [self] in
            var id: CGWindowID = 0
            _ = _AXUIElementGetWindow(window, &id)
            let app = AXUIElementCreateApplication(pid)
            guard let now = frame(of: window) else { return }
            glide(window: window, app: app, pid: pid, id: id, from: glides[id]?.current() ?? now, to: target.integral, done: nil)
            mtlog("window motion: switcher move window \(id) \(Self.str(now)) → \(Self.str(target))")
        }
    }

    private func glide(window: AXUIElement, app: AXUIElement, pid: pid_t, id: CGWindowID, from: CGRect, to: CGRect, done: ((CGRect) -> Void)?) {
        AXUIElementSetMessagingTimeout(window, 0.4)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let T0 = CACurrentMediaTime(); func T(_ n: String) { if Self.timing { mtlog(String(format: "glide timing %@ %.1f ms", n, (CACurrentMediaTime() - T0) * 1000)) } }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let busy = queue.sync(execute: { flights[id] }) != nil
        guard !reduce, id != 0, let capture = Self.windowImage, canCapture(), from.width >= 40, from.height >= 40, !busy else {
            animate(window: window, app: app, id: id, from: from, to: to, sizeOnly: false, done: done)
            return
        }
        T("guard"); let realNow = frame(of: window) ?? from; T("ax frame")
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func cocoa(_ q: CGRect) -> CGRect { CGRect(x: q.minX, y: top - q.maxY, width: q.width, height: q.height) }
        func quartz(_ c: CGRect) -> CGRect { CGRect(x: c.minX, y: top - c.maxY, width: c.width, height: c.height) }
        let path = from.union(to).union(realNow)
        let cover = cocoa(path.insetBy(dx: -70, dy: -70))                               // room for the shadow
        // one cover per display the window passes over, only as big as needed there
        let regions = NSScreen.screens.filter { $0.frame.intersects(cocoa(path)) }.map { $0.frame.intersection(cover).integral }
        // what sits above the window (menu bar, Dock, floating windows, windows on other displays) is drawn over the glide
        let me = getpid()
        let above = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] ?? []).filter {
            ($0[kCGWindowOwnerPID as String] as? pid_t) != me && (($0[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01 &&
            { guard let b = $0[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
              return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).intersects(quartz(cover)) }($0)
        }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        var aboveIDs: [UnsafeRawPointer?] = above.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let aboveArray = above.isEmpty ? nil : CFArrayCreate(nil, &aboveIDs, aboveIDs.count, nil)
        // the window alone (no shadow), everything below it and everything above it, per display
        let n = regions.count
        var shots = [CGImage?](repeating: nil, count: 1 + 2 * n)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 1 + 2 * n) { i in
            var img: CGImage?
            if i == 0 { img = capture(.null, 8, id, 1 | 8)?.takeRetainedValue() }
            else if i <= n { img = capture(quartz(regions[i - 1]), 4, id, 8)?.takeRetainedValue() }
            else if let aboveArray { img = Self.arrayImage?(quartz(regions[i - 1 - n]), aboveArray, 8)?.takeRetainedValue() }
            lock.lock(); shots[i] = img; lock.unlock()
        }
        T("captured")
        guard let front = shots[0], shots[0...n].allSatisfy({ $0 != nil }) else {
            animate(window: window, app: app, id: id, from: from, to: to, sizeOnly: false, done: done)
            return
        }
        let parts = regions.enumerated().map { (region: $0.element, back: shots[$0.offset + 1]!, over: shots[$0.offset + 1 + n]) }
        let old = glides[id]
        let g = Glide(target: to, from: from)
        let area = Self.axScreens().flatMap { Self.screen(for: to, in: $0)?.visible } ?? to
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in parts {
            let rf = part.region
            func local(_ q: CGRect) -> CGRect { CGRect(x: q.minX - rf.minX, y: (top - q.maxY) - rf.minY, width: q.width, height: q.height) }
            let panel = takePanel(old: old)
            panel.setFrame(rf, display: false)
            let root = panel.contentView!.layer!
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            root.removeAllAnimations(); root.opacity = 1
            let backLayer = CALayer(); backLayer.frame = CGRect(origin: .zero, size: rf.size); backLayer.contents = part.back
            let frontLayer = CALayer(); frontLayer.contents = front; frontLayer.contentsGravity = .resize
            frontLayer.anchorPoint = .zero
            frontLayer.shadowColor = NSColor.black.cgColor; frontLayer.shadowOpacity = 0.3
            frontLayer.shadowRadius = 20; frontLayer.shadowOffset = CGSize(width: 0, height: -10)
            // the picture stays on the window until the app has said what size it can really take
            let a = local(from)
            frontLayer.position = a.origin; frontLayer.bounds = CGRect(origin: .zero, size: a.size); frontLayer.shadowPath = Self.shadow(a.size)
            root.addSublayer(backLayer); root.addSublayer(frontLayer)
            if let over = part.over {
                let overLayer = CALayer(); overLayer.frame = backLayer.frame; overLayer.contents = over
                root.addSublayer(overLayer)
            }
            panel.orderFrontRegardless()
            g.panels.append((panel, rf, frontLayer))
        }
        T("panels")
        CATransaction.commit()
        CATransaction.flush()
        T("flushed")
        glides[id] = g
        old?.close()                                                    // the new cover is already up, so no gap
        let token = g.token
        func launch(_ r: CGRect) {
            DispatchQueue.main.async { [self] in
                if let g = glides[id], g.token == token { g.move(to: r) }
            }
        }
        // a busy app can sit on the AX calls: don't leave the picture waiting for it
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [self] in
            if let g = glides[id], g.token == token, g.launched == nil { g.move(to: to) }
        }
        // move the real window once, underneath the cover (one frame later, so the cover is surely on screen)
        queue.asyncAfter(deadline: .now() + 0.017) { [self] in
            var enhanced = false
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &v) == .success, (v as? Bool) == true {
                enhanced = true
                AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            }
            setSize(window, to.size); setPosition(window, to.origin); setSize(window, to.size)
            if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
            // Read back what the app did, glide the picture there, and once it has redrawn blend the picture into the
            // real thing, so the moment the cover goes it already matches.
            func check(_ n: Int) {
                let landed = frame(of: window) ?? to
                let (goal, final) = SnapFit.judge(now: landed, before: realNow, to: to, area: area, limit: limits[id], tries: n)
                launch(goal)
                if !final {
                    // some apps (Electron: Spotify, Discord…) drop a resize while they are busy: insist until it sticks
                    if n % 2 == 1 { setPosition(window, to.origin); setSize(window, to.size); setPosition(window, to.origin) }
                    queue.asyncAfter(deadline: .now() + 0.025) { check(n + 1) }; return
                }
                if !SnapFit.same(goal.size, to.size) {
                    setPosition(window, goal.origin)
                    if limits.count > 300 { limits.removeAll() }
                    var l = limits[id] ?? SnapFit.unlimited
                    if goal.width < to.width - 3 { l.width = goal.width }
                    if goal.height < to.height - 3 { l.height = goal.height }
                    limits[id] = l
                    mtlog("window motion: window \(id) only takes \(Int(goal.width))×\(Int(goal.height)), placed at \(Self.str(goal))")
                } else if !SnapFit.same(landed, to) {
                    mtlog("window motion: window \(id) stayed at \(Self.str(landed)), wanted \(Self.str(to))")
                }
                queue.asyncAfter(deadline: .now() + 0.025) { [self] in            // a frame for the app to draw
                    let there = frame(of: window).map { SnapFit.same($0, goal) } ?? false
                    let fresh = there ? Self.windowImage?(.null, 8, id, 1 | 8)?.takeRetainedValue() : nil
                    DispatchQueue.main.async { [self] in
                        guard let g = glides[id], g.token == token else { return }
                        let now = CACurrentMediaTime()
                        var revealAt = (g.launched ?? now) + Self.glideDuration * 0.95
                        if let fresh {
                            let xf = 0.06                                     // quick: a slow blend reads as a double exposure
                            for p in g.panels {
                                let anim = CABasicAnimation(keyPath: "contents")
                                anim.fromValue = p.front.contents; anim.toValue = fresh
                                anim.duration = xf; anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                                p.front.contents = fresh
                                p.front.add(anim, forKey: "blend")
                            }
                            revealAt = max(revealAt, now + xf)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, revealAt - now)) { [self] in
                            guard let g = glides[id], g.token == token else { return }
                            reveal(g, id: id)
                            done?(frame(of: window) ?? goal)
                        }
                    }
                }
            }
            check(0)
        }
    }

    /// fade the cover away; the real window is already in place under it
    private func reveal(_ g: Glide, id: CGWindowID) {
        let fade = 0.07
        for p in g.panels {
            guard let root = p.panel.contentView?.layer else { continue }
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1; anim.toValue = 0; anim.duration = fade
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            root.opacity = 0
            root.add(anim, forKey: "reveal")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.02) { [self] in
            g.close()
            if glides[id]?.token == g.token { glides[id] = nil }
        }
    }

    // MARK: AX helpers

    private func focusedWindow() -> (AXUIElement, AXUIElement, pid_t)? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success, let w = v, CFGetTypeID(w) == AXUIElementGetTypeID() {
            return ((w as! AXUIElement), app, front.processIdentifier)
        }
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &v) == .success, let w = v, CFGetTypeID(w) == AXUIElementGetTypeID() {
            return ((w as! AXUIElement), app, front.processIdentifier)
        }
        return nil
    }

    func frame(of w: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    private func setPosition(_ w: AXUIElement, _ p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
    }

    private func setSize(_ w: AXUIElement, _ s: CGSize) {
        var s = s
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
    }

    private func settable(_ w: AXUIElement, _ attr: String) -> Bool {
        var ok: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(w, attr as CFString, &ok) == .success && ok.boolValue
    }

    private func bool(_ w: AXUIElement, _ attr: String) -> Bool {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(w, attr as CFString, &v) == .success && (v as? Bool) == true
    }

    /// screens in AX coordinates (origin top-left of the primary display, y down)
    struct AXScreen { let frame: CGRect; let visible: CGRect }
    static func axScreens() -> [AXScreen]? {
        guard let primary = NSScreen.screens.first?.frame else { return nil }
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: primary.maxY - r.maxY, width: r.width, height: r.height) }
        return NSScreen.screens.map { AXScreen(frame: flip($0.frame), visible: flip($0.visibleFrame)) }
    }

    static func screen(for r: CGRect, in screens: [AXScreen]) -> AXScreen? {
        let centre = CGPoint(x: r.midX, y: r.midY)
        if let s = screens.first(where: { $0.frame.contains(centre) }) { return s }
        return screens.max { a, b in
            let ia = a.frame.intersection(r), ib = b.frame.intersection(r)
            return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }
    }

    static func str(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }

    // MARK: test hooks (harness only)
    func debugGlide(_ id: CGWindowID) -> Glide? { glides[id] }
    func testAnimate(window: AXUIElement, app: AXUIElement, to: CGRect, done: @escaping (CGRect) -> Void) {
        var id: CGWindowID = 0
        _ = _AXUIElementGetWindow(window, &id)
        guard let now = frame(of: window) else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        glide(window: window, app: app, pid: pid, id: id, from: now, to: to, done: done)
    }
}
