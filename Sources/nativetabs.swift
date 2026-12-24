import AppKit
import ApplicationServices
import Carbon

struct TabSweep<ID: Hashable> {
    private(set) var selected: Set<ID> = []
    private var base: Set<ID> = []
    private var anchor: ID?
    private var subtract = false

    mutating func hover(_ item: ID, ordered: [ID]) {
        guard let end = ordered.firstIndex(of: item) else { return }
        if anchor == nil {
            anchor = item
            base = selected
            subtract = base.contains(item)
        }
        guard let anchor, let start = ordered.firstIndex(of: anchor) else { return }
        let range = ordered[min(start, end)...max(start, end)]
        selected = subtract ? base.subtracting(range) : base.union(range)
    }

    mutating func commit() { anchor = nil }

    mutating func retain(_ items: [ID]) {
        let available = Set(items)
        selected.formIntersection(available)
        base.formIntersection(available)
        if let anchor, !available.contains(anchor) { commit() }
    }

    mutating func clear() { self = Self() }
}

final class NativeTabs: NSObject {
    /// Menu and button names for a Mac that is not in English, from defaults (string arrays).
    static func localized(_ key: String) -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    private struct Tile {
        let element: AXUIElement
        let frame: CGRect
    }

    private struct Overview {
        let root: AXUIElement
        let window: AXUIElement
        let viewport: CGRect
        let tiles: [Tile]

        func tile(at point: CGPoint) -> Tile? {
            guard viewport.contains(point) else { return nil }
            return tiles.first { $0.frame.contains(point) }
        }
    }

    private struct CloseBatch {
        let window: AXUIElement
        let opened: Int
        let closed: Int
        var restored: Set<AXUIElement> = []
    }

    private var lastClose: CloseBatch?
    private var transitioning = false
    private var overview: Overview? { didSet { showing.value = overview != nil } }
    private let showing = Shared(false)
    private var snapshotTime: TimeInterval = 0
    private var sweep = TabSweep<AXUIElement>()
    private var markers: [AXUIElement: NSPanel] = [:]
    private var monitor: Any?
    private var maintenance: Timer?
    private enum OverviewGesture {
        case pass
        case enterFinder
        case exit(AXUIElement)
    }
    // the pinch in progress (input thread)
    private var pinch: CGFloat = 0
    private var lastPinch: TimeInterval = 0
    private var gestureMode: OverviewGesture = .pass
    private var gesturePID: pid_t = 0
    private var gestureTriggered = false
    private var gestureEnded = false
    private let allowed: Set<String> = ["com.apple.Safari", "com.apple.finder"]

    func start() {
        InputHub.shared.watch(.session, order: 50, [.keyDown, .otherMouseDown, .leftMouseDown]) { [unowned self] type, event in
            filter(type, event) ? nil : event
        }
        InputHub.shared.watch(.session, order: 40, [Self.gestureEvent, Self.magnifyEvent]) { [unowned self] _, event in
            magnify(event) ? nil : event
        }
        InputHub.shared.afterGap { [weak self] in self?.clear() }
        watchPointer()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(clear),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(watchPointer),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let timer = Timer(timeInterval: 0.14, repeats: true) { [weak self] _ in
            guard let self, self.overview != nil else { return }
            self.updateSweep(flags: NSEvent.modifierFlags)
        }
        RunLoop.main.add(timer, forMode: .common)
        maintenance = timer
        mtlog("native tabs: overview-only range selection and Finder gesture hooks ready")
    }

    /// Only while Safari or Finder is in front: every pointer move costs the main thread a turn, 8000 a second with a
    /// gaming mouse.
    @objc private func watchPointer() {
        let wanted = currentApp != nil
        guard wanted != (monitor != nil) else { return }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil; return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .flagsChanged, .scrollWheel]) { [weak self] event in
            self?.updateSweep(flags: event.modifierFlags, immediate: event.type == .flagsChanged)
        }
    }

    /// Input thread: true = swallow. Only what could mean an open tab overview is put to the main thread.
    private func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard Feature.on("nativeTabs") else { return false }
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let front = FrontApp.bundle, candidate = allowed.contains(front), point = event.location
        if type == .leftMouseDown {
            if candidate, flags == .maskShift { return InputHub.shared.ask(0.08) { self.select(at: point) } }
            if showing.value { InputHub.onMain { self.clear() } }
            return false
        }
        guard candidate else { return false }
        if type == .otherMouseDown {
            guard event.getIntegerValueField(.mouseEventButtonNumber) == 2, flags.isEmpty else { return false }
        } else {
            switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
            case kVK_Escape: guard showing.value else { return false }
            case kVK_ANSI_Backslash: guard flags == [.maskCommand, .maskShift], front == "com.apple.finder" else { return false }
            case kVK_ANSI_Z: guard flags == [.maskCommand, .maskShift], front == "com.apple.Safari" else { return false }
            case kVK_ANSI_Y: guard flags == .maskCommand, front == "com.apple.Safari" else { return false }
            case kVK_ANSI_W: guard flags == .maskCommand else { return false }
            default: return false
            }
        }
        guard let copy = event.copy() else { return false }
        return InputHub.shared.ask(0.08, finish: 0.4) { self.handle(type, copy) }
    }

    private func select(at point: CGPoint) -> (() -> Void)? {
        guard let app = currentApp, let view = refreshOverview(app), let tile = view.tile(at: point) else { clear(); return nil }
        return { [self] in
            sweep.hover(tile.element, ordered: view.tiles.map(\.element))
            paint(view)
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> (() -> Void)? {
        let mouse = type == .otherMouseDown
        if !mouse {
            switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
            case kVK_Escape:
                guard !sweep.selected.isEmpty, let app = currentApp, refreshOverview(app) != nil else { return nil }
                return { self.clear() }
            case kVK_ANSI_Backslash:
                guard let app = currentApp else { return nil }
                let exit = nativeOverview(app) != nil
                guard let item = finderOverviewItem(app, exit: exit) else { return nil }
                return { self.toggleFinderOverview(item, exit: exit) }
            case kVK_ANSI_Z: return tabHistory(undo: true)
            case kVK_ANSI_Y: return tabHistory(undo: false)
            default: break
            }
        }

        guard let app = currentApp, let view = refreshOverview(app) else { return nil }
        let point = mouse ? event.location : (CGEvent(source: nil)?.location ?? event.location)
        let safari = app.bundleIdentifier == "com.apple.Safari"
        if !mouse && safari && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return {} }
        let hovered = safari ? safariHit(view, point, app) : view.tile(at:point)
        let targets: [AXUIElement]
        if !mouse, !sweep.selected.isEmpty, !safari || hovered.map({sweep.selected.contains($0.element)}) == true {
            targets = view.tiles.reversed().map(\.element).filter(sweep.selected.contains)
        } else if let hovered {
            targets = [hovered.element]
        } else {
            return safari && (!mouse || view.viewport.contains(point)) ? {} : nil
        }

        if transitioning { return {} }
        return { self.closeTiles(targets, in: view, app: app) }
    }

    private func safariHit(_ view:Overview,_ point:CGPoint,_ app:NSRunningApplication) -> Tile? {
        guard Self.frame(view.window)?.contains(point) == true else { return nil }
        var hit:AXUIElement?
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax,0.10)
        if AXUIElementCopyElementAtPosition(ax,Float(point.x),Float(point.y),&hit) == .success {
            for _ in 0..<10 {
                guard let node=hit else { break }
                if let tile=view.tiles.first(where:{$0.element == node}) { return tile }
                if node == view.root || node == view.window { break }
                hit=element(axAttr(node,kAXParentAttribute))
            }
        }
        return view.tile(at:point)
    }

    private func closeTiles(_ targets: [AXUIElement], in view: Overview, app: NSRunningApplication) {
        let operations = targets
        clear()
        guard !operations.isEmpty else { NSSound.beep(); return }
        lastClose = nil
        transitioning = true

        // Let the native card move and disappear together with its contents.
        let interval: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.13

        var closed = 0
        func next(_ index: Int) {
            guard index < operations.count, currentApp?.processIdentifier == app.processIdentifier,
                  let current = nativeOverview(app), current.window == view.window else {
                transitioning = false
                if closed > 0 {
                    if app.bundleIdentifier == "com.apple.Safari" {
                        lastClose = CloseBatch(window: view.window, opened: view.tiles.count, closed: closed)
                    }
                    mtlog("native tabs: closed \(closed) native overview tab(s)")
                }
                return
            }
            let tile = operations[index]
            if current.tiles.contains(where: { $0.element == tile }),
               let button = closeButton(tile), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
                closed += 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { next(index + 1) }
        }
        DispatchQueue.main.async { next(0) }
    }

    private func tabHistory(undo: Bool) -> (() -> Void)? {
        guard !transitioning, let app = currentApp, app.bundleIdentifier == "com.apple.Safari",
              let view = refreshOverview(app), let batch = lastClose, batch.window == view.window else { return nil }

        if !undo {
            guard !batch.restored.isEmpty, view.tiles.count == batch.opened else { return nil }
            let restored = view.tiles.reversed().map(\.element).filter(batch.restored.contains)
            guard restored.count == batch.closed else { return nil }
            return { self.closeTiles(restored, in: view, app: app) }
        }

        guard batch.restored.isEmpty, view.tiles.count == batch.opened - batch.closed,
              let first = safariUndoMenu(app) else { return nil }
        return { self.reopenTabs(batch, first, in: view, app: app) }
    }

    private func reopenTabs(_ closed: CloseBatch, _ first: AXUIElement, in view: Overview, app: NSRunningApplication) {
        var batch = closed
        transitioning = true
        clear()
        let before = Set(view.tiles.map(\.element))
        func reopen(_ menu: AXUIElement, previousCount: Int) {
            guard AXUIElementPerformAction(menu, kAXPressAction as CFString) == .success else {
                transitioning = false
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                finishReopen(previousCount: previousCount, restoreOverview: true)
            }
        }
        func finishReopen(previousCount: Int, restoreOverview: Bool) {
            guard currentApp?.processIdentifier == app.processIdentifier else {
                transitioning = false; return
            }
            guard let current = nativeOverview(app), current.window == batch.window else {
                if restoreOverview, pressSafariOverviewButton(app, window: batch.window) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                        finishReopen(previousCount: previousCount, restoreOverview: false)
                    }
                } else { transitioning = false }
                return
            }
            guard current.tiles.count > previousCount else { transitioning = false; return }
            if current.tiles.count < batch.opened, let following = safariUndoMenu(app) {
                reopen(following, previousCount: current.tiles.count)
            } else {
                let after = Set(current.tiles.map(\.element))
                let added = after.subtracting(before)
                if current.tiles.count == batch.opened, before.isSubset(of: after), added.count == batch.closed {
                    batch.restored = added
                    lastClose = batch
                }
                transitioning = false
            }
        }
        reopen(first, previousCount: view.tiles.count)
    }

    private func safariUndoMenu(_ app: NSRunningApplication) -> AXUIElement? {
        menuItem(of: app.processIdentifier, titles: ["Undo Close Tab", "Undo Close Tabs"], menus: ["Edit"])
            ?? menuItem(of: app.processIdentifier, titles: ["Reopen Last Closed Tab"], menus: ["History"])
    }

    private func pressSafariOverviewButton(_ app: NSRunningApplication, window: AXUIElement) -> Bool {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        let focused = element(axAttr(application, kAXFocusedWindowAttribute)) ?? element(axAttr(application, kAXMainWindowAttribute))
        guard focused == window else { return false }
        var rows = children(window).filter { (axAttr($0, kAXRoleAttribute) as? String) == kAXToolbarRole }
        for _ in 0..<4 {
            if let button = rows.first(where: { (axAttr($0, kAXIdentifierAttribute) as? String) == "TabOverviewButton" }) {
                return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
            }
            rows = rows.flatMap(children)
        }
        return false
    }

    private var currentApp: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              allowed.contains(bundle) else { return nil }
        return app
    }

    private func updateSweep(flags: NSEvent.ModifierFlags, immediate: Bool = false) {
        guard !transitioning else { return }
        let shifted = flags.contains(.shift) && flags.intersection([.command, .option, .control]).isEmpty
        if !shifted {
            sweep.commit()
            if sweep.selected.isEmpty { clear(); return }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard immediate || now - snapshotTime >= 0.065 else { return }
        guard let app = currentApp else { clear(); return }
        guard let view = refreshOverview(app) else { return }
        if shifted, let cursor = CGEvent(source: nil)?.location, let tile = view.tile(at: cursor) {
            sweep.hover(tile.element, ordered: view.tiles.map(\.element))
        }
        paint(view)
    }

    private func refreshOverview(_ application: NSRunningApplication) -> Overview? {
        snapshotTime = ProcessInfo.processInfo.systemUptime
        guard let next = nativeOverview(application) else { clear(); return nil }
        if let previous = overview, previous.root != next.root { clear() }
        overview = next
        sweep.retain(next.tiles.map(\.element))
        return next
    }

    private func nativeOverview(_ application: NSRunningApplication) -> Overview? {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let window = element(axAttr(app, kAXFocusedWindowAttribute)) ?? element(axAttr(app, kAXMainWindowAttribute)),
              let windowFrame = Self.frame(window) else { return nil }

        let safari = application.bundleIdentifier == "com.apple.Safari"
        // Look at the front window’s native groups. Web content and normal tab bars are never candidates.
        var level = children(window)
        for _ in 0..<5 {
            var next: [AXUIElement] = []
            for node in level.prefix(55) {
                let role = axAttr(node, kAXRoleAttribute) as? String
                guard [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXLayoutAreaRole].contains(role ?? "") else { continue }
                let contents = children(node)
                let isSafariGrid = safari && (axAttr(node, kAXIdentifierAttribute) as? String) == "TabOverviewLocalTabs"
                let finderTiles = !safari && role == kAXGroupRole ? contents.filter(hasFinderThumbnail) : []
                let tileElements = isSafariGrid ? contents.filter { (axAttr($0, kAXRoleAttribute) as? String) == kAXGroupRole } : finderTiles
                if isSafariGrid || !finderTiles.isEmpty {
                    let tiles = tileElements.compactMap { element in
                        Self.frame(element).map { bounds in
                            // In Safari, the accessibility group's horizontal bounds differ from the painted thumbnail.
                            let card = safari ? bounds.offsetBy(dx: -4, dy: 0).insetBy(dx: -1.5, dy: 0) : bounds
                            return Tile(element: element, frame: card)
                        }
                    }
                    let scroll = self.element(axAttr(node, kAXParentAttribute))
                    let scrollFrame = scroll.flatMap { (axAttr($0, kAXRoleAttribute) as? String) == kAXScrollAreaRole ? Self.frame($0) : nil }
                    let viewport = windowFrame.intersection(scrollFrame ?? Self.frame(node) ?? windowFrame)
                    return Overview(root: node, window: window, viewport: viewport, tiles: tiles)
                }
                next.append(contentsOf: contents)
            }
            if next.isEmpty { break }
            level = next
        }
        return nil
    }

    private func hasFinderThumbnail(_ tile: AXUIElement) -> Bool {
        guard (axAttr(tile, kAXRoleAttribute) as? String) == kAXGroupRole else { return false }
        return children(tile).contains { (axAttr($0, kAXIdentifierAttribute) as? String) == "thumbnailView" }
    }

    private func closeButton(_ tile: AXUIElement) -> AXUIElement? {
        let direct = children(tile)
        let controls = direct + direct.flatMap { child in
            (axAttr(child, kAXRoleAttribute) as? String) == kAXGroupRole ? children(child) : []
        }
        if let native = element(axAttr(tile,kAXCloseButtonAttribute)), (axAttr(native,kAXRoleAttribute) as? String) == kAXButtonRole, controls.contains(native) { return native }
        return controls.first { button in
            guard (axAttr(button, kAXRoleAttribute) as? String) == kAXButtonRole else { return false }
            let closeNames = Set(["close", "close tab", "zavřít", "zavřít panel", "zavřít kartu"] + NativeTabs.localized("nativeTabsCloseNames").map { $0.lowercased() })
            return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].contains {
                closeNames.contains((axAttr(button, $0) as? String)?.lowercased() ?? "")
            }
        }
    }

    @objc private func clear() {
        overview = nil
        sweep.clear()
        for marker in markers.values { marker.orderOut(nil) }
        markers.removeAll()
    }

    private func paint(_ view: Overview) {
        for key in Array(markers.keys) where !sweep.selected.contains(key) {
            markers.removeValue(forKey: key)?.orderOut(nil)
        }
        for tile in view.tiles where sweep.selected.contains(tile.element) {
            guard let rect = displayFrame(tile, in: view) else {
                markers[tile.element]?.orderOut(nil)
                continue
            }
            let marker = markers[tile.element] ?? makeMarker(rect)
            markers[tile.element] = marker
            if marker.frame != rect { marker.setFrame(rect, display: true) }
            if !marker.isVisible {
                marker.alphaValue = 0
                marker.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.11
                    marker.animator().alphaValue = 1
                }
            }
        }
    }

    private func displayFrame(_ tile: Tile, in view: Overview) -> NSRect? {
        let frame = tile.frame.insetBy(dx: 1, dy: 1).intersection(view.viewport)
        guard !frame.isNull, frame.width >= 10, frame.height >= 6 else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    private func makeMarker(_ frame: NSRect) -> NSPanel {
        let marker = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        marker.isOpaque = false
        marker.backgroundColor = .clear
        marker.level = .floating
        marker.hasShadow = false
        marker.ignoresMouseEvents = true
        marker.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        let highlight = NSView(frame: NSRect(origin: .zero, size: frame.size))
        highlight.wantsLayer = true
        highlight.layer?.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        highlight.layer?.borderWidth = 0.75
        highlight.layer?.cornerRadius = 13
        let badge = NSImageView(frame: NSRect(x: frame.width - 28, y: frame.height - 26, width: 17, height: 17))
        badge.autoresizingMask = [.minXMargin, .minYMargin]
        badge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        badge.contentTintColor = NSColor.white.withAlphaComponent(0.90)
        highlight.addSubview(badge)
        marker.contentView = highlight
        return marker
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        (axAttr(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    // a trackpad gesture as it leaves the driver: its kind (8 = pinch), its phase and how far it went
    private static let gestureEvent = CGEventType(rawValue: 29)!, magnifyEvent = CGEventType(rawValue: 30)!
    private static let gestureKind = CGEventField(rawValue: 110)!, gesturePhase = CGEventField(rawValue: 132)!, gestureAmount = CGEventField(rawValue: 113)!

    /// Input thread: only the first event of a pinch asks the main thread whether there is an overview to close or open.
    private func magnify(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(Self.gestureKind) == 8, Feature.on("nativeTabs") else { return false }
        let front = FrontApp.bundle, pid = FrontApp.pid
        guard allowed.contains(front) else { return false }
        let phase = event.getIntegerValueField(Self.gesturePhase)       // 1 began, 2 changed, 4 ended, 8 cancelled
        let amount = CGFloat(event.getDoubleValueField(Self.gestureAmount))
        let now = ProcessInfo.processInfo.systemUptime
        let timedOut = now - lastPinch > 0.36
        let isNewGesture = timedOut || gesturePID != pid || (phase & 1 != 0 && (!gestureTriggered || gestureEnded))
        lastPinch = now
        if isNewGesture {
            gesturePID = pid
            pinch = 0
            gestureTriggered = false
            gestureEnded = false
            let found = Shared(OverviewGesture.pass)
            let meant = InputHub.shared.ask(0.06) { [self] in
                guard let app = currentApp, app.processIdentifier == pid else { return nil }
                if let view = nativeOverview(app) { found.value = .exit(view.window) }
                else if app.bundleIdentifier == "com.apple.finder" { found.value = .enterFinder }
                else { return nil }
                return {}
            }
            gestureMode = meant ? found.value : .pass
        }
        defer { if phase & 12 != 0 { gestureEnded = true } }

        switch gestureMode {
        case .pass:
            return false
        case .enterFinder where !gestureTriggered && pinch == 0 && amount >= 0:
            return false
        default:
            break
        }
        if gestureTriggered { return true }
        if phase & 8 != 0 { return true }

        pinch += amount
        let opening: Bool
        switch gestureMode {
        case .enterFinder: opening = true
        case .exit: opening = false
        case .pass: return false
        }
        guard opening ? pinch <= -0.10 : pinch >= 0.10 else { return true }
        gestureTriggered = true
        let mode = gestureMode
        DispatchQueue.main.async { [weak self] in
            guard let self, let app = self.currentApp, app.processIdentifier == pid else { return }
            switch mode {
            case .enterFinder:
                if self.nativeOverview(app) == nil, let item = self.finderOverviewItem(app, exit: false) { self.toggleFinderOverview(item, exit: false) }
            case .exit(let window):
                guard self.nativeOverview(app)?.window == window else { return }
                self.clear()
                if app.bundleIdentifier == "com.apple.finder" {
                    if let item = self.finderOverviewItem(app, exit: true) { self.toggleFinderOverview(item, exit: true) }
                } else {
                    _ = self.pressSafariOverviewButton(app, window: window)
                }
            case .pass:
                break
            }
        }
        // Keep the rest of the same gesture out of the page after the overview closes.
        return true
    }

    private func finderOverviewItem(_ app: NSRunningApplication, exit: Bool) -> AXUIElement? {
        let titles = Set(exit ? ["Exit Tab Overview"] + Self.localized("nativeTabsExitTitles") : ["Show All Tabs"] + Self.localized("nativeTabsShowTitles"))
        return menuItem(of: app.processIdentifier, titles: titles, menus: Set(["View"] + Self.localized("nativeTabsViewMenu")))
    }

    private func toggleFinderOverview(_ item: AXUIElement, exit: Bool) {
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { return }
        mtlog("native tabs: \(exit ? "closed" : "opened") Finder’s tab overview")
    }

    private func menuItem(of pid: pid_t, titles: Set<String>, menus: Set<String>) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let bar = element(axAttr(app, kAXMenuBarAttribute)) else { return nil }
        for menu in (axAttr(bar, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            guard let title = axAttr(menu, kAXTitleAttribute) as? String,
                  menus.contains(title) else { continue }
            for group in (axAttr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                for item in (axAttr(group, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                    if let title = axAttr(item, kAXTitleAttribute) as? String, titles.contains(title),
                       (axAttr(item, kAXEnabledAttribute) as? Bool) == true { return item }
                }
            }
        }
        return nil
    }

    private func element(_ raw: AnyObject?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        if let raw = axAttr(element, "AXFrame"), CFGetTypeID(raw) == AXValueGetTypeID() {
            var rect = CGRect.zero
            if AXValueGetValue(raw as! AXValue, .cgRect, &rect) { return rect }
        }
        guard let p = axAttr(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = axAttr(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
