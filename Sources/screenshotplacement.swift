import AppKit
import ApplicationServices
import Carbon

/// Keeps the Cmd+Shift+5 options toolbar directly below the selected area.
/// Apple hides the toolbar while a selection is being dragged, so the session is tracked by the
/// screencaptureui process (not by the toolbar window) and the toolbar is moved once it reappears.
final class ScreenshotPlacement {
    private static let bundle = "com.apple.screencaptureui"

    private var toolbar: CGWindowID?
    private var toolbarFrame: CGRect?
    private var toolbarPID: pid_t = 0
    private var shortcut: (CGPoint, TimeInterval)?
    private var triggerPoint: CGPoint?

    private var sessionActive = false
    private var absentSince: TimeInterval = 0
    private var userHasToolbar = false
    private var selection: CGRect?
    private var placedFor: CGRect?
    private var anchor: CGRect?   // zero-size rect at where the cursor was released
    private var gliding = false

    private var buttonDown = false
    private var dragStart: CGPoint?
    private var dragLast: CGPoint?
    private var dragOnToolbar = false

    private var checkTimer: Timer?
    private var mouseTimer: Timer?
    private let placement = DispatchQueue(label: "com.uonknomew.mactweaks.screenshot")

    func start() {
        let check = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.check() }
        let mouse = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.pollMouse() }
        checkTimer = check
        mouseTimer = mouse
        RunLoop.main.add(check, forMode: .common)
        RunLoop.main.add(mouse, forMode: .common)
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func quartzMouse() -> CGPoint? {
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: top - p.y)
    }

    // MARK: mouse

    private func pollMouse() {
        guard sessionActive, let point = quartzMouse() else { buttonDown = false; return }
        let down = NSEvent.pressedMouseButtons & 1 != 0
        if down && !buttonDown {
            buttonDown = true
            dragStart = point
            dragLast = point
            dragOnToolbar = toolbarFrame.map { $0.insetBy(dx: -6, dy: -6).contains(point) } ?? false
            if dragOnToolbar { userHasToolbar = true }
        } else if down {
            dragLast = point
        } else if !down && buttonDown {
            buttonDown = false
            let start = dragStart, end = dragLast ?? point
            dragStart = nil
            dragLast = nil
            if let start, !dragOnToolbar { finishDrag(from: start, to: end) }
            dragOnToolbar = false
        }
    }

    /// A drag that begins on the existing selection or its edges moves or resizes it; any other drag draws a new one.
    private func finishDrag(from start: CGPoint, to end: CGPoint) {
        let dx = end.x - start.x, dy = end.y - start.y
        guard abs(dx) >= 3 || abs(dy) >= 3 else { return }
        // A drag that begins on the existing selection or its edges only moves/resizes it: leave the toolbar alone.
        if let old = selection, old.insetBy(dx: -14, dy: -14).contains(start) { return }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(dx), height: abs(dy))
        guard rect.width >= 24, rect.height >= 24 else { return }
        selection = rect
        anchor = CGRect(x: end.x, y: end.y, width: 0, height: 0)
        userHasToolbar = false
        mtlog("screenshot: new selection \(Int(rect.width))×\(Int(rect.height)), toolbar follows cursor")
    }

    // MARK: placement maths

    /// Toolbar origin (Quartz coordinates) directly below the selection; above it only when there is no room below.
    static func originBelow(_ rect: CGRect, toolbar size: CGSize, screens: [NSScreen]) -> CGPoint? {
        guard let top = screens.first?.frame.maxY else { return nil }
        let center = CGPoint(x: rect.midX, y: top - rect.midY)
        guard let screen = screens.first(where: { $0.frame.contains(center) }) ?? screens.first(where: { $0.frame.intersects(CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)) }) else { return nil }
        let visible = screen.visibleFrame
        let minX = visible.minX, maxX = max(visible.minX, visible.maxX - size.width)
        let screenBottom = top - screen.frame.minY     // the Dock is hidden during capture
        let screenTop = top - visible.maxY             // below the menu bar / notch band
        let gap: CGFloat = 14, edge: CGFloat = 8
        var y = rect.maxY + gap
        if y + size.height > screenBottom - edge { y = rect.minY - gap - size.height }
        if y < screenTop + edge { y = screenBottom - size.height - 22 }   // selection fills the display: tuck inside at the bottom
        return CGPoint(x: min(max((rect.midX - size.width / 2).rounded(), minX), maxX), y: y.rounded())
    }

    static func origin(for frame: CGRect, triggeredAt point: CGPoint, screens: [NSScreen]) -> CGPoint? {
        guard let top = screens.first?.frame.maxY else { return nil }
        let cocoa = CGPoint(x: point.x, y: top - point.y)
        let currentCenter = CGPoint(x: frame.midX, y: top - frame.midY)
        guard let screen = screens.first(where: { $0.frame.contains(cocoa) }) else { return nil }
        let visible = screen.visibleFrame
        let bottom = visible.minY + 22
        let target = CGPoint(x: (visible.midX - frame.width / 2).rounded(),
                             y: (top - bottom - frame.height).rounded())
        guard abs(frame.origin.x - target.x) > 2 || abs(frame.origin.y - target.y) > 2 || !screen.frame.contains(currentCenter) else { return nil }
        return target
    }

    func observeShortcut(_ event: CGEvent) {
        guard Feature.on("screenshotPlacement") else { return }
        let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        guard modifiers == [.maskCommand, .maskShift],
              event.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_5,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
        shortcut = (event.location, now())
    }

    // MARK: session tracking

    private func endSession() {
        sessionActive = false
        toolbar = nil
        toolbarFrame = nil
        selection = nil
        placedFor = nil
        anchor = nil
        userHasToolbar = false
        buttonDown = false
        dragStart = nil
    }

    private func findToolbar() -> (CGWindowID, CGRect, pid_t)? {
        guard let owner = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).first else { return nil }
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == owner.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 1499,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= 360, (45...145).contains(frame.height) else { continue }
            return (id, frame, owner.processIdentifier)
        }
        return nil
    }

    private func check() {
        guard Feature.on("screenshotPlacement") else { return }
        let t = now()
        guard let (id, frame, pid) = findToolbar() else {
            guard sessionActive else { return }
            // The toolbar vanishes while a selection is dragged; only a quiet absence ends the session.
            if buttonDown || NSEvent.pressedMouseButtons & 1 != 0 { absentSince = t; return }
            if t - absentSince > 1.5 { endSession() }
            return
        }
        absentSince = t
        toolbarPID = pid
        if gliding { return }

        if !sessionActive {
            sessionActive = true
            selection = nil
            placedFor = nil
            anchor = nil
            userHasToolbar = false
            let fromShortcut = shortcut.flatMap { t - $0.1 < 2 ? $0.0 : nil }
            triggerPoint = fromShortcut ?? CGEvent(source: nil)?.location
            shortcut = nil
            toolbar = id
            toolbarFrame = frame
            mtlog("screenshot: session started, toolbar \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))")
            if let point = triggerPoint, let target = Self.origin(for: frame, triggeredAt: point, screens: NSScreen.screens) {
                glide(to: target, size: frame.size, from: frame.origin, label: "trigger display", animated: false)
            }
            return
        }

        let isNew = id != toolbar
        toolbar = id
        toolbarFrame = frame
        guard !buttonDown, !userHasToolbar else { return }

        if let rect = selection, let spot = anchor {
            guard placedFor != rect || isNew else { return }
            guard let target = Self.originBelow(spot, toolbar: frame.size, screens: NSScreen.screens) else { return }
            placedFor = rect
            if abs(frame.origin.x - target.x) > 2 || abs(frame.origin.y - target.y) > 2 {
                glide(to: target, size: frame.size, from: frame.origin, label: "below the cursor", animated: true)
            }
        } else if isNew, let point = triggerPoint,
                  let target = Self.origin(for: frame, triggeredAt: point, screens: NSScreen.screens) {
            glide(to: target, size: frame.size, from: frame.origin, label: "trigger display", animated: false)
        }
    }

    // MARK: moving the toolbar (Accessibility)

    private func glide(to target: CGPoint, size: CGSize, from original: CGPoint, label: String, animated: Bool) {
        gliding = true
        toolbarFrame = CGRect(origin: target, size: size)
        let pid = toolbarPID
        placement.async { [weak self] in
            let moved = Self.moveWindow(pid: pid, size: size, to: target, animated: animated)
            mtlog("screenshot: toolbar \(moved ? "moved" : "NOT moved") → \(label) (\(Int(target.x)),\(Int(target.y)))")
            DispatchQueue.main.async { self?.gliding = false }
        }
    }

    /// Fast-in, slow-out glide (cubic ease-out, no overshoot), ~0.2 s.
    private static func moveWindow(pid: pid_t, size: CGSize, to target: CGPoint, animated: Bool) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        for attempt in 0..<4 {
            let windows = axAttr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            for window in windows {
                guard let rawP = axAttr(window, kAXPositionAttribute), CFGetTypeID(rawP) == AXValueGetTypeID(),
                      let rawS = axAttr(window, kAXSizeAttribute), CFGetTypeID(rawS) == AXValueGetTypeID() else { continue }
                var position = CGPoint.zero, extent = CGSize.zero
                guard AXValueGetValue(rawP as! AXValue, .cgPoint, &position),
                      AXValueGetValue(rawS as! AXValue, .cgSize, &extent),
                      abs(extent.width - size.width) < 3, abs(extent.height - size.height) < 3 else { continue }
                let steps = animated ? 14 : 1
                for i in 1...steps {
                    let t = CGFloat(i) / CGFloat(steps)
                    let eased = 1 - pow(1 - t, 3)
                    var goal = CGPoint(x: position.x + (target.x - position.x) * eased, y: position.y + (target.y - position.y) * eased)
                    if let value = AXValueCreate(.cgPoint, &goal) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
                    if animated { usleep(14_000) }
                }
                return true
            }
            if attempt < 3 { usleep(80_000) }
        }
        return false
    }
}
