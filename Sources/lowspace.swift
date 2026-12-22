import AppKit

/// Low disk space card: Mac Tweaks' own panel (not a system notification), with a button that frees the space on the spot.
/// Clean up = empty the Trash (through Finder) + clear caches that apps rebuild by themselves. Nothing else is touched.
final class LowSpace: NSObject {
    static let shared = LowSpace()
    static let key = "LowSpaceCard"
    private static let snoozeKey = "LowSpaceSnoozedUntil"
    private let limit: Int64 = 40_000_000_000
    private var timer: Timer?
    private var panel: NSPanel?
    private let headline = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
    private let button = Pill()
    private let spinner = NSProgressIndicator()
    private var busy = false

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); newValue ? start() : stop() }
    }

    func start() {
        guard enabled, timer == nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 60; RunLoop.main.add(t, forMode: .common); timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.check() }
    }
    func stop() { timer?.invalidate(); timer = nil; close() }

    static func free() -> Int64 {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 else { return .max }
        return Int64(s.f_bavail) * Int64(s.f_bsize)
    }
    private static func text(_ b: Int64) -> String { "\(max(0, b) / 1_000_000_000) GB" }

    private func check() {
        guard enabled, !busy else { return }
        let f = Self.free()
        if f >= limit { UserDefaults.standard.removeObject(forKey: Self.snoozeKey); close(); return }
        guard Date().timeIntervalSince1970 > UserDefaults.standard.double(forKey: Self.snoozeKey) else { return }
        show(free: f)
    }

    // MARK: cleaning

    /// Folders apps rebuild on their own. The bundle id is skipped while that app is running.
    private static let caches: [(path: String, app: String?)] = [
        ("Library/Caches/Adobe/After Effects", "com.adobe.AfterEffects"),
        ("Library/Caches/com.spotify.client", "com.spotify.client"),
        ("Library/Developer/Xcode/DerivedData", "com.apple.dt.Xcode"),
        ("Library/Caches/Homebrew", nil), ("Library/Caches/pip", nil), ("Library/Caches/node-gyp", nil),
        ("Library/Caches/org.swift.swiftpm", nil), (".npm/_cacache", nil), (".cache/clang", nil),
    ]

    private static func clearCaches() {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        for c in caches {
            if let app = c.app, running.contains(where: { $0.hasPrefix(app) }) { continue }
            let dir = home.appendingPathComponent(c.path)
            guard dir.resolvingSymlinksInPath().path == dir.path else { continue }   // moved elsewhere by a link: leave it
            for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: item) }
        }
    }

    /// Returns nil when it worked. Finder does the emptying, so no Full Disk Access is needed.
    private static func emptyTrash() -> String? {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "with timeout of 1800 seconds\ntell application \"Finder\"\nif (count of items of trash) > 0 then\nset w to warns before emptying of trash\nset warns before emptying of trash to false\ntry\nempty trash\nend try\nset warns before emptying of trash to w\nend if\nend tell\nend timeout"]
        p.standardError = err; p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return "\(error)" }
        let e = err.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return p.terminationStatus == 0 ? nil : String(decoding: e, as: UTF8.self)
    }

    @objc private func clean() {
        guard !busy else { return }
        busy = true
        let before = Self.free()
        button.isHidden = true; spinner.isHidden = false; spinner.startAnimation(nil)
        headline.stringValue = "Cleaning up"; detail.stringValue = "Emptying the Trash and clearing app caches"
        DispatchQueue.global(qos: .userInitiated).async {
            Self.clearCaches()
            let failure = Self.emptyTrash()
            Thread.sleep(forTimeInterval: 3)   // APFS hands the blocks back a moment later
            let after = Self.free()
            DispatchQueue.main.async {
                self.spinner.stopAnimation(nil); self.spinner.isHidden = true; self.busy = false
                self.headline.stringValue = "Freed \(Self.text(after - before))"
                if let failure {
                    mtlog("low space: Trash not emptied: \(failure.trimmingCharacters(in: .whitespacesAndNewlines))")
                    self.detail.stringValue = "Caches are cleared, but Finder didn't empty the Trash"
                    self.button.title = "Try again"; self.button.isHidden = false
                    return
                }
                self.detail.stringValue = "\(Self.text(after)) free now"
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if !self.busy { self.close() } }
            }
        }
    }

    // MARK: card

    private final class Card: NSView {
        var onClick: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseUp(with event: NSEvent) { onClick?() }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }
    /// Solid blue capsule, so the action reads on glass over any wallpaper.
    private final class Pill: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var isFlipped: Bool { true }
        override var isHighlighted: Bool { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            let blue = NSColor.systemBlue
            (isHighlighted ? blue.blended(withFraction: 0.25, of: .black)! : blue).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
            let t = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
            let z = t.size(); t.draw(at: NSPoint(x: (bounds.width - z.width) / 2, y: (bounds.height - z.height) / 2))
        }
    }
    private final class PressButton: NSButton { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }

    static let size = NSSize(width: 392, height: 84)

    /// The card's contents, also used by the offscreen preview.
    func makeCard(free f: Int64) -> NSView {
        let card = Card(frame: NSRect(origin: .zero, size: Self.size))
        card.onClick = { [weak self] in   // body click: look at what would go
            guard self?.busy == false else { return }
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
        }
        let icon = NSImageView(frame: NSRect(x: 16, y: 18, width: 48, height: 48))
        icon.image = NSWorkspace.shared.icon(forFile: "/Applications/Mac Tweaks.app"); icon.imageScaling = .scaleProportionallyUpOrDown
        headline.stringValue = "\(Self.text(f)) left on your Mac"
        headline.font = .systemFont(ofSize: 14, weight: .semibold); headline.textColor = .labelColor
        headline.frame = NSRect(x: 76, y: 44, width: 180, height: 19)
        detail.stringValue = "Empty the Trash and clear app caches"
        detail.font = .systemFont(ofSize: 12); detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 2; detail.lineBreakMode = .byWordWrapping; detail.cell?.wraps = true
        detail.frame = NSRect(x: 76, y: 11, width: 176, height: 32)
        button.title = "Clean up"; button.isHidden = false; button.target = self; button.action = #selector(clean)
        button.frame = NSRect(x: 262, y: 25, width: 92, height: 34)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isHidden = true
        spinner.frame = NSRect(x: 300, y: 34, width: 16, height: 16)
        let x = PressButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Not today")!
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))!, target: self, action: #selector(snooze))
        x.isBordered = false; x.contentTintColor = .tertiaryLabelColor
        x.frame = NSRect(x: Self.size.width - 28, y: Self.size.height - 28, width: 20, height: 20)
        [icon, headline, detail, button, spinner, x].forEach(card.addSubview)
        return card
    }

    private func show(free f: Int64) {
        if panel != nil { headline.stringValue = "\(Self.text(f)) left on your Mac"; return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        let end = NSRect(x: v.maxX - Self.size.width - 14, y: v.maxY - Self.size.height - 14, width: Self.size.width, height: Self.size.height)
        let p = NSPanel(contentRect: end.offsetBy(dx: 40, dy: 0), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: Self.size)); glass.cornerRadius = 22
        glass.contentView = makeCard(free: f); p.contentView = glass
        p.alphaValue = 0; p.orderFrontRegardless(); panel = p
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.25; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0, 0, 1)
            p.animator().setFrame(end, display: true); p.animator().alphaValue = 1
        }
    }

    /// The X: quiet for a day.
    @objc private func snooze() {
        UserDefaults.standard.set(Date().timeIntervalSince1970 + 86_400, forKey: Self.snoozeKey)
        if !busy { close() }
    }
    private func close() {
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.15; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0, 0, 1)
            p.animator().setFrame(p.frame.offsetBy(dx: 40, dy: 0), display: true); p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}
