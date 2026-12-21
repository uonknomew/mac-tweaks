import AppKit
import Carbon.HIToolbox

// MARK: - Clips
// Clipboard history on ⌥⌘C. The store and its history file are the ones the old Clips app used.

final class Clips {
    static let shared = Clips()
    private(set) var history: History?
    private(set) var shelf: Shelf?
    private let hotKey = LauncherHotKey()
    private var activity: NSObjectProtocol?
    private(set) var hotKeyOK = false

    var enabled: Bool {
        get { Feature.on("clips") }
        set { Feature.set("clips", newValue); newValue ? start() : stop() }
    }

    func start() {
        guard enabled else { return }
        if history == nil {
            history = History()
            shelf = Shelf(history: history!)
        }
        history?.watchCopies(true)
        // no App Nap: a napping process answers the hot key late
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Clips opens on a hot key") }
        hotKeyOK = hotKey.register(id: 50, keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in self?.shelf?.toggle() }
        mtlog("clips: hot key ⌥⌘C registered=\(hotKeyOK)")
    }

    func stop() {
        history?.watchCopies(false)
        hotKey.unregister(id: 50)
        shelf?.close(animated: false)
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    /// Plays the chosen flight from the middle of the screen to the pointer, so the settings can be tried.
    func previewFlight() {
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 336, height: 92)
        let img = NSImage(size: size, flipped: false) { r in
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 16, yRadius: 16)
            NSColor(white: 0.17, alpha: 0.92).setFill(); p.fill()
            clipMint.setStroke(); p.lineWidth = 2; p.stroke()
            ("Preview of a pasted entry" as NSString).draw(at: NSPoint(x: 16, y: 38), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white])
            return true
        }
        let from = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + 120, width: size.width, height: size.height)
        ClipFly.run([(img, from)], to: NSEvent.mouseLocation)
    }
}

/// Dev check, off every screen: `--clips-snapshot <dir>` draws the shelf and frames of each flight.
func clipsSnapshot(_ dir: String) {
    History.readOnly = true
    let h = History()
    let sh = Shelf(history: h)
    sh.offscreen = true
    sh.open()
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    // picking check: two separate ⇧ presses must keep both cards, a held sweep adds a run, ⌘ takes one out
    var ok = true
    func press(_ i: Int) { sh.hovered = i; sh.shiftChanged(true) }
    func expect(_ want: [Int], _ what: String) { let got = sh.picked.sorted(); if got != want { ok = false }; print(got == want ? "ok  " : "FAIL", what, got) }
    press(0); sh.shiftChanged(false); press(2); expect([0, 2], "two separate ⇧ presses")
    sh.clicked(sh.cards[2], .shift); expect([0, 2], "⇧-click keeps the gap")
    sh.shiftChanged(false); press(4); sh.sweep(to: 6); expect([0, 2, 4, 5, 6], "held sweep adds a run")
    sh.sweep(to: 5); expect([0, 2, 4, 5], "sweeping back shrinks only the run")
    sh.shiftChanged(false); sh.clicked(sh.cards[2], .command); expect([0, 4, 5], "⌘-click removes one")
    sh.clearPicked(); expect([], "clear")
    print(ok ? "picking: all passed" : "picking: FAILED")
    sh.hovered = nil
    sh.picked = [1, 2]; sh.keyed = 0; sh.updateSelection()
    func shot(_ w: NSWindow, _ name: String) {
        typealias Cap = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage"),
              let img = unsafeBitCast(f, to: Cap.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    shot(sh.panel, "shelf.png")
    let cards = sh.cards.prefix(3).map { (image: $0.snapshot(), frame: $0.frame.offsetBy(dx: -30000, dy: -30000)) }
    let saved = ClipFly.style
    for (id, _) in ClipFly.styles {
        ClipFly.style = id
        let d = ClipFly.run(Array(cards), to: NSPoint(x: -29200, y: -29500), offscreen: true)
        let start = Date()
        for (i, f) in [0.12, 0.3, 0.55].enumerated() {
            RunLoop.main.run(until: start.addingTimeInterval(d * f))
            if let w = ClipFly.windows.first { shot(w, "\(id)-\(i).png") }
        }
        RunLoop.main.run(until: start.addingTimeInterval(d + 0.2))
    }
    ClipFly.style = saved
}
