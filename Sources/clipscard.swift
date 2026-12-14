import Cocoa
import QuartzCore

// MARK: - Card

final class CardView: NSView, NSDraggingSource {
    let clip: Clip
    weak var shelf: Shelf?
    var downAt: NSPoint?
    let bg = CALayer(), ring = CALayer()
    var ageLabel: NSTextField?
    var appIcon: NSImageView?
    let tools = NSView()                  // hover actions, in the footer where the age is
    let pickMark = NSButton()
    var pinButton: GlyphButton?

    init(clip: Clip, shelf: Shelf, frame: NSRect) {
        self.clip = clip; self.shelf = shelf
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        bg.cornerRadius = 16; bg.cornerCurve = .continuous
        bg.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        bg.borderColor = NSColor(white: 1, alpha: 0.10).cgColor; bg.borderWidth = 1
        ring.cornerRadius = 16; ring.cornerCurve = .continuous
        ring.borderColor = clipMint.cgColor; ring.borderWidth = 2; ring.opacity = 0
        bg.frame = bounds; ring.frame = bounds
        layer?.addSublayer(bg); layer?.addSublayer(ring)
        buildContent()
        toolTip = clip.kind == .text ? String((clip.text ?? "").prefix(400)) : nil
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func layout() { super.layout(); bg.frame = bounds; ring.frame = bounds }

    static func height(_ c: Clip) -> CGFloat {
        switch c.kind {
        case .image: return 164
        case .files: return (c.paths?.count == 1 && History.isImage(c.paths![0])) ? 164 : 92
        case .text:
            let s = c.text ?? ""
            return s.count < 44 && !s.contains("\n") ? 60 : 92
        }
    }

    private func buildContent() {
        let w = bounds.width, h = bounds.height
        let inner = NSRect(x: 12, y: 10, width: w - 24, height: h - 40)
        switch clip.kind {
        case .text:
            let t = NSTextField(wrappingLabelWithString: String((clip.text ?? "").prefix(300)))
            t.font = .systemFont(ofSize: 12, weight: .regular); t.textColor = .labelColor
            t.maximumNumberOfLines = h > 70 ? 3 : 1; t.lineBreakMode = .byWordWrapping
            t.cell?.truncatesLastVisibleLine = true
            t.isSelectable = false; t.isEditable = false
            t.frame = inner; addSubview(t)
        case .image:
            let iv = NSImageView(frame: inner)
            if let u = shelf?.history.imageURL(clip) { Thumbs.shared.image(u) { [weak iv] img in iv?.image = img } }
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.wantsLayer = true; iv.layer?.cornerRadius = 10; iv.layer?.masksToBounds = true
            addSubview(iv)
        case .files:
            let p = clip.paths?.first ?? ""
            if History.isImage(p), FileManager.default.fileExists(atPath: p) {
                // an image file shows its picture, with the name underneath
                let iv = NSImageView(frame: NSRect(x: 12, y: 10, width: w - 24, height: h - 58))
                iv.image = NSWorkspace.shared.icon(forFile: p)
                Thumbs.shared.image(URL(fileURLWithPath: p)) { [weak iv] img in iv?.image = img }
                iv.imageScaling = .scaleProportionallyUpOrDown
                iv.wantsLayer = true; iv.layer?.cornerRadius = 8; iv.layer?.masksToBounds = true
                addSubview(iv)
            } else {
                let iv = NSImageView(frame: NSRect(x: (w - 40) / 2, y: 10, width: 40, height: 36))
                iv.image = NSWorkspace.shared.icon(forFile: p)
                addSubview(iv)
            }
            let n = NSTextField(labelWithString: (clip.paths?.count ?? 0) > 1 ? "\(clip.paths!.count) files" : URL(fileURLWithPath: p).lastPathComponent)
            n.font = .systemFont(ofSize: 11, weight: .medium); n.alignment = .center; n.lineBreakMode = .byTruncatingMiddle
            n.frame = NSRect(x: 10, y: h - 46, width: w - 20, height: 16); addSubview(n)
        }
        // footer: source app (or the pick mark) on the left; age on the right, which turns into the
        // action glyphs while hovered. Nothing ever floats over the clip itself.
        if let id = clip.sourceApp, let icon = Thumbs.shared.appIcon(id) {
            let ic = NSImageView(frame: NSRect(x: 12, y: h - 25, width: 16, height: 16))
            ic.image = icon; addSubview(ic); appIcon = ic
        }
        pickMark.frame = NSRect(x: 9, y: h - 28, width: 22, height: 22)
        pickMark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Selected")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        pickMark.isBordered = false; pickMark.imagePosition = .imageOnly; pickMark.title = ""
        pickMark.target = self; pickMark.action = #selector(unpick); pickMark.toolTip = "Deselect"
        pickMark.contentTintColor = clipMint; pickMark.isHidden = true
        addSubview(pickMark)
        if clip.pinned == true {
            let pin = NSImageView(frame: NSRect(x: 34, y: h - 24, width: 14, height: 14))
            pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
            pin.contentTintColor = clipMint; pin.toolTip = "Pinned — kept forever"; addSubview(pin)
        }
        let age = NSTextField(labelWithString: Self.age(clip.date))
        age.font = .systemFont(ofSize: 10, weight: .medium); age.textColor = .tertiaryLabelColor; age.alignment = .right
        age.frame = NSRect(x: w - 116, y: h - 24, width: 104, height: 14); addSubview(age)
        ageLabel = age

        var buttons: [GlyphButton] = []
        if clip.kind == .text { buttons.append(GlyphButton("pencil", "Edit (⌘E) — select part of it to drag or paste just that", target: self, action: #selector(editMe))) }
        let pb = GlyphButton(clip.pinned == true ? "pin.fill" : "pin", clip.pinned == true ? "Unpin" : "Pin — keep forever", target: self, action: #selector(pinMe))
        if clip.pinned == true { pb.rest = clipMint }
        buttons.append(pb); pinButton = pb
        let del = GlyphButton("trash", "Delete (⌫)", target: self, action: #selector(removeMe)); del.hot = NSColor(red: 1, green: 0.48, blue: 0.45, alpha: 1)
        buttons.append(del)
        let step: CGFloat = 24
        tools.frame = NSRect(x: w - 8 - step * CGFloat(buttons.count), y: h - 28, width: step * CGFloat(buttons.count), height: 22)
        for (n, b) in buttons.enumerated() { b.frame.origin = NSPoint(x: CGFloat(n) * step + 1, y: 0); tools.addSubview(b) }
        tools.alphaValue = 0
        addSubview(tools)
    }

    func reset() {
        ageLabel?.stringValue = Self.age(clip.date); ageLabel?.alphaValue = 1; tools.alphaValue = 0
        alphaValue = 1; layer?.removeAllAnimations()
    }

    static func age(_ d: Date) -> String {
        let s = Int(-d.timeIntervalSinceNow)
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86400 ? "\(s / 3600)h" : "\(s / 86400)d"
    }

    private var state = (false, false)
    func setState(focused: Bool, picked: Bool) {
        guard state != (focused, picked) else { return }
        state = (focused, picked)
        CATransaction.begin(); CATransaction.setAnimationDuration(0.1)
        ring.opacity = focused ? 1 : 0
        bg.backgroundColor = picked ? clipMint.withAlphaComponent(0.18).cgColor : NSColor(white: 1, alpha: focused ? 0.14 : 0.07).cgColor
        bg.borderColor = picked ? clipMint.withAlphaComponent(0.7).cgColor : NSColor(white: 1, alpha: 0.10).cgColor
        CATransaction.commit()
        pickMark.isHidden = !picked
        appIcon?.isHidden = picked
    }
    @objc func unpick() { shelf?.toggle(self) }

    /// The card as a picture, for the flight to the caret.
    func snapshot() -> NSImage {
        let img = NSImage(size: bounds.size)
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return img }
        let wasTools = tools.alphaValue
        tools.alphaValue = 0
        cacheDisplay(in: bounds, to: rep)
        tools.alphaValue = wasTools
        let r = NSRect(origin: .zero, size: bounds.size)
        img.lockFocus()
        let plate = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
        NSColor(white: 0.17, alpha: 0.92).setFill(); plate.fill()
        clipMint.setStroke(); plate.lineWidth = 2; plate.stroke()
        rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        img.unlockFocus()
        return img
    }

    func fold(delay: Double) {
        let f = CABasicAnimation(keyPath: "opacity"); f.toValue = 0
        let s = CABasicAnimation(keyPath: "transform.translation.x"); s.toValue = -28
        let g = CAAnimationGroup(); g.animations = [f, s]; g.duration = 0.2; g.timingFunction = clipEaseAway
        g.beginTime = CACurrentMediaTime() + delay; g.fillMode = .forwards; g.isRemovedOnCompletion = false
        layer?.add(g, forKey: "fold")
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hover(true); shelf?.cardHovered(self, inside: true) }
    override func mouseExited(with e: NSEvent) { hover(false); shelf?.cardHovered(self, inside: false) }
    func hover(_ on: Bool) {
        tools.alphaValue = on ? 1 : 0
        ageLabel?.alphaValue = on ? 0 : 1
    }

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    /// The whole card takes the mouse (press = paste, drag = drag out); only the footer glyph buttons keep their
    /// own clicks. Without this the text label grabbed the press and a drag just selected words.
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard let hit = super.hitTest(p) else { return nil }
        var v: NSView? = hit
        while let x = v, x !== self { if x is NSButton { return hit }; v = x.superview }
        return self
    }
    override func mouseDown(with e: NSEvent) { downAt = e.locationInWindow }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 6 else { return }
        downAt = nil
        guard let sh = shelf else { return }
        // dragging a selected card carries the whole selection
        let views = sh.cards.enumerated().filter { sh.picked.contains($0.offset) }.map(\.element)
        let group = views.contains { $0 === self } ? views : [self]
        var items: [NSDraggingItem] = []
        for (n, v) in group.enumerated() {
            let writers: [NSPasteboardWriting]
            if v.clip.kind == .files, let paths = v.clip.paths, !paths.isEmpty {
                writers = paths.map { URL(fileURLWithPath: $0) as NSURL }
            } else {
                let item = NSPasteboardItem(); sh.history.fill(item, v.clip)
                // images also travel as a real file, so apps that only take files (Finder, chats, uploads) accept them
                if v.clip.kind == .image, let u = sh.history.dragFile(v.clip) { item.setString(u.absoluteString, forType: .fileURL) }
                writers = [item]
            }
            let snap = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: snap)
            let img = NSImage(size: v.bounds.size); img.addRepresentation(snap)
            for w in writers {
                let di = NSDraggingItem(pasteboardWriter: w)
                di.setDraggingFrame(bounds.offsetBy(dx: CGFloat(n) * 8, dy: CGFloat(n) * 8), contents: img)   // a small fanned stack
                items.append(di)
            }
        }
        let session = beginDraggingSession(with: items, event: e, source: self)
        session.draggingFormation = .pile
    }
    override func mouseUp(with e: NSEvent) {
        guard downAt != nil else { return }
        downAt = nil
        shelf?.clicked(self, e.modifierFlags)
    }
    override func rightMouseDown(with e: NSEvent) {
        let m = NSMenu()
        if clip.kind == .text {
            let ed = NSMenuItem(title: "Edit", action: #selector(editMe), keyEquivalent: ""); ed.target = self
            ed.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: "Edit"); m.addItem(ed)
        }
        let pin = NSMenuItem(title: clip.pinned == true ? "Unpin" : "Pin (keep forever)", action: #selector(pinMe), keyEquivalent: ""); pin.target = self
        pin.image = NSImage(systemSymbolName: clip.pinned == true ? "pin.slash" : "pin", accessibilityDescription: "Pin"); m.addItem(pin)
        let many = (shelf?.picked.count ?? 0) > 1 && (shelf.map { sh in sh.picked.contains { sh.cards.indices.contains($0) && sh.cards[$0] === self } } ?? false)
        let del = NSMenuItem(title: many ? "Delete \(shelf!.picked.count) clips" : "Delete", action: many ? #selector(removePicked) : #selector(removeMe), keyEquivalent: ""); del.target = self
        del.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Remove")
        m.addItem(del)
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    @objc func removeMe() { shelf?.history.remove(clip) }
    @objc func removePicked() { shelf?.deletePicked() }
    @objc func editMe() { shelf?.edit(clip) }
    @objc func pinMe() { shelf?.history.togglePin(clip) }

    var dragList: [Clip] {
        guard let sh = shelf else { return [clip] }
        let views = sh.cards.enumerated().filter { sh.picked.contains($0.offset) }.map(\.element)
        return (views.contains { $0 === self } ? views : [self]).map(\.clip)
    }

    // copy / generic / link: some apps only take a "generic" or "link" drop; never .move, the original stays put
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .generic, .link] }
    /// Once the drag leaves the shelf, the shelf gets out of the way (invisible, clicks and drops pass through), so
    /// whatever window sits under the cursor — even behind where the shelf was — can take the drop.
    func draggingSession(_ s: NSDraggingSession, movedTo p: NSPoint) {
        guard let sh = shelf, let panel = sh.panel else { return }
        let outside = !panel.frame.insetBy(dx: -4, dy: -4).contains(p)
        if outside, let pid = Shelf.appUnder(p) { sh.wakeAX(pid) }
        guard outside != panel.ignoresMouseEvents else { return }
        panel.ignoresMouseEvents = outside
        sh.editor.panel?.ignoresMouseEvents = outside
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = outside ? 0.16 : 0.2
            panel.animator().alphaValue = outside ? 0 : 1
            sh.editor.panel?.animator().alphaValue = outside ? 0 : 1
        }
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        guard let sh = shelf else { return }
        clog("drag ended op=\(operation.rawValue) at \(Int(p.x)),\(Int(p.y))")
        if operation != [] {
            sh.close(animated: false); sh.panel.ignoresMouseEvents = false
            // Some apps (Electron/Chromium ones like Claude, Discord) say yes to every drag and then drop text on the floor.
            // Check the text field under the drop actually got it; if not, paste it there.
            if !sh.panel.frame.contains(p) { sh.checkDrop(at: p, dragList) }
            return
        }
        // The app under the cursor refused the drop (most apps only take drops on a text field / drop zone).
        // Fall back to what the user meant: bring that app forward and paste the clip(s) into its focused field.
        if !sh.panel.frame.contains(p), let pid = Shelf.appUnder(p) {
            let list = dragList
            clog("drop fallback: paste into pid \(pid)")
            sh.panel.ignoresMouseEvents = false
            sh.pasteInto(pid: pid, list)
            return
        }
        // dropped nowhere: bring the shelf back
        sh.panel.ignoresMouseEvents = false
        sh.editor.panel?.ignoresMouseEvents = false
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.2; sh.panel.animator().alphaValue = 1; sh.editor.panel?.animator().alphaValue = 1 }
    }
}


/// A bare SF Symbol button: no plate, soft at rest, brightens under the pointer.
final class GlyphButton: NSButton {
    var rest = NSColor(white: 1, alpha: 0.5) { didSet { contentTintColor = rest } }
    var hot: NSColor = .white
    convenience init(_ sym: String, _ tip: String, target: AnyObject, action: Selector, size: CGFloat = 12) {
        self.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        isBordered = false; imagePosition = .imageOnly; imageScaling = .scaleNone; title = ""
        self.target = target; self.action = action; toolTip = tip
        contentTintColor = rest
        focusRingType = .none
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { contentTintColor = hot }
    override func mouseExited(with e: NSEvent) { contentTintColor = rest }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}
