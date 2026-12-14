import Cocoa
import QuartzCore
import Carbon.HIToolbox

// MARK: - Clips shelf
// A vertical column of glass, centred on the pointer's display, that rises from the bottom edge. The slide is a Core
// Animation transform, run by the window server, so it stays smooth while this process or the Mac is busy. The cards
// are built when the history changes, not when the shelf is asked for.

let clipEase = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)          // fast in, slow out
let clipEaseAway = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
let clipMint = NSColor(red: 0.45, green: 0.85, blue: 0.62, alpha: 1)

func clog(_ s: String) {
    let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Clips.log")
    let line = "\(Date()) \(s)\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

func postPaste() {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)   // V
        e?.flags = .maskCommand
        e?.post(tap: .cghidEventTap)
    }
}

final class ShelfPanel: NSPanel {
    weak var shelf: Shelf?
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    // ⌘1–9 paste, ⌘E edit — also while the search field has the keyboard
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard let sh = shelf, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return super.performKeyEquivalent(with: e) }
        let ch = e.charactersIgnoringModifiers ?? ""
        if let n = Int(ch), (1...9).contains(n), sh.cards.indices.contains(n - 1) { sh.paste([sh.cards[n - 1].clip]); return true }
        if ch == "e", sh.cards.indices.contains(sh.focus) { sh.edit(sh.cards[sh.focus].clip); return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class Shelf: NSObject, NSDraggingDestination, NSSearchFieldDelegate {
    static let width: CGFloat = 360
    let history: History
    var panel: ShelfPanel!
    var root: DropView!
    var scroll: NSScrollView!
    var strip: ClipStrip!
    var cards: [CardView] = []
    var isOpen = false
    var offscreen = false
    let pad: CGFloat = 12, gap: CGFloat = 8, headerH: CGFloat = 52, margin: CGFloat = 14
    var search: NSSearchField!
    var countLabel: NSTextField!
    var query = ""
    var picked: [Int] = []
    var anchor: Int?
    private var base: [Int] = []          // what was picked when this ⇧ sweep began: sweeps only ever add to it
    var hovered: Int?
    var keyed = 0                        // where ↑/↓ left the selection
    var focus: Int { hovered ?? keyed }
    var actionBar: NSStackView!
    var pickedLabel: NSTextField!
    var downAt: NSPoint?
    var clickMonitor: Any?, flagsMonitor: Any?
    var dirty = true
    private var list: [Clip] = [], frames: [NSRect] = []     // cards are made only as far as they are scrolled to
    var rebuildQueued = false
    var generation = 0, buildGen = 0
    /// Where the paste will land (AppKit screen coordinates), found while the shelf is open.
    var target: NSPoint?
    var axWoken: Set<pid_t> = []
    lazy var editor = Editor(shelf: self)

    var visible: [Clip] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return history.items }
        return history.items.filter { c in
            if c.text?.lowercased().contains(q) == true { return true }
            if c.paths?.contains(where: { URL(fileURLWithPath: $0).lastPathComponent.lowercased().contains(q) }) == true { return true }
            if let id = c.sourceApp, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
               u.deletingPathExtension().lastPathComponent.lowercased().contains(q) { return true }
            return false
        }
    }

    init(history: History) {
        self.history = history
        super.init()
        build()
        history.onChange = { [weak self] in
            guard let self else { return }
            self.warmThumbs()
            if self.isOpen { self.reload() } else { self.dirty = true; self.queueRebuild() }
        }
        warmThumbs()
        queueRebuild()
    }

    func warmThumbs() { Thumbs.shared.warm(history.items.prefix(60).compactMap { $0.kind == .image ? history.imageURL($0) : nil }) }

    /// Rebuild while hidden, so the next open has nothing left to do.
    func queueRebuild() {
        guard !rebuildQueued else { return }
        rebuildQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.rebuildQueued = false
            if !self.isOpen && self.dirty { self.reload() }
        }
    }

    func toggle() { isOpen ? close() : open() }

    // MARK: open / close

    private var hiddenOffset: CGFloat { -(panel.frame.height + 40) }

    private func slide(to y: CGFloat, duration: CFTimeInterval, curve: CAMediaTimingFunction, done: (() -> Void)? = nil) {
        guard let l = root.layer else { done?(); return }
        let from = (l.presentation() ?? l).value(forKeyPath: "sublayerTransform.translation.y") as? CGFloat ?? 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let done { CATransaction.setCompletionBlock(done) }
        l.sublayerTransform = CATransform3DMakeTranslation(0, y, 0)
        let a = CABasicAnimation(keyPath: "sublayerTransform.translation.y")
        a.fromValue = from; a.toValue = y; a.duration = duration; a.timingFunction = curve
        l.add(a, forKey: "slide")
        CATransaction.commit()
        CATransaction.flush()                    // hand it to the window server now, whatever this thread does next
    }

    func open() {
        let t0 = CACurrentMediaTime()
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let dockHides = UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "autohide") ?? false
        let bottom = dockHides ? screen.frame.minY : vf.minY
        let h = min(680, (vf.height * 0.74).rounded())
        var frame = NSRect(x: (screen.frame.midX - Self.width / 2).rounded(), y: bottom, width: Self.width, height: h + margin)
        if offscreen { frame.origin = NSPoint(x: -30000, y: -30000) }
        generation += 1
        isOpen = true
        findTarget(fallback: mouse)
        picked = []; anchor = nil; hovered = nil; keyed = 0
        if !query.isEmpty { query = ""; search.stringValue = ""; dirty = true }
        let resized = panel.frame.size != frame.size
        panel.setFrame(frame, display: false)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        if dirty || resized || cards.isEmpty { reload() } else {
            cards.forEach { $0.reset() }
            strip.scroll(.zero)
            updateSelection()
        }
        if offscreen { panel.orderFrontRegardless(); return }
        if !panel.isVisible {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            root.layer?.removeAllAnimations()
            root.layer?.sublayerTransform = CATransform3DMakeTranslation(0, hiddenOffset, 0)
            CATransaction.commit()
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(search)
        slide(to: 0, duration: 0.3, curve: clipEase)
        clog(String(format: "open in %.0f ms", (CACurrentMediaTime() - t0) * 1000))
        removeMonitors()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] e in
            guard let self else { return }
            switch e.type {
            case .leftMouseDown: self.downAt = NSEvent.mouseLocation
            case .leftMouseUp:
                let p = NSEvent.mouseLocation
                if let d = self.downAt, hypot(p.x - d.x, p.y - d.y) < 6 { self.close() }
                self.downAt = nil
            default: self.close()
            }
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in self?.shiftChanged(e.modifierFlags.contains(.shift)); return e }
    }

    private func removeMonitors() {
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
    }

    /// Slides away a little slower than it came. `animated: false` is for pasting, which needs the keyboard gone now.
    func close(animated: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        generation += 1
        let g = generation
        editor.close(save: true)
        removeMonitors()
        panel.ignoresMouseEvents = true
        if !animated { panel.orderOut(nil); if dirty { queueRebuild() }; return }
        slide(to: hiddenOffset, duration: 0.38, curve: clipEaseAway) { [weak self] in
            guard let self, self.generation == g else { return }
            self.panel.orderOut(nil)
            if self.dirty { self.queueRebuild() }
        }
    }

    // MARK: build

    private func build() {
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.shelf = self

        root = DropView(frame: panel.contentLayoutRect); root.shelf = self
        root.wantsLayer = true
        root.registerForDraggedTypes([.string, .fileURL, .png, .tiff])
        panel.contentView = root

        let inner = NSRect(x: 0, y: margin, width: root.bounds.width, height: root.bounds.height - margin)
        let glass: NSView
        if let G = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            glass = G.init(frame: inner); glass.setValue(26.0, forKey: "cornerRadius")
        } else {
            let v = NSVisualEffectView(frame: inner); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
            v.wantsLayer = true; v.layer?.cornerRadius = 26; v.layer?.masksToBounds = true; glass = v
        }
        glass.autoresizingMask = [.width, .height]
        root.addSubview(glass)

        let box = ClipFlipped(frame: NSRect(origin: .zero, size: inner.size))
        box.autoresizingMask = [.width, .height]
        box.wantsLayer = true; box.layer?.cornerRadius = 26; box.layer?.cornerCurve = .continuous; box.layer?.masksToBounds = true

        scroll = NSScrollView(frame: NSRect(x: 0, y: headerH, width: inner.width, height: inner.height - headerH))
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .allowed
        scroll.contentView.drawsBackground = false
        strip = ClipStrip(); strip.shelf = self
        scroll.documentView = strip
        box.addSubview(scroll)
        // scrolling moves cards under a still pointer, which sends no enter/exit: re-read what is under it
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in self?.rehover() }

        search = NSSearchField(frame: NSRect(x: pad, y: 14, width: inner.width - pad * 2 - 96, height: 26))
        search.placeholderString = "Search"
        search.delegate = self
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 13)
        box.addSubview(search)
        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right
        countLabel.frame = NSRect(x: inner.width - pad - 86, y: 19, width: 82, height: 16)
        box.addSubview(countLabel)
        pickedLabel = NSTextField(labelWithString: "")
        pickedLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); pickedLabel.textColor = clipMint
        func barButton(_ sym: String, _ tip: String, _ sel: Selector) -> NSButton {
            let b = GlyphButton(sym, tip, target: self, action: sel, size: 13)
            if sym == "trash" { b.hot = NSColor(red: 1, green: 0.48, blue: 0.45, alpha: 1) }
            b.widthAnchor.constraint(equalToConstant: 20).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return b
        }
        actionBar = NSStackView(views: [pickedLabel,
                                        barButton("doc.on.clipboard", "Paste the selected clips (↩)", #selector(pastePicked)),
                                        barButton("trash", "Delete the selected clips (⌫)", #selector(deletePicked)),
                                        barButton("xmark", "Clear the selection (Esc)", #selector(clearPicked))])
        actionBar.orientation = .horizontal; actionBar.spacing = 3; actionBar.alphaValue = 0
        actionBar.frame = NSRect(x: inner.width - pad - 90, y: 13, width: 90, height: 28)
        actionBar.isHidden = true
        box.addSubview(actionBar)
        if glass.responds(to: Selector(("setContentView:"))) { glass.setValue(box, forKey: "contentView") } else { glass.addSubview(box) }
    }

    func reload() {
        dirty = !query.isEmpty
        strip.subviews.forEach { $0.removeFromSuperview() }
        list = visible
        countLabel.stringValue = query.isEmpty ? "\(list.count)" : "\(list.count) / \(history.items.count)"
        buildGen += 1
        cards = []
        var y: CGFloat = 4
        frames = list.map { c in
            let h = CardView.height(c)
            defer { y += h + gap }
            return NSRect(x: pad, y: y, width: Self.width - pad * 2, height: h)
        }
        strip.frame = NSRect(x: 0, y: 0, width: Self.width, height: max(scroll.contentSize.height, y + pad - gap))
        extend(to: 12)
        let gen = buildGen
        DispatchQueue.main.async { if gen == self.buildGen { self.extend(to: 30) } }
        if list.isEmpty {
            let l = NSTextField(labelWithString: query.isEmpty ? "Copy something, it shows up here" : "Nothing matches “\(query)”")
            l.textColor = .secondaryLabelColor; l.font = .systemFont(ofSize: 13, weight: .medium)
            l.sizeToFit(); l.frame.origin = NSPoint(x: (Self.width - l.frame.width) / 2, y: 60)
            strip.addSubview(l)
        }
        picked = picked.filter { $0 < list.count }
        keyed = min(keyed, max(0, list.count - 1))
        strip.scroll(.zero)
        updateSelection()
    }

    private func extend(to count: Int) {
        let to = min(list.count, count)
        guard to > cards.count else { return }
        let first = cards.isEmpty
        for i in cards.count..<to {
            let v = CardView(clip: list[i], shelf: self, frame: frames[i])
            cards.append(v); strip.addSubview(v)
        }
        if !first { updateSelection() }
    }

    // MARK: selection

    func updateSelection() {
        for (i, c) in cards.enumerated() { c.setState(focused: i == focus, picked: picked.contains(i)) }
        pickedLabel.stringValue = "\(picked.count)"
        actionBar.isHidden = picked.isEmpty
        actionBar.alphaValue = picked.isEmpty ? 0 : 1
        countLabel.isHidden = !picked.isEmpty
    }

    func cardHovered(_ card: CardView, inside: Bool) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        if inside { hovered = i } else if hovered == i { hovered = nil }
        if inside, NSEvent.modifierFlags.contains(.shift) {
            if anchor == nil { begin(at: i) }
            sweep(to: i)
        } else { updateSelection() }
    }

    func rehover() {
        let bottom = scroll.contentView.bounds.maxY
        if let last = cards.last, bottom > last.frame.maxY - 700 { extend(to: cards.count + 20) }
        guard isOpen, !offscreen else { return }
        let p = strip.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
        let now = scroll.contentView.bounds.contains(scroll.contentView.convert(panel.mouseLocationOutsideOfEventStream, from: nil))
            ? cards.firstIndex(where: { $0.frame.contains(p) }) : nil
        guard now != hovered else { return }
        if let h = hovered, cards.indices.contains(h) { cards[h].hover(false) }
        hovered = now
        if let n = now { cards[n].hover(true) }
        updateSelection()
    }

    func shiftChanged(_ down: Bool) {
        if down, let h = hovered { begin(at: h); sweep(to: h) }
        if !down { anchor = nil }
    }

    func begin(at i: Int) { anchor = i; base = picked }

    func sweep(to i: Int) {
        guard let a = anchor else { return }
        picked = base + (min(a, i)...max(a, i)).filter { !base.contains($0) }
        updateSelection()
    }

    var pickedClips: [Clip] { picked.sorted().filter { cards.indices.contains($0) }.map { cards[$0].clip } }

    @objc func clearPicked() { picked = []; anchor = nil; updateSelection() }
    @objc func deletePicked() { let gone = pickedClips; picked = []; anchor = nil; history.remove(gone) }
    @objc func pastePicked() { paste(pickedClips) }

    func toggle(_ card: CardView) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        if let k = picked.firstIndex(of: i) { picked.remove(at: k) } else { picked.append(i) }
        updateSelection()
    }

    /// Click pastes; ⌘-click adds or removes one; ⇧ adds the card, and sweeping with it held adds a run.
    func clicked(_ card: CardView, _ mods: NSEvent.ModifierFlags) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        if mods.contains(.command) { toggle(card); return }
        if mods.contains(.shift) { if anchor == nil { begin(at: i) }; sweep(to: i); return }
        if picked.contains(i) { pastePicked() } else { paste([card.clip], from: [card]) }
    }

    func move(_ d: Int) {
        guard !cards.isEmpty else { return }
        extend(to: focus + 10)
        keyed = max(0, min(cards.count - 1, focus + d)); hovered = nil
        updateSelection()
        strip.scrollToVisible(cards[keyed].frame.insetBy(dx: 0, dy: -gap))
    }

    // MARK: keys

    func controlTextDidChange(_ n: Notification) {
        query = search.stringValue
        keyed = 0; hovered = nil; picked = []; anchor = nil
        reload()
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)):
            if !picked.isEmpty { pastePicked() } else if cards.indices.contains(focus) { paste([cards[focus].clip], from: [cards[focus]]) }
        case #selector(NSResponder.cancelOperation(_:)):
            if !picked.isEmpty { clearPicked() }
            else if query.isEmpty { close() } else { search.stringValue = ""; controlTextDidChange(Notification(name: .init(""))) }
        case #selector(NSResponder.deleteBackward(_:)):
            guard search.stringValue.isEmpty else { return false }
            if !picked.isEmpty { deletePicked() } else if cards.indices.contains(focus) { history.remove(cards[focus].clip) }
        default: return false
        }
        return true
    }

    func edit(_ c: Clip) {
        guard c.kind == .text else { return }
        editor.open(c, above: panel.frame)
    }

    // MARK: paste

    /// Looks up the caret (or focused field) of the app underneath, off the main thread.
    private func findTarget(fallback: NSPoint) {
        target = fallback
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let g = generation
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { wakeAX(pid) }
        guard !offscreen else { return }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.3)
            func ax(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
            guard let f = ax(sys, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() else { return }
            let e = f as! AXUIElement
            var rect = CGRect.zero
            if let r = ax(e, kAXSelectedTextRangeAttribute) {
                var out: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(e, kAXBoundsForRangeParameterizedAttribute as CFString, r, &out) == .success, let o = out {
                    AXValueGetValue(o as! AXValue, .cgRect, &rect)
                }
            }
            if rect.height < 4, let p = ax(e, kAXPositionAttribute), let s = ax(e, kAXSizeAttribute) {
                var o = CGPoint.zero, z = CGSize.zero
                AXValueGetValue(p as! AXValue, .cgPoint, &o); AXValueGetValue(s as! AXValue, .cgSize, &z)
                rect = CGRect(origin: o, size: z)
            }
            guard rect.height >= 4 else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                self.target = NSPoint(x: rect.midX, y: top - rect.midY)
            }
        }
    }

    /// Paste into the app underneath. The history order does not change.
    func paste(_ list: [Clip], from views: [CardView]? = nil) {
        guard !list.isEmpty else { return }
        editor.close(save: true)
        let flying = views ?? cards.filter { v in list.contains { $0.id == v.clip.id } }
        let steps: [Clip] = list.allSatisfy { $0.kind == .text }
            ? [Clip(kind: .text, text: list.compactMap(\.text).joined(separator: "\n"))] : list
        let write = { (after: Double) in
            for (n, c) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + after + Double(n) * 0.25) { self.history.write(c); postPaste() }
            }
        }
        guard ClipFly.enabled, isOpen, !offscreen, let to = target, !flying.isEmpty else {
            close(animated: false); write(0.08); return
        }
        // the unpicked entries fold away, the picked ones fly to the caret; ⌘V goes once the shelf has let go of the keyboard
        let flyers = flying.prefix(8).map { v in (image: v.snapshot(), frame: panel.convertToScreen(v.convert(v.bounds, to: nil))) }
        flying.forEach { $0.alphaValue = 0 }
        let shown = scroll.contentView.bounds
        for (n, v) in cards.filter({ c in !flying.contains { $0 === c } && c.frame.intersects(shown) }).enumerated() { v.fold(delay: Double(n) * 0.018) }
        let time = ClipFly.run(Array(flyers), to: to)
        isOpen = false
        generation += 1
        let g = generation
        removeMonitors()
        panel.ignoresMouseEvents = true
        slide(to: hiddenOffset, duration: 0.34, curve: clipEaseAway)
        let leave = max(0.3, time * 0.82)
        DispatchQueue.main.asyncAfter(deadline: .now() + leave) {
            if self.generation == g { self.panel.orderOut(nil) }
            write(0.06)
        }
    }

    /// The app whose window is under a screen point, skipping ourselves and non-window layers.
    static func appUnder(_ p: NSPoint) -> pid_t? {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let q = CGPoint(x: p.x, y: top - p.y)
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(q),
                  ((w[kCGWindowAlpha as String] as? CGFloat) ?? 1) > 0.05 else { continue }
            return pid
        }
        return nil
    }

    func pasteInto(pid: pid_t, _ list: [Clip]) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { paste(list); return }
        close(animated: false)
        app.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { self.pasteClosed(list) }
    }

    private func pasteClosed(_ list: [Clip]) {
        let steps: [Clip] = list.allSatisfy { $0.kind == .text }
            ? [Clip(kind: .text, text: list.compactMap(\.text).joined(separator: "\n"))] : list
        for (n, c) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(n) * 0.25) { self.history.write(c); postPaste() }
        }
    }

    // MARK: drag out → make sure text arrived
    /// Chromium/Electron apps only build their accessibility tree once asked.
    func wakeAX(_ pid: pid_t) {
        guard !axWoken.contains(pid), pid != ProcessInfo.processInfo.processIdentifier else { return }
        axWoken.insert(pid)
        DispatchQueue.global(qos: .userInitiated).async {
            let a = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(a, 0.5)
            AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    func checkDrop(at p: NSPoint, _ list: [Clip]) {
        guard list.allSatisfy({ $0.kind == .text }), let pid = Shelf.appUnder(p) else { return }
        let text = list.compactMap(\.text).joined(separator: "\n")
        let first = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let needle = String(first.prefix(30))
        guard !needle.isEmpty else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
            func ax(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.5)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(top - p.y), &hit) == .success, var e = hit else { return }
            var field: AXUIElement?
            for _ in 0..<10 {
                let role = ax(e, kAXRoleAttribute) as? String ?? ""
                var settable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
                if ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role) || (settable.boolValue && ax(e, kAXValueAttribute) is String) { field = e; break }
                guard let up = ax(e, kAXParentAttribute) else { break }
                e = up as! AXUIElement
            }
            guard let f = field else { return }
            let squash = { (s: String) in s.filter { !$0.isWhitespace } }
            if squash(ax(f, kAXValueAttribute) as? String ?? "").contains(squash(needle)) { return }
            DispatchQueue.main.async {
                clog("drop check: app took the drop but no text appeared, pasting into that field")
                NSRunningApplication(processIdentifier: pid)?.activate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    AXUIElementSetAttributeValue(f, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    self.pasteClosed(list)
                }
            }
        }
    }

    // MARK: drop onto the shelf → new entry
    func accept(_ info: NSDraggingInfo) -> Bool {
        let pb = info.draggingPasteboard
        let src = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            history.add(Clip(kind: .files, paths: history.durable(urls).map(\.path), sourceApp: src))
        } else if let s = pb.string(forType: .string) {
            history.add(Clip(kind: .text, text: s, sourceApp: src))
        } else if let img = NSImage(pasteboard: pb), let png = img.pngData() {
            let name = UUID().uuidString + ".png"
            try? png.write(to: history.dir.appendingPathComponent("images").appendingPathComponent(name))
            history.add(Clip(kind: .image, imageFile: name, sourceApp: src))
        } else { return false }
        return true
    }
}

final class ClipFlipped: NSView { override var isFlipped: Bool { true } }

/// The list itself: a click between cards clears the selection.
final class ClipStrip: NSView {
    weak var shelf: Shelf?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { shelf?.clearPicked() }
}

final class DropView: NSView {
    weak var shelf: Shelf?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { shelf?.clearPicked() }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { s.draggingSource is CardView ? [] : .copy }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { s.draggingSource is CardView ? [] : .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { shelf?.accept(s) ?? false }
}
