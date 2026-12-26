import AppKit
import ApplicationServices
import Carbon
import UniformTypeIdentifiers
import QuartzCore

struct SwitcherDisplay {
    let bounds: CGRect
    let workArea: CGRect

    func destinationFrame(for window: CGRect, from source: SwitcherDisplay, fullScreen: Bool) -> CGRect? {
        guard bounds != source.bounds else { return nil }
        let fillsSource = abs(window.minX - source.workArea.minX) <= 2 &&
                          abs(window.minY - source.workArea.minY) <= 2 &&
                          abs(window.maxX - source.workArea.maxX) <= 2 &&
                          abs(window.maxY - source.workArea.maxY) <= 2
        if fullScreen || fillsSource { return workArea }
        let width = min(window.width, workArea.width)
        let height = min(window.height, workArea.height)
        return CGRect(x: workArea.midX - width / 2, y: workArea.midY - height / 2, width: width, height: height)
    }

    static func containing(_ point: CGPoint, in displays: [Self]) -> Self? {
        displays.first { $0.bounds.contains(point) }
    }
}

struct SwitcherSelection {
    var index: Int
    var count: Int

    mutating func advance(_ step: Int) {
        guard count > 0 else { return }
        index = (index + step + count) % count
    }

    func visibleIndices(capacity: Int) -> Range<Int> {
        let length = min(count, capacity)
        let start = max(0, min(index - length / 2, count - length))
        return start..<(start + length)
    }
}

// Sample a critically damped spring from elapsed time so a reversal inherits its velocity.
private struct SelectionGlide {
    let start: CGFloat
    let velocity: CGFloat
    let end: CGFloat
    let began: CFTimeInterval

    func sample(_ time: CFTimeInterval) -> (position: CGFloat, velocity: CGFloat) {
        let t = max(0, time - began)
        let frequency: CGFloat = 32
        let delta = start - end
        let slope = velocity + frequency * delta
        let decay = exp(-frequency * t)
        return (end + (delta + slope * t) * decay, (velocity - frequency * slope * t) * decay)
    }
}

/// Edge of a glass lens: a thin stroke that catches light at the top-left and bottom-right and fades between,
/// over a barely-there sheen, so it reads as a lens and not as a grey chip.
final class GlassRimView: NSView {
    private let sheen = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let rimMask = CAShapeLayer()
    var radius: CGFloat = 24
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        sheen.colors = [NSColor.white.withAlphaComponent(0.16).cgColor, NSColor.white.withAlphaComponent(0.02).cgColor,
                        NSColor.white.withAlphaComponent(0.07).cgColor]
        sheen.startPoint = CGPoint(x: 0, y: 1); sheen.endPoint = CGPoint(x: 1, y: 0)
        rim.colors = [NSColor.white.withAlphaComponent(0.95).cgColor, NSColor.white.withAlphaComponent(0.10).cgColor,
                      NSColor.white.withAlphaComponent(0.10).cgColor, NSColor.white.withAlphaComponent(0.65).cgColor]
        rim.locations = [0, 0.32, 0.62, 1]
        rim.startPoint = CGPoint(x: 0, y: 1); rim.endPoint = CGPoint(x: 1, y: 0)
        rimMask.fillColor = nil
        rimMask.strokeColor = NSColor.white.cgColor
        rimMask.lineWidth = 1.8
        rim.mask = rimMask
        layer?.addSublayer(sheen)
        layer?.addSublayer(rim)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sheen.frame = bounds
        sheen.cornerRadius = radius
        sheen.cornerCurve = .continuous
        rim.frame = bounds
        rimMask.frame = bounds
        rimMask.path = CGPath(roundedRect: bounds.insetBy(dx: 0.9, dy: 0.9), cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
    }
}

final class CursorAppSwitcher: NSObject {
    private enum Reveal {
        case open, commit, cancel, flip
    }

    private struct Surface {
        let panel: NSPanel
        let screen: NSRect
        let restingFrame: NSRect
        let canvas: NSView
        let highlight: NSView
        let icons: [pid_t: NSImageView]
        let hitAreas: [Int: NSRect]
    }

    private struct Session {
        var apps: [NSRunningApplication]
        var selection: SwitcherSelection
        var screen: NSScreen
        var pointer: CGPoint
    }

    private static let preference = "CursorAppSwitcherEnabled"
    private static let windowPickerPreference = "CursorAppSwitcherWindowPickerEnabled"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? false }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.preference)
            sessionEnded()
        }
    }

    private let latestFocus = Shared(UUID())      // `focusRequest`, for the window-raising queue
    private var focusRequest = UUID() { didSet { latestFocus.value = focusRequest } }
    private var missingCommandSince: CFTimeInterval?
    private var started = false

    // What the input thread needs to know. `sent` counts the events on their way to the main thread: until they are dealt
    // with, the input thread goes by `open`, what they will have led to.
    private let paused = Shared(false)
    private let gate = Shared((open: false, sent: 0))
    private let fences = Shared<[DockFence]>([])
    private var open = false, heldKeys = Set<Int>(), heldClick = false      // input thread only

    @objc private func pauseInput() {
        paused.value = true
        sessionEnded()
    }

    @objc private func resumeInput() {
        paused.value = false
        sessionEnded()
    }

    private var recent: [pid_t] = []
    private var session: Session? {
        didSet {
            guard (session == nil) != (oldValue == nil) else { return }
            let shown = session != nil && !flipping
            fences.value = shown ? DockFence.all() : []
            gate.with { $0.open = shown }
        }
    }
    private var timer: Timer?
    private var surface: Surface?
    private var glide: SelectionGlide?
    private var revealTimer: Timer?
    private var departingPanel: NSPanel?
    private var fadingPanel: NSPanel?
    private var renderQueued = false
    private var magnifyRects: [pid_t: (rect: NSRect, index: Int)] = [:]
    private var magnifyScale: [pid_t: CGFloat] = [:]
    private var magnifyPortrait = false
    private var magnifySide: CGFloat = 84
    private var magnifyClock: CFTimeInterval = 0
    private var cursorDriven = false
    private var hoverSticky: pid_t?
    private var spreadOpening = true
    private var link: CADisplayLink?
    private var chipScale: CGFloat = 1
    private var openedAt: CFTimeInterval = 0
    // Smart open: ⌘Tab alone builds nothing. The full panel appears only once the user shows intent (holds ⌘, presses Tab/arrows again, or moves the cursor).
    // A quick ⌘Tab-and-release to the previous app does a small two-icon swap instead of opening the whole panel.
    private var engaged = false
    private var openOrigin = CGPoint.zero
    private var holdTimer: Timer?
    private var suppressOpenReveal = false
    private var flipping = false                   // `session` is only there to draw the flip, no keys belong to it
    private static let holdToOpen: CFTimeInterval = 0.16   // Quick taps skip the full panel. A second Tab engages immediately.
    private static let moveToOpen: CGFloat = 24            // real cursor movement, not jitter
    private var lastCommitAt: CFTimeInterval = 0           // the app's own cursor glide after a switch must not count as "the user moved the cursor"
    private var lensCentre: CGPoint?   // the lens's own position, eased toward the selected tile once per frame (single writer)
    private var spreadProgress: CGFloat = 1
    private var spreadCenter = CGPoint.zero
    private var magnifySelected = 0
    private var driftOffset = CGPoint.zero
    // Quit/hide/close of a tile: the icon zooms out and fades where it stands, then the others slide over and the pill narrows around them.
    private struct Departing { let icon: NSImageView; let centre: CGPoint; let side: CGFloat; let began: CFTimeInterval }
    private var departing: [Departing] = []
    private var iconCentre: [pid_t: CGPoint] = [:]     // smoothed centres, in the resting frame's canvas coordinates
    private var panelGoal: NSRect?
    private var panelCursor: NSRect?     // unrounded frame being eased (AppKit rounds the real window frame, which stalled the ease)
    private var glideHold: CFTimeInterval = 0
    private static let departDuration: CFTimeInterval = 0.32
    private static let glideDelay: CFTimeInterval = 0.14
    private var highlightRest: NSRect?
    private var lastMagnifyPointer = CGPoint.zero
    private let windows = DispatchQueue(label: "com.uonknomew.mactweaks.app-switcher")

    private lazy var nativeSelection = NativeSwitchSelection(
        display: { [weak self] point in
            guard let self, let screen = self.screen(at: point) else { return nil }
            return self.display(for: screen)
        },
        place: { [weak self] app, display in
            guard let self else { return }
            self.place(app, on: display, connectedDisplays: NSScreen.screens.map(self.display(for:)))
        }
    )
    var onScreenshotKey: ((CGEvent) -> Void)?       // ⌘⇧5, on its way to macOS

    func start() {
        guard !started else { return }
        started = true
        let workspace = NSWorkspace.shared
        nativeSelection.start()
        workspace.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            workspace.notificationCenter.addObserver(self, selector: #selector(pauseInput), name: name, object: nil)
        }
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didWakeNotification] {
            workspace.notificationCenter.addObserver(self, selector: #selector(resumeInput), name: name, object: nil)
        }
        screenLayout = Self.currentLayout()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let orderedWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let regularApps = Set(workspace.runningApplications.filter { $0.activationPolicy == .regular }
            .map(\.processIdentifier))
        var seen = Set<pid_t>()
        recent = orderedWindows.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
            .filter { regularApps.contains($0) && seen.insert($0).inserted }
        if let app = workspace.frontmostApplication { record(app) }
        InputHub.shared.watch(.device, order: 50, [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .mouseMoved, .leftMouseDragged]) {
            [unowned self] type, event in filter(type, event) ? nil : event
        }
        // A gap must not close the switcher under a held ⌘: only reset if the key was let go meanwhile.
        InputHub.shared.afterGap { [weak self] in
            if !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) { self?.sessionEnded() }
        }
        mtlog("app switcher: \(enabled ? "cursor-following panel" : "Apple’s panel") ready, screen capture \(CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed")")
        MainStallWatch.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.warmUp() }
    }

    /// The first panel of a launch took several times as long as the later ones (cold icons and glass): make one, unseen.
    private func warmUp() {
        guard enabled, session == nil, let screen = NSScreen.main else { return }
        let panel = makePanel(NSRect(x: screen.frame.midX - 100, y: screen.frame.midY - 50, width: 200, height: 100))
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.alphaValue = 0
        let canvas = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let icon = NSImageView(frame: NSRect(x: 0, y: 0, width: 90, height: 90))
            icon.image = app.icon
            canvas.addSubview(icon)
        }
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: canvas.frame)
            glass.style = .clear
            glass.contentView = canvas
            panel.contentView = glass
        } else { panel.contentView = canvas }
        panel.orderFrontRegardless()
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { panel.orderOut(nil) }
    }

    private static let panelKeys: Set<Int> = [kVK_Tab, kVK_LeftArrow, kVK_UpArrow, kVK_ANSI_Grave, kVK_RightArrow, kVK_DownArrow, kVK_Escape,
                                              kVK_Return, kVK_ANSI_KeypadEnter, kVK_ANSI_H, kVK_ANSI_W, kVK_ANSI_Q]

    /// Input thread: true = swallow. ⌘Tab and the keys of the open panel are taken at once and acted on in the main
    /// thread's next turn; only a click on the open panel has to wait for an answer.
    private func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .mouseMoved || type == .leftMouseDragged {
            let fences = fences.value
            if !fences.isEmpty { DockFence.hold(event, fences) }
            return false
        }
        guard !paused.value else { return false }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let main = gate.value, open = main.sent == 0 ? main.open : self.open
        switch type {
        case .keyUp: return heldKeys.remove(key) != nil
        case .leftMouseUp: defer { heldClick = false }; return heldClick
        case .flagsChanged:
            guard !flags.contains(.maskCommand) else { return false }
            if open { send(event, leaves: false) } else { observe(type, event) }
        case .leftMouseDown:
            let point = event.location
            heldClick = open && InputHub.shared.ask(0.1) { self.click(at: point) }
            if !open { observe(type, event) }
            return heldClick
        case .keyDown:
            if key == kVK_ANSI_5, flags == [.maskCommand, .maskShift], let copy = event.copy() { InputHub.onMain { self.onScreenshotKey?(copy) } }
            let opens = key == kVK_Tab && (flags == .maskCommand || flags == [.maskCommand, .maskShift])
            if open ? flags.contains(.maskCommand) && Self.panelKeys.contains(key) : opens && enabled {
                heldKeys.insert(key)
                send(event, leaves: ![kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(key))
                return true
            }
            heldKeys.remove(key)
            if open && !flags.contains(.maskCommand) { send(event, leaves: false) }
            if !open && (opens || key == kVK_Escape) { observe(type, event) }
        default: break
        }
        return false
    }

    /// `leaves`: whether the panel is open once the main thread has dealt with it.
    private func send(_ event: CGEvent, leaves: Bool) {
        guard let copy = event.copy() else { return }
        open = leaves
        gate.with { $0.sent += 1 }
        let sent = CACurrentMediaTime()
        InputHub.onMain { [self] in
            let late = CACurrentMediaTime() - sent
            if late > 0.1 { mtlog("app switcher: key handled \(Int(late * 1000)) ms late") }
            handle(copy)
            gate.with { $0.sent -= 1 }
        }
    }

    /// With Apple's own panel: only watched.
    private func observe(_ type: CGEventType, _ event: CGEvent) {
        guard !enabled, Feature.on("nativeSwitchFollows"), let copy = event.copy() else { return }
        InputHub.onMain { self.nativeSelection.observe(type, copy) }
    }

    @objc private func activated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        record(app)
    }

    private func record(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular else { return }
        recent.removeAll { $0 == app.processIdentifier }
        recent.insert(app.processIdentifier, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }

    private var screenLayout: [CGRect] = []
    private static func currentLayout() -> [CGRect] { NSScreen.screens.map(\.frame) }

    /// macOS also posts this when only the Dock changes side, which dockedges does each time the pointer enters another
    /// display. Only a real display change (plugged, unplugged, moved, resized) may close the switcher or cancel a focus.
    @objc private func screensChanged() {
        let now = Self.currentLayout()
        guard now != screenLayout else {
            if session != nil { mtlog("app switcher: Dock changed side, staying open") }
            return
        }
        screenLayout = now
        sessionEnded()
    }

    @objc private func sessionEnded() {
        focusRequest = UUID()
        nativeSelection.reset()
        dismiss()
    }

    private struct WindowChoice {
        let app:NSRunningApplication
        let element:AXUIElement
        let title:String
        let minimized:Bool
        let size:CGSize
        let id:CGWindowID
    }
    private let listing=DispatchQueue(label:"com.uonknomew.mactweaks.window-list",qos:.userInteractive)
    private var listingWork:DispatchWorkItem?
    private var groupScreen=NSRect.zero
    private var thumbnails:[CGWindowID:NSImage]=[:]
    private var instances:[pid_t:[NSRunningApplication]]=[:]
    private var groupPanel:NSPanel?
    private var choiceRects:[NSRect]=[]
    private var choiceViews:[NSView]=[]
    private var choices:[WindowChoice]=[]
    private var groupOwner:pid_t?
    private var groupGeneration=UUID()
    private var groupHighlight:Int?
    // One sheet of glass for the whole switcher session: it grows out of the selected tile, reshapes itself
    // from one app's windows to the next, and folds back toward the tile when the switcher closes.
    private var groupContent:NSView?
    private var groupFrame=NSRect.zero     // where the sheet is heading (it may still be animating)
    private var groupAnchor=NSPoint.zero
    private var groupLens:NSView?
    private var groupPictures:[CGWindowID:NSImageView]=[:]
    private var groupShown:pid_t?
    private var rowCache:[pid_t:[WindowChoice]]=[:]     // only visited apps, only until release
    private var sheetKey:[String]=[]                    // what the sheet shows now
    private var sheetHidden=false
    // Bound the expensive WindowServer work, including during rapid repeated Tab.
    private let captures: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    private static func key(_ rows:[WindowChoice])->[String] { rows.map { "\($0.app.processIdentifier) \($0.id) \($0.minimized) \($0.title)" } }
    /// The pointer is on the glass while the next app's cards are still on their way: such a click must do nothing.
    private func overLoadingSheet(_ point:CGPoint)->Bool { choices.isEmpty && !sheetHidden && groupPanel?.frame.contains(cocoa(point)) == true }
    private static let groupEase=CAMediaTimingFunction(controlPoints:0.16,0,0,1)
    private var reduceMotion:Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private func animate(_ duration:TimeInterval,_ changes:()->Void,done:(@Sendable ()->Void)?=nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration=reduceMotion ? 0 : duration
            ctx.timingFunction=Self.groupEase
            ctx.allowsImplicitAnimation=true
            changes()
        },completionHandler:done)
    }
    private func clearGroup() {
        retireGroup()
        guard let panel=groupPanel else { return }
        groupPanel=nil
        groupContent=nil
        groupLens=nil
        groupShown=nil
        groupPictures=[:]
        sheetKey=[]
        sheetHidden=false
        let small=Self.seed(of:panel.frame,toward:groupAnchor,scale:0.9)
        animate(0.15,{ panel.animator().setFrame(small,display:true); panel.animator().alphaValue=0 },done:{ DispatchQueue.main.async { panel.orderOut(nil) } })
    }
    /// Stop listening to the current list. The glass stays where it is until the next list arrives.
    private func retireGroup() {
        listingWork?.cancel()
        listingWork=nil
        groupGeneration=UUID()
        groupOwner=nil
        groupHighlight=nil
        groupLens?.animator().alphaValue=0
        choices=[]
        choiceRects=[]
        choiceViews=[]
    }
    private static func seed(of frame:NSRect,toward anchor:NSPoint,scale:CGFloat)->NSRect {
        NSRect(x:anchor.x+(frame.minX-anchor.x)*scale,y:anchor.y+(frame.minY-anchor.y)*scale,width:frame.width*scale,height:frame.height*scale)
    }
    private func groupHit(_ point:CGPoint)->Int? {
        // Against what is drawn right now (the sheet may still be moving), never against where it is going.
        guard let panel=groupPanel, let content=groupContent, panel.alphaValue > 0.5 else { return nil }
        let p=cocoa(point)
        return choiceRects.firstIndex { $0.offsetBy(dx:panel.frame.minX+content.frame.minX,dy:panel.frame.minY+content.frame.minY).contains(p) }
    }
    /// The sheet's one place: centred over the switcher (beside it on a portrait display), whatever is selected.
    private func groupPlace(size:NSSize,resting:NSRect,visible:NSRect)->(frame:NSRect,anchor:NSPoint) {
        if magnifyPortrait {
            let y=min(visible.maxY-size.height-8,max(visible.minY+8,resting.midY-size.height/2))
            return (NSRect(origin:NSPoint(x:resting.maxX+8,y:y),size:size),NSPoint(x:resting.maxX,y:resting.midY))
        }
        let x=min(visible.maxX-size.width-8,max(visible.minX+8,resting.midX-size.width/2))
        let y=min(resting.maxY+7,visible.maxY-size.height-8)
        return (NSRect(origin:NSPoint(x:x,y:y),size:size),NSPoint(x:resting.midX,y:resting.maxY))
    }
    private func hideSheet() {
        choices=[]
        choiceRects=[]
        choiceViews=[]
        sheetKey=[]
        sheetHidden=true
        guard let panel=groupPanel else { return }
        animate(0.12) { panel.animator().alphaValue=0 }
    }
    private static func windowRows(_ group:[NSRunningApplication],cancelled:()->Bool={ false })->[WindowChoice] {
        var rows:[WindowChoice]=[]
        for owner in group {
            if cancelled() { return rows }
            let root=AXUIElementCreateApplication(owner.processIdentifier)
            AXUIElementSetMessagingTimeout(root,0.4)
            for w in axAttr(root,kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                if cancelled() { return rows }
                AXUIElementSetMessagingTimeout(w,0.12)
                // Real windows only: palettes, tooltips and other helpers made the list a mess.
                let subrole=axAttr(w,kAXSubroleAttribute) as? String
                let minimized=axAttr(w,kAXMinimizedAttribute) as? Bool ?? false
                guard minimized || subrole == "AXStandardWindow" || subrole == "AXDialog" else { continue }
                var size=CGSize.zero
                if let value=axAttr(w,kAXSizeAttribute), CFGetTypeID(value)==AXValueGetTypeID() { AXValueGetValue(value as! AXValue,.cgSize,&size) }
                guard minimized || (size.width >= 120 && size.height >= 80) else { continue }
                let title=axAttr(w,kAXTitleAttribute) as? String ?? ""
                var id:CGWindowID=0
                _=_AXUIElementGetWindow(w,&id)
                rows.append(WindowChoice(app:owner,element:w,title:title.isEmpty ? owner.localizedName ?? "Window" : title,minimized:minimized,size:size,id:id))
            }
        }
        return rows
    }
    private func updateGroup(_ point:CGPoint) {
        guard UserDefaults.standard.bool(forKey: Self.windowPickerPreference) else {
            if groupOwner != nil { clearGroup() }
            return
        }
        guard engaged, let state=session,surface != nil, fadingPanel == nil else { return }
        let idx=state.selection.index
        let app=state.apps[idx]
        let pid=app.processIdentifier
        if groupOwner != pid || groupScreen != state.screen.frame {
            if groupScreen != state.screen.frame { clearGroup() } else { retireGroup() }
            groupOwner=pid
            groupScreen=state.screen.frame
            let token=groupGeneration
            let group=instances[pid] ?? [app]
            let capture = CGPreflightScreenCaptureAccess() ? Self.windowImage : nil
            let cancellation = DispatchWorkItem {}
            listingWork = cancellation
            if let cached = rowCache[pid] { showGroup(cached) }
            let queue = captures
            listing.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                guard !cancellation.isCancelled else { return }
                let rows = Self.windowRows(group) { cancellation.isCancelled }
                guard !cancellation.isCancelled else { return }
                DispatchQueue.main.async {
                    guard let self, self.groupGeneration == token, self.groupOwner == pid else { return }
                    self.rowCache[pid] = rows
                    if self.choices.isEmpty || Self.key(rows) != self.sheetKey || self.sheetHidden {
                        self.showGroup(rows)
                    }
                }
                guard rows.count > 1, let capture else { return }
                for row in rows where row.id != 0 {
                    queue.addOperation { [weak self] in
                        guard !cancellation.isCancelled,
                              let image = Self.thumbnail(capture,row.id,row.size),
                              !cancellation.isCancelled else { return }
                        DispatchQueue.main.async {
                            guard let self, self.groupGeneration == token, self.groupOwner == pid,
                                  let view = self.groupPictures[row.id] else { return }
                            let picture = NSImage(cgImage:image,size:.zero)
                            if self.thumbnails.count < 12 { self.thumbnails[row.id] = picture }
                            SwitcherPreviews.show(picture,in:view)
                        }
                    }
                }
            }
        }
        guard !choices.isEmpty else { return }
        let hit=groupHit(point)
        if hit != groupHighlight {
            groupHighlight=hit
            if let lens=groupLens {
                if let i=hit {
                    if lens.alphaValue == 0 { lens.frame=choiceRects[i] }
                    animate(0.18) { lens.animator().frame=choiceRects[i]; lens.animator().alphaValue=1 }
                } else {
                    animate(0.15) { lens.animator().alphaValue=0 }
                }
            }
        }
    }
    private static func thumbnail(_ capture:WindowImageFn,_ id:CGWindowID,_ size:CGSize)->CGImage? {
        // Big windows at 1x: the card is no larger, and it is a quarter of the pixels.
        let option:UInt32 = size.width >= 1120 || size.height >= 720 ? 1 | 16 : 1 | 8
        guard let image=capture(.null,8,id,option)?.takeRetainedValue(), image.width>2, image.height>2 else { return nil }
        let scale=min(1,1120/CGFloat(image.width),720/CGFloat(image.height))
        let w=max(1,Int(CGFloat(image.width)*scale)), h=max(1,Int(CGFloat(image.height)*scale))
        guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        return ctx.makeImage()
    }
    private func showGroup(_ rows:[WindowChoice]) {
        guard UserDefaults.standard.bool(forKey: Self.windowPickerPreference),
              let state=session,let surface else { return }
        // The selection may have moved while the windows were being listed. Never put up a list that has
        // no tile to sit on: it would stay where nothing moves or closes it. The next tick asks again.
        guard fadingPanel == nil, state.apps[state.selection.index].processIdentifier == groupOwner,
              surface.screen == state.screen.frame,     // not yet redrawn on the display the pointer moved to
              surface.hitAreas[state.selection.index] != nil else { groupOwner=nil; return }
        // One window (or none) is nothing to choose between: no sheet.
        guard rows.count > 1 else { hideSheet(); return }
        let visible=state.screen.visibleFrame
        let resting=surface.restingFrame
        let maxWidth=max(200, magnifyPortrait ? visible.maxX-resting.maxX-20 : visible.width-24)
        let maxHeight=max(120, magnifyPortrait ? visible.height-24 : visible.maxY-resting.maxY-16)
        var rows=rows
        func fit()->(size:NSSize,cards:[NSRect]) {
            SwitcherPreviews.layout(aspects: rows.map { $0.size.height > 0 ? $0.size.width/$0.size.height : 1.5 },maxWidth:maxWidth,maxHeight:maxHeight)
        }
        var layout=fit()
        while layout.size.width > maxWidth, rows.count > 2 { rows.removeLast(); layout=fit() }
        let size=layout.size
        let place=groupPlace(size:size,resting:resting,visible:visible)
        let fresh=groupPanel == nil
        let panel:NSPanel
        if let existing=groupPanel { panel=existing } else {
            panel=NSPanel(contentRect:Self.seed(of:place.frame,toward:place.anchor,scale:0.86),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isOpaque=false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents=true
            panel.level=surface.panel.level
            panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
            panel.hasShadow=true
            let glass=NSGlassEffectView(frame:NSRect(origin:.zero,size:panel.frame.size))
            glass.cornerRadius=26
            // frosted and darkened: with clear glass the text behind ran through the pictures
            glass.style = .regular
            glass.tintColor = NSColor.black.withAlphaComponent(0.35)
            panel.appearance = NSAppearance(named:.darkAqua)
            let host=NSView(frame:glass.bounds)
            host.wantsLayer=true
            host.layer?.masksToBounds=true
            host.layer?.cornerRadius=26
            glass.contentView=host
            panel.contentView=glass
            panel.alphaValue=0
            groupPanel=panel
        }
        guard let host=(panel.contentView as? NSGlassEffectView)?.contentView else { return }
        if sheetHidden && !fresh { panel.setFrame(place.frame,display:false) }
        sheetHidden=false
        sheetKey=Self.key(rows)
        // New cards sit at the bottom middle of the sheet (the edge nearest the tile) while it reshapes around them.
        let start=panel.frame.size
        let content=NSView(frame:NSRect(x:(start.width-size.width)/2,y:0,width:size.width,height:size.height))
        content.autoresizingMask=[.minXMargin,.maxXMargin,.maxYMargin]
        content.wantsLayer=true
        let lens=NSView(frame:.zero)
        lens.wantsLayer=true
        lens.layer?.cornerRadius=16
        lens.layer?.backgroundColor=NSColor.white.withAlphaComponent(0.16).cgColor
        lens.layer?.borderColor=NSColor.white.withAlphaComponent(0.35).cgColor
        lens.layer?.borderWidth=1
        lens.alphaValue=0
        content.addSubview(lens)
        choices=rows
        choiceViews=[]
        choiceRects=[]
        groupPictures=[:]

        for (i,item) in rows.enumerated() {
            let frame=layout.cards[i]
            let (card,picture)=SwitcherPreviews.card(frame:frame,title:item.title,image:thumbnails[item.id],icon:item.app.icon,minimized:item.minimized)
            groupPictures[item.id]=picture
            content.addSubview(card)
            choiceViews.append(card)
            choiceRects.append(frame)
        }
        groupContent?.removeFromSuperview()
        content.alphaValue=fresh || groupShown == groupOwner ? 1 : 0
        // stays centred while the sheet reshapes around it
        content.setFrameOrigin(NSPoint(x:(host.bounds.width-content.frame.width)/2,y:0))
        content.autoresizingMask=[.minXMargin,.maxXMargin]
        host.addSubview(content)
        groupContent=content
        groupShown=groupOwner
        groupLens=lens
        groupFrame=place.frame
        groupAnchor=place.anchor
        groupHighlight=nil
        panel.orderFrontRegardless()
        animate(fresh ? 0.2 : 0.14) {
            panel.animator().setFrame(place.frame,display:true)
            panel.animator().alphaValue=1
            content.animator().alphaValue=1
        }
        updateGroup(state.pointer)
    }
    private func windowAction(_ i:Int,quit:Bool) {
        let choice=choices[i]
        if quit {
            clearGroup()
            _=choice.app.terminate()
            dismiss()
        } else {
            windows.async {
                if let b=axAttr(choice.element,kAXCloseButtonAttribute),CFGetTypeID(b)==AXUIElementGetTypeID() {
                    AXUIElementPerformAction(b as! AXUIElement,kAXPressAction as CFString)
                }
            }
            // List again once the app has really removed the window.
            let token=groupGeneration
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
                if self?.groupGeneration == token { self?.groupOwner=nil }
            }
        }
    }
    private func chooseWindow(_ i:Int) {
        let choice=choices[i]
        dismiss(.commit)
        choice.app.unhide()
        choice.app.activate(options:[])
        windows.async {
            let w=choice.element
            if choice.minimized { AXUIElementSetAttributeValue(w,kAXMinimizedAttribute as CFString,kCFBooleanFalse) }
            AXUIElementSetAttributeValue(w,kAXMainAttribute as CFString,kCFBooleanTrue)
            AXUIElementPerformAction(w,kAXRaiseAction as CFString)
        }
    }
    func middleAt(_ point:CGPoint,quit:Bool)->Bool {
        guard session != nil, engaged else { return false }
        if let i=groupHit(point) { windowAction(i,quit:quit); return true }
        guard let i=tile(at:point) else { return true }
        session?.selection.index=i
        if quit { performOnSelection(sound:"quit") { $0.terminate() } }
        else { performOnSelection(sound:"hide") { $0.hide() } }
        scheduleRender()
        return true
    }
    private func click(at point: CGPoint) -> (() -> Void)? {
        guard session != nil else { return nil }
        if !engaged { dismiss(); return nil }   // no panel was ever shown: the click is just a click
        if let i=groupHit(point) { return { self.chooseWindow(i) } }
        if overLoadingSheet(point) { return {} }
        guard let index = tile(at: point) else { dismiss(); return nil }
        return {
            self.session?.selection.index = index
            self.commit(at: point, clicked: true)
        }
    }

    /// The events `filter` has sent on: ⌘ let go, ⌘Tab, and the keys of the open panel.
    private func handle(_ event: CGEvent) {
        if event.type == .flagsChanged {
            if session != nil { commit(at: event.location, clicked: false) }
            return
        }
        guard event.flags.contains(.maskCommand) else { if session != nil { sessionEnded() }; return }  // a missed key-up must never turn plain Q or W into a quit or hide
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        let first = session == nil
        if first {
            guard key == kVK_Tab, flags == .maskCommand || flags == [.maskCommand, .maskShift],
                  open(at: event.location, reversed: flags.contains(.maskShift)) else { return }
        } else {
            if [kVK_ANSI_H,kVK_ANSI_Q,kVK_ANSI_W].contains(key), event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            if (key == kVK_ANSI_W || key == kVK_ANSI_Q), let i=groupHit(event.location) {
                if event.getIntegerValueField(.keyboardEventAutorepeat)==0 { windowAction(i,quit:key == kVK_ANSI_Q) }
                return
            }
            if (key == kVK_ANSI_W || key == kVK_ANSI_Q), overLoadingSheet(event.location) { return }
            switch key {
            case kVK_Tab: session?.selection.advance(flags.contains(.maskShift) ? -1 : 1)
            case kVK_LeftArrow, kVK_UpArrow, kVK_ANSI_Grave: session?.selection.advance(-1)
            case kVK_RightArrow, kVK_DownArrow: session?.selection.advance(1)
            case kVK_Escape: dismiss()
            case kVK_Return, kVK_ANSI_KeypadEnter: commit(at: event.location, clicked: false)
            case kVK_ANSI_H, kVK_ANSI_W: performOnSelection(sound: "hide") { $0.hide() }
            case kVK_ANSI_Q: performOnSelection(sound: "quit") { $0.terminate() }
            default: return
            }
        }
        cursorDriven = false
        if !first { engage(); scheduleRender() }
    }

    private func open(at point: CGPoint, reversed: Bool) -> Bool {
        focusRequest = UUID()
        let workspace = NSWorkspace.shared
        if let front = workspace.frontmostApplication { record(front) }
        // Helper processes whose path contains a hidden fragment (defaults switcherHiddenPaths) never get a tile.
        let hiddenPaths = UserDefaults.standard.stringArray(forKey: "switcherHiddenPaths") ?? []
        let running = workspace.runningApplications.filter {
            app in app.activationPolicy == .regular && !app.isTerminated && !hiddenPaths.contains { app.executableURL?.path.contains($0) ?? false }
        }
        let byPID = Dictionary(running.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let seen = Set(recent)
        let ordered = recent.compactMap { byPID[$0] } + running.filter { !seen.contains($0.processIdentifier) }
        var leaders:[String:pid_t]=[:]
        instances.removeAll()
        let apps=ordered.filter { item in
            let key=item.bundleIdentifier ?? item.bundleURL?.standardizedFileURL.path ?? "pid-\(item.processIdentifier)"
            if let leader=leaders[key] { instances[leader,default:[]].append(item);return false }
            leaders[key]=item.processIdentifier
            instances[item.processIdentifier]=[item]
            return true
        }
        guard !apps.isEmpty, let screen = screen(at: point) ?? NSScreen.main else { return false }
        var selection = SwitcherSelection(index: workspace.frontmostApplication?.processIdentifier == apps.first?.processIdentifier ? 0 : apps.count - 1, count: apps.count)
        selection.advance(reversed ? -1 : 1)
        revealTimer?.invalidate()
        revealTimer = nil
        departingPanel?.orderOut(nil)
        departingPanel = nil
        clearQuitAnimation()
        openedAt = CACurrentMediaTime()
        session = Session(apps: apps, selection: selection, screen: screen, pointer: point)
        engaged = false
        openOrigin = point
        holdTimer?.invalidate()
        let hold = Timer(timeInterval: Self.holdToOpen, repeats: false) { [weak self] _ in self?.engage() }
        RunLoop.main.add(hold, forMode: .common)
        holdTimer = hold
        startLink(on: screen)
        return true
    }

    /// The user showed intent (held ⌘, pressed another key, moved the cursor): build and show the full panel now.
    private func engage() {
        holdTimer?.invalidate()
        holdTimer = nil
        guard session != nil, !engaged else { return }
        engaged = true
        scheduleRender()
    }

    /// Drive hover, magnification and drift from the display's own refresh (ProMotion included), not a fixed timer.
    private func startLink(on screen: NSScreen) {
        link?.invalidate()
        let link = screen.displayLink(target: self, selector: #selector(linkTick(_:)))
        let top = Float(max(60, screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, top), maximum: top, preferred: top)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func linkTick(_ link: CADisplayLink) {
        guard self.link === link, session != nil else { return }
        let now = CACurrentMediaTime()
        if !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
            // Give the normal flagsChanged event two frames to arrive. Never
            // commit a stale selection after a lost release or a sleep cycle.
            if let since = missingCommandSince {
                if now - since > 0.085 { sessionEnded(); return }
            } else { missingCommandSince = now }
        } else { missingCommandSince = nil }
        if let point = CGEvent(source: nil)?.location { followCursor(to: point); updateGroup(point) }
        tickMagnify()
        keepArrow()
    }

    /// While the switcher is up the pointer is a plain arrow, not whatever the app underneath left behind (a hand over a link).
    private static let allowBackgroundCursor: Void = {
        typealias Main = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let h = dlopen(nil, RTLD_NOW), let m = dlsym(h, "CGSMainConnectionID"), let f = dlsym(h, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(m, to: Main.self)()
        _ = unsafeBitCast(f, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()
    private var loggedCursor = false
    private func keepArrow() {
        guard engaged, fadingPanel == nil else { loggedCursor = false; return }
        _ = Self.allowBackgroundCursor
        if !loggedCursor { loggedCursor = true; if NSCursor.currentSystem != NSCursor.arrow { mtlog("app switcher: pointer was not an arrow, forced") } }
        NSCursor.arrow.set()
    }

    /// Dock-style magnification: continuous falloff around the cursor (or the keyboard selection), smoothed per frame.
    private func tickMagnify() {
        guard let surface, let current = session, !magnifyRects.isEmpty else { return }
        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - (magnifyClock == 0 ? now - 1.0 / 120 : magnifyClock)))
        magnifyClock = now
        let portrait = magnifyPortrait, side = magnifySide
        let local = cocoa(current.pointer)
        let inside = surface.panel.frame.insetBy(dx: -6, dy: -6).contains(local)
        if inside && fadingPanel == nil, current.pointer != lastMagnifyPointer { cursorDriven = true }
        lastMagnifyPointer = current.pointer
        let focus: CGFloat? = cursorDriven && inside
            ? (portrait ? local.y - surface.panel.frame.minY : local.x - surface.panel.frame.minX) : nil
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Drift toward the cursor by shifting the pill's contents (the window itself can only sit on whole pixels,
        // which made it step). Layer positions are sub-pixel, so this glides.
        if !reduce, revealTimer == nil, fadingPanel == nil, panelGoal == nil {
            let rest = surface.restingFrame
            let reach = max(rest.width, rest.height) * 0.9
            let pull = CGPoint(x: max(-1, min(1, (local.x - rest.midX) / reach)), y: max(-1, min(1, (local.y - rest.midY) / reach)))
            let wanted = CGPoint(x: pull.x * 1.6, y: pull.y * 1.6)
            let drift = 1 - exp(-dt * 7)
            driftOffset = CGPoint(x: driftOffset.x + (wanted.x - driftOffset.x) * drift, y: driftOffset.y + (wanted.y - driftOffset.y) * drift)
            let origin = CGPoint(x: -driftOffset.x, y: -driftOffset.y)
            if surface.canvas.bounds.origin != origin {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                surface.canvas.bounds = CGRect(origin: origin, size: surface.canvas.bounds.size)
                CATransaction.commit()
            }
        }
        let grow = reduce ? 1 : 1 - exp(-dt * 38)      // quick to swell
        let relax = reduce ? 1 : 1 - exp(-dt * 10)      // settles back a bit slower than it swells
        for (pid, entry) in magnifyRects {
            guard let icon = surface.icons[pid] else { continue }
            let rect = entry.rect
            let centre = portrait ? rect.midY : rect.midX
            // Only the icon under the cursor (or the keyboard selection) grows; gaps magnify nothing.
            let target: CGFloat
            if let focus {
                // Hysteresis: once an icon is hovered it stays hovered until the cursor is clearly outside it,
                // so sitting on an edge can't flicker it between sizes.
                let margin: CGFloat = hoverSticky == pid ? 3 : 0
                let over = abs(focus - centre) <= side / 2 + margin
                if over { if hoverSticky != pid { hoverSticky = pid } } else if hoverSticky == pid { hoverSticky = nil }
                target = over ? 1.045 : 1
            } else {
                target = entry.index == current.selection.index ? 1.045 : 1
            }
            if entry.index == current.selection.index {
                let beforeChip = chipScale
                let wanted: CGFloat = target
                chipScale = beforeChip + (wanted - beforeChip) * (wanted > beforeChip ? grow : relax)
            }
            let before = magnifyScale[pid] ?? 1
            let value = before + (target - before) * (target > before ? grow : relax)
            magnifyScale[pid] = value
        }
        magnifySelected = current.selection.index
        tickDeparting(surface, now: now, dt: dt)
        if let entry = magnifyRects.first(where: { $0.value.index == current.selection.index }) {
            // follow the selected icon's own (gliding) centre so the lens never runs ahead of it
            let target = entry.value.rect
            let goal = iconCentre[entry.key] ?? CGPoint(x: target.midX, y: target.midY)
            if let c = lensCentre, !reduce {
                let follow = 1 - exp(-dt * 24)   // fast in, slow out
                lensCentre = CGPoint(x: c.x + (goal.x - c.x) * follow, y: c.y + (goal.y - c.y) * follow)
            } else { lensCentre = goal }
        }
        glideDt = dt
        placeIcons(surface)
    }

    /// Drives the leaving icons (zoom-out + fade, ~0.26 s, fade done by 75 %) and the pill narrowing around the rest.
    private func tickDeparting(_ surface: Surface, now: CFTimeInterval, dt: CGFloat) {
        let resting = surface.restingFrame
        departing.removeAll { d in
            let t = min(1, (now - d.began) / Self.departDuration)
            if t >= 1 { d.icon.removeFromSuperview(); return true }
            let e = 1 - pow(1 - t, 3)
            let side = d.side * (1 - 0.42 * e)
            d.icon.frame = NSRect(x: d.centre.x - side / 2, y: d.centre.y - side / 2, width: side, height: side)
            let u = min(1, t / 0.78)   // fade is finished a little before the zoom-out ends
            d.icon.alphaValue = 1 - u * u * (3 - 2 * u)
            return false
        }
        guard let goal = panelGoal else { return }
        var f = panelCursor ?? surface.panel.frame
        if now >= glideHold {
            let k = 1 - exp(-dt * 12)
            func step(_ a: CGFloat, _ b: CGFloat) -> CGFloat { abs(b - a) < 1.0 ? b : a + (b - a) * k }
            f = NSRect(x: step(f.minX, goal.minX), y: step(f.minY, goal.minY), width: step(f.width, goal.width), height: step(f.height, goal.height))
        }
        let done = f == goal
        panelCursor = done ? nil : f
        let real = NSRect(x: f.minX.rounded(), y: f.minY.rounded(), width: f.width.rounded(), height: f.height.rounded())
        if surface.panel.frame != real { surface.panel.setFrame(real, display: true) }
        let actual = surface.panel.frame
        // keep the icons still on screen while the window changes under them (same trick the open/commit reveal uses)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        surface.canvas.bounds = CGRect(origin: CGPoint(x: actual.minX - resting.minX, y: actual.minY - resting.minY), size: actual.size)
        CATransaction.commit()
        if done { panelGoal = nil }
    }

    /// Where the Dock sits on a display (its edge midpoint): where the pill comes out of and goes back into.
    private func dockPoint(for frame: NSRect) -> CGPoint {
        guard let screen = NSScreen.screens.first(where: { $0.frame == frame }) else { return CGPoint(x: frame.midX, y: frame.minY) }
        let f = screen.frame
        switch NativeDockEdges.edge(for: screen) {
        case .left: return CGPoint(x: f.minX, y: f.midY)
        case .right: return CGPoint(x: f.maxX, y: f.midY)
        case .bottom: return CGPoint(x: f.midX, y: f.minY)
        }
    }

    /// Lays out every icon (and the selection lens) from the current magnify scales and the spread progress.
    /// spread 0 = all icons bunched under the selected tile, 1 = in their slots.
    private var glideDt: CGFloat = 1.0 / 60
    private func placeIcons(_ surface: Surface) {
        let side = magnifySide
        for (pid, entry) in magnifyRects {
            guard let icon = surface.icons[pid] else { continue }
            let rect = entry.rect
            let sp: CGFloat = 1   // icons are not animated; the glass window opens around them
            let value = magnifyScale[pid] ?? 1
            let grown = side * value * (0.5 + 0.5 * sp)
            let tx = spreadCenter.x + (rect.midX - spreadCenter.x) * sp
            let ty = spreadCenter.y + (rect.midY - spreadCenter.y) * sp
            // Fast in, slow out toward the slot (no overshoot); held a beat so a leaving icon finishes its zoom-out first.
            var centre = iconCentre[pid] ?? CGPoint(x: tx, y: ty)
            if CACurrentMediaTime() >= glideHold {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { centre = CGPoint(x: tx, y: ty) } else {
                    let k = 1 - exp(-glideDt * 11)
                    centre = CGPoint(x: centre.x + (tx - centre.x) * k, y: centre.y + (ty - centre.y) * k)
                    if hypot(tx - centre.x, ty - centre.y) < 0.15 { centre = CGPoint(x: tx, y: ty) }
                }
            }
            iconCentre[pid] = centre
            let cx = centre.x, cy = centre.y
            let frame = NSRect(x: cx - grown / 2, y: cy - grown / 2, width: grown, height: grown)
            icon.alphaValue = min(1, sp * 1.7)
            if entry.index == magnifySelected {
                // The lens hugs the grown icon: same centre, 7 % larger on every side, corner radius in proportion.
                let chipSide = side * chipScale * (0.5 + 0.5 * sp)
                let lc = lensCentre ?? CGPoint(x: cx, y: cy)
                let chip = NSRect(x: lc.x - chipSide * 0.57, y: lc.y - chipSide * 0.57, width: chipSide * 1.14, height: chipSide * 1.14)
                if surface.highlight.frame != chip {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    surface.highlight.frame = chip
                    if #available(macOS 26, *), let lens = surface.highlight as? NSGlassEffectView {
                        lens.cornerRadius = chip.width * 0.28
                        (lens.contentView as? GlassRimView)?.radius = chip.width * 0.28
                    }
                    CATransaction.commit()
                }
                surface.highlight.alphaValue = min(1, max(0, (sp - 0.25) * 2))
            }
            if abs(icon.frame.width - frame.width) > 0.01 || abs(icon.frame.minX - frame.minX) > 0.01 || abs(icon.frame.minY - frame.minY) > 0.01 {
                icon.frame = frame
            }
        }
    }


    private func scheduleRender() {
        guard session != nil, engaged, !renderQueued else { return }
        renderQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderQueued = false
            guard self.engaged else { return }
            self.render()
        }
    }

    private func followCursor(to point: CGPoint) {
        guard let current = session, current.pointer != point, let next = screen(at: point) else { return }
        session?.pointer = point
        if !engaged, CACurrentMediaTime() - lastCommitAt > 1.0, hypot(point.x - openOrigin.x, point.y - openOrigin.y) > Self.moveToOpen { engage() }
        if !engaged, CACurrentMediaTime() - lastCommitAt <= 1.0 { openOrigin = point }   // follow the glide so only movement after it settles counts
        if current.screen.frame != next.frame {
            session?.screen = next
            startLink(on: next)
            scheduleRender()
        } else if fadingPanel == nil, let index = tile(at: point), index != current.selection.index {
            session?.selection.index = index
            scheduleRender()
        }
    }

    private func tile(at point: CGPoint) -> Int? {
        guard let surface else { return nil }
        let location = cocoa(point)
        guard surface.panel.frame.contains(location) else { return nil }
        return surface.hitAreas.first {
            $0.value.offsetBy(dx: surface.panel.frame.minX, dy: surface.panel.frame.minY).contains(location)
        }?.key
    }

    /// `clicked`: the user clicked a tile, so the app's window comes to the display under the cursor. Otherwise
    /// (⌘ released / Return) the window stays where it is, gets focus, and the cursor goes to it.
    private func commit(at eventPoint: CGPoint, clicked: Bool) {
        guard let snapshot = session else { return }
        let point = CGEvent(source: nil)?.location ?? eventPoint
        if let i=groupHit(point) { chooseWindow(i); return }
        let screen = screen(at: point) ?? snapshot.screen
        let app = snapshot.apps[snapshot.selection.index]
        // Where the window pops out from: the chosen icon (Quartz coordinates), or the middle of the display when no panel was shown.
        var popAnchor: CGPoint? = nil
        if let surface, let area = surface.hitAreas[snapshot.selection.index] {
            let r = area.offsetBy(dx: surface.panel.frame.minX, dy: surface.panel.frame.minY)
            popAnchor = CGPoint(x: r.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.midY)
        } else {
            let f = snapshot.screen.frame
            popAnchor = CGPoint(x: f.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - f.midY)
        }
        // A quick ⌘Tab-and-release to the previous app (the constant back-and-forth) gets its own swap animation.
        // Never engaged (no panel was shown): the previous app gets a small two-icon swap; anything else just switches, silently.
        lastCommitAt = CACurrentMediaTime()
        let request = UUID()
        focusRequest = request
        let direct = !clicked && !engaged && snapshot.selection.index == 1
        let quickFlip = !clicked && engaged && snapshot.selection.index == 1 && CACurrentMediaTime() - openedAt < 0.4
        if direct {
            // Built and started before the switch itself: put off to a later turn, a busy Mac showed the swap long after the
            // other app was already there. (`commit` runs on the main thread's own turn, never inside an event tap.)
            dismiss()
            flipping = true
            session = snapshot
            suppressOpenReveal = true
            render()
            suppressOpenReveal = false
            dismiss(.flip, direct: true)
            flipping = false
            CATransaction.flush()
        } else {
            dismiss(quickFlip ? .flip : .commit)
        }
        guard !app.isTerminated else { return }
        let displays = NSScreen.screens.map(display(for:))
        if app.isHidden { app.unhide() }
        _ = app.activate(options: [])
        bringForward(app, target: display(for: screen), displays: displays, request: request, attempt: 0, moveWindow: clicked, anchor: popAnchor)
    }

    private func bringForward(_ app: NSRunningApplication, target: SwitcherDisplay,
                              displays: [SwitcherDisplay], request: UUID, attempt: Int, moveWindow: Bool, anchor: CGPoint?) {
        guard focusRequest == request, !app.isTerminated else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let latest = latestFocus
        // This app's own windows (Settings) are AppKit's, so their calls belong on the main thread.
        (app.processIdentifier == getpid() ? DispatchQueue.main : windows).async { [weak self] in
            guard latest.value == request else { return }
            AXUIElementSetMessagingTimeout(element, 0.12)
            let preferred = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].compactMap { key -> AXUIElement? in
                guard let value = axAttr(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                return (value as! AXUIElement)
            }
            let listed = axAttr(element, kAXWindowsAttribute) as? [AXUIElement]
            let candidates = preferred + (listed ?? []).filter {
                (axAttr($0, kAXSubroleAttribute) as? String) != "AXFloatingWindow"
            }
            let window = candidates.first { (axAttr($0, kAXMinimizedAttribute) as? Bool) != true } ?? candidates.first
            var raised = false
            if let window {
                // a slow app can take long enough that another switch has been made meanwhile: check before every change
                if latest.value == request, (axAttr(window, kAXMinimizedAttribute) as? Bool) == true {
                    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                if latest.value == request, !app.isActive { _ = app.activate(options: []) }
                if latest.value == request { AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue) }
                raised = latest.value == request && AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
                    && (axAttr(window, kAXMinimizedAttribute) as? Bool) != true
            }
            DispatchQueue.main.async {
                guard let self, self.focusRequest == request, !app.isTerminated else { return }
                if let window {
                    if raised && app.isActive {
                        if moveWindow { self.place(app, on: target, connectedDisplays: displays, selected: window) } else { self.pointCursor(at: window, app: app, anchor: anchor) }
                        return
                    }
                }
                // Finder with no window on screen (closed, or none on this Space): ⌘Tab alone leaves just the desktop, so open one like the Dock icon would.
                if attempt >= 2, app.bundleIdentifier == "com.apple.finder", app.isActive, self.finderWindowRequest != request,
                   !self.hasOnScreenWindow(pid: app.processIdentifier) {
                    self.finderWindowRequest = request
                    self.postCommandN(to: app.processIdentifier)
                }
                if attempt == 1, (!app.isActive || (window == nil && listed?.isEmpty == true)), let url = app.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    config.createsNewApplicationInstance = false
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
                }
                if attempt < 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        self.bringForward(app, target: target, displays: displays, request: request, attempt: attempt + 1, moveWindow: moveWindow, anchor: anchor)
                    }
                } else if let window, app.isActive {
                    if moveWindow { self.place(app, on: target, connectedDisplays: displays, selected: window) } else { self.pointCursor(at: window, app: app, anchor: anchor) }
                }
            }
        }
    }


    // MARK: window pop-out
    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let windowImage: WindowImageFn? = {
        // CGWindowListCreateImage is marked obsolete in the SDK but still ships; resolve it at run time (synchronous, unlike ScreenCaptureKit).
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(f, to: WindowImageFn.self)
    }()
    private var popPanel: NSPanel?

    /// The window you land in grows out of the icon you chose, on a fast-in, slow-out curve (no overshoot), over the scene it came from.
    /// Done with pictures of the window and of what is behind it, laid over the real window; the real one is already in front underneath.
    func popOut(_ window: AXUIElement, app: NSRunningApplication, anchor: CGPoint?) {
        guard UserDefaults.standard.bool(forKey: "SwitcherPopOut"), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let anchor, let capture = Self.windowImage,
              CGPreflightScreenCaptureAccess(), (axAttr(window, "AXFullScreen") as? Bool) != true,
              let frame = self.frame(of: window), frame.width >= 160, frame.height >= 100 else { return }
        let pid = app.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let info = list.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 &&
                  { guard let b = $0[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                    return abs((b["X"] ?? -9e9) - frame.minX) < 3 && abs((b["Y"] ?? -9e9) - frame.minY) < 3 && abs((b["Width"] ?? 0) - frame.width) < 3 }($0)
              }), let number = info[kCGWindowNumber as String] as? UInt32 else { return }
        let margin: CGFloat = 60
        let backRect = frame.insetBy(dx: -margin, dy: -margin)
        guard let front = capture(.null, 8, number, 1 | 8)?.takeRetainedValue(),            // the window alone, rounded corners kept
              let back = capture(backRect, 4, number, 8)?.takeRetainedValue() else { return }  // everything behind it
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: centre.x, y: top - centre.y)) }) else { return }

        popPanel?.orderOut(nil)
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.ignoresMouseEvents = true
        panel.level = .popUpMenu; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size)); root.wantsLayer = true
        panel.contentView = root
        // Cocoa (bottom-left) rects inside the panel.
        func local(_ q: CGRect) -> CGRect { CGRect(x: q.minX - screen.frame.minX, y: (top - q.maxY) - screen.frame.minY, width: q.width, height: q.height) }
        let backLayer = CALayer(); backLayer.frame = local(backRect); backLayer.contents = back; backLayer.contentsGravity = .resize
        let winRect = local(frame)
        let frontLayer = CALayer(); frontLayer.contents = front; frontLayer.contentsGravity = .resize
        let a = CGPoint(x: anchor.x - screen.frame.minX, y: (top - anchor.y) - screen.frame.minY)   // anchor in panel coordinates
        frontLayer.bounds = CGRect(origin: .zero, size: winRect.size)
        frontLayer.anchorPoint = CGPoint(x: (a.x - winRect.minX) / winRect.width, y: (a.y - winRect.minY) / winRect.height)
        frontLayer.position = a
        root.layer?.addSublayer(backLayer); root.layer?.addSublayer(frontLayer)
        panel.orderFrontRegardless()
        popPanel = panel

        let duration = 0.3
        let ease = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak panel] in
            panel?.orderOut(nil); if self?.popPanel === panel { self?.popPanel = nil }
        }
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.66; grow.toValue = 1
        grow.duration = duration; grow.timingFunction = ease
        let rise = CABasicAnimation(keyPath: "opacity"); rise.fromValue = 0; rise.toValue = 1
        rise.duration = duration * 0.55; rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        frontLayer.add(grow, forKey: "grow"); frontLayer.add(rise, forKey: "rise")
        // Hold the old scene until the window has nearly landed, then let the real window (and its shadow) through.
        let clear = CABasicAnimation(keyPath: "opacity"); clear.fromValue = 1; clear.toValue = 0
        clear.beginTime = CACurrentMediaTime() + duration * 0.82; clear.duration = duration * 0.18 + 0.04
        clear.fillMode = .both; clear.isRemovedOnCompletion = false
        backLayer.add(clear, forKey: "clear")
        CATransaction.commit()
        mtlog("app switcher: window pop-out")
    }

    private var finderWindowRequest: UUID?

    /// True when the app has a normal-sized, normal-level window visible on the current Space (the desktop itself sits below level 0).
    private func hasOnScreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 &&
            (($0[kCGWindowAlpha as String] as? Double) ?? 1) > 0.05 &&
            { guard let b = $0[kCGWindowBounds as String] as? [String: CGFloat] else { return false }; return (b["Width"] ?? 0) >= 120 && (b["Height"] ?? 0) >= 80 }($0)
        }
    }

    private func postCommandN(to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 45, keyDown: down)
            event?.flags = .maskCommand
            event?.postToPid(pid)
        }
    }

    private let cursorGlider = CursorGlider()

    /// Carries the cursor to `target` along a path that stays on real screens, frame-synced, on the user's ease (cubic-bezier 0.16, 0, 0, 1).
    private func glideCursor(from start: CGPoint, to target: CGPoint) {
        cursorGlider.glide(from: start, to: target)
    }

    /// Moves the cursor onto the focused window (unless it is already over it).
    private func pointCursor(at window: AXUIElement, app: NSRunningApplication, anchor: CGPoint?) {
        popOut(window, app: app, anchor: anchor)
        let request = focusRequest
        windows.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, let frame = self.frame(of: window) else { return }
            let now = CGEvent(source: nil)?.location ?? .zero
            let centre = CGPoint(x: frame.midX, y: frame.midY)
            // Only when the window is on another display: glide the cursor there (fast-in, slow-out). Same display: leave the cursor alone.
            func displayID(_ p: CGPoint) -> CGDirectDisplayID? {
                var id: CGDirectDisplayID = 0, n: UInt32 = 0
                return CGGetDisplaysWithPoint(p, 1, &id, &n) == .success && n > 0 ? id : nil
            }
            guard let to = displayID(centre), displayID(now) != to else { return }
            DispatchQueue.main.async { guard self.focusRequest == request, self.session == nil, app.isActive else { return }; self.glideCursor(from: now, to: centre) }
            mtlog("app switcher: cursor gliding to the other display")
        }
    }

    private func performOnSelection(sound: String = "", _ action: (NSRunningApplication) -> Bool) {
        guard var snapshot = session, action(snapshot.apps[snapshot.selection.index]) else { return }
        snapshot.apps.remove(at: snapshot.selection.index)
        guard !snapshot.apps.isEmpty else { dismiss(); return }
        snapshot.selection.count = snapshot.apps.count
        snapshot.selection.index = min(snapshot.selection.index, snapshot.apps.count - 1)
        session = snapshot
    }

#if SWITCHER_HARNESS
    // Test-only (compiled into the separate harness, never the app): drive a session without keys, mouse or taps.
    var testRows: [String] = []
    var testSession: Bool { session != nil }
    var testEngaged: Bool { engaged }
    var testClean: Bool { session == nil && link == nil && listingWork == nil && thumbnails.isEmpty && holdTimer == nil }
    func testInput(_ type: CGEventType, _ event: CGEvent) -> Bool {
        defer { RunLoop.main.run(mode: .common, before: Date()) }
        return filter(type, event)
    }
    func testPause() { pauseInput() }
    func testOpen(_ apps: [NSRunningApplication], on screen: NSScreen) {
        var sel = SwitcherSelection(index: 0, count: apps.count); sel.index = min(1, apps.count - 1)
        session = Session(apps: apps, selection: sel, screen: screen, pointer: CGPoint(x: 0, y: 0))
        startLink(on: screen)
        render()
    }
    func testQuit(index: Int) { session?.selection.index = index; performOnSelection { $0.terminate() }; render() }
    func testSample(_ label: String) {
        guard let surface else { return }
        let ic = surface.icons.sorted { $0.key < $1.key }.map { String(format: "%d:%.1f/%.0f/%.2f", $0.key, $0.value.frame.midX, $0.value.frame.width, $0.value.alphaValue) }.joined(separator: " ")
        let dp = departing.map { String(format: "D:%.1f/%.0f/%.2f", $0.icon.frame.midX, $0.icon.frame.width, $0.icon.alphaValue) }.joined(separator: " ")
        testRows.append(String(format: "%@ t=%.3f panelW=%.1f x=%.1f goal=%@ rest=%@ | %@ %@", label, CACurrentMediaTime(), surface.panel.frame.width, surface.panel.frame.minX, panelGoal.map { "\($0.minX),\($0.width)" } ?? "nil", "\(surface.restingFrame.minX),\(surface.restingFrame.width)", ic, dp))
    }
    func testSnapshot(to path: String) {
        guard let canvas = surface?.canvas, let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return }
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    var testWindowID: CGWindowID { CGWindowID(surface?.panel.windowNumber ?? 0) }
#endif

    private func clearQuitAnimation() {
        for d in departing { d.icon.removeFromSuperview() }
        departing.removeAll(); iconCentre.removeAll(); panelGoal = nil; panelCursor = nil; glideHold = 0
    }

    private func dismiss(_ reason: Reveal = .cancel, direct: Bool = false) {
        clearGroup()
        captures.cancelAllOperations()
        thumbnails.removeAll()
        rowCache.removeAll()
        missingCommandSince = nil
        timer?.invalidate()
        holdTimer?.invalidate()
        holdTimer = nil
        engaged = false
        clearQuitAnimation()
        link?.invalidate()
        link = nil
        timer = nil
        session = nil
        if let surface {
            animateReveal(surface, toward: reason, direct: direct)
        }
        surface = nil
        glide = nil
        lensCentre = nil
        fadingPanel?.orderOut(nil)
        fadingPanel = nil
    }

    private func cocoa(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        let location = cocoa(point)
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    private func display(for screen: NSScreen) -> SwitcherDisplay {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func quartz(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        }
        return SwitcherDisplay(bounds: quartz(screen.frame), workArea: quartz(screen.visibleFrame))
    }

    private func render() {
        guard let session else { return }
        let workArea = session.screen.visibleFrame
        let portrait = session.screen.frame.height > session.screen.frame.width
        let pad: CGFloat = 13
        let gap: CGFloat = 10
        let dotRoom: CGFloat = 0
        let span = portrait ? workArea.height : workArea.width
        let fit = floor((span - 72 - 2 * pad + gap) / CGFloat(session.apps.count)) - gap
        let side = min(portrait ? 82 : 90, max(60, fit))
        let tile = CGSize(width: side, height: side)
        let tileSpan = portrait ? tile.height : tile.width
        let capacity = max(1, Int((span - 80 - 2 * pad + gap) / (tileSpan + gap)))
        let indices = session.selection.visibleIndices(capacity: capacity)
        let combined = tileSpan * CGFloat(indices.count) + gap * CGFloat(indices.count - 1) + 2 * pad
        let size = CGSize(width: portrait ? tile.width + 2 * pad + dotRoom : combined,
                          height: portrait ? combined : tile.height + 2 * pad + dotRoom)
        let frame = NSRect(x: workArea.midX - size.width / 2, y: workArea.midY - size.height / 2,
                           width: size.width, height: size.height).integral
        let old = surface
        let transfer = old.map { $0.screen != session.screen.frame } ?? false
        let newPanel = transfer || old == nil
        let panel = newPanel ? makePanel(frame) : old!.panel
        let previous = newPanel ? nil : old
        let background = previous?.canvas ?? NSView()
        let contentBounds = NSRect(origin: .zero, size: frame.size)
        if newPanel {
            iconCentre.removeAll()
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView(frame: contentBounds)
                glass.style = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .regular : .clear
                glass.cornerRadius = min(frame.width, frame.height) * 0.3
                glass.contentView = background
                panel.contentView = glass
            } else {
                let effect = NSVisualEffectView(frame: contentBounds)
                effect.material = .popover
                effect.blendingMode = .behindWindow
                effect.state = .active
                effect.addSubview(background)
                panel.contentView = effect
            }
        }
        if newPanel || (revealTimer == nil && previous?.restingFrame.size == frame.size) { background.frame = contentBounds }
        background.autoresizingMask = [.width, .height]
        let highlight: NSView
        if let existing = previous?.highlight { highlight = existing } else {
            let rim = GlassRimView()
            rim.radius = side * 0.3
            if #available(macOS 26, *) {
                let lens = NSGlassEffectView()
                lens.style = .clear
                lens.tintColor = NSColor.white.withAlphaComponent(0.03)
                lens.cornerRadius = side * 0.3
                lens.contentView = rim
                highlight = lens
            } else {
                highlight = rim
            }
            background.addSubview(highlight)
        }
        let animateSelection = previous != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        background.wantsLayer = true
        var icons: [pid_t: NSImageView] = [:]
        var areas: [Int: NSRect] = [:]
        magnifyRects.removeAll()
        magnifyPortrait = portrait
        magnifySide = side
        for (slot, index) in indices.enumerated() {
            let run = CGFloat(slot) * (tileSpan + gap)
            let rect = NSRect(x: portrait ? pad + dotRoom : pad + run,
                              y: portrait ? frame.height - pad - run - tile.height : pad + dotRoom,
                              width: tile.width, height: tile.height)
            let app = session.apps[index]
            let icon = previous?.icons[app.processIdentifier] ?? NSImageView()
            if icon.superview == nil {
                icon.image = app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.setAccessibilityLabel(appName(app))
                background.addSubview(icon)
            }
            let selected = index == session.selection.index
            if selected {
                moveHighlight(highlight, to: rect.insetBy(dx: -side * 0.07, dy: -side * 0.07), portrait: portrait, animate: animateSelection)
            }
            icon.wantsLayer = true
            // Frames are driven per frame by tickMagnify (cursor-reactive); this only records where each icon rests.
            magnifyRects[app.processIdentifier] = (rect, index)
            if magnifyScale[app.processIdentifier] == nil || icon.frame == .zero {
                magnifyScale[app.processIdentifier] = 1
                icon.frame = rect
            }
            icons[app.processIdentifier] = icon
            areas[index] = rect
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let previous {
            // everything below lives in the resting frame's canvas coordinates; the frame may have changed size, so re-anchor
            let shift = CGPoint(x: previous.restingFrame.minX - frame.minX, y: previous.restingFrame.minY - frame.minY)
            for (pid, c) in iconCentre { iconCentre[pid] = CGPoint(x: c.x + shift.x, y: c.y + shift.y) }
            for (pid, icon) in previous.icons where icons[pid] == nil {
                if reduceMotion { icon.removeFromSuperview() } else {
                    let live = iconCentre[pid] ?? CGPoint(x: icon.frame.midX + shift.x, y: icon.frame.midY + shift.y)
                    departing.append(Departing(icon: icon, centre: live, side: icon.frame.width, began: CACurrentMediaTime()))
                    glideHold = CACurrentMediaTime() + Self.glideDelay
                }
                iconCentre[pid] = nil
                magnifyScale[pid] = nil
            }
            if let c = lensCentre { lensCentre = CGPoint(x: c.x + shift.x, y: c.y + shift.y) }
        }
        surface = Surface(panel: panel, screen: session.screen.frame, restingFrame: frame, canvas: background, highlight: highlight, icons: icons, hitAreas: areas)
        if !newPanel {
            if !NSEqualRects(panel.frame, frame) && fadingPanel == nil && revealTimer == nil {
                if reduceMotion || (departing.isEmpty && panelGoal == nil) { panelGoal = nil; panelCursor = nil; panel.setFrame(frame, display: true) } else { panelGoal = frame }
            }
            return
        }
        fadingPanel?.orderOut(nil)
        fadingPanel = nil
        revealTimer?.invalidate()
        revealTimer = nil
        if let old, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // The pill flies to the other display: the new one leaves from where the old one was, the old one
            // rides to the new spot while it fades, so it reads as one object moving.
            // Switching displays: never resize or rotate a window in flight (that drew a cross). The old pill slides
            // a little toward the new display while it fades; the new one, already in its own orientation,
            // slides in from the side the cursor came from. Strictly one after the other, so only one is visible.
            let from = old.panel.frame
            let dx = frame.midX - from.midX, dy = frame.midY - from.midY
            let length = max(1, hypot(dx, dy))
            let nudge = CGPoint(x: dx / length * 36, y: dy / length * 36)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.07
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                old.panel.animator().setFrame(from.offsetBy(dx: nudge.x, dy: nudge.y), display: true)
                old.panel.animator().alphaValue = 0
            }, completionHandler: { old.panel.orderOut(nil) })
            panel.setFrame(frame.offsetBy(dx: -nudge.x, dy: -nudge.y), display: false)
            panel.alphaValue = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak panel] in
                guard let panel else { return }
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.9, 0.2, 1)
                    panel.animator().setFrame(frame, display: true)
                    panel.animator().alphaValue = 1
                }
            }
        } else {
            old?.panel.orderOut(nil)
            if let surface, !suppressOpenReveal { animateReveal(surface, toward: .open) }
        }
    }

    /// Scales the whole glass pill about its centre without changing the window (so nothing clips or relays out).
    private func scalePill(_ panel: NSPanel, _ scale: CGFloat) {
        guard let layer = panel.contentView?.layer else { return }
        let b = layer.bounds
        let transform = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(b.midX, b.midY, 0), scale, scale, 1), -b.midX, -b.midY, 0)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
    }

    /// `direct`: the panel was never shown (quick ⌘Tab tap). The flip then starts as the compact two-icon pill, already closed in, fading in over 70 ms.
    private func animateReveal(_ surface: Surface, toward phase: Reveal, direct: Bool = false) {
        let opening = phase == .open
        revealTimer?.invalidate()
        revealTimer = nil
        let panel = surface.panel
        if !opening { departingPanel = panel }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if opening { panel.orderFrontRegardless() } else { panel.orderOut(nil); departingPanel = nil }
            return
        }
        // Open: a centred square that expands into the pill. Esc: it splits into two halves that narrow away.
        // Choosing an app: every edge folds in to a square around that app's tile. Fast, a feel more than a thing.
        let full = surface.restingFrame
        let tile = surface.highlight.frame.offsetBy(dx: full.minX, dy: full.minY)
        let squareSide = min(full.width, full.height)
        let centred = CGRect(x: full.midX - squareSide / 2, y: full.midY - squareSide / 2, width: squareSide, height: squareSide)
        let tileSquare = full.width >= full.height
            ? CGRect(x: tile.midX - full.height / 2, y: full.minY, width: full.height, height: full.height)
            : CGRect(x: full.minX, y: tile.midY - full.width / 2, width: full.width, height: full.width)
        let pair = magnifyRects.values.filter { $0.index <= 1 }.map { $0.rect }
        let pairUnion = pair.dropFirst().reduce(pair.first ?? .zero) { $0.union($1) }
        let flipSize = pairUnion.insetBy(dx: -13, dy: -13).size
        // The compact pill closes in on the pill's own centre, not on where the two tiles happened to sit.
        let flipRect = CGRect(x: full.midX - flipSize.width / 2, y: full.midY - flipSize.height / 2, width: flipSize.width, height: flipSize.height)
        let flipShift = CGPoint(x: (full.width / 2) - pairUnion.midX, y: (full.height / 2) - pairUnion.midY)   // local coords: tiles → centre
        let start = direct ? flipRect : (opening ? centred : panel.frame)
        let end: CGRect = phase == .open ? full : (phase == .commit ? tileSquare : (phase == .flip ? flipRect : start))
        let started = CACurrentMediaTime()
        let duration = phase == .open ? 0.2 : (phase == .commit ? 0.15 : (phase == .flip ? 0.42 : 0.16))   // flip: 0.26 s swap + a soft zoom-out/fade that is finished by ~75 %
        let initialAlpha = direct ? 1.0 : (opening ? 0.0 : panel.alphaValue)
        spreadProgress = 1
        if opening {
            // Start already leaning toward the cursor, so nothing travels after the open finishes.
            let m = NSEvent.mouseLocation
            let reach = max(full.width, full.height) * 0.9
            let pull = CGPoint(x: max(-1, min(1, (m.x - full.midX) / reach)), y: max(-1, min(1, (m.y - full.midY) / reach)))
            driftOffset = CGPoint(x: pull.x * 1.6, y: pull.y * 1.6)
        }
        func draw(_ t: CGFloat) {
            let eased = 1 - pow(1 - t, 4)
            switch phase {
            case .open, .commit:
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * eased }
                let rect = CGRect(x: mix(start.minX, end.minX), y: mix(start.minY, end.minY),
                                  width: mix(start.width, end.width), height: mix(start.height, end.height)).integral
                panel.setFrame(rect, display: false)
                // Glass owns its content view's layout, so move the icons' common child instead.
                surface.canvas.bounds = CGRect(origin: CGPoint(x: rect.minX - full.minX - driftOffset.x, y: rect.minY - full.minY - driftOffset.y), size: rect.size)
                panel.alphaValue = opening ? 0.4 + 0.6 * min(1, t * 6) : initialAlpha * (1 - t * t * t)
            case .flip:
                // The two apps trade places on a small orbit while the pill closes in around just them, then it fades.
                // The swap and the pill closing in keep their original 0.26 s pace; the pill then eases out (about 6 % zoom-out + fade) instead of vanishing in the last 80 ms.
                let el = t * CGFloat(duration)
                let base = min(1, el / 0.26)
                let eased = 1 - pow(1 - base, 4)
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * eased }
                let rect = CGRect(x: mix(start.minX, end.minX), y: mix(start.minY, end.minY),
                                  width: mix(start.width, end.width), height: mix(start.height, end.height)).integral
                panel.setFrame(rect, display: false)
                surface.canvas.bounds = CGRect(origin: CGPoint(x: rect.minX - full.minX, y: rect.minY - full.minY), size: rect.size)
                let entries = magnifyRects.sorted { $0.value.index < $1.value.index }
                let a = entries.first { $0.value.index == 0 }, b = entries.first { $0.value.index == 1 }
                let horizontal = full.width >= full.height
                let swap = min(1, base / 0.8)
                let move = 1 - pow(1 - swap, 3)
                let arc = sin(CGFloat.pi * move) * magnifySide * 0.2
                if let a, let b {
                    func place(_ me: (key: pid_t, value: (rect: NSRect, index: Int)), toward other: NSRect, sign: CGFloat) {
                        guard let icon = surface.icons[me.key] else { return }
                        let closeIn = direct ? 1 : eased   // direct: the pill is already compact, so the tiles start centred
                        let cx = me.value.rect.midX + (other.midX - me.value.rect.midX) * move + flipShift.x * closeIn + (horizontal ? 0 : sign * arc)
                        let cy = me.value.rect.midY + (other.midY - me.value.rect.midY) * move + flipShift.y * closeIn + (horizontal ? sign * arc : 0)
                        let side = icon.frame.width
                        icon.frame = NSRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
                        if me.value.index == 1 {
                            let chip = side * 1.14
                            CATransaction.begin(); CATransaction.setDisableActions(true)
                            surface.highlight.frame = NSRect(x: cx - chip / 2, y: cy - chip / 2, width: chip, height: chip)
                            CATransaction.commit()
                        }
                    }
                    place(a, toward: b.value.rect, sign: -1)
                    place(b, toward: a.value.rect, sign: 1)
                }
                for (pid, entry) in magnifyRects where entry.index > 1 {
                    surface.icons[pid]?.alphaValue = direct ? 0 : max(0, 1 - base / 0.35)
                }
                let tail = min(1, max(0, (el - 0.18) / 0.135))   // starts as the swap lands, done at 0.315 s (75 % of 0.42 s)
                let soft = 1 - pow(1 - tail, 3)
                if let layer = panel.contentView?.layer {
                    let b = layer.bounds, k = 1 - 0.06 * soft
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    layer.transform = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(b.midX, b.midY, 0), k, k, 1), -b.midX, -b.midY, 0)
                    CATransaction.commit()
                }
                panel.alphaValue = initialAlpha * (1 - soft) * (direct ? min(1, el / 0.07) : 1)
            case .cancel:
                // Dismiss: a slight zoom out while fading, nothing cut away.
                guard let layer = panel.contentView?.layer else { return }
                let b = layer.bounds
                let scale = 1 - 0.06 * eased
                CATransaction.begin(); CATransaction.setDisableActions(true)
                layer.transform = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(b.midX, b.midY, 0), scale, scale, 1), -b.midX, -b.midY, 0)
                CATransaction.commit()
                panel.alphaValue = initialAlpha * (1 - eased)   // fade starts the instant the zoom does
            }
        }
        draw(0)
        if opening || direct { panel.orderFrontRegardless() }
        let tracker = Timer(timeInterval: 1.0 / Double(max(60, panel.screen?.maximumFramesPerSecond ?? 60)), repeats: true) { [weak self] timer in
            let t = min(1, (CACurrentMediaTime() - started) / duration)
            draw(t)
            if t >= 1 {
                timer.invalidate()
                self?.revealTimer = nil
                if !opening { panel.orderOut(nil); panel.contentView?.layer?.transform = CATransform3DIdentity; self?.departingPanel = nil }
            }
        }
        revealTimer = tracker
        RunLoop.main.add(tracker, forMode: .common)
    }

    private func moveHighlight(_ view: NSView, to rect: CGRect, portrait: Bool, animate: Bool) {
        let now = CACurrentMediaTime()
        let end = portrait ? rect.minY : rect.minX
        guard animate, let last = glide, let layer = view.layer else {
            highlightRest = rect
            glide = SelectionGlide(start: end, velocity: 0, end: end, began: now)
            view.frame = rect
            view.layer?.removeAnimation(forKey: "travel")
            return
        }
        // The lens is positioned once per frame in tickMagnify/placeIcons; no second animation fights it.
        highlightRest = rect
    }

    private func makePanel(_ frame: NSRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        return panel
    }

    private func appName(_ app: NSRunningApplication) -> String {
        app.localizedName ?? app.bundleIdentifier ?? "Application"
    }

    private func place(_ app: NSRunningApplication, on target: SwitcherDisplay, connectedDisplays: [SwitcherDisplay], selected: AXUIElement? = nil) {
        windows.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            guard let self, app.isActive else { return }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.3)
            guard let focused = selected ?? axAttr(element, kAXFocusedWindowAttribute) ?? axAttr(element, kAXMainWindowAttribute),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else { return }
            let window = focused as! AXUIElement
            let fullScreen = (axAttr(window, "AXFullScreen") as? Bool) == true
            guard (axAttr(window, kAXMinimizedAttribute) as? Bool) != true, let frame = self.frame(of: window),
                  let source = SwitcherDisplay.containing(CGPoint(x: frame.midX, y: frame.midY), in: connectedDisplays),
                  let requested = target.destinationFrame(for: frame, from: source, fullScreen: fullScreen) else { return }
            if fullScreen {
                guard AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse) == .success else { return }
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                self.windows.asyncAfter(deadline: .now() + 0.4) {
                    self.finishFullScreenMove(window, to: requested, on: target, app: app, deadline: deadline)
                }
            } else if WindowMotion.shared.enabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                WindowMotion.shared.glideFromSwitcher(window: window, pid: app.processIdentifier, to: requested)   // animated (windowmotion.swift)
            } else if self.move(window, to: requested, on: target) {
                mtlog("app switcher: moved focused window to cursor display")
            }
        }
    }

    private func finishFullScreenMove(_ window: AXUIElement, to requested: CGRect, on target: SwitcherDisplay,
                                      app: NSRunningApplication, deadline: TimeInterval) {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard app.isActive else { return }
        let exited = (axAttr(window, "AXFullScreen") as? Bool) == false
        if exited, move(window, to: requested, on: target, requireExactFill: true) {
            mtlog("app switcher: moved full-screen window and filled cursor display")
        } else if remaining > 0 {
            windows.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.finishFullScreenMove(window, to: requested, on: target, app: app, deadline: deadline)
            }
        } else if exited {
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
        }
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        guard let rawPosition = axAttr(window, kAXPositionAttribute), CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              let rawSize = axAttr(window, kAXSizeAttribute), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(rawPosition as! AXValue, .cgPoint, &position),
              AXValueGetValue(rawSize as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func move(_ window: AXUIElement, to requested: CGRect, on target: SwitcherDisplay,
                      requireExactFill: Bool = false) -> Bool {
        guard let previous = frame(of: window) else { return false }
        var position = requested.origin
        var size = requested.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else { return false }
        // A window larger than the destination may need to shrink before AppKit accepts its new origin.
        if previous.width > size.width || previous.height > size.height {
            var compact = CGSize(width: min(previous.width, size.width), height: min(previous.height, size.height))
            if let value = AXValueCreate(.cgSize, &compact) {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            }
        }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        if frame(of: window)?.size != size {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        guard let actual = frame(of: window) else { return false }
        if requireExactFill {
            return abs(actual.minX - requested.minX) <= 2 && abs(actual.minY - requested.minY) <= 2 &&
                   abs(actual.maxX - requested.maxX) <= 2 && abs(actual.maxY - requested.maxY) <= 2
        }
        return target.bounds.contains(CGPoint(x: actual.midX, y: actual.midY))
    }
}

struct SwitcherDestination<Display> {
    let openingDisplay: Display
    private var clickedDisplay: Display?

    init(openingDisplay: Display) { self.openingDisplay = openingDisplay }

    mutating func clicked(on display: Display) { clickedDisplay = display }

    func destination(atRelease display: Display?) -> Display {
        clickedDisplay ?? display ?? openingDisplay
    }
}

/// While the switcher is open the pointer must not touch the Dock's screen edge: that would reveal the Dock
/// on top of it. Hold the pointer a few points in from that edge (never where another display continues).
struct DockFence {
    let bounds: CGRect, edge: DockEdge

    static func all() -> [DockFence] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return DockFence(bounds: CGDisplayBounds(id), edge: NativeDockEdges.edge(for: screen))
        }
    }

    static func hold(_ event: CGEvent, _ fences: [DockFence]) {
        let point = event.location, held = hold(point, fences)
        if held != point { event.location = held }
    }

    static func hold(_ point: CGPoint, _ fences: [DockFence]) -> CGPoint {
        guard let here = fences.first(where: { $0.bounds.contains(point) }) else { return point }
        func hasDisplay(_ x: CGFloat, _ y: CGFloat) -> Bool { fences.contains { $0.bounds.contains(CGPoint(x: x, y: y)) } }
        let bounds = here.bounds, inset: CGFloat = 3
        var held = point
        switch here.edge {
        case .bottom: if point.y > bounds.maxY - inset, !hasDisplay(point.x, bounds.maxY + 2) { held.y = bounds.maxY - inset }
        case .left: if point.x < bounds.minX + inset, !hasDisplay(bounds.minX - 2, point.y) { held.x = bounds.minX + inset }
        case .right: if point.x > bounds.maxX - inset, !hasDisplay(bounds.maxX + 2, point.y) { held.x = bounds.maxX - inset }
        }
        return held
    }
}

// Apple handles the panel and shortcut. This observes only the committed app and target display.
private final class NativeSwitchSelection: NSObject {
    private let display: (CGPoint) -> SwitcherDisplay?
    private let apply: (NSRunningApplication, SwitcherDisplay) -> Void
    private var destination: SwitcherDestination<SwitcherDisplay>?
    private var releasedTarget: SwitcherDisplay?
    private let system = AXUIElementCreateSystemWide()
    private var originApp: pid_t?
    private var currentTarget: NSRunningApplication?
    private var commandUp = false
    private var token: UUID?

    init(display: @escaping (CGPoint) -> SwitcherDisplay?,
         place: @escaping (NSRunningApplication, SwitcherDisplay) -> Void) {
        self.display = display
        self.apply = place
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func reset() {
        destination = nil
        releasedTarget = nil
        originApp = nil
        currentTarget = nil
        commandUp = false
        token = nil
    }

    func observe(_ type: CGEventType, _ event: CGEvent) {
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        if type == .leftMouseDown {
            guard destination != nil, !commandUp else { return }
            guard nativeSwitcherContains(event.location), let display = display(event.location) else {
                reset()
                return
            }
            destination?.clicked(on: display)
            return
        }
        if type == .keyDown {
            let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if key == kVK_Escape { reset(); return }
            guard key == kVK_Tab, (flags == .maskCommand || flags == [.maskCommand, .maskShift]) else { return }
            if commandUp { reset() }
            guard destination == nil, let display = display(event.location) else { return }
            destination = SwitcherDestination(openingDisplay: display)
            originApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            token = UUID()
        } else if type == .flagsChanged, let destination, !commandUp, !flags.contains(.maskCommand) {
            let point = CGEvent(source: nil)?.location ?? event.location
            releasedTarget = destination.destination(atRelease: display(point))
            commandUp = true
            if let currentTarget { place(currentTarget) }
            else {
                let session = token
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                    if self?.token == session { self?.reset() }
                }
            }
        }
    }

    private func nativeSwitcherContains(_ point: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else { return false }
        var pid: pid_t = 0
        AXUIElementGetPid(node, &pid)
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock" else { return false }
        for _ in 0..<7 {
            if (axAttr(node, kAXSubroleAttribute) as? String) == "AXProcessSwitcherList" { return true }
            guard let parent = axAttr(node, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            node = parent as! AXUIElement
        }
        return false
    }

    @objc private func activated(_ notification: Notification) {
        guard destination != nil, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.activationPolicy == .regular, app.processIdentifier != originApp else { return }
        currentTarget = app
        if commandUp { place(app) }
    }

    private func place(_ app: NSRunningApplication) {
        guard let target = releasedTarget else { return }
        reset()
        apply(app, target)
    }
}


/// Smooth cross-display cursor move: display-linked (120 Hz on ProMotion), cubic-bezier(0.16, 0, 0, 1) ease,
/// and a curved path through the edge the two displays share, so the cursor never pins against a gap between screens.
final class CursorGlider: NSObject {
    private var link: CADisplayLink?
    private var path: (CGFloat) -> CGPoint = { _ in .zero }
    private var began: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.35
    private var screens: [CGRect] = []

    func glide(from start: CGPoint, to target: CGPoint) {
        link?.invalidate(); link = nil
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        screens = Self.displayRects()
        path = Self.makePath(from: start, to: target, screens: screens)
        let distance = Double(hypot(target.x - start.x, target.y - start.y))
        duration = min(0.5, 0.3 + distance / 9000)
        began = CACurrentMediaTime()
        let host = NSScreen.screens.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) ?? NSScreen.main
        guard let link = host?.displayLink(target: self, selector: #selector(step(_:))) else { CGWarpMouseCursorPosition(target); return }
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let t = min(1, (link.targetTimestamp - began) / duration)
        let p = Self.clamp(path(CGFloat(Self.ease(t))), to: screens)
        CGWarpMouseCursorPosition(p)
        if t >= 1 { link.invalidate(); self.link = nil }
    }

    /// cubic-bezier(0.16, 0, 0, 1): solve x(u) = t by Newton + bisection, return y(u).
    static func ease(_ t: Double) -> Double {
        if t <= 0 { return 0 }; if t >= 1 { return 1 }
        let x1 = 0.16, y1 = 0.0, x2 = 0.0, y2 = 1.0
        func bx(_ u: Double) -> Double { 3 * (1 - u) * (1 - u) * u * x1 + 3 * (1 - u) * u * u * x2 + u * u * u }
        func by(_ u: Double) -> Double { 3 * (1 - u) * (1 - u) * u * y1 + 3 * (1 - u) * u * u * y2 + u * u * u }
        var lo = 0.0, hi = 1.0, u = t
        for _ in 0..<40 { let x = bx(u); if abs(x - t) < 1e-6 { break }; if x < t { lo = u } else { hi = u }; u = (lo + hi) / 2 }
        return by(u)
    }

    static func displayRects() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16); var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).map { CGDisplayBounds($0) }
    }

    private static func onScreen(_ p: CGPoint, _ rects: [CGRect]) -> Bool { rects.contains { $0.insetBy(dx: -0.5, dy: -0.5).contains(p) } }

    static func clamp(_ p: CGPoint, to rects: [CGRect]) -> CGPoint {
        if rects.isEmpty || onScreen(p, rects) { return p }
        var best = p, bestD = CGFloat.infinity
        for r in rects {
            let q = CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1))
            let d = hypot(q.x - p.x, q.y - p.y); if d < bestD { bestD = d; best = q }
        }
        return best
    }

    /// Straight line when it stays on screens; otherwise a quadratic curve through a portal point on the shared edge.
    static func makePath(from s: CGPoint, to e: CGPoint, screens: [CGRect]) -> (CGFloat) -> CGPoint {
        let line: (CGFloat) -> CGPoint = { t in CGPoint(x: s.x + (e.x - s.x) * t, y: s.y + (e.y - s.y) * t) }
        if (0...40).allSatisfy({ onScreen(line(CGFloat($0) / 40), screens) }) { return line }
        guard let a = screens.first(where: { $0.contains(s) }), let b = screens.first(where: { $0.contains(e) }) else { return line }
        let margin: CGFloat = 60
        var portal: CGPoint?
        if abs(a.maxX - b.minX) < 1 || abs(b.maxX - a.minX) < 1 {          // side by side
            let x = abs(a.maxX - b.minX) < 1 ? a.maxX : a.minX
            let lo = max(a.minY, b.minY) + margin, hi = min(a.maxY, b.maxY) - margin
            if lo <= hi { let ty = (x - s.x) / (e.x - s.x == 0 ? 1 : e.x - s.x); let y = s.y + (e.y - s.y) * ty; portal = CGPoint(x: x, y: min(max(y, lo), hi)) }
        } else if abs(a.maxY - b.minY) < 1 || abs(b.maxY - a.minY) < 1 {   // stacked
            let y = abs(a.maxY - b.minY) < 1 ? a.maxY : a.minY
            let lo = max(a.minX, b.minX) + margin, hi = min(a.maxX, b.maxX) - margin
            if lo <= hi { let tx = (y - s.y) / (e.y - s.y == 0 ? 1 : e.y - s.y); let x = s.x + (e.x - s.x) * tx; portal = CGPoint(x: min(max(x, lo), hi), y: y) }
        }
        guard let p = portal else { return line }
        let c = CGPoint(x: 2 * p.x - (s.x + e.x) / 2, y: 2 * p.y - (s.y + e.y) / 2)   // B(0.5) = portal
        return { t in
            let u = 1 - t
            return CGPoint(x: u * u * s.x + 2 * u * t * c.x + t * t * e.x, y: u * u * s.y + 2 * u * t * c.y + t * t * e.y)
        }
    }
}

/// Names the culprit when the main thread freezes (stuttering switcher, disabled event taps): logs every stall
/// and, at most every 10 minutes, saves a one-second `sample` of this app taken while it is still stuck.
enum MainStallWatch {
    private static var timer: DispatchSourceTimer?
    private static var lastSample = Date.distantPast

    static func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 2, repeating: 0.5)
        t.setEventHandler {
            let reply = DispatchSemaphore(value: 0), began = DispatchTime.now()
            DispatchQueue.main.async { reply.signal() }
            guard reply.wait(timeout: began + 0.4) == .timedOut else { return }
            if Date().timeIntervalSince(lastSample) > 600 {
                lastSample = Date()
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                p.arguments = ["\(getpid())", "1", "-file", NSHomeDirectory() + "/Library/Logs/MacTweaks-stall.txt"]
                p.standardOutput = nil
                p.standardError = nil
                try? p.run()
            }
            reply.wait()
            let ms = (DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds) / 1_000_000
            mtlog("main thread stalled \(ms) ms")
        }
        t.resume()
        timer = t
    }
}
