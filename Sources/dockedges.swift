import AppKit
import Darwin

enum DockEdge: UInt32, CaseIterable {
    case bottom = 2
    case left = 3
    case right = 4

    var title: String {
        switch self {
        case .bottom: return "Bottom"
        case .left: return "Left"
        case .right: return "Right"
        }
    }

    static func preferred(isBuiltIn: Bool, configured: DockEdge?, frame: CGRect,
                          displayCount: Int, lowestLandscapeMidY: CGFloat?) -> DockEdge {
        if isBuiltIn { return .bottom }
        if let configured { return configured }
        if frame.width < frame.height && displayCount > 1 { return .left }
        if let lowestLandscapeMidY, frame.midY > lowestLandscapeMidY + 80 { return .right }
        return .bottom
    }

    func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        switch self {
        case .bottom: return point.y - frame.minY
        case .left: return point.x - frame.minX
        case .right: return frame.maxX - point.x
        }
    }

    func pointBeyond(_ point: CGPoint, frame: CGRect) -> CGPoint {
        switch self {
        case .bottom: return CGPoint(x: point.x, y: frame.minY - 2)
        case .left: return CGPoint(x: frame.minX - 2, y: point.y)
        case .right: return CGPoint(x: frame.maxX + 2, y: point.y)
        }
    }
}

private struct DockOrientationBridge {
    typealias Read = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Void
    typealias Write = @convention(c) (UInt32, UInt32) -> Void
    typealias AutoHide = @convention(c) () -> UInt8
    typealias SetAutoHide = @convention(c) (UInt8) -> Void

    let read: Read
    let write: Write
    let autoHide: AutoHide
    let setAutoHide: SetAutoHide

    init?() {
        let library = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices", RTLD_LAZY)
        guard let library, let read = dlsym(library, "CoreDockGetOrientationAndPinning"),
              let write = dlsym(library, "CoreDockSetOrientationAndPinning"),
              let autoHide = dlsym(library, "CoreDockGetAutoHideEnabled"),
              let setAutoHide = dlsym(library, "CoreDockSetAutoHideEnabled") else { return nil }
        self.read = unsafeBitCast(read, to: Read.self)
        self.write = unsafeBitCast(write, to: Write.self)
        self.autoHide = unsafeBitCast(autoHide, to: AutoHide.self)
        self.setAutoHide = unsafeBitCast(setAutoHide, to: SetAutoHide.self)
    }

    var orientation: UInt32 {
        var edge: UInt32 = 0
        var pinning: UInt32 = 0
        read(&edge, &pinning)
        return edge
    }
}

final class NativeDockEdges: NSObject, NSMenuDelegate {
    private struct Assignment {
        let identifier: String
        let displayID: CGDirectDisplayID
        let name: String
        let frame: CGRect
        let isBuiltIn: Bool
        let edge: DockEdge
    }

    private static let configurationKey = "PerDisplayDockEdges"
    private let bridge = DockOrientationBridge()
    private let placement = DockPlacement(log: mtlog)
    private let defaults = UserDefaults.standard
    private let enabledKey = "PerDisplayDockEdgesEnabled"
    private var timer: Timer?
    private var baseline: UInt32?
    private var mostRecentWrite: UInt32?
    private var assignments: [Assignment] = []
    private var armedDisplay: String?
    private var lastPointer: CGPoint?
    private var lastDisplay: String?
    private var pendingDisplay: Assignment?
    private var pendingSince: Date?
    private var lastDismiss = Date.distantPast
    private var tick = 0
    /// The push on a side edge that was already answered, and when the pointer got there.
    private var pushedDisplay: String?
    private var pushSince: Date?
    /// The display the Dock was opened on by request, until it is closed again.
    private var opened: (display: Assignment, at: Date, awaySince: Date?)?

    /// The Dock side assigned to a display (same rules as the pointer tracking), for UI that should come out of it.
    static func edge(for screen: NSScreen) -> DockEdge {
        let screens = NSScreen.screens
        let overrides = UserDefaults.standard.dictionary(forKey: configurationKey) ?? [:]
        return assignment(for: screen, displayCount: screens.count, lowestLandscapeMidY: lowestLandscapeMidY(in: screens),
                          overrides: overrides)?.edge ?? .bottom
    }

    private static func lowestLandscapeMidY(in screens: [NSScreen]) -> CGFloat? {
        screens.filter { $0.frame.width >= $0.frame.height }.map { $0.frame.midY }.min()
    }

    private static func assignment(for screen: NSScreen, displayCount: Int, lowestLandscapeMidY: CGFloat?,
                                   overrides: [String: Any]) -> Assignment? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let displayID = number.uint32Value
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        let identifier = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "display-\(displayID)"
        let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
        let configured = (overrides[identifier] as? NSNumber).flatMap { DockEdge(rawValue: $0.uint32Value) }
        let edge = DockEdge.preferred(isBuiltIn: isBuiltIn, configured: configured, frame: screen.frame,
                                     displayCount: displayCount, lowestLandscapeMidY: lowestLandscapeMidY)
        return Assignment(identifier: identifier, displayID: displayID, name: screen.localizedName, frame: screen.frame, isBuiltIn: isBuiltIn, edge: edge)
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screensChanged),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screensChanged()
        placement.moved = { [weak self] in
            guard let self, let display = self.assignments.first(where: { $0.identifier == self.lastDisplay }) else { return }
            self.opened = (display, Date(), nil)
        }
        if defaults.object(forKey: enabledKey) as? Bool ?? true { beginTracking() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        placement.stop()
        if opened != nil, dockIsShowing() { tuckAway() }
        opened = nil
        if let bridge, let baseline, baseline != 0, bridge.orientation == mostRecentWrite {
            bridge.write(baseline, 0)
        }
        resetTracking()
        baseline = nil
        mostRecentWrite = nil
    }

    private func beginTracking() {
        guard let bridge, timer == nil else { return }
        baseline = bridge.orientation
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.assignments.count > 1 {
                self.trackPointer(to: NSEvent.mouseLocation)
                self.checkPush()
                if self.opened != nil, self.tick % 6 == 0 { self.checkOpened() }
            } else if self.tick % 60 == 0, self.pendingDisplay == nil,
                      let display = self.assignments.first, display.isBuiltIn {
                // A disconnect can leave the Dock on the last external edge without any mouse movement.
                self.pendingDisplay = display
                self.flushPendingEdge(reason: "MacBook display only")
            }
            self.tick += 1
            if self.pendingDisplay != nil, self.tick % 6 == 0 { self.flushPendingEdge(reason: "Dock hidden again") }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private var layout: [CGRect] = []

    /// Our own side changes post this too. Only a real layout change may reset the tracking, otherwise a side still
    /// waiting for the Dock to hide is forgotten.
    @objc private func screenParametersChanged() {
        if NSScreen.screens.map(\.frame) != layout { screensChanged() }
    }

    @objc private func screensChanged() {
        let screens = NSScreen.screens
        layout = screens.map(\.frame)
        let lowestMidY = Self.lowestLandscapeMidY(in: screens)
        let overrides = defaults.dictionary(forKey: Self.configurationKey) ?? [:]
        assignments = screens.compactMap {
            Self.assignment(for: $0, displayCount: screens.count, lowestLandscapeMidY: lowestMidY, overrides: overrides)
        }
        resetTracking()
    }

    private func resetTracking() {
        armedDisplay = nil
        lastPointer = nil
        lastDisplay = nil
        pendingDisplay = nil
        pendingSince = nil
        pushedDisplay = nil
        pushSince = nil
        tick = 0
    }

    private func trackPointer(to point: CGPoint) {
        guard lastPointer != point else { return }
        lastPointer = point
        guard let bridge,
              let display = assignments.first(where: { $0.frame.contains(point) }) else {
            armedDisplay = nil
            return
        }
        // On entering another display, switch to its edge right away so a corner touch never reveals the old edge.
        // Never while the Dock is showing something (revealed Dock, an open folder/stack): changing its side then
        // re-lays it out mid-popup and it glitches. Wait until it is hidden again, then apply.
        if lastDisplay != display.identifier {
            lastDisplay = display.identifier
            pendingDisplay = display
            pendingSince = nil
            pressedFor = nil
            flushPendingEdge(reason: "entered \(display.name)")
        }
        // Set the side just before the pointer reaches it so Dock can handle its own edge reveal.
        guard display.edge.distance(from: point, to: display.frame) <= 8,
              !assignments.contains(where: { $0.frame.contains(display.edge.pointBeyond(point, frame: display.frame)) }) else {
            armedDisplay = nil
            return
        }
        guard armedDisplay != display.identifier, bridge.autoHide() != 0 else { return }
        armedDisplay = display.identifier
        pendingDisplay = display
        flushPendingEdge(reason: "armed on \(display.name)")
    }

    /// macOS never puts a side Dock on a display above or below the main one, so a push on that edge finds nothing there.
    /// Open the Dock on it at that moment. Not while a button is held (scroll bars, dragging) or in a full-screen game,
    /// and in a full-screen space only after a longer push, as macOS does.
    private func checkPush() {
        guard let point = lastPointer, let display = assignments.first(where: { $0.identifier == lastDisplay }),
              display.edge != .bottom, armedDisplay == display.identifier else { pushedDisplay = nil; pushSince = nil; return }
        guard display.edge.distance(from: point, to: display.frame) <= 1 else { pushSince = nil; return }
        let since = pushSince ?? Date()
        pushSince = since
        guard pushedDisplay != display.identifier, pendingDisplay == nil, NSEvent.pressedMouseButtons == 0,
              let bridge, bridge.autoHide() != 0, !FrontApp.fullScreenGame,
              Date().timeIntervalSince(since) > (FullScreenSpace.isShowing(on: display.displayID) ? 0.6 : 0) else { return }
        pushedDisplay = display.identifier
        placement.open(on: display.displayID) { [weak self] in
            guard let self, self.timer != nil, self.pushedDisplay == display.identifier else { return false }
            return NSEvent.pressedMouseButtons == 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.pushedDisplay == display.identifier, self.pushSince != nil else { return }
            mtlog("dock edges: pushed on \(display.name)'s \(display.edge.title.lowercased()) edge, Dock \(self.dockIsShowing() ? "open" : "NOT open") (it is on display \(self.placement.display ?? 0), pointer on \(display.displayID))")
        }
    }

    /// The Dock closes itself when the pointer leaves it. After being opened by request it misses that if the pointer was
    /// never on it, and would stay open: close it once the pointer has been away for a moment.
    private func checkOpened() {
        guard var open = opened, Date().timeIntervalSince(open.at) > 0.3 else { return }
        guard dockIsShowing() else { opened = nil; return }
        let dock = dockContents()
        let near = lastDisplay == open.display.identifier
            && lastPointer.map { open.display.edge.distance(from: $0, to: open.display.frame) <= dock.thickness + 24 } == true
        if near || dock.popupOpen || NSEvent.pressedMouseButtons != 0 { open.awaySince = nil; opened = open; return }
        let since = open.awaySince ?? Date()
        open.awaySince = since
        opened = open
        guard Date().timeIntervalSince(since) > 0.25 else { return }
        opened = nil
        tuckAway()
        mtlog("dock edges: the pointer left the Dock, closed it")
    }

    /// Hiding switched off and straight on again: the setting ends as it was, and switching it on makes the Dock slide away.
    private func tuckAway() {
        guard let bridge, bridge.autoHide() != 0 else { return }
        bridge.setAutoHide(0)
        bridge.setAutoHide(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if bridge.autoHide() == 0 { bridge.setAutoHide(1) } }
    }

    /// How far the Dock reaches from its edge, and whether a folder or menu is open on it.
    private func dockContents() -> (thickness: CGFloat, popupOpen: Bool) {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return (100, false) }
        func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? {
            var x: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, n as CFString, &x) == .success ? x : nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        for list in (attr(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where (attr(list, kAXRoleAttribute) as? String) == "AXList" {
            var size = CGSize.zero
            if let value = attr(list, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() { AXValueGetValue(value as! AXValue, .cgSize, &size) }
            let popup = ((attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains { !((attr($0, kAXChildrenAttribute) as? [AXUIElement]) ?? []).isEmpty }
            return (size.width > 0 ? min(size.width, size.height) + 20 : 100, popup)
        }
        return (100, false)
    }

    /// True while the Dock has anything on screen: the revealed Dock itself or a folder/stack popup. (Hidden auto-hide
    /// Dock windows report off-screen; the desktop picture windows it owns are on a negative layer and ignored.)
    private func dockIsShowing() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            (w[kCGWindowOwnerName as String] as? String) == "Dock"
                && (w[kCGWindowLayer as String] as? Int ?? -1) >= 0
                && (w[kCGWindowAlpha as String] as? Double ?? 0) > 0.01
        }
    }

    /// Collapse whatever the Dock has open. An open folder/stack is a child group of its Dock item; pressing that item again
    /// closes it and the auto-hide Dock slides away. (Escape posted to the Dock does nothing for stacks.)
    private var pressedFor: String?
    private func dismissDock() {
        guard let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" })?.processIdentifier else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? {
            var x: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, n as CFString, &x) == .success ? x : nil
        }
        var closed = false
        // One press closes an open folder/stack; a second one would open it again. A menu's item is never pressed: that
        // would open its app.
        let mayPress = pressedFor != pendingDisplay?.identifier
        let top = (attr(app, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        for list in top where (attr(list, kAXRoleAttribute) as? String) == "AXList" {
            for item in (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                if mayPress, let open = attr(item, kAXChildrenAttribute) as? [AXUIElement], !open.isEmpty,
                   !open.contains(where: { (attr($0, kAXRoleAttribute) as? String) == kAXMenuRole }) {
                    pressedFor = pendingDisplay?.identifier
                    AXUIElementPerformAction(item, kAXPressAction as CFString)
                    closed = true
                }
            }
        }
        if !closed {
            let src = CGEventSource(stateID: .privateState)
            for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: down)?.postToPid(pid) }
        }
        mtlog("dock edges: left the display with the Dock open, collapsing it (\(closed ? "stack closed" : "escape"))")
    }

    /// Apply the wanted Dock side, or keep it pending while the Dock is busy.
    private func flushPendingEdge(reason: String) {
        guard let display = pendingDisplay, let bridge else { return }
        let edge = display.edge
        let autoHide = bridge.autoHide() != 0
        if (!display.isBuiltIn && !autoHide) || bridge.orientation == edge.rawValue {
            pendingDisplay = nil
            pendingSince = nil
            return
        }
        if autoHide, opened != nil, dockIsShowing(), !dockContents().popupOpen {
            // Opened by request and left behind: Escape does nothing to it.
            opened = nil
            tuckAway()
            return
        }
        if autoHide && dockIsShowing() {
            // Leaving the display with a folder/stack (or the Dock) open: collapse it, then switch sides once it's gone.
            let now = Date()
            let requestedAt = pendingSince ?? now
            pendingSince = requestedAt
            if now.timeIntervalSince(requestedAt) < 1.5 {
                if now.timeIntervalSince(lastDismiss) > 0.3 { lastDismiss = now; dismissDock() }
                return
            }
        }
        pendingDisplay = nil
        pendingSince = nil
        bridge.write(edge.rawValue, 0)
        mostRecentWrite = edge.rawValue
        mtlog("dock edges: \(reason), dock side \(edge.title.lowercased())")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let toggle = NSMenuItem(title: "Use display-specific edges", action: #selector(toggleTracking), keyEquivalent: "")
        toggle.target = self
        toggle.isEnabled = bridge != nil
        toggle.state = timer == nil ? .off : .on
        menu.addItem(toggle)
        menu.addItem(.separator())
        for display in assignments {
            if display.isBuiltIn {
                menu.addItem(NSMenuItem(title: "\(display.name) — \(display.edge.title)", action: nil, keyEquivalent: ""))
                continue
            }
            let row = NSMenuItem(title: display.name, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: display.name)
            for edge in DockEdge.allCases {
                let choice = NSMenuItem(title: edge.title, action: #selector(setEdge(_:)), keyEquivalent: "")
                choice.representedObject = display.identifier
                choice.tag = Int(edge.rawValue)
                choice.target = self
                choice.state = edge == display.edge ? .on : .off
                submenu.addItem(choice)
            }
            row.submenu = submenu
            menu.addItem(row)
        }
    }

    @objc private func setEdge(_ item: NSMenuItem) {
        guard let identifier = item.representedObject as? String,
              assignments.contains(where: { $0.identifier == identifier && !$0.isBuiltIn }) else { return }
        var settings = defaults.dictionary(forKey: Self.configurationKey) ?? [:]
        settings[identifier] = item.tag
        defaults.set(settings, forKey: Self.configurationKey)
        screensChanged()
    }

    @objc private func toggleTracking() {
        let turnOn = timer == nil
        defaults.set(turnOn, forKey: enabledKey)
        if turnOn { beginTracking() } else { stop() }
    }
}

// For the settings window.
extension NativeDockEdges {
    struct DisplayEdge: Identifiable { let id: String; let name: String; let isBuiltIn: Bool; let edge: DockEdge }
    var available: Bool { bridge != nil }
    var tracking: Bool { timer != nil }
    var displays: [DisplayEdge] { assignments.map { DisplayEdge(id: $0.identifier, name: $0.name, isBuiltIn: $0.isBuiltIn, edge: $0.edge) } }
    func setTracking(_ on: Bool) { if on != tracking { toggleTracking() } }
    func set(_ edge: DockEdge, for display: String) {
        guard assignments.contains(where: { $0.identifier == display && !$0.isBuiltIn }) else { return }
        var settings = defaults.dictionary(forKey: Self.configurationKey) ?? [:]
        settings[display] = Int(edge.rawValue)
        defaults.set(settings, forKey: Self.configurationKey)
        screensChanged()
    }
}

/// Whether a display is showing a full-screen space.
private enum FullScreenSpace {
    private static let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let connection = dlsym(library, "SLSMainConnectionID").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }
    private static let current = dlsym(library, "SLSManagedDisplayGetCurrentSpace").map { unsafeBitCast($0, to: (@convention(c) (Int32, CFString) -> UInt64).self) }
    private static let kind = dlsym(library, "SLSSpaceGetType").map { unsafeBitCast($0, to: (@convention(c) (Int32, UInt64) -> Int32).self) }

    static func isShowing(on display: CGDirectDisplayID) -> Bool {
        guard let connection, let current, let kind, let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let name = CFUUIDCreateString(nil, uuid) else { return false }
        return kind(connection(), current(connection(), name)) == 4
    }
}
