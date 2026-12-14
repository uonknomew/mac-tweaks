import Cocoa

// Editing a text clip: a glass panel that rises above the shelf. Change the text (saved back into the same
// history slot), or select part of it and drag that out / paste or copy just that part.

final class EditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class EditorTextView: NSTextView {
    weak var editor: Editor?
    override func keyDown(with e: NSEvent) {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.keyCode == 53 { editor?.close(save: true); return }                          // esc: keep edits, close
        if (e.keyCode == 36 || e.keyCode == 76) && mods == .command { editor?.pasteSelection(); return }   // ⌘↩ paste
        if e.charactersIgnoringModifiers == "s" && mods == .command { editor?.save(); return }
        super.keyDown(with: e)
    }
}

final class Editor: NSObject {
    unowned let shelf: Shelf
    var panel: EditorPanel?
    var clip: Clip?
    var tv: EditorTextView!

    init(shelf: Shelf) { self.shelf = shelf }

    var isOpen: Bool { panel != nil }

    func open(_ c: Clip, above f: NSRect) {
        close(save: true, animated: false)
        clip = c
        let size = NSSize(width: min(640, max(460, f.width * 0.6)), height: 300)
        var frame = NSRect(x: f.midX - size.width / 2, y: f.maxY + 12, width: size.width, height: size.height)
        if shelf.offscreen { frame.origin = NSPoint(x: -30000, y: -29000) }
        let p = EditorPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.appearance = NSAppearance(named: .darkAqua)

        let glass: NSView
        if let G = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            glass = G.init(frame: NSRect(origin: .zero, size: size)); glass.setValue(22.0, forKey: "cornerRadius")
        } else {
            let v = NSVisualEffectView(frame: NSRect(origin: .zero, size: size)); v.material = .hudWindow; v.state = .active
            v.wantsLayer = true; v.layer?.cornerRadius = 22; v.layer?.masksToBounds = true; glass = v
        }
        let box = ClipFlipped(frame: NSRect(origin: .zero, size: size))

        // toolbar: source app + pencil on the left, actions on the right (icons, words in tooltips)
        if let id = c.sourceApp, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let ic = NSImageView(frame: NSRect(x: 16, y: 12, width: 20, height: 20)); ic.image = NSWorkspace.shared.icon(forFile: u.path)
            box.addSubview(ic)
        }
        let pen = NSImageView(frame: NSRect(x: 42, y: 13, width: 18, height: 18))
        pen.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: "Editing"); pen.contentTintColor = .secondaryLabelColor
        box.addSubview(pen)
        var x = size.width - 16
        for (sym, tip, sel) in [("xmark", "Close (Esc) — edits are kept", #selector(closeTapped)),
                                ("checkmark", "Save (⌘S)", #selector(save)),
                                ("doc.on.doc", "Copy the selection (or all)", #selector(copySelection)),
                                ("doc.on.clipboard", "Paste the selection (or all) into the app underneath (⌘↩)", #selector(pasteSelection))] {
            x -= 30
            let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip)!, target: self, action: sel)
            b.isBordered = false; b.contentTintColor = sym == "checkmark" ? NSColor(red: 0.45, green: 0.85, blue: 0.62, alpha: 1) : .white
            b.frame = NSRect(x: x, y: 10, width: 26, height: 24); b.toolTip = tip
            box.addSubview(b)
        }

        let sv = NSScrollView(frame: NSRect(x: 12, y: 42, width: size.width - 24, height: size.height - 54))
        sv.drawsBackground = false; sv.hasVerticalScroller = true; sv.autohidesScrollers = true; sv.borderType = .noBorder
        let t = EditorTextView(frame: sv.bounds)
        t.editor = self
        t.isRichText = false; t.allowsUndo = true; t.drawsBackground = false
        t.font = .systemFont(ofSize: 13); t.textColor = .labelColor
        t.insertionPointColor = NSColor(red: 0.45, green: 0.85, blue: 0.62, alpha: 1)
        t.textContainerInset = NSSize(width: 6, height: 6)
        t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false
        t.minSize = NSSize(width: 0, height: sv.bounds.height); t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        t.isVerticallyResizable = true; t.autoresizingMask = [.width]
        t.textContainer?.widthTracksTextView = true
        t.string = c.text ?? ""
        sv.documentView = t
        box.addSubview(sv)
        tv = t

        if glass.responds(to: Selector(("setContentView:"))) { glass.setValue(box, forKey: "contentView") } else { glass.addSubview(box) }
        p.contentView = glass
        panel = p

        // rise: fast in, slow out
        p.alphaValue = 0
        p.setFrame(frame.offsetBy(dx: 0, dy: -18), display: false)
        p.orderFrontRegardless()
        if shelf.offscreen { p.alphaValue = 1; p.setFrame(frame, display: true); return }
        p.makeKey()
        p.makeFirstResponder(t)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.36; ctx.timingFunction = clipEase
            p.animator().setFrame(frame, display: true); p.animator().alphaValue = 1
        }
    }

    @objc func save() {
        guard let c = clip, let t = tv else { return }
        shelf.history.update(c, text: t.string)
        clip?.text = t.string
    }

    @objc func closeTapped() { close(save: true) }

    func close(save keep: Bool, animated: Bool = true) {
        guard let p = panel else { return }
        if keep { save() }
        panel = nil; clip = nil
        guard animated else { p.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14; ctx.timingFunction = clipEaseAway
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
        if shelf.isOpen { shelf.panel.makeKey(); shelf.panel.makeFirstResponder(shelf.search) }
    }

    /// the selected text, or everything when nothing is selected
    var chosen: String {
        guard let t = tv else { return "" }
        let r = t.selectedRange()
        return r.length > 0 ? (t.string as NSString).substring(with: r) : t.string
    }

    @objc func copySelection() {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(chosen, forType: .string)       // a real copy: it goes into the history too
    }

    @objc func pasteSelection() {
        let text = chosen
        save()
        shelf.history.write(Clip(kind: .text, text: text))
        close(save: false)
        shelf.close(animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down); e?.flags = .maskCommand
                e?.post(tap: .cghidEventTap)
            }
        }
    }
}
