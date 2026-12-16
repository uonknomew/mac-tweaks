import AppKit

// MARK: - Raycast shine
// Raycast cannot be restyled (signed, closed app), so the launcher's bright rim and sheen are drawn in a click-through
// window laid exactly over Raycast's own panel. Rows and selection stay Raycast's.

final class RaycastShine {
    static let shared = RaycastShine()
    private var panel: NSPanel?
    private var rim: LauncherRimView?
    private var timer: Timer?
    private var monitor: Any?
    private var fastUntil = Date.distantPast
    private var shown = false
    private var radius: CGFloat = 20
    private var measured = false
    private var fast = false

    var enabled: Bool {
        get { Feature.on("raycastShine") }
        set { Feature.set("raycastShine", newValue); newValue ? start() : stop() }
    }

    func start() {
        guard enabled, timer == nil else { return }
        // look often right after ⌘Space or any key while it is up, rarely otherwise
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseUp]) { [weak self] _ in
            guard let self else { return }
            self.fastUntil = Date().addingTimeInterval(0.6)
            if !self.fast { self.schedule(fast: true) }
        }
        schedule(fast: false)
    }

    private func schedule(fast: Bool) {
        timer?.invalidate()
        self.fast = fast
        let t = Timer(timeInterval: fast ? 0.025 : 0.25, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = fast ? 0.004 : 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        panel?.orderOut(nil); shown = false
    }

    private let windows = DispatchQueue(label: "mactweaks.raycastshine", qos: .userInitiated)
    private var looking = false

    /// The window list comes from the window server and can take seconds on a busy Mac, so never on the main thread.
    private func tick() {
        guard !looking else { return }
        looking = true
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        windows.async { [weak self] in
            let found = self?.find(top: top)
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                guard self.timer != nil else { return }
                if let w = found { self.show(w) } else { self.hide() }
                let busy = self.shown || Date() < self.fastUntil
                if busy != self.fast { self.schedule(fast: busy) }
            }
        }
    }

    private func find(top: CGFloat) -> (frame: NSRect, layer: Int, id: CGWindowID)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard (w[kCGWindowOwnerName as String] as? String) == "Raycast",
                  let layer = w[kCGWindowLayer as String] as? Int, layer > 0, layer < 25,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], let width = b["Width"], let height = b["Height"],
                  width > 500, width < 1100, height > 50, height < 800,
                  ((w[kCGWindowAlpha as String] as? CGFloat) ?? 1) > 0.5,
                  let id = w[kCGWindowNumber as String] as? CGWindowID else { continue }
            return (NSRect(x: b["X"] ?? 0, y: top - (b["Y"] ?? 0) - height, width: width, height: height), layer, id)
        }
        return nil
    }

    /// Reads Raycast's own corner radius from the transparency at its corner (needs Screen Recording; else a default).
    private func measure(_ id: CGWindowID, width: CGFloat) {
        guard !measured, CGPreflightScreenCaptureAccess() else { return }
        typealias Cap = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage"),
              let img = unsafeBitCast(f, to: Cap.self)(.null, 1 << 3, id, 1 << 0)?.takeRetainedValue() else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        let scale = CGFloat(rep.pixelsWide) / width
        for d in 0..<min(rep.pixelsWide, rep.pixelsHigh) / 4 where (rep.colorAt(x: d, y: d)?.alphaComponent ?? 0) > 0.5 {
            let r = CGFloat(d) / scale / 0.293
            if r > 6, r < 44 { radius = r.rounded(); measured = true; mtlog("raycast shine: corner radius \(Int(radius))") }
            return
        }
    }

    private func show(_ w: (frame: NSRect, layer: Int, id: CGWindowID)) {
        if panel == nil {
            let p = NSPanel(contentRect: w.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
            p.animationBehavior = .none
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            let v = LauncherRimView(frame: NSRect(origin: .zero, size: w.frame.size))
            v.autoresizingMask = [.width, .height]
            p.contentView = v
            panel = p; rim = v
        }
        guard let p = panel else { return }
        if p.frame != w.frame { p.setFrame(w.frame, display: true) }
        if !shown {
            shown = true
            measure(w.id, width: w.frame.width)
            rim?.radius = radius
            p.level = NSWindow.Level(rawValue: w.layer + 1)
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; p.animator().alphaValue = 1 }
        }
    }

    private func hide() {
        guard shown else { return }
        shown = false
        panel?.orderOut(nil)
    }
}
