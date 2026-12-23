import AppKit
import Carbon.HIToolbox
import NaturalLanguage
import FoundationModels

// MARK: - Glass Launcher
// A command palette in the switcher's language: clear Liquid Glass that samples what is behind it, a clear glass lens
// for the selected row with the switcher's rim, fast-in slow-out motion with no overshoot. Opens on a global hot key
// (Carbon, no event tap), searches apps and a few system commands, does sums, falls back to a web search.
// The bottom action pill (primary action ↩, Actions ⌘K) and the running-app dot follow Raycast.

private let launcherEase = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

/// Solves the cubic-bezier ease for a manual timer (x → y), so frame-driven motion uses the same curve as Core Animation.
private func easeOut(_ x: CGFloat) -> CGFloat {
    let p1 = CGPoint(x: 0.16, y: 1), p2 = CGPoint(x: 0.3, y: 1)
    func bez(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t }
    var lo: CGFloat = 0, hi: CGFloat = 1, t: CGFloat = x
    for _ in 0..<24 { t = (lo + hi) / 2; if bez(t, p1.x, p2.x) < x { lo = t } else { hi = t } }
    return bez(t, p1.y, p2.y)
}

final class LauncherRimView: NSView {
    private let sheen = CAGradientLayer(), rim = CAGradientLayer(), rimMask = CAShapeLayer()
    var radius: CGFloat = 15 { didSet { needsLayout = true } }
    var strength: CGFloat = 1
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
        rimMask.lineWidth = 1.4
        rim.mask = rimMask
        layer?.addSublayer(sheen)
        layer?.addSublayer(rim)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sheen.frame = bounds; sheen.cornerRadius = radius; sheen.cornerCurve = .continuous
        sheen.opacity = Float(strength)
        rim.frame = bounds; rimMask.frame = bounds; rim.opacity = Float(strength)
        rimMask.path = CGPath(roundedRect: bounds.insetBy(dx: 0.7, dy: 0.7), cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
    }
}

// MARK: Model

enum LauncherCommand: String, CaseIterable {
    case emoji, searchFiles, lock, sleep, darkMode, hideOthers, quitOthers, restartFrontmost
    var title: String {
        switch self {
        case .emoji: return "Search Emoji & Symbols"
        case .searchFiles: return "Search Files"
        case .lock: return "Lock Screen"
        case .sleep: return "Sleep"
        case .darkMode: return "Toggle Dark Mode"
        case .hideOthers: return "Hide All Apps Except Frontmost"
        case .quitOthers: return "Quit All Apps Except Frontmost"
        case .restartFrontmost: return "Restart Frontmost App"
        }
    }
    var keywords: String {
        switch self {
        case .emoji: return "emoji symbols smiley face picker"
        case .searchFiles: return "files file find finder documents folder"
        case .lock: return "lock screen"
        case .sleep: return "sleep computer"
        case .darkMode: return "dark mode light appearance theme"
        case .hideOthers: return "hide others"
        case .quitOthers: return "quit others close"
        case .restartFrontmost: return "restart relaunch reopen"
        }
    }
    var symbol: String {
        switch self {
        case .emoji: return "face.smiling"
        case .searchFiles: return "doc.text.magnifyingglass"
        case .lock: return "lock.fill"
        case .sleep: return "moon.zzz.fill"
        case .darkMode: return "circle.lefthalf.filled"
        case .hideOthers: return "eye.slash.fill"
        case .quitOthers: return "xmark.circle.fill"
        case .restartFrontmost: return "arrow.clockwise"
        }
    }
    var colors: (NSColor, NSColor) {
        switch self {
        case .searchFiles: return (NSColor(srgbRed: 0.40, green: 0.72, blue: 1, alpha: 1), NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 1))
        case .emoji: return (NSColor(srgbRed: 1.00, green: 0.80, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.96, green: 0.55, blue: 0.10, alpha: 1))
        case .lock: return (NSColor(srgbRed: 0.45, green: 0.48, blue: 0.56, alpha: 1), NSColor(srgbRed: 0.27, green: 0.29, blue: 0.36, alpha: 1))
        case .sleep: return (NSColor(srgbRed: 0.42, green: 0.40, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.26, green: 0.22, blue: 0.70, alpha: 1))
        case .darkMode: return (NSColor(srgbRed: 0.30, green: 0.32, blue: 0.40, alpha: 1), NSColor(srgbRed: 0.10, green: 0.11, blue: 0.15, alpha: 1))
        case .hideOthers: return (NSColor(srgbRed: 0.35, green: 0.70, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.10, green: 0.45, blue: 0.85, alpha: 1))
        case .quitOthers: return (NSColor(srgbRed: 1.00, green: 0.45, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.82, green: 0.18, blue: 0.20, alpha: 1))
        case .restartFrontmost: return (NSColor(srgbRed: 0.40, green: 0.85, blue: 0.55, alpha: 1), NSColor(srgbRed: 0.12, green: 0.62, blue: 0.35, alpha: 1))
        }
    }
}

enum LauncherAction: Equatable {
    case open, showInFinder, quit, hide, copyPath, run, copyAnswer, searchWeb
    case favorite, unfavorite, moveUp, moveDown, setHotkey, setAlias, resetRanking, pasteEmoji, copyEmoji, openLink, quickLook
    var title: String {
        switch self {
        case .open: return "Open Application"
        case .showInFinder: return "Show in Finder"
        case .quit: return "Quit Application"
        case .hide: return "Hide Application"
        case .copyPath: return "Copy Path"
        case .run: return "Run Command"
        case .copyAnswer: return "Copy Answer"
        case .searchWeb: return "Search Web"
        case .favorite: return "Add to Favorites"
        case .unfavorite: return "Remove from Favorites"
        case .moveUp: return "Move Up in Favorites"
        case .moveDown: return "Move Down in Favorites"
        case .setHotkey: return "Record Hotkey…"
        case .setAlias: return "Set Alias…"
        case .resetRanking: return "Reset Ranking"
        case .pasteEmoji: return "Paste Emoji"
        case .copyEmoji: return "Copy Emoji"
        case .openLink: return "Open Result"
        case .quickLook: return "Quick Look"
        }
    }
    var symbol: String {
        switch self {
        case .open: return "arrow.up.forward.app"
        case .showInFinder: return "folder"
        case .quit: return "xmark.circle"
        case .hide: return "eye.slash"
        case .copyPath: return "doc.on.doc"
        case .run: return "play"
        case .copyAnswer: return "doc.on.doc"
        case .searchWeb: return "magnifyingglass"
        case .favorite: return "star"
        case .unfavorite: return "star.slash"
        case .moveUp: return "arrow.up"
        case .moveDown: return "arrow.down"
        case .setHotkey: return "keyboard"
        case .setAlias: return "character.cursor.ibeam"
        case .resetRanking: return "arrow.counterclockwise"
        case .pasteEmoji: return "doc.on.clipboard"
        case .copyEmoji: return "doc.on.doc"
        case .openLink: return "arrow.up.right.square"
        case .quickLook: return "eye"
        }
    }
    /// Raycast's default keys for the same actions; they work straight from the list, not only inside ⌘K.
    var shortcut: [String] {
        switch self {
        case .open, .run, .copyAnswer, .searchWeb, .pasteEmoji, .openLink: return ["↩"]
        case .copyEmoji: return ["⌘", "↩"]
        case .quickLook: return ["⌘", "Y"]
        case .showInFinder: return ["⌘", "↩"]
        case .copyPath: return ["⌘", "⇧", "C"]
        case .favorite, .unfavorite: return ["⌘", "⇧", "F"]
        case .moveUp: return ["⌥", "⌘", "↑"]
        case .moveDown: return ["⌥", "⌘", "↓"]
        default: return []
        }
    }
    /// Actions that change the launcher itself and keep it open.
    var staysOpen: Bool { [.favorite, .unfavorite, .moveUp, .moveDown, .setHotkey, .setAlias, .resetRanking].contains(self) }
}

struct LauncherItem {
    enum Kind { case app(URL), command(LauncherCommand), calc(String), web(String), action(LauncherAction), emoji(String), answer(LauncherAnswer), file(URL) }
    let id: String
    let title: String
    var subtitle: String = ""
    let accessory: String
    let kind: Kind
    var primary: LauncherAction {
        switch kind {
        case .app: return .open
        case .command: return .run
        case .calc: return .copyAnswer
        case .web: return .searchWeb
        case .action(let a): return a
        case .emoji: return .pasteEmoji
        case .answer(let a): return a.copy != nil ? .copyAnswer : .openLink
        case .file: return .open
        }
    }
}

/// Tiny arithmetic parser (+ − × ÷ ^, parentheses, decimal comma or point). Returns nil for anything else, never throws.
enum LauncherCalc {
    static func evaluate(_ raw: String) -> Double? {
        let s = raw.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "x", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        let chars = Array(s.filter { !$0.isWhitespace })
        guard chars.contains(where: { $0.isNumber }), chars.contains(where: { "+-*/^()".contains($0) }),
              chars.allSatisfy({ $0.isNumber || ".+-*/^()".contains($0) }) else { return nil }
        var i = 0
        func peek() -> Character? { i < chars.count ? chars[i] : nil }
        func number() -> Double? {
            let start = i
            while let c = peek(), c.isNumber || c == "." { i += 1 }
            return i > start ? Double(String(chars[start..<i])) : nil
        }
        func primary() -> Double? {
            if peek() == "(" { i += 1; let v = expr(); guard peek() == ")" else { return nil }; i += 1; return v }
            return number()
        }
        func unary() -> Double? {
            if peek() == "-" { i += 1; return unary().map { -$0 } }
            if peek() == "+" { i += 1; return unary() }
            return primary()
        }
        func power() -> Double? {
            guard let base = unary() else { return nil }
            if peek() == "^" { i += 1; guard let e = power() else { return nil }; return pow(base, e) }
            return base
        }
        func term() -> Double? {
            guard var v = power() else { return nil }
            while let c = peek(), c == "*" || c == "/" {
                i += 1; guard let r = power() else { return nil }
                v = c == "*" ? v * r : v / r
            }
            return v
        }
        func expr() -> Double? {
            guard var v = term() else { return nil }
            while let c = peek(), c == "+" || c == "-" {
                i += 1; guard let r = term() else { return nil }
                v = c == "+" ? v + r : v - r
            }
            return v
        }
        guard let v = expr(), i == chars.count, v.isFinite else { return nil }
        return v
    }
    static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.10g", v)
        if s.contains(".") && !s.contains("e") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
        return s
    }
}

private func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

/// Higher is better; nil = no match. Prefix > word start > initials > substring > in-order letters.
private func matchScore(_ name: String, _ query: String) -> Int? {
    let n = fold(name), q = fold(query)
    guard !q.isEmpty else { return nil }
    if n == q { return 1000 }
    if n.hasPrefix(q) { return 900 - min(60, n.count - q.count) }
    var words: [String] = []
    var current = ""
    var previous: Character = " "
    for c in name {
        let boundary = c == " " || c == "-" || c == "." || c == "_"
        if boundary { if !current.isEmpty { words.append(current) }; current = ""; previous = c; continue }
        if c.isUppercase && previous.isLowercase && !current.isEmpty { words.append(current); current = "" }
        current.append(c); previous = c
    }
    if !current.isEmpty { words.append(current) }
    let folded = words.map(fold)
    if folded.contains(where: { $0.hasPrefix(q) }) { return 800 }
    let initials = String(folded.compactMap { $0.first })
    if initials.hasPrefix(q) { return 720 }
    if n.contains(q) { return 600 }
    guard let first = q.first, folded.contains(where: { $0.first == first }) else { return nil }
    var gaps = 0, qi = q.startIndex, last: String.Index? = nil
    for idx in n.indices where qi < q.endIndex {
        if n[idx] == q[qi] {
            if let l = last, n.index(after: l) != idx { gaps += 1 }
            last = idx; qi = q.index(after: qi)
        }
    }
    return qi == q.endIndex ? max(50, 300 - gaps * 60) : nil
}

// MARK: Hot key (Carbon: no event tap, nothing on the keystroke path)


private var launcherHotKeyHandlers: [UInt32: () -> Void] = [:]
private let launcherHotKeySignature = OSType(0x4D544C43)   // 'MTLC'

/// Carbon hot keys for the launcher (id 1) and per-item hotkeys (id ≥ 100). The handler answers ONLY keys with the 'MTLC'
/// signature: other Mac Tweaks modules (the F5 mic key) share the same event target, and handlers installed later run first.
final class LauncherHotKey {
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private static var installed = false
    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, _ handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        if !Self.installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hk = EventHotKeyID()
                let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                            nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                guard err == noErr, hk.signature == launcherHotKeySignature, let h = launcherHotKeyHandlers[hk.id] else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async { h() }
                return noErr
            }, 1, &spec, nil, nil)
            Self.installed = true
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: launcherHotKeySignature, id: id), GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        launcherHotKeyHandlers[id] = handler
        return true
    }
    func unregister(id: UInt32) {
        if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
        launcherHotKeyHandlers[id] = nil
    }
    func unregisterAll(from: UInt32) { for id in refs.keys where id >= from { unregister(id: id) } }
}

// MARK: Views

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Flipped so rows lay out top-down.
class LauncherFlippedView: NSView { override var isFlipped: Bool { true } }

final class LauncherRowView: LauncherFlippedView {
    let icon = NSImageView()
    let dot = NSView()
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(labelWithString: "")
    let accessory = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
        dot.layer?.cornerRadius = 2
        for t in [title, subtitle, accessory] {
            t.lineBreakMode = .byTruncatingTail
            t.maximumNumberOfLines = 1
            let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = 3; sh.shadowOffset = .zero
            t.shadow = sh
        }
        title.font = .systemFont(ofSize: 15)
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = NSColor.white.withAlphaComponent(0.5)
        accessory.font = .systemFont(ofSize: 13)
        accessory.textColor = NSColor.white.withAlphaComponent(0.5)
        accessory.alignment = .right
        [icon, dot, title, subtitle, accessory].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var capViews: [LauncherKeyCap] = []

    /// caps: keycaps drawn left of the accessory text (an item's hotkey and alias, or an action's shortcut).
    func show(_ item: LauncherItem, image: NSImage?, running: Bool, selected: Bool, caps: [String] = [], accessoryText: String? = nil) {
        let h = bounds.height, w = bounds.width
        icon.image = image
        icon.frame = NSRect(x: 14, y: (h - 30) / 2 - 1, width: 30, height: 30)
        dot.isHidden = !running
        dot.frame = NSRect(x: 14 + 13, y: icon.frame.maxY + 1.5, width: 4, height: 4)
        title.stringValue = item.title
        title.font = .systemFont(ofSize: 15, weight: selected ? .semibold : .regular)
        title.textColor = NSColor.white.withAlphaComponent(selected ? 1 : 0.88)
        accessory.stringValue = accessoryText ?? item.accessory
        let accessoryW = accessory.stringValue.isEmpty ? 0 : ceil(accessory.attributedStringValue.size().width) + 4
        accessory.frame = NSRect(x: w - 16 - accessoryW, y: (h - 18) / 2, width: accessoryW, height: 18)
        if capViews.map(\.string) != caps {
            capViews.forEach { $0.removeFromSuperview() }
            capViews = caps.map { LauncherKeyCap($0) }
            capViews.forEach(addSubview)
        }
        var x = accessory.frame.minX - (accessoryW > 0 ? 12 : 0)
        for cap in capViews.reversed() {
            let cw = cap.width
            x -= cw
            cap.frame = NSRect(x: x, y: (h - 22) / 2, width: cw, height: 22)
            x -= 4
        }
        let rightEdge = capViews.isEmpty ? accessory.frame.minX : x
        let titleW = min(ceil(title.attributedStringValue.size().width) + 4, rightEdge - 56 - 20)
        title.frame = NSRect(x: 56, y: (h - 20) / 2, width: max(0, titleW), height: 20)
        subtitle.stringValue = item.subtitle
        subtitle.isHidden = item.subtitle.isEmpty
        let subX = title.frame.maxX + 8
        subtitle.frame = NSRect(x: subX, y: (h - 18) / 2 + 0.5, width: max(0, rightEdge - 12 - subX), height: 18)
    }
}

final class LauncherKeyCap: NSView {
    private let text = NSTextField(labelWithString: "")
    init(_ s: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        text.stringValue = s
        text.font = .systemFont(ofSize: 11, weight: .medium)
        text.textColor = NSColor.white.withAlphaComponent(0.75)
        text.alignment = .center
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    var string: String { text.stringValue }
    var width: CGFloat { max(20, ceil(text.attributedStringValue.size().width) + 12) }
    override func layout() {
        super.layout()
        let ih = text.intrinsicContentSize.height
        text.frame = NSRect(x: 0, y: (bounds.height - ih) / 2, width: bounds.width, height: ih)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The Raycast-style action pill: "<primary> ↩ | Actions ⌘ K" on a clear glass capsule.
final class LauncherActionPill: NSView {
    let glass: NSView
    private let rim = LauncherRimView()
    private let primary = NSTextField(labelWithString: "Open Application")
    private let actions = NSTextField(labelWithString: "Actions")
    private let enterCap = LauncherKeyCap("↩")
    private let cmdCap = LauncherKeyCap("⌘")
    private let kCap = LauncherKeyCap("K")
    private(set) var primaryRect = NSRect.zero
    private(set) var actionsRect = NSRect.zero
    override init(frame: NSRect) {
        if #available(macOS 26, *) {
            let g = NSGlassEffectView()
            g.style = .clear
            g.tintColor = NSColor.black.withAlphaComponent(0.16)
            glass = g
        } else {
            let v = NSVisualEffectView(); v.material = .hudWindow; v.state = .active; glass = v
        }
        super.init(frame: frame)
        addSubview(glass)
        let content = LauncherFlippedView()
        if #available(macOS 26, *), let g = glass as? NSGlassEffectView { g.contentView = content } else { glass.addSubview(content) }
        rim.strength = 0.55
        content.addSubview(rim)
        for t in [primary, actions] {
            t.font = .systemFont(ofSize: 13, weight: .medium)
            content.addSubview(t)
        }
        primary.textColor = NSColor.white.withAlphaComponent(0.95)
        actions.textColor = NSColor.white.withAlphaComponent(0.6)
        [enterCap, cmdCap, kCap].forEach(content.addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setPrimary(_ s: String) { primary.stringValue = s; needsLayout = true; layoutSubtreeIfNeeded() }

    private func measure(_ t: NSTextField) -> NSSize {
        let s = t.attributedStringValue.size()
        return NSSize(width: ceil(s.width) + 2, height: ceil(s.height))
    }

    var fittingWidth: CGFloat {
        14 + measure(primary).width + 8 + enterCap.width + 16 + measure(actions).width + 8 + cmdCap.width + 4 + kCap.width + 8
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        glass.frame = bounds
        if #available(macOS 26, *), let g = glass as? NSGlassEffectView { g.cornerRadius = h / 2 } else { glass.wantsLayer = true; glass.layer?.cornerRadius = h / 2 }
        rim.frame = bounds; rim.radius = h / 2
        let capH: CGFloat = 20
        var x: CGFloat = 14
        let pw = measure(primary).width, ph = measure(primary).height
        primary.frame = NSRect(x: x, y: (h - ph) / 2, width: pw, height: ph); x += pw + 8
        enterCap.frame = NSRect(x: x, y: (h - capH) / 2, width: enterCap.width, height: capH); x += enterCap.width
        primaryRect = NSRect(x: 0, y: 0, width: x + 8, height: h)
        x += 16
        let aw = measure(actions).width
        actions.frame = NSRect(x: x, y: (h - ph) / 2, width: aw, height: ph)
        let actionsStart = x - 8
        x += aw + 8
        cmdCap.frame = NSRect(x: x, y: (h - capH) / 2, width: cmdCap.width, height: capH); x += cmdCap.width + 4
        kCap.frame = NSRect(x: x, y: (h - capH) / 2, width: kCap.width, height: capH); x += kCap.width
        actionsRect = NSRect(x: actionsStart, y: 0, width: bounds.width - actionsStart, height: h)
    }
}

/// Glass body: all content lives in here, laid out top-down from the search bar.
final class LauncherBody: LauncherFlippedView {
    weak var owner: GlassLauncher?
    override var acceptsFirstResponder: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { owner?.hover(convert(event.locationInWindow, from: nil)) }
    override func mouseDown(with event: NSEvent) { owner?.click(convert(event.locationInWindow, from: nil)) }
    override func scrollWheel(with event: NSEvent) { owner?.scroll(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas) }
}

final class LauncherField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
}

// MARK: Smart answers

/// A result shown straight in the launcher (weather, a conversion, a definition…), so there is nothing to search for.
struct LauncherAnswer {
    let symbol: String
    let colors: (NSColor, NSColor)
    var copy: String? = nil
    var url: URL? = nil
}

/// Answers for what you type: local ones (units, dictionary) instantly, network ones (weather, time, currency,
/// Wikipedia, Google suggestions) a moment later. Only the typed text is sent, and only to the service that answers it.
enum LauncherSmart {
    static let ua = "GlassLauncher/1.0 (macOS)"
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    static func item(_ id: String, _ title: String, _ subtitle: String, _ accessory: String, _ a: LauncherAnswer) -> LauncherItem {
        LauncherItem(id: "answer." + id, title: title, subtitle: subtitle, accessory: accessory, kind: .answer(a))
    }
    private static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }
    static func number(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{a0}", with: "").replacingOccurrences(of: ",", with: "."))
    }
    static func format(_ v: Double, digits: Int = 2) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(v) < 1 ? 4 : digits
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }

    // MARK: units (local)

    private static let units: [String: Dimension] = {
        var u: [String: Dimension] = [:]
        func add(_ d: Dimension, _ names: String) { for n in names.split(separator: " ") { u[String(n)] = d } }
        add(UnitLength.meters, "m meter meters metre metres"); add(UnitLength.kilometers, "km kilometer kilometers kilometre kilometres")
        add(UnitLength.centimeters, "cm centimeter centimeters"); add(UnitLength.millimeters, "mm millimeter millimeters")
        add(UnitLength.miles, "mi mile miles"); add(UnitLength.feet, "ft foot feet"); add(UnitLength.inches, "in inch inches")
        add(UnitLength.yards, "yd yard yards")
        add(UnitMass.kilograms, "kg kilo kilos kilogram kilograms"); add(UnitMass.grams, "g gram grams"); add(UnitMass.pounds, "lb lbs pound pounds")
        add(UnitMass.ounces, "oz ounce ounces"); add(UnitMass.metricTons, "t ton tons tonne tonnes")
        add(UnitTemperature.celsius, "c °c celsius"); add(UnitTemperature.fahrenheit, "f °f fahrenheit"); add(UnitTemperature.kelvin, "k kelvin")
        add(UnitVolume.liters, "l liter liters litre litres"); add(UnitVolume.milliliters, "ml milliliter milliliters")
        add(UnitVolume.gallons, "gal gallon gallons"); add(UnitVolume.cups, "cup cups"); add(UnitVolume.fluidOunces, "floz")
        add(UnitSpeed.kilometersPerHour, "kmh km/h kph"); add(UnitSpeed.milesPerHour, "mph"); add(UnitSpeed.metersPerSecond, "m/s")
        return u
    }()
    private static let defaultTarget: [Dimension: Dimension] = [
        UnitLength.kilometers: UnitLength.miles, UnitLength.miles: UnitLength.kilometers, UnitLength.meters: UnitLength.feet,
        UnitLength.feet: UnitLength.meters, UnitLength.centimeters: UnitLength.inches, UnitLength.inches: UnitLength.centimeters,
        UnitLength.millimeters: UnitLength.inches, UnitLength.yards: UnitLength.meters,
        UnitMass.kilograms: UnitMass.pounds, UnitMass.pounds: UnitMass.kilograms, UnitMass.grams: UnitMass.ounces, UnitMass.ounces: UnitMass.grams,
        UnitMass.metricTons: UnitMass.pounds,
        UnitTemperature.celsius: UnitTemperature.fahrenheit, UnitTemperature.fahrenheit: UnitTemperature.celsius, UnitTemperature.kelvin: UnitTemperature.celsius,
        UnitVolume.liters: UnitVolume.gallons, UnitVolume.gallons: UnitVolume.liters, UnitVolume.milliliters: UnitVolume.fluidOunces,
        UnitVolume.cups: UnitVolume.milliliters, UnitVolume.fluidOunces: UnitVolume.milliliters,
        UnitSpeed.kilometersPerHour: UnitSpeed.milesPerHour, UnitSpeed.milesPerHour: UnitSpeed.kilometersPerHour, UnitSpeed.metersPerSecond: UnitSpeed.kilometersPerHour]

    private static let conversionPattern = #"^\s*([\d][\d\s.,]*)\s*([^\d\s]+?)(?:\s+(?:to|in|into|na|v|=|->|→)\s+([^\d\s]+))?\s*$"#

    static func unitAnswer(_ q: String) -> LauncherItem? {
        guard let m = match(q, conversionPattern), let v = number(m[1]), let from = units[m[2].lowercased()] else { return nil }
        let to: Dimension
        if !m[3].isEmpty { guard let t = units[m[3].lowercased()], type(of: t) == type(of: from) else { return nil }; to = t }
        else { guard let t = defaultTarget[from] else { return nil }; to = t }
        let out = Measurement(value: v, unit: from).converted(to: to)
        let fmt = MeasurementFormatter(); fmt.unitOptions = .providedUnit; fmt.unitStyle = .medium
        fmt.numberFormatter.maximumFractionDigits = abs(out.value) < 1 ? 4 : 2
        let title = fmt.string(from: out)
        return item("unit", title, fmt.string(from: Measurement(value: v, unit: from)), "Conversion",
                    LauncherAnswer(symbol: "arrow.left.arrow.right", colors: (rgb(0.55, 0.45, 1), rgb(0.35, 0.22, 0.85)),
                                   copy: fmt.numberFormatter.string(from: NSNumber(value: out.value))))
    }

    // MARK: dictionary (local, the macOS Dictionary)

    static func definition(_ q: String, explicit: inout Bool) -> LauncherItem? {
        var word = q.trimmingCharacters(in: .whitespaces)
        explicit = false
        for p in [#"^(?:define|definition of|meaning of|what does)\s+(.+?)(?:\s+mean)?\??$"#, #"^(.+?)\s+(?:meaning|definition)$"#] {
            if let m = match(word, p) { word = m[1]; explicit = true; break }
        }
        guard word.count >= 2, word.count < 40 else { return nil }
        guard let def = DCSCopyTextDefinition(nil, word as CFString, CFRange(location: 0, length: (word as NSString).length))?.takeRetainedValue() as String? else { return nil }
        // the dictionary text starts with the headword and pronunciation; keep the meaning
        var text = def.replacingOccurrences(of: "\n", with: " ")
        if let r = text.range(of: #"\b(noun|verb|adjective|adverb|exclamation|preposition|pronoun|conjunction)\b"#, options: .regularExpression) {
            text = String(text[r.lowerBound...])
        }
        let enc = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        return item("define", word, String(text.prefix(220)), "Dictionary",
                    LauncherAnswer(symbol: "character.book.closed.fill", colors: (rgb(0.85, 0.30, 0.30), rgb(0.62, 0.12, 0.16)),
                                   copy: nil, url: URL(string: "dict://" + enc)))
    }

    // MARK: network answers

    private static func get(_ url: URL, _ done: @escaping (Any?) -> Void) {
        var r = URLRequest(url: url, timeoutInterval: 5)
        r.setValue(ua, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: r) { data, _, _ in done(data.flatMap { try? JSONSerialization.jsonObject(with: $0) }) }.resume()
    }
    private static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+="))) ?? s }

    private static func geocode(_ place: String, _ done: @escaping ([String: Any]?) -> Void) {
        guard let u = URL(string: "https://geocoding-api.open-meteo.com/v1/search?count=1&name=" + q(place)) else { done(nil); return }
        get(u) { j in done(((j as? [String: Any])?["results"] as? [[String: Any]])?.first) }
    }

    private static func weatherInfo(_ code: Int, day: Bool) -> (String, String) {
        switch code {
        case 0: return ("Clear", day ? "sun.max.fill" : "moon.stars.fill")
        case 1: return ("Mostly clear", day ? "sun.max.fill" : "moon.stars.fill")
        case 2: return ("Partly cloudy", day ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3: return ("Overcast", "cloud.fill")
        case 45, 48: return ("Fog", "cloud.fog.fill")
        case 51, 53, 55: return ("Drizzle", "cloud.drizzle.fill")
        case 56, 57, 66, 67: return ("Freezing rain", "cloud.sleet.fill")
        case 61, 63, 65: return ("Rain", "cloud.rain.fill")
        case 71, 73, 75, 77, 85, 86: return ("Snow", "cloud.snow.fill")
        case 80, 81, 82: return ("Showers", "cloud.heavyrain.fill")
        case 95, 96, 99: return ("Thunderstorm", "cloud.bolt.rain.fill")
        default: return ("Weather", "cloud.fill")
        }
    }

    /// The city your Mac's time zone is set to (Europe/London → London): the default for weather without a place.
    static var homeCity: String { TimeZone.current.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "London" }

    static func weather(_ place: String, _ done: @escaping (LauncherItem?) -> Void) {
        geocode(place.isEmpty ? homeCity : place) { g in
            guard let g, let lat = g["latitude"] as? Double, let lon = g["longitude"] as? Double, let name = g["name"] as? String,
                  let u = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,apparent_temperature,weather_code,wind_speed_10m,is_day&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto&forecast_days=1")
            else { done(nil); return }
            get(u) { j in
                guard let j = j as? [String: Any], let c = j["current"] as? [String: Any], let t = (c["temperature_2m"] as? NSNumber)?.doubleValue else { done(nil); return }
                let code = (c["weather_code"] as? NSNumber)?.intValue ?? -1
                let (text, sym) = weatherInfo(code, day: (c["is_day"] as? NSNumber)?.intValue != 0)
                let d = j["daily"] as? [String: Any]
                let hi = ((d?["temperature_2m_max"] as? [NSNumber])?.first)?.doubleValue
                let lo = ((d?["temperature_2m_min"] as? [NSNumber])?.first)?.doubleValue
                let rain = ((d?["precipitation_probability_max"] as? [NSNumber])?.first)?.intValue
                var sub: [String] = []
                if let f = (c["apparent_temperature"] as? NSNumber)?.doubleValue { sub.append("Feels \(Int(f.rounded()))°") }
                if let hi, let lo { sub.append("H \(Int(hi.rounded()))°  L \(Int(lo.rounded()))°") }
                if let rain, rain > 0 { sub.append("Rain \(rain) %") }
                if let w = (c["wind_speed_10m"] as? NSNumber)?.doubleValue { sub.append("Wind \(Int(w.rounded())) km/h") }
                let title = "\(Int(t.rounded()))°  \(text) in \(name)"
                done(item("weather", title, sub.joined(separator: " · "), "Weather · Open-Meteo",
                          LauncherAnswer(symbol: sym, colors: (rgb(0.38, 0.68, 1), rgb(0.12, 0.38, 0.86)),
                                         copy: nil, url: URL(string: "https://www.google.com/search?q=" + q("weather " + name)))))
            }
        }
    }

    static func time(_ place: String, _ done: @escaping (LauncherItem?) -> Void) {
        geocode(place) { g in
            guard let g, let tzName = g["timezone"] as? String, let tz = TimeZone(identifier: tzName), let name = g["name"] as? String else { done(nil); return }
            let now = Date()
            let tf = DateFormatter(); tf.timeZone = tz; tf.dateFormat = "HH:mm"
            let df = DateFormatter(); df.timeZone = tz; df.dateFormat = "EEEE d MMM"
            let diff = Double(tz.secondsFromGMT(for: now) - TimeZone.current.secondsFromGMT(for: now)) / 3600
            let rel = diff == 0 ? "same time as here" : (diff > 0 ? "+" : "−") + format(abs(diff), digits: 1) + " h from here"
            let country = (g["country"] as? String).map { ", " + $0 } ?? ""
            done(item("time", "\(tf.string(from: now))  in \(name)", "\(df.string(from: now)) · \(rel)\(country)", "Time",
                      LauncherAnswer(symbol: "clock.fill", colors: (rgb(0.98, 0.62, 0.25), rgb(0.88, 0.38, 0.10)), copy: tf.string(from: now))))
        }
    }

    private static let currencyNames: [String: String] = {
        var m: [String: String] = ["$": "USD", "dollar": "USD", "dollars": "USD", "€": "EUR", "euro": "EUR", "euros": "EUR", "eur": "EUR",
                                   "£": "GBP", "pound": "GBP", "pounds": "GBP", "kč": "CZK", "zł": "PLN", "¥": "JPY", "yen": "JPY", "zloty": "PLN", "franc": "CHF", "francs": "CHF"]
        for c in "AUD BGN BRL CAD CHF CNY CZK DKK EUR GBP HKD HUF IDR ILS INR ISK JPY KRW MXN MYR NOK NZD PHP PLN RON SEK SGD THB TRY USD ZAR".split(separator: " ") {
            m[c.lowercased()] = String(c)
        }
        // extra names from your own language: defaults write com.uonknomew.mactweaks launcherCurrencyWords -dict koruna CZK
        for (k, v) in UserDefaults.standard.dictionary(forKey: "launcherCurrencyWords") as? [String: String] ?? [:] { m[k.lowercased()] = v }
        return m
    }()

    /// Converting without a target goes to the currency of your region, or from it to the euro (or dollar).
    static var localCurrency: String { Locale.current.currency?.identifier ?? "USD" }

    static func currency(_ query: String, _ done: @escaping (LauncherItem?) -> Void) -> Bool {
        var s = query
        // "$100" / "€20": symbol first
        if let m = match(s, #"^\s*([$€£¥])\s*([\d][\d\s.,]*)(.*)$"#) { s = m[2] + " " + m[1] + m[3] }
        guard let m = match(s, conversionPattern), let v = number(m[1]), let from = currencyNames[m[2].lowercased()] else { return false }
        let to = m[3].isEmpty ? (from == localCurrency ? (from == "EUR" ? "USD" : "EUR") : localCurrency) : (currencyNames[m[3].lowercased()] ?? "")
        guard !to.isEmpty, to != from, let u = URL(string: "https://api.frankfurter.dev/v1/latest?amount=\(v)&from=\(from)&to=\(to)") else { return false }
        get(u) { j in
            guard let j = j as? [String: Any], let r = (j["rates"] as? [String: Any])?[to] as? NSNumber else { done(nil); return }
            let date = j["date"] as? String ?? ""
            done(item("currency", "\(format(r.doubleValue)) \(to)", "\(format(v)) \(from) · ECB rate \(date)", "Currency",
                      LauncherAnswer(symbol: "dollarsign.arrow.circlepath", colors: (rgb(0.35, 0.85, 0.55), rgb(0.10, 0.60, 0.35)),
                                     copy: format(r.doubleValue))))
        }
        return true
    }

    static func wikipedia(_ query: String, _ done: @escaping (LauncherItem?) -> Void) {
        var term = query
        if let m = match(term, #"^(?:who|what|where|when)\s+(?:is|was|are|were)\s+(?:a\s+|an\s+|the\s+)?(.+?)\??$"#) { term = m[1] }
        guard let u = URL(string: "https://en.wikipedia.org/w/api.php?action=query&format=json&generator=search&gsrlimit=1&prop=extracts%7Cdescription%7Cinfo&inprop=url&exintro=1&explaintext=1&exsentences=2&gsrsearch=" + q(term)) else { done(nil); return }
        get(u) { j in
            guard let pages = ((j as? [String: Any])?["query"] as? [String: Any])?["pages"] as? [String: Any],
                  let p = pages.values.first as? [String: Any], let title = p["title"] as? String else { done(nil); return }
            // only a page that is clearly what was typed: every word of its title appears in the query ("elon musk" → Elon Musk),
            // never a loose hit ("best pizza in brno" → "Deaths in 2026")
            let stop: Set<String> = ["in", "of", "the", "a", "an", "and", "on", "at", "to", "for", "de", "la"]
            func words(_ s: String) -> [String] {
                s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
                    .replacingOccurrences(of: #"\(.*?\)"#, with: "", options: .regularExpression)
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !stop.contains($0) }
            }
            let qw = words(term), tw = words(title)
            guard !tw.isEmpty, tw.allSatisfy({ t in qw.contains { $0 == t || (t.count > 3 && $0.count > 3 && (t.hasPrefix($0) || $0.hasPrefix(t))) } }) else { done(nil); return }
            let desc = (p["extract"] as? String).map {
                $0.replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: #"\(\s*[;,]\s*"#, with: "(", options: .regularExpression)   // "( ; born" left by stripped pronunciation
                    .replacingOccurrences(of: #"\(\s*\)\s*"#, with: "", options: .regularExpression)
            } ?? (p["description"] as? String ?? "")
            done(item("wiki", title, desc, "Wikipedia",
                      LauncherAnswer(symbol: "book.fill", colors: (rgb(0.62, 0.64, 0.70), rgb(0.36, 0.38, 0.44)),
                                     copy: nil, url: (p["fullurl"] as? String).flatMap(URL.init(string:)))))
        }
    }

    static func suggestions(_ query: String, _ done: @escaping ([String]) -> Void) {
        guard let u = URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&q=" + q(query)) else { done([]); return }
        get(u) { j in done(((j as? [Any])?.dropFirst().first as? [String]) ?? []) }
    }

    /// Words in your own language for "weather", "time" and "in", from defaults (arrays), as extra regex alternatives.
    static func extraWords(_ key: String) -> String {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).map { "|" + NSRegularExpression.escapedPattern(for: $0) }.joined()
    }

    /// Network answers for one query. Calls back once, on the main queue, with answers and Google suggestions.
    static func fetch(_ query: String, localAnswer: Bool, strongLocal: Bool, _ done: @escaping ([LauncherItem], [String]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var answers: [LauncherItem] = [], sugg: [String] = []
        func add(_ i: LauncherItem?) { if let i { lock.lock(); answers.append(i); lock.unlock() } }
        var claimed = localAnswer
        if !claimed, let m = match(query, #"^(?:weather|forecast\#(extraWords("launcherWeatherWords")))(?:\s+(?:in|for\#(extraWords("launcherPlaceWords"))))?\s*(.*)$"#) ?? match(query, #"^(.+?)\s+(?:weather|forecast\#(extraWords("launcherWeatherWords")))$"#) {
            claimed = true; group.enter(); weather(m[1].trimmingCharacters(in: .whitespaces)) { add($0); group.leave() }
        }
        if !claimed, let m = match(query, #"^(?:time\#(extraWords("launcherTimeWords")))(?:\s+(?:in\#(extraWords("launcherPlaceWords"))))?\s+(.+)$"#) ?? match(query, #"^(.+?)\s+time$"#) {
            claimed = true; group.enter(); time(m[1]) { add($0); group.leave() }
        }
        if !claimed {
            group.enter()
            if currency(query, { add($0); group.leave() }) { claimed = true } else { group.leave() }
        }
        if !claimed, !strongLocal, query.count >= 3 {
            group.enter(); wikipedia(query) { add($0); group.leave() }
        }
        group.enter(); suggestions(query) { s in lock.lock(); sugg = s; lock.unlock(); group.leave() }
        group.notify(queue: .main) { done(answers, sugg) }
    }
}

// MARK: Emoji & Symbols

/// Which Spotlight hits count as the user's files: iCloud Drive yes (it lives under ~/Library/Mobile Documents),
/// the rest of Library, hidden folders, app bundles and package folders no.
enum LauncherFiles {
    static func wanted(_ path: String) -> Bool {
        if path.contains("/.") || path.contains(".app/") || path.contains(".photoslibrary/") || path.contains(".bundle/") || path.contains(".framework/") { return false }
        for junk in ["/node_modules/", "/DerivedData/", "/build/", "/Build/", "/__pycache__/", "/site-packages/", "/Caches/", "/target/", "/dist/", "/.git/", "/vendor/"]
            where path.contains(junk) { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        if ["o", "pcm", "class", "d", "swiftmodule", "swiftdoc", "swiftdeps", "pyc", "dylib", "a", "dSYM", "mcfunction", "mcmeta", "nbt", "mca", "dat_old", "log", "tmp", "lock", "map"].contains(ext) { return false }
        guard let r = path.range(of: "/Library/") else { return true }
        return path[r.upperBound...].hasPrefix("Mobile Documents/com~apple~CloudDocs/")
    }
}

/// Anything the tables don't know ("yeehaw", "brb shower", "my boss is yelling") goes to Apple's on-device model
/// (Apple Intelligence, FoundationModels): private, offline, about 0.4 s.
enum LauncherEmojiAI {
    static var available: Bool {
        if #available(macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        return false
    }
    private static let instructions = """
    You are an emoji keyboard. For the text the user types, reply with the 6 to 10 emoji a young person would actually send for it, most fitting first, separated by spaces. Understand slang, memes, innuendo, typos and stretched words (ayyy = ay). Only emoji that fit the meaning; never filler like 🔥 💥 🚀 unless the text is about that. No words.
    Examples:
    dawg → 🐶 🐕 🤝 👊 🫂
    ayyy → 🤙 😎 🥳 🙌 👉😎👉 🎉
    cock → 🍆 🐓 💦 😏
    my cat died → 😿 💔 😭 🐈 🕊️ 🪦
    """
    static func suggest(_ query: String, _ done: @escaping (String) -> Void) {
        guard #available(macOS 26, *), available else { done(""); return }
        Task.detached(priority: .userInitiated) {
            let session = LanguageModelSession(instructions: instructions)
            let text = (try? await session.respond(to: query, options: GenerationOptions(temperature: 0)).content) ?? ""
            await MainActor.run { done(text) }
        }
    }
}

/// How people actually write it. Keys (comma-separated) → emoji, best first. Apple's own names and keywords cover the
/// plain words; this covers slang, innuendo and moods the system search misses ("dawg", "cock" → 🍆, "vibe", "no cap").
private let slangTable = """
ay, ayy, ayo, ayoo, aye, eyy, ey, ayyy: 🤙 😎 👉😎👉 🥳 🙌 🎉 👋
dick, cock, penis, dong, schlong, wiener, weiner, peen, pp, eggplant: 🍆 🌭 🐓
dicks, cocks, penises: 🍆 🌭
balls, nuts, testicles: 🥜 🏀 🍒
ass, butt, booty, bum, thicc, dumper, badonkadonk, gyatt, gyat: 🍑 🍰 🫦
tits, boobs, titties, breasts, boob, tiddies, melons, jugs: 🍈 🍒 🥥 👙
pussy, vagina, coochie: 🌮 🐱 🌸 🦪
sex, smash, bang, hookup, hook up, netflix and chill, horny, thirsty, frisky, freaky, kinky: 🍆 🍑 💦 😏 🥵 🔥 🌶️ 😈
cum, cumming, im cumming, i'm cumming, i am cumming, bout to cum, about to cum: 💦 😩 🥵 😮‍💨
splash, wet, nut: 💦 🌊 🍆
spicy, hot, sexy, steamy: 🌶️ 🥵 🔥 😏 💋
sus, suspicious, sussy, imposter, impostor, among us: 🤨 📮 🧐 👀 🤔
dawg, doggo, pupper, pup, homie, homey, bro, brah, bud, buddy, pal, fam, mate, dude, bestie, friend, friends: 🐶 🐕 🤝 🫂 👊 🤜 🤛 👬
vibe, vibes, vibing, vibin, mood, chill, chillin, chilling, relax, relaxed, relaxing, groove, groovy: ✨ 😎 🎶 🌊 🕺 🌴 😌 🎧 🍹 🌙
goat, greatest, legend, legendary, best: 🐐 🏆 👑 🥇
fire, lit, litty, hot, banger, heat, flames: 🔥 💯 🚀 🤩
cap, lie, lying, liar, lies, capping, cappin: 🧢 🤥 🚫
no cap, nocap, fr, for real, frfr, deadass, honest, truth, real, facts: 💯 🚫🧢 ✅ 🙏 🗣️
dead, ded, dying, rip, deceased, skull: 💀 ☠️ 🪦 ⚰️
im dead, i'm dead: 💀 😂 🤣 😭
lol, lmao, lmfao, rofl, haha, hahaha, hehe, funny, hilarious, joke, jk, kek, xd: 😂 🤣 😆 💀 😹 😅
cry, crying, sad, tears, sob, sobbing, depressed, heartbroken, upset: 😭 😢 🥲 💔 😞 😔 🥺
pls, please, plz, pleading, begging, puppy eyes, uwu, owo, cute, aww, awww: 🥺 🙏 👉👈 🥹 🫶
shy, nervous, awkward, embarrassed, oops: 👉👈 😳 😬 🫣 😅 🙈
love, luv, ily, ilysm, ily2, crush, bae, babe, baby, boo, honey, sweetheart, darling, wifey, hubby, romance, romantic: ❤️ 😍 🥰 😘 💕 💖 💘 💞 🫶 💑 💍
heart, hearts, xoxo, kiss, kisses, mwah, smooch: ❤️ 😘 💋 💕 😚 💖
slay, slayed, slaying, she ate, he ate, ate that, ate it up, ate and left no crumbs, no crumbs, queen, yass, yas, yasss, iconic, serve, serving, ate, mother, diva, sassy, sass, fierce: 💅 👑 🔥 💁‍♀️ ✨ 💃
king, boss, ceo, alpha, sigma: 👑 🤴 🐺 💼 🗿
sigma, chad, gigachad, based, stone face, moai: 🗿 💪 😎 🐺
rizz, rizzler, flirt, flirty, flirting, smooth, wink: 😏 😉 😘 🫦 💋 🤌
drip, dripping, swag, swagger, fresh, fit, outfit, stylish, fashion, fashionable, flex, flexing, flexin: 💧 🥶 💎 😎 👟 🧥 💅 💪
ice, iced out, bling, diamond, diamonds, jewelry, rich, baller, ballin: 💎 🥶 💍 💰 🤑
cold, freezing, chilly, cold blooded, savage: 🥶 ❄️ 🧊 😈
money, cash, bands, racks, guap, bread, paper, dough, moolah, bucks, dollars, paid, payday, salary, pay: 💰 💵 🤑 💸 🏦 💲
broke, poor, no money, brokey: 💸 😭 🪙 🫠
bussin, bussing, delicious, yummy, yum, tasty, mouthwatering, drooling, hungry, starving, famished: 🤤 😋 🍔 🍕 🔥 💯
food, eat, eating, munchies, snack, snacks: 🍔 🍕 🍟 🌮 😋 🍿
weed, pot, ganja, marijuana, kush, blunt, joint, stoned, high, 420, cannabis, dank, smoke, smoking, smokin: 🍃 🌿 💨 🚬 😶‍🌫️ 🥦
drunk, wasted, hammered, tipsy, lit, turnt, booze, alcohol, drinks, drinking, shots, cheers, beer, beers, wine: 🍻 🥴 🍺 🍷 🥂 🍸 🥃 🍹
party, partying, turn up, celebrate, celebration, congrats, congratulations, yay, woohoo, hooray, birthday, bday: 🎉 🥳 🎊 🍾 🪩 🎈 🎂 🕺 💃
dance, dancing, twerk, twerking, boogie: 💃 🕺 🪩 🍑 🎶
music, song, songs, bop, bops, tune, tunes, jam, banger, playlist, beats: 🎶 🎵 🎧 🔥 🎤 🎸
mind blown, mindblown, shook, shooketh, shocked, wow, omg, omfg, whoa, woah, insane, crazy, no way: 🤯 😱 😮 😳 🫨 😲
big brain, galaxy brain, smart, genius, clever, iq: 🧠 🤓 💡 🌌 🧐
damn bro, damn bruh, damn dude, daamn bro, bruhhh: 😮‍💨 💀 😳 🤯 😭 😮
bruh moment, bruh, facepalm, smh, ugh, why, seriously, really: 🤦 🤦‍♂️ 😑 🙄 😒 🫠
eye roll, eyeroll, whatever, annoyed, irritated, bored, meh, unimpressed: 🙄 😒 😑 🥱 😐
tea, spill, spill the tea, gossip, drama, juicy, sip, sipping, receipts: ☕ 🍵 🐸 👀 🍿 🗣️
popcorn, drama, watching, grab popcorn, entertaining, this is good: 🍿 👀 😮
eyes, looking, look, stare, staring, watching, peep, peeping, lurk, lurking, side eye, sideeye, observe: 👀 👁️ 🫣 🧐 👁️‍🗨️
yikes, cringe, cringy, cringey, awkward, eek, grimace, oof, uh oh, uhoh: 😬 🫠 😖 💀 🙈
melt, melting, dying inside, embarrassed, hot, heat, sweating, sweaty: 🫠 🥵 😓 💦
angry, mad, pissed, pissed off, furious, rage, raging, livid, salty, triggered, fuming, heated, malding: 😡 🤬 😤 💢 🧂 👿 😠
salty, salt, bitter, jealous, envy, envious, petty: 🧂 😒 😤 🤢 💚
middle finger, fuck you, fuck off, fu, screw you, flip off, flipping off, f off: 🖕 😡 🤬
fuck, fucking, shit, damn, swear, swearing, curse, cursing, wtf, wth: 🤬 😤 💩 😳 🙀
shit, crap, poop, poo, turd, shitty, bullshit, bs: 💩 🐂💩 🧻 🤮
gross, ew, eww, disgusting, nasty, yuck, vomit, puke, barf, sick: 🤢 🤮 🥴 😷 😖
sick, ill, covid, flu, cold, fever, unwell: 🤒 🤧 😷 🤢 🌡️ 🤕
tired, sleepy, sleep, exhausted, sleeping, nap, napping, zzz, bed, bedtime, gn, good night, goodnight, nite, dead tired: 😴 💤 🥱 🛌 😪 🌙 😩
morning, gm, good morning, wake up, coffee, caffeine, rise and shine: ☀️ ☕ 🌅 😴 🥱
nice, cool, awesome, great, sweet, rad, dope, sick, epic, amazing, perfect, excellent, chef's kiss, chefs kiss: 👌 😎 🔥 🤌 💯 🙌 ⭐ 👍 🤩
ok, okay, kk, alright, sure, fine, gotcha, bet, got it, yes, yep, yup, yeah, agree, agreed, approved, deal: 👍 👌 🫡 ✅ 🤝 💯
no, nope, nah, never, disagree, wrong, bad, fail, failed, fail, deny, denied, nuh uh: 👎 ❌ 🚫 🙅 😤 🙅‍♂️
yes sir, salute, respect, aye aye, roger, roger that, on it, will do: 🫡 👍 🙌 💯
thanks, thank you, thx, ty, tysm, grateful, gratitude, appreciate, appreciated, blessed, bless, amen, pray, praying, hope, hoping, please god: 🙏 🫶 ❤️ 😇 🥹 ✨
clap, applause, bravo, well done, good job, proud, congrats, kudos, props: 👏 🙌 🎉 🫶 🏆 👍
strong, strength, gym, workout, gains, swole, buff, muscle, muscles, lift, lifting, fitness, flex: 💪 🏋️ 🦾 🔥 🥵
stonks, stocks, profit, gains, up, mooning, to the moon, moon, bullish, growth, growing, rocket, launch: 📈 🚀 🌕 💰 🤑 🐂
crash, losing, loss, losses, down, bearish, tanking, rekt: 📉 💸 🐻 😭 🔥
crazy, insane, nuts, psycho, unhinged, wild, chaos, chaotic, clown, clowning, clown behavior, circus: 🤪 🤡 🥴 😵‍💫 🌀 🎪
clown, joke, fool, idiot, stupid, dumb, dummy, goofy, silly: 🤡 🤪 🥴 🙃 🤦
think, thinking, hmm, hmmm, wonder, wondering, curious, idk, unsure, confused, confusing, huh, what: 🤔 🧐 🤷 😕 ❓ 🫤
shrug, idk, dunno, whatever, who knows, idc, dont care, don't care: 🤷 🤷‍♂️ 🤷‍♀️ 🫤
hello, hi, hey, hiya, yo, sup, wassup, wave, waving, bye, goodbye, cya, see ya, later, ttyl: 👋 🙋 🤙 ✌️ 😊
peace, peace out, chill out, hang loose, shaka, call me: ✌️ 🤙 ☮️ 🕊️ 😎
fingers crossed, hope, luck, lucky, good luck, gl, wish, wishing: 🤞 🍀 🙏 ✨ 🌠
evil, devil, devilish, mischief, mischievous, naughty, bad boy, bad girl, villain: 😈 👿 😏 🔥 🤭
angel, innocent, halo, pure, holy, saint, wholesome: 😇 👼 🕊️ ✨ 🥹
ghost, ghosted, ghosting, spooky, halloween, boo, scary, creepy: 👻 💀 🎃 🕸️ 🦇 😱
scared, afraid, terrified, fear, panic, panicking, anxious, anxiety, stress, stressed, worried, worry: 😱 😨 😰 😬 🫣 😟 😖
calm, peaceful, zen, meditate, meditation, serene, blessed, content, happy place: 😌 🧘 🕊️ 🌿 ☮️ ✨
happy, glad, joy, joyful, excited, hyped, hype, pumped, stoked, yay, cheerful, smile, smiling: 😄 😁 🥳 🤩 😊 🙌 ✨ 🎉
hyped, hype, lets go, let's go, letsgo, lfg, here we go, go, gogogo: 🚀 🔥 🙌 💪 🤩 😤 🏃
win, won, winner, winning, victory, champion, champ, first, dub: 🏆 🥇 🎉 💪 👑 🙌 ✌️
lose, lost, loser, took an l, defeat, defeated, rip: 💀 😭 🫠 📉 🪦 👎
time, late, waiting, wait, hurry, hurry up, deadline, soon, clock, tick tock, tick-tock: ⏰ ⏳ ⌛ 🕐 ⌚ 🏃
fast, quick, speed, speedy, zoom, zoomies, rush, rushing, running: 💨 ⚡ 🏃 🚀 🏎️
slow, sloth, lazy, chilling, couch, couch potato, procrastinate, procrastinating: 🦥 🐢 🐌 🛋️ 😴
hot weather, sunny, summer, beach, vacation, holiday, holidays, vacay, travel, trip: ☀️ 🏖️ 🌴 😎 🍹 ✈️ 🌊
winter, snow, snowing, christmas, xmas, holidays, cozy, comfy: ❄️ ☃️ 🎄 🎅 🧣 ☕ 🔥 🛋️
rain, raining, rainy, storm, stormy, gloomy, cloudy: 🌧️ ☔ ⛈️ 🌩️ ☁️ 😔
work, working, job, office, grind, grinding, hustle, hustling, busy, productive, meeting, meetings, email: 💼 💻 😤 📈 📊 📧 ⏰
school, study, studying, homework, exam, exams, test, class, college, uni, university, learn, learning: 📚 📝 🎓 🤓 ✏️ 🏫
gaming, gamer, game, games, play, playing, video games, controller, gg, ez, noob, pwned: 🎮 🕹️ 👾 🏆 🎯 💻
phone, call, calling, text, texting, dm, dms, message, slide into dms, hit me up: 📱 📞 💬 📲 🤙 ✉️
car, drive, driving, ride, road trip, whip: 🚗 🏎️ 🚙 🛣️ 🔑
home, house, chill at home, stay home, crib: 🏠 🏡 🛋️ 🛏️
cat, cats, kitty, kitten, meow, kitties: 🐱 🐈 😺 😻 🐈‍⬛
snake, snakes, fake, two faced, traitor, backstab, backstabber, betrayal, liar: 🐍 🤥 🎭 🔪
rat, snitch, snitching, tattletale, narc: 🐀 🤐 👮 🗣️
pig, cop, cops, police, popo, 5-0, five o: 🐷 👮 🚔 🚨
alien, weird, strange, ufo, et, out of this world: 👽 🛸 👾 🤨
robot, ai, bot, bots, chatgpt, claude: 🤖 💻 🧠 ⚙️
nerd, nerdy, geek, smart, glasses, actually: 🤓 🧠 📚 👓 ☝️🤓
actually, um actually, well actually, correct, correction, technically: ☝️🤓 🤓 ☝️ 🧐
point, pointing, this, look here, see, that: 👉 👆 ☝️ 👇 👈 🫵
you, ur, your, yours: 🫵 👉 😏
me, mine, myself: 🙋 👈 🫵 😌
sparkle, sparkles, sparkly, shiny, magic, magical, special, glitter, aesthetic, pretty, beautiful, gorgeous, stunning: ✨ 💖 🌸 💫 🌟 😍
star, stars, starry, superstar, famous, celebrity, rated: ⭐ 🌟 💫 🤩 🌠
flower, flowers, bouquet, roses, rose, bloom, blossom, spring: 🌸 🌹 💐 🌷 🌺 🌼
nature, plant, plants, tree, trees, forest, green, eco, earth: 🌿 🌳 🌱 🍃 🌍 🌲
ocean, sea, wave, waves, surf, surfing, water, swim, swimming: 🌊 🏄 🐚 💧 🏊 🐬
mountain, mountains, mountain peak: 🏔️ ⛰️ 🗻 🏞️
hike, hiking, trekking: 🥾 ⛰️ 🎒 🧭
camping, camp, campsite, tent: 🏕️ ⛺ 🔥 🥾
outdoors, adventure: 🏞️ 🥾 🏕️ 🧭
travel, trip, flight, fly, flying, airport, plane, abroad: ✈️ 🌍 🧳 🗺️ 🛫
skull, skeleton, bones, death, die, kill, killed, murder, rip, gone: 💀 ☠️ 🪦 ⚰️ 🔪
gun, shoot, shooting, pew, pew pew, bang: 🔫 💥 🎯
bomb, boom, explode, explosion, explosive, kaboom, blow up, blew up, blowing up: 💣 💥 🤯 🔥
nuke, nuclear, apocalypse, doom, doomed: ☢️ 💣 💥 🌋 ☠️
hundred, 100, perfect score, keep it 100, a hundred: 💯 🔥 ✅
check, checked, done, complete, completed, finished, success, correct, right, approved, verified: ✅ ✔️ ☑️ 💯 👍
wrong, error, cross, fail, failed, denied, rejected, incorrect, false: ❌ ✖️ 🚫 👎 ⛔
warning, careful, caution, alert, danger, dangerous, red flag, red flags, toxic: ⚠️ 🚩 🚨 ☢️ ☣️
red flag, red flags, toxic, sketchy, shady: 🚩 ☠️ 🤨 🐍 ⚠️
green flag, green flags, safe, wholesome, healthy: 🟢 ✅ 💚 🥰
new, fresh, brand new, update, updated, launch, release: 🆕 ✨ 🚀 🎁
idea, ideas, lightbulb, inspiration, brainstorm, eureka, aha: 💡 🧠 ✨ ⚡
gift, present, presents, surprise, giveaway: 🎁 🎉 🎀 🥳
mail, email, letter, inbox, envelope: ✉️ 📧 📬 📩 💌
lock, private, secret, secure, password, safe: 🔒 🔐 🤫 🗝️ 🔑
secret, shh, shush, quiet, hush, silence, quiet please, keep it down, zip it: 🤫 🤐 🔒 🙊 🔇
listen, hear, ears, hearing, audio, sound, loud: 👂 🎧 🔊 📢 🗣️
speak, talk, talking, say, saying, yell, yelling, scream, screaming, shout, loud: 🗣️ 📢 😱 💬 🔊
see no evil, monkey, monkeys, oops, cheeky: 🙈 🙉 🙊 🐒 🐵
bear, hug, hugs, hugging, cuddle, cuddles, cuddling, embrace, comfort, support: 🫂 🤗 🧸 ❤️ 🥰
handshake, deal, agreement, partner, partners, partnership, team, teamwork, collab, collaboration, together: 🤝 💼 🙌 👥 🫱🫲
hands up, raise the roof, celebrate, hooray, praise, praise be, hallelujah: 🙌 🎉 🥳 🙏 ✨
pinch, italian, chefs kiss, ma che vuoi, what do you want, perfecto: 🤌 🇮🇹 🍝 👌
gay, lgbt, lgbtq, pride, queer, rainbow: 🏳️‍🌈 🌈 ✨ 💅 💖
trans, transgender: 🏳️‍⚧️ 💖 💙 🤍
usa, america, american, murica, freedom: 🇺🇸 🦅 🗽 🍔
baby, babies, infant, kid, kids, child, children, toddler: 👶 🍼 🧒 👧 👦 🧸
old, elderly, grandpa, grandma, boomer, ancient: 👴 👵 🧓 🦖 🗿
dinosaur, dino, extinct, prehistoric, ancient: 🦖 🦕 🦴 🌋
unicorn, rare, mythical, fantasy, magical: 🦄 🌈 ✨ 🧚
cow, moo, beef, steak, meat: 🐄 🥩 🍖 🐮
chicken, chick, hen, rooster, poultry, bird, birds, tweet: 🐔 🐓 🐣 🐥 🐦
fish, fishy, fishing, catfish, catfished, catfishing: 🐟 🎣 🐠 🐡 🤨
clown fish, nemo: 🐠 🌊
butterfly, butterflies, nervous excited, transformation, glow up, glowup: 🦋 ✨ 💫 🌸
glow up, glowup, before and after, transformation, makeover, upgrade: ✨ 🦋 💅 📈 🔥
cookie, cookies, sweets, dessert, sugar, sweet tooth, candy, chocolate: 🍪 🍫 🍬 🍭 🍰 🧁 🍩
pizza, pizza time: 🍕 😋
burger, fast food, mcdonalds, junk food: 🍔 🍟 🌭 🥤
coffee, caffeine, latte, espresso, cappuccino, starbucks: ☕ 🥤 ⚡ 😵‍💫
water, hydrate, hydration, thirsty, drink, drink water: 💧 🥤 🚰 🥛
pill, pills, meds, medicine, drugs, doctor, hospital, health, healthy: 💊 💉 🩺 🏥 🩹
cigarette, smoke, smoking, vape, vaping: 🚬 💨 😶‍🌫️
crown, royal, royalty, princess, prince: 👑 👸 🤴 💎 🏰
heart eyes, obsessed, crush, in love, smitten, simp, simping: 😍 🥰 😻 🫠 💘
simp, simping, whipped, down bad, desperate, pathetic: 🥺 🫠 😩 💘 🐕 🤡
down bad, horny, desperate, needy, thirst trap: 🥵 😩 🫦 💦 👀
bite lip, lip bite, biting lip, seductive, sultry: 🫦 😏 💋 🥵
mouth, lips, kiss, lipstick: 💋 👄 🫦 😘
tongue, lick, licking, silly, blep, :p: 😛 👅 😜 😝
wink, winking, ;), joking, kidding, just kidding: 😉 😜 😏 😘
smirk, smug, cocky, sly, knowing: 😏 😼 😎 🤭
cool, sunglasses, swag, chill, deal with it: 😎 🕶️ 🆒 🧊
upside down, sarcasm, sarcastic, irony, ironic, sure jan, fine whatever: 🙃 😏 🤡 😒
crying laughing, dying laughing, cry laughing, tears of joy: 😂 🤣 💀 😹
nervous laugh, sweat smile, phew, close call, relieved, relief: 😅 😮‍💨 😌 🥲
smiling through pain, holding back tears, its fine, it's fine, everything is fine, this is fine, fine: 🥲 🙂 🫠 🔥🐶☕ 😃
this is fine, everything is fine, disaster, burning, dumpster fire, mess, chaos: 🔥 🫠 🙂 🗑️🔥 ☕
facepalm, embarrassing, my bad, oops, mistake, sorry, apologize, apology, forgive, forgive me: 🤦 😅 🙏 😬 🥺
sorry, sry, apology, my bad, forgive, regret: 🙏 🥺 😔 😓 💔
promise, swear, pinky promise, pinky swear, trust, trust me: 🤞 🤙 🫡 🙏 🤝
fight, fighting, beef, punch, fist, boxing, brawl, square up, throw hands: 👊 🥊 💥 🤜 😤 🔪
fist bump, bro fist, brofist, pound, respect: 👊 🤜🤛 🤝 💯
rock, rock on, metal, heavy metal, rocker, punk, devil horns: 🤘 🎸 🔥 😈
call me, phone me, hang loose, shaka, surfer: 🤙 📞 🏄
peace sign, victory, two, deuces, peace out: ✌️ 😎 ☮️
thumbs up, like, liked, approve, good, sounds good, nice one, cool cool: 👍 👌 🫡 💯
thumbs down, dislike, disapprove, boo, booo, bad, terrible, awful, sucks, trash, garbage: 👎 🗑️ 💩 🤮 😒
trash, garbage, rubbish, dumpster, worthless, mid, meh: 🗑️ 🚮 💩 🤢 😐
mid, average, mediocre, okayish, so so, so-so, eh, alright: 😐 🫤 🤷 😑 👌
npc, robotic, bot, boring, basic, normie: 🤖 🗿 😐 🧍
touch grass, outside, go outside, get outside, nature: 🌱 🌿 🌳 ☀️ 🏞️
main character, protagonist, star, spotlight, center of attention: 🌟 🎬 👑 💅 ✨
delulu, delusional, dreaming, dream, dreams, fantasy, manifest, manifesting: 🦄 🌈 💭 ✨ 🌙 🔮
cringe, cringey, cringy, second hand embarrassment, secondhand embarrassment: 😬 🫣 🙈 💀 😖
ick, the ick, turned off, turnoff, no thanks, nope: 🤢 😖 🙅 🚫 😬
ok boomer, boomer, old man, old school: 👴 📺 ☎️ 🙄
pog, poggers, pogchamp, hype, insane play, clutch: 😮 🤩 🔥 🎮 🏆
skibidi, toilet, bathroom, restroom, pee, peeing, poop, potty: 🚽 🧻 💩 🚻
ohio, weird, cursed, cursed image, unholy: 🌽 🤨 💀 👁️👄👁️
cursed, demonic, unholy, ominous, sinister: 👁️👄👁️ 😈 💀 🕯️ 🌑
chef, cooking, cook, kitchen, recipe, baking, bake: 👨‍🍳 🍳 🔪 🥘 🧁
art, artist, paint, painting, draw, drawing, creative, design, designer: 🎨 🖌️ ✏️ 🖼️ 💡
photo, photos, picture, pictures, camera, selfie, pic, pics, photography: 📸 🤳 📷 🖼️
video, film, movie, movies, cinema, netflix, tv, show, binge: 🎬 🍿 📺 🎥 🎞️
book, books, read, reading, reader, novel, library: 📚 📖 🤓 📕
computer, laptop, coding, code, coder, programmer, developer, dev, hacker, hacking, tech: 💻 👨‍💻 🖥️ ⌨️ 🤓 ☕
bug, bugs, debugging, glitch, broken: 🐛 🪲 💥 🔧 😵
fix, fixed, fixing, repair, tool, tools, build, building, construction, wip: 🔧 🛠️ 🔨 🏗️ 🚧
search, find, looking for, investigate, detective, sherlock: 🔍 🔎 🕵️ 🧐
tired of this, done, so done, over it, fed up, i give up, give up, surrender: 😩 😤 🏳️ 🫠 😑
weekend, friday, saturday, sunday, tgif, day off, off work: 🎉 🍻 😎 🛋️ 🥳
monday, mondays, back to work, ugh monday: 😩 ☕ 💼 😴 🙄
birthday, bday, hbd, happy birthday, candles: 🎂 🥳 🎉 🎈 🎁 🕯️
wedding, married, marry, marriage, engaged, engagement, proposal, propose, ring, wife, husband: 💍 👰 🤵 💒 💐 💕
pregnant, pregnancy, expecting, baby on the way: 🤰 👶 🍼 💕
fat, chonk, chonky, chonker, thick, big, huge, massive, giant: 🐷 🍔 🐳 🦣 💪
small, tiny, little, smol, mini, short, baby: 🤏 🐜 🐭 👶 🥹
pinching, tiny bit, a little, little bit, small amount, smol pp: 🤏 😏 😂
clean, cleaning, shower, bath, wash, soap, fresh: 🧼 🛁 🚿 🧽 ✨
naked, nude, nudes, birthday suit: 🙈 🍑 🍆 🫣 🔞
nsfw, 18+, adult, explicit, porn, onlyfans: 🔞 🍆 🍑 💦 😈 🫣
dumb, stupid, brainless, no brain, airhead: 🤪 🥴 🙃 🤡 🫥
annoying, annoyed, irritating, ugh, frustrated, frustrating: 😤 😒 🙄 😩 💢
smart move, galaxy brain, five head, 5head, outsmarted: 🧠 🤓 😏 ♟️
plot twist, twist, surprised, unexpected, didn't see that coming: 😮 🤯 😱 🔄 🎭
same, mood, relatable, me too, real: 💯 🙋 😂 🫠
"""

/// Apple's own emoji data: the category lists the system picker uses (EmojiFoundation), English names (CoreEmoji's
/// AppleName.strings) and the system emoji search keywords (CoreEmoji SearchModel-en, doc ids = CoreEmoji token indexes).
final class LauncherEmojiStore {
    struct Entry { let emoji: String; let name: String }
    private(set) var sections: [(title: String, entries: [Entry])] = []
    private(set) var loaded = false
    private var loading = false
    private var all: [Entry] = []
    private var keyed: [String: Int] = [:]
    private var terms: [(term: String, ids: [(Int, Double)])] = []   // keyword → (entry, Apple's relevance weight)
    private var termIndex: [String: [(Int, Double)]] = [:]
    private var nameWords: [[String]] = []
    private var slang: [String: [Int]] = [:]      // how people actually say it ("dawg", "no cap", "cock") → emoji, best first
    private var vocab: [String] = []              // every searchable word, for typos
    private var semantic: [String] = []           // the keywords the system word model knows, for "means the same" matches
    private var embedding: NLEmbedding?
    private var waiters: [() -> Void] = []

    static func norm(_ s: String) -> String { s.replacingOccurrences(of: "\u{FE0F}", with: "") }
    private static func stripTones(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }))
    }

    func load(_ done: @escaping () -> Void) {
        if loaded { done(); return }
        waiters.append(done)
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let built = Self.build()
            let extra = Self.extras(built.1, built.2, built.3)
            DispatchQueue.main.async {
                guard let self else { return }
                (self.sections, self.all, self.keyed, self.terms) = built
                self.all = extra.all; self.keyed = extra.keyed; self.slang = extra.slang
                self.termIndex = Dictionary(self.terms.map { ($0.term, $0.ids) }, uniquingKeysWith: { a, _ in a })
                self.nameWords = self.all.map { $0.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
                self.vocab = extra.vocab; self.semantic = extra.semantic; self.embedding = extra.embedding
                self.loaded = true; self.loading = false
                let w = self.waiters; self.waiters = []; w.forEach { $0() }
            }
        }
    }

    private static func build() -> ([(String, [Entry])], [Entry], [String: Int], [(String, [(Int, Double)])]) {
        let res = "/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources"
        var names: [String: String] = [:]
        for (k, v) in (NSDictionary(contentsOfFile: res + "/en.lproj/AppleName.strings") as? [String: String] ?? [:]) { names[norm(k)] = v }
        var sections: [(String, [Entry])] = []
        var all: [Entry] = [], keyed: [String: Int] = [:]
        func add(_ title: String, _ list: [String]) {
            var entries: [Entry] = []
            for e in list where keyed[norm(e)] == nil {
                let name = names[norm(e)] ?? ""
                let entry = Entry(emoji: e, name: name)
                keyed[norm(e)] = all.count
                all.append(entry); entries.append(entry)
            }
            if !entries.isEmpty { sections.append((title, entries)) }
        }
        dlopen("/System/Library/PrivateFrameworks/EmojiFoundation.framework/EmojiFoundation", RTLD_NOW)
        let cats: [(String, String)] = [("PeopleEmoji", "Smileys & People"), ("NatureEmoji", "Animals & Nature"), ("FoodAndDrinkEmoji", "Food & Drink"),
                                        ("ActivityEmoji", "Activity"), ("TravelAndPlacesEmoji", "Travel & Places"), ("ObjectsEmoji", "Objects"),
                                        ("SymbolsEmoji", "Symbols")]
        let cls = NSClassFromString("EMFEmojiCategory") as? NSObject.Type
        for (sel, title) in cats {
            let list = cls?.perform(NSSelectorFromString(sel))?.takeUnretainedValue() as? [String] ?? []
            add(title, list)
        }
        // flags: the few special ones, then every country flag the system has a name for, by name
        var flags = cls?.perform(NSSelectorFromString("FlagsEmoji"))?.takeUnretainedValue() as? [String] ?? []
        var countries: [(String, String)] = []
        for code in Locale.isoRegionCodes where code.count == 2 {
            let flag = String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
            if let n = names[norm(flag)] { countries.append((n, flag)) }
        }
        flags += countries.sorted { $0.0 < $1.0 }.map { $0.1 }
        add("Flags", flags)
        if all.isEmpty {   // EmojiFoundation missing: fall back to the plain name list
            add("Emoji", names.keys.sorted())
        }

        // search keywords: term → CoreEmoji token indexes → our entries
        var terms: [(String, [(Int, Double)])] = []
        let weights = NSDictionary(contentsOfFile: res + "/SearchModel-en/document_index.plist") as? [String: [String: [String: NSNumber]]] ?? [:]
        if let h = dlopen("/System/Library/PrivateFrameworks/CoreEmoji.framework/CoreEmoji", RTLD_NOW),
           let pLD = dlsym(h, "CEMCreateEmojiLocaleData"), let pIdx = dlsym(h, "CEMEmojiTokenCreateWithIndex"), let pStr = dlsym(h, "CEMEmojiTokenGetString"),
           let index = NSDictionary(contentsOfFile: res + "/SearchModel-en/term_index.plist") as? [String: [Int]] {
            typealias CreateLD = @convention(c) (CFString) -> Unmanaged<AnyObject>?
            typealias WithIndex = @convention(c) (Int, AnyObject?) -> Unmanaged<AnyObject>?
            typealias GetString = @convention(c) (AnyObject) -> Unmanaged<CFString>?
            let ld = unsafeBitCast(pLD, to: CreateLD.self)("en" as CFString)?.takeRetainedValue()
            let withIndex = unsafeBitCast(pIdx, to: WithIndex.self), getString = unsafeBitCast(pStr, to: GetString.self)
            var map: [Int: Int] = [:], missing = Set<Int>()
            func entry(_ doc: Int) -> Int? {
                if let m = map[doc] { return m }
                if missing.contains(doc) { return nil }
                guard let t = withIndex(doc, ld)?.takeRetainedValue(), let s = getString(t)?.takeUnretainedValue() as String?,
                      let i = keyed[norm(s)] ?? keyed[norm(stripTones(s))] else { missing.insert(doc); return nil }
                map[doc] = i
                return i
            }
            for (term, docs) in index {
                var best: [Int: Double] = [:]
                for doc in docs {
                    guard let i = entry(doc) else { continue }
                    let w = weights[String(doc)]?[term]?["w"]?.doubleValue ?? 0
                    best[i] = max(best[i] ?? 0, w)
                }
                if !best.isEmpty { terms.append((term, best.map { ($0.key, $0.value) })) }
            }
        }
        return (sections, all, keyed, terms)
    }

    /// Slang table, typo list and the word model (background, once).
    private static func extras(_ all0: [Entry], _ keyed0: [String: Int], _ terms: [(String, [(Int, Double)])])
        -> (all: [Entry], keyed: [String: Int], slang: [String: [Int]], vocab: [String], semantic: [String], embedding: NLEmbedding?) {
        var all = all0, keyed = keyed0
        var slang: [String: [Int]] = [:]
        // your own words on top: defaults write com.uonknomew.mactweaks launcherExtraKeywords "hola, ola: 👋 😊"
        let table = slangTable + "\n" + (UserDefaults.standard.string(forKey: "launcherExtraKeywords") ?? "")
        for line in table.split(separator: "\n") {
            guard let r = line.range(of: ": ") else { continue }
            let keys = line[..<r.lowerBound].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            var ids: [Int] = []
            for e in line[r.upperBound...].split(separator: " ").map(String.init) {
                if let i = keyed[norm(e)] { ids.append(i); continue }
                // a combo (👉👈, ☝️🤓, 🚫🧢): its own entry, named after its parts
                let parts = e.map { String($0) }
                guard parts.count > 1 else { continue }
                let names = parts.compactMap { keyed[norm($0)].map { all[$0].name } }
                guard names.count == parts.count else { continue }
                keyed[norm(e)] = all.count
                ids.append(all.count)
                all.append(Entry(emoji: e, name: names.joined(separator: " + ")))
            }
            for k in keys where !k.isEmpty {
                var list = slang[k] ?? []
                for i in ids where !list.contains(i) { list.append(i) }
                slang[k] = list
            }
        }
        var words = Set<String>()
        for (t, _) in terms where t.count >= 3 && !t.contains(" ") { words.insert(t) }
        for e in all { for w in e.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count >= 3 { words.insert(String(w)) } }
        for k in slang.keys where k.count >= 3 && !k.contains(" ") { words.insert(k) }
        let vocab = words.sorted()
        let emb = NLEmbedding.wordEmbedding(for: .english)
        let semantic = emb.map { e in vocab.filter { e.contains($0) } } ?? []
        return (all, keyed, slang, vocab, semantic, emb)
    }

    /// One query word: name match, Apple's keyword match, slang match.
    private func scoreWord(_ w: String) -> (score: [Int: Int], weight: [Int: Double]) {
        var score: [Int: Int] = [:], weight: [Int: Double] = [:]
        for (i, nw) in nameWords.enumerated() {
            if nw.count == 1 && nw[0] == w || all[i].name.lowercased() == w { score[i] = 12 }   // the emoji literally named that ("eyes" → 👀)
            else if nw.contains(w) { score[i] = 10 }
            else if nw.contains(where: { $0.hasPrefix(w) }) { score[i] = 6 }
        }
        if let ids = termIndex[w] {
            for (i, wt) in ids { if (score[i] ?? 0) < 8 { score[i] = 8 }; weight[i, default: 0] += wt }
        }
        if w.count >= 2 {
            for t in terms where t.term.count > w.count && t.term.hasPrefix(w) { for (i, _) in t.ids where (score[i] ?? 0) < 3 { score[i] = 3 } }
        }
        if let ids = slang[w] {   // slang beats everything, in the table's order
            for (pos, i) in ids.enumerated() { score[i] = 14; weight[i] = 1e12 - Double(pos) * 1e9 }
        } else if w.count >= 3 {
            for (k, ids) in slang where k.count > w.count && k.hasPrefix(w) && !k.contains(" ") {
                for (pos, i) in ids.enumerated() where (score[i] ?? 0) < 5 { score[i] = 5; weight[i, default: 0] += 10 - Double(pos) * 0.1 }
            }
        }
        return (score, weight)
    }

    /// The closest known word for a typo ("dwag" → dawg, "eggplnt" → eggplant). Edit distance with swapped letters counting once.
    private func closest(_ w: String) -> String? {
        guard w.count >= 4 else { return nil }
        let maxD = w.count >= 7 ? 2 : 1
        let a = Array(w)
        var best: (Int, String)?
        for v in vocab where abs(v.count - a.count) <= maxD {
            let b = Array(v)
            var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in 0...a.count { d[i][0] = i }
            for j in 0...b.count { d[0][j] = j }
            var tooFar = false
            for i in 1...a.count {
                var rowMin = Int.max
                for j in 1...b.count {
                    d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                    if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
                    rowMin = min(rowMin, d[i][j])
                }
                if rowMin > maxD { tooFar = true; break }
            }
            guard !tooFar else { continue }
            let dist = d[a.count][b.count]
            guard dist <= maxD else { continue }
            if best == nil || dist < best!.0 || (dist == best!.0 && slang[v] != nil && slang[best!.1] == nil) { best = (dist, v) }
        }
        return best?.1
    }

    /// Words that mean about the same ("lonely" → sad, "furious" → angry), from the system's English word model.
    private func meaning(_ w: String) -> [(String, Double)] {
        guard let e = embedding, w.count >= 3, e.contains(w) else { return [] }
        var near: [(String, Double)] = []
        for t in semantic where t != w {
            let d = e.distance(between: w, and: t)
            if d < 0.95 { near.append((t, d)) }
        }
        return Array(near.sorted { $0.1 < $1.1 }.prefix(6))
    }

    /// Full phrases lead, then entries matching every word. Strong individual words keep mixed phrases useful.
    private(set) var lastTopScore = 0
    private(set) var allowsAISuggestion = false

    /// "ayyy" → ay, "lmaooo" → lmao, "goood" → good: runs of a repeated letter, squeezed to two and to one.
    private static func squeezed(_ w: String) -> [String] {
        var two = "", one = ""
        var prev: Character?, run = 0
        for c in w {
            run = c == prev ? run + 1 : 1
            if run <= 2 { two.append(c) }
            if run == 1 { one.append(c) }
            prev = c
        }
        return [two, one].filter { $0 != w }
    }

    /// Emoji the on-device model suggested ("🤙 😎 👉😎👉") as entries, combos included.
    func entries(fromSuggestion text: String) -> [Entry] {
        var out: [Entry] = [], seen = Set<String>()
        for raw in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
            let token = String(raw.filter { ch in ch.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF) } })
            guard !token.isEmpty, seen.insert(Self.norm(token)).inserted else { continue }
            if let i = keyed[Self.norm(token)] ?? keyed[Self.norm(Self.stripTones(token))] { out.append(all[i]); continue }
            let parts = token.map { String($0) }
            let names = parts.map { p in keyed[Self.norm(p)].map { all[$0].name } ?? "" }
            out.append(Entry(emoji: token, name: names.filter { !$0.isEmpty }.joined(separator: " + ")))
        }
        return out
    }

    func search(_ query: String) -> [Entry] {
        lastTopScore = 0
        allowsAISuggestion = false
        let q = query.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = q.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        if let literal = slang[q] {
            lastTopScore = 99
            return literal.map { all[$0] }
        }
        guard !words.isEmpty else { return [] }
        if words.count > 1, let exact = slang[words.joined(separator: " ")] {
            lastTopScore = 99
            return exact.map { all[$0] }
        }
        let prefixes: [[String]] = [["i", "am"], ["i", "feel"], ["i'm"], ["im"]]
        let prefix = prefixes.first { words.count > $0.count && words.starts(with: $0) } ?? []
        let contentWords = Array(words.dropFirst(prefix.count))
        if let known = slang[contentWords.joined(separator: " ")] {
            lastTopScore = 99
            return known.map { all[$0] }
        }
        let fullName = contentWords.joined(separator: " ")
        let names = all.filter { $0.name.lowercased() == fullName }
        if !names.isEmpty {
            lastTopScore = 99
            return names
        }
        allowsAISuggestion = contentWords.contains { $0.count >= 3 && embedding?.contains($0) == true }
        let direct = contentWords.map(scoreWord)
        let hasStrongDirect = direct.contains { $0.0.values.contains(where: { $0 >= 8 }) }
        var total: [Int: Int]?
        var partial: [Int: Int] = [:]
        var weight: [Int: Double] = [:]
        for (index, w) in contentWords.enumerated() {
            var (score, wt) = direct[index]
            if hasStrongDirect, !score.values.contains(where: { $0 >= 8 }) { continue }
            if score.isEmpty { for v in Self.squeezed(w) { (score, wt) = scoreWord(v); if !score.isEmpty { break } } }
            if score.isEmpty, let fixed = closest(w) { (score, wt) = scoreWord(fixed) }
            if slang[w] == nil, score.count < 6 {
                for (n, d) in meaning(w) {
                    let (s2, _) = scoreWord(n)
                    for (i, v) in s2 where v >= 8 && score[i] == nil { score[i] = 4; wt[i, default: 0] += (1 - d) * 10 }
                }
            }
            if hasStrongDirect { score = score.filter { $0.value >= 8 } }
            for (i, v) in wt { weight[i, default: 0] += v }
            for (i, value) in score where value >= 8 { partial[i, default: 0] += value }
            if let prev = total {
                var next: [Int: Int] = [:]
                for (i, s) in score { if let p = prev[i] { next[i] = p + s } }
                total = next
            } else {
                total = score
            }
        }
        // best score first; among equals the slang order, Apple's popularity, then the plainest emoji ("heart" → ❤️ before 😍)
        func wordCount(_ i: Int) -> Int { nameWords.indices.contains(i) ? nameWords[i].count : 9 }
        let exact = total ?? [:]
        let allowPartial = contentWords.count > 1 && exact.isEmpty
        let order = (allowPartial ? partial : exact).sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            let ra = weight[a.key] ?? 0, rb = weight[b.key] ?? 0
            if ra != rb { return ra > rb }
            let wa = wordCount(a.key), wb = wordCount(b.key)
            if wa != wb { return wa < wb }
            if all[a.key].name.count != all[b.key].name.count { return all[a.key].name.count < all[b.key].name.count }
            return a.key < b.key
        }.map { $0.key }
        lastTopScore = hasStrongDirect ? (order.first.flatMap { exact[$0] } ?? 0) : 0
        return (allowPartial ? Array(order.prefix(12)) : order).map { all[$0] }
    }

    func entry(for emoji: String) -> Entry? { keyed[Self.norm(emoji)].map { all[$0] } }

    // frequently used, like the system picker's first section
    func recordUse(_ e: String) {
        var u = UserDefaults.standard.dictionary(forKey: "glassLauncherEmojiUse") ?? [:]
        let old = u[e] as? [Double] ?? [0, 0]
        u[e] = [old[0] + 1, Date().timeIntervalSince1970]
        UserDefaults.standard.set(u, forKey: "glassLauncherEmojiUse")
    }
    func frequent(_ n: Int = 20) -> [Entry] {
        let u = UserDefaults.standard.dictionary(forKey: "glassLauncherEmojiUse") ?? [:]
        let now = Date().timeIntervalSince1970
        return u.compactMap { (k, v) -> (Double, Entry)? in
            guard let a = v as? [Double], a.count == 2, let e = entry(for: k) else { return nil }
            return (a[0] * pow(0.5, (now - a[1]) / 86400 / 14), e)
        }.sorted { $0.0 > $1.0 }.prefix(n).map { $0.1 }
    }
}

/// Emoji grid with section headers. Draws only the visible lines; the launcher's glass lens marks the selected cell.
final class LauncherEmojiGrid: LauncherFlippedView {
    enum Line { case header(String), cells(Int, Int) }
    static let cols = 10
    static let cellH: CGFloat = 58
    static let headerH: CGFloat = 30
    private(set) var flat: [LauncherEmojiStore.Entry] = []
    private var lines: [Line] = []
    private var lineY: [CGFloat] = []
    private var cellLine: [Int] = []
    private(set) var contentH: CGFloat = 0
    var emptyText = ""
    var scrollY: CGFloat = 0 { didSet { needsDisplay = true } }
    var cellW: CGFloat { (bounds.width - 24) / CGFloat(Self.cols) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ sections: [(title: String, entries: [LauncherEmojiStore.Entry])]) {
        flat = []; lines = []; lineY = []; cellLine = []
        var y: CGFloat = 0
        for s in sections where !s.entries.isEmpty {
            lines.append(.header(s.title)); lineY.append(y); y += Self.headerH
            var i = 0
            while i < s.entries.count {
                let n = min(Self.cols, s.entries.count - i)
                let start = flat.count
                flat += s.entries[i..<(i + n)]
                for _ in 0..<n { cellLine.append(lines.count) }
                lines.append(.cells(start, start + n)); lineY.append(y); y += Self.cellH
                i += n
            }
        }
        contentH = y + 4
        scrollY = 0
        needsDisplay = true
    }

    /// cell rect in this view's coordinates (scroll applied)
    func cellRect(_ i: Int) -> NSRect {
        guard cellLine.indices.contains(i), case .cells(let start, _) = lines[cellLine[i]] else { return .zero }
        return NSRect(x: 12 + CGFloat(i - start) * cellW, y: lineY[cellLine[i]] - scrollY, width: cellW, height: Self.cellH)
    }
    func ensureVisible(_ i: Int) {
        guard cellLine.indices.contains(i) else { return }
        let L = cellLine[i]
        var top = lineY[L]
        if L > 0, case .header = lines[L - 1] { top = lineY[L - 1] }   // show the section title with its first row
        let bottom = lineY[L] + Self.cellH
        if top < scrollY { scrollY = top }
        if bottom > scrollY + bounds.height { scrollY = bottom - bounds.height }
    }
    func scroll(by dy: CGFloat) { scrollY = max(0, min(max(0, contentH - bounds.height), scrollY - dy)) }
    /// ← → step, ↑ ↓ jump to the same column on the next or previous cell row (across section headers)
    func move(from i: Int, dx: Int, dy: Int) -> Int {
        guard !flat.isEmpty else { return 0 }
        if dx != 0 { return max(0, min(flat.count - 1, i + dx)) }
        guard cellLine.indices.contains(i), case .cells(let start, _) = lines[cellLine[i]] else { return i }
        let col = i - start
        var L = cellLine[i] + dy
        while lines.indices.contains(L) {
            if case .cells(let s, let e) = lines[L] { return min(s + col, e - 1) }
            L += dy
        }
        return i
    }
    func index(at p: NSPoint) -> Int? {
        let y = p.y + scrollY
        guard let L = lineY.lastIndex(where: { $0 <= y }), case .cells(let s, let e) = lines[L] else { return nil }
        let c = Int((p.x - 12) / cellW)
        return c >= 0 && s + c < e ? s + c : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if flat.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white.withAlphaComponent(0.5)]
            let sz = (emptyText as NSString).size(withAttributes: a)
            (emptyText as NSString).draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: 40), withAttributes: a)
            return
        }
        let headerAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                          .foregroundColor: NSColor.white.withAlphaComponent(0.5)]
        let emojiAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30)]
        for (L, line) in lines.enumerated() {
            let y = lineY[L] - scrollY
            if y > bounds.height || y + Self.cellH < 0 { continue }
            switch line {
            case .header(let t): (t as NSString).draw(at: NSPoint(x: 22, y: y + 10), withAttributes: headerAttrs)
            case .cells(let s, let e):
                for i in s..<e {
                    let r = NSRect(x: 12 + CGFloat(i - s) * cellW, y: y, width: cellW, height: Self.cellH)
                    let str = flat[i].emoji as NSString
                    let sz = str.size(withAttributes: emojiAttrs)
                    str.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: emojiAttrs)
                }
            }
        }
    }
}

// MARK: Launcher

final class GlassLauncher: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let width: CGFloat = 750
    static let headerH: CGFloat = 64
    static let rowH: CGFloat = 44
    static let maxRows = 8
    static let footerH: CGFloat = 52
    static let radius: CGFloat = 26

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "glassLauncher") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "glassLauncher")
            if newValue { registerHotKey() } else { hotKey.unregister(id: 1); hotKey.unregisterAll(from: 100) }
            registerEmojiHotKey()
        }
    }

    var emojiShortcutEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "glassLauncherEmojiShortcut") as? Bool ?? enabled }
        set {
            UserDefaults.standard.set(newValue, forKey: "glassLauncherEmojiShortcut")
            registerEmojiHotKey()
        }
    }

    // Favorites (ordered item ids), aliases (id → text) and per-item hotkeys (id → key code, Carbon mods, label).
    private var favorites: [String] {
        get { UserDefaults.standard.stringArray(forKey: "glassLauncherFavorites") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "glassLauncherFavorites") }
    }
    private var aliases: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "glassLauncherAliases") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "glassLauncherAliases") }
    }
    private var itemHotKeys: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: "glassLauncherItemKeys") as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "glassLauncherItemKeys") }
    }
    private func hotKeyCaps(_ id: String) -> [String] {
        guard let label = itemHotKeys[id]?["label"] as? String else { return [] }
        // "⌥⌘S" → ⌥ ⌘ S, "⌃⌥Space" → ⌃ ⌥ Space
        var caps: [String] = []
        var rest = Substring(label)
        while let c = rest.first, "⌃⌥⇧⌘".contains(c) { caps.append(String(c)); rest = rest.dropFirst() }
        if !rest.isEmpty { caps.append(String(rest)) }
        return caps
    }
    /// Carbon key code + modifier mask. Default ⌥Space so it never fights Raycast's own shortcut.
    var hotKeyCode: UInt32 { UInt32(UserDefaults.standard.object(forKey: "glassLauncherKey") as? Int ?? kVK_Space) }
    var hotKeyMods: UInt32 { UInt32(UserDefaults.standard.object(forKey: "glassLauncherMods") as? Int ?? optionKey) }
    var hotKeyLabel: String {
        var s = ""
        if hotKeyMods & UInt32(controlKey) != 0 { s += "⌃" }
        if hotKeyMods & UInt32(optionKey) != 0 { s += "⌥" }
        if hotKeyMods & UInt32(shiftKey) != 0 { s += "⇧" }
        if hotKeyMods & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (hotKeyCode == UInt32(kVK_Space) ? "Space" : "key \(hotKeyCode)")
    }

    private let hotKey = LauncherHotKey()
    private(set) var hotKeyOK = false
    private var panel: LauncherPanel?
    private var glass: NSView!
    private var backdropBlur: NSVisualEffectView?
    private var body: LauncherBody!
    private var field: LauncherField!
    private var magnifier: NSImageView!
    private var separator: NSView!
    private var listClip: LauncherFlippedView!
    private var rows: [LauncherRowView] = []
    private var lens: NSView!
    private var lensRim: LauncherRimView!
    private var pill: LauncherActionPill!
    private var modeLabel: NSTextField!
    private var footerLabel: NSTextField!
    // Emoji & Symbols mode (a grid inside the launcher, like Raycast's command)
    private let emojiStore = LauncherEmojiStore()
    private var emojiGrid: LauncherEmojiGrid!
    private var emojiMode = false
    private var emojiSel = 0
    private var emojiSavedQuery = ""
    private var emojiAICache: [String: [LauncherEmojiStore.Entry]] = [:]
    private var emojiAIWork: DispatchWorkItem?
    private var showingGrid: Bool { emojiMode && actionMode == nil }
    // smart answers for the current text (network ones arrive a moment after typing stops)
    private var smartQuery = ""
    private var smartAnswers: [LauncherItem] = []
    private var smartSuggestions: [String] = []
    private var smartWork: DispatchWorkItem?
    private var lastLocalAnswer = false
    private var lastStrongLocal = false
    private var keysLogged = 0
    // Search Files mode (Spotlight index, like Raycast's File Search)
    private var fileMode = false
    private var fileSavedQuery = ""
    private var fileQuery: NSMetadataQuery?
    private var fileObservers: [NSObjectProtocol] = []
    private var fileWork: DispatchWorkItem?
    // files matching the text, shown in the normal results (Spotlight's index, by name)
    private var rootQuery: NSMetadataQuery?
    private var rootObserver: NSObjectProtocol?
    private var rootWork: DispatchWorkItem?
    private var rootFilesQuery = ""
    private var rootFiles: [LauncherItem] = []
    private var emojiDirect = false   // opened straight into Emoji & Symbols (⌘⌥E): Esc closes

    private var apps: [(name: String, url: URL)] = []
    private var indexedAt: Date = .distantPast
    private var indexing = false
    private var iconCache: [String: NSImage] = [:]
    private var running: Set<String> = []        // regular (Dock) apps: these get the dot
    private var anyRunning: Set<String> = []     // also menu-bar / background agents: these can still be quit

    private var results: [LauncherItem] = []
    // Raycast's compact bar: it opens as the search pill alone, pinned items sit as icons on its right, ↓ shows them as a list
    private var expanded = false
    private var pinViews: [NSImageView] = []
    private var pinItems: [LauncherItem] = []
    private var selected = 0
    private var offset = 0
    private var actionMode: (item: LauncherItem, saved: [LauncherItem], savedSelected: Int, savedOffset: Int)?
    private var frontmost: NSRunningApplication?
    private var heightTimer: Timer?
    private var closing = false
    private var keyMonitor: Any?
    private var lastMouse = NSPoint(x: -1, y: -1)

    func start() {
        reindex()
        // macOS also posts this when only the Dock changes side (every display crossing): that must not close an open panel.
        var layout = NSScreen.screens.map(\.frame)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            let now = NSScreen.screens.map(\.frame)
            guard now != layout else { return }
            layout = now
            self?.dismiss(cancel: true)
        }
        if enabled { registerHotKey() }
        registerEmojiHotKey()
        // A shared Carbon hot key goes to whoever registered it last. If Raycast (or another launcher) starts later and
        // still holds the same key, register again a moment after it so the key keeps opening this launcher.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.enabled || self.emojiShortcutEnabled,
                  let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier,
                  id.hasPrefix("com.raycast") || id == "com.apple.Spotlight" || id.hasPrefix("com.runningwithcrayons.Alfred") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if self.enabled { self.registerHotKey() }
                if self.emojiShortcutEnabled { self.registerEmojiHotKey() }
            }
        }
    }

    func registerHotKey() {
        hotKeyOK = hotKey.register(id: 1, keyCode: hotKeyCode, modifiers: hotKeyMods) { [weak self] in self?.toggle() }
        mtlog("launcher: hot key \(hotKeyLabel) registered=\(hotKeyOK)")
        registerItemHotKeys()
    }

    private func registerEmojiHotKey() {
        guard emojiShortcutEnabled else { hotKey.unregister(id: 2); return }
        let emojiOK = hotKey.register(id: 2, keyCode: UInt32(kVK_ANSI_E), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in self?.toggleEmoji() }
        mtlog("launcher: hot key ⌥⌘E (Emoji & Symbols) registered=\(emojiOK)")
    }

    /// Per-item hotkeys open their app / run their command directly, without showing the launcher.
    private func registerItemHotKeys() {
        hotKey.unregisterAll(from: 100)
        guard enabled else { return }
        for (n, (id, spec)) in itemHotKeys.sorted(by: { $0.key < $1.key }).enumerated() {
            guard let code = spec["key"] as? Int, let mods = spec["mods"] as? Int else { continue }
            let ok = hotKey.register(id: UInt32(100 + n), keyCode: UInt32(code), modifiers: UInt32(mods)) { [weak self] in
                guard let self, let item = self.item(for: id) else { return }
                if self.isOpen { self.dismiss(cancel: false) }
                self.recordUse(id)
                self.perform(item.primary, on: item, frontmost: NSWorkspace.shared.frontmostApplication)
            }
            if !ok { mtlog("launcher: item hotkey \(spec["label"] ?? "?") for \(id) not registered") }
        }
    }

    var isOpen: Bool { panel?.isVisible == true && !closing }

    func toggle() { isOpen ? dismiss(cancel: true) : show() }

    /// ⌥⌘E: straight into Emoji & Symbols; pressed again (or Esc) it closes.
    func toggleEmoji() {
        if isOpen && emojiMode { dismiss(cancel: true); return }
        if !isOpen { show() }
        emojiDirect = true
        enterEmoji()
    }

    // MARK: Index

    func reindex() {
        guard !indexing else { return }
        indexing = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            var found: [String: (String, URL)] = [:]
            let home = fm.homeDirectoryForCurrentUser.path
            let deep = ["/Applications", "/System/Applications", home + "/Applications"]
            let shallow = ["/System/Library/CoreServices/Applications", "/System/Library/CoreServices/Finder.app/Contents/Applications"]
            func add(_ url: URL) {
                let path = url.resolvingSymlinksInPath().path   // /Applications/Safari.app is a link into the cryptex
                guard found[path] == nil else { return }
                var name = fm.displayName(atPath: path)
                if name.hasSuffix(".app") { name.removeLast(4) }
                found[path] = (name, url)
            }
            for root in deep {
                guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                            options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
                for case let url as URL in e {
                    if url.pathExtension == "app" { add(url) }
                    if e.level > 3 { e.skipDescendants() }
                }
            }
            for root in deep + shallow {
                for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                    let link = URL(fileURLWithPath: root + "/" + name)
                    add(link)
                }
            }
            for root in shallow {
                for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") { add(URL(fileURLWithPath: root + "/" + name)) }
            }
            add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
            let list = found.values.map { (name: $0.0, url: $0.1) }.sorted { $0.name < $1.name }
            DispatchQueue.main.async {
                self?.apps = list
                self?.indexedAt = Date()
                self?.indexing = false
                if self?.isOpen == true { self?.refresh() }
            }
        }
    }

    // MARK: Usage (frecency)

    private func boost(_ id: String) -> Int {
        guard let use = UserDefaults.standard.dictionary(forKey: "glassLauncherUse")?[id] as? [Double], use.count == 2 else { return 0 }
        let days = max(0, Date().timeIntervalSince1970 - use[1]) / 86400
        return Int(min(220, use[0] * 22) * pow(0.5, days / 14))
    }
    private func recordUse(_ id: String) {
        var all = UserDefaults.standard.dictionary(forKey: "glassLauncherUse") ?? [:]
        let old = all[id] as? [Double] ?? [0, 0]
        all[id] = [old[0] + 1, Date().timeIntervalSince1970]
        UserDefaults.standard.set(all, forKey: "glassLauncherUse")
    }

    // MARK: Search

    private func appItem(_ name: String, _ url: URL) -> LauncherItem {
        LauncherItem(id: url.path, title: name, accessory: "Application", kind: .app(url))
    }
    private func commandItem(_ cmd: LauncherCommand) -> LauncherItem {
        LauncherItem(id: "cmd." + cmd.rawValue, title: cmd.title, subtitle: "System", accessory: "Command", kind: .command(cmd))
    }
    private func item(for id: String) -> LauncherItem? {
        if id.hasPrefix("cmd.") { return LauncherCommand(rawValue: String(id.dropFirst(4))).map(commandItem) }
        if let app = apps.first(where: { $0.url.path == id }) { return appItem(app.name, app.url) }
        guard FileManager.default.fileExists(atPath: id) else { return nil }   // index not built yet
        var name = FileManager.default.displayName(atPath: id)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return appItem(name, URL(fileURLWithPath: id))
    }

    /// An alias typed exactly wins over everything; an alias prefix ranks like a strong name prefix.
    private func aliasScore(_ id: String, _ q: String, _ table: [String: String]) -> Int? {
        guard let a = table[id], !a.isEmpty else { return nil }
        let fa = fold(a), fq = fold(q)
        if fa == fq { return 1100 }
        if fa.hasPrefix(fq) { return 950 - (fa.count - fq.count) }
        return nil
    }

    private func search(_ query: String) -> [LauncherItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return expanded ? favorites.compactMap(item(for:)) : [] }   // empty bar: just the pill (↓ lists the pins)
        let favs = Set(favorites), table = aliases
        var out: [LauncherItem] = []
        if let v = LauncherCalc.evaluate(q) {
            let s = LauncherCalc.format(v)
            out.append(LauncherItem(id: "calc", title: s, subtitle: q, accessory: "Calculator", kind: .calc(s)))
        }
        var scored: [(Int, LauncherItem)] = []
        let minRaw = q.count >= 3 ? 300 : 0   // scattered-letter matches are noise once a real word is typed
        var bestRaw = 0   // how well the best app/command matches, before usage boosts
        for app in apps {
            let id = app.url.path
            guard var score = [matchScore(app.name, q), aliasScore(id, q, table)].compactMap({ $0 }).max(), score >= minRaw else { continue }
            bestRaw = max(bestRaw, score)
            score += boost(id) + (running.contains(app.url.resolvingSymlinksInPath().path) ? 15 : 0) + (favs.contains(id) ? 150 : 0)
            scored.append((score, appItem(app.name, app.url)))
        }
        for cmd in LauncherCommand.allCases {
            let id = "cmd." + cmd.rawValue
            let s = [matchScore(cmd.title, q), cmd.keywords.split(separator: " ").compactMap { matchScore(String($0), q).map { $0 - 120 } }.max(),
                     aliasScore(id, q, table)].compactMap { $0 }.max()
            guard var score = s, score >= minRaw else { continue }
            bestRaw = max(bestRaw, score)
            score += boost(id) - 10 + (favs.contains(id) ? 150 : 0)
            scored.append((score, commandItem(cmd)))
        }
        scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.title.count < $1.1.title.count }
        let local = scored.prefix(40).map { $0.1 }
        // a typed app name keeps its app on top; anything else puts the answer first
        let strongLocal = bestRaw >= 720
        var answers: [LauncherItem] = []
        if out.isEmpty, let u = LauncherSmart.unitAnswer(q) { answers.append(u) }
        var explicit = false
        if out.isEmpty, answers.isEmpty, let d = LauncherSmart.definition(q, explicit: &explicit),
           explicit || (!strongLocal && !q.contains(" ") && q.count >= 4) { answers.append(d) }
        lastLocalAnswer = !answers.isEmpty || !out.isEmpty
        lastStrongLocal = strongLocal
        if smartQuery == q { answers += smartAnswers }
        let files = rootFilesQuery == q ? rootFiles : []
        out += strongLocal ? local + answers + files : answers + files + local
        out.append(LauncherItem(id: "web", title: "Search Google for “\(q)”", accessory: "Google", kind: .web(q)))
        if smartQuery == q {
            for sug in smartSuggestions.prefix(5) where sug.lowercased() != q.lowercased() {
                out.append(LauncherItem(id: "web." + sug, title: sug, accessory: "Google", kind: .web(sug)))
            }
        }
        return out
    }

    private func image(for item: LauncherItem) -> NSImage? {
        if let c = iconCache[item.id] { return c }
        var img: NSImage?
        switch item.kind {
        case .app(let url): img = NSWorkspace.shared.icon(forFile: url.path)
        case .command(let cmd): img = tile(cmd.symbol, cmd.colors)
        case .calc: img = tile("equal", (NSColor(srgbRed: 1, green: 0.62, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.93, green: 0.40, blue: 0.10, alpha: 1)))
        case .web:   // the browser the search opens in (Safari)
            if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://www.google.com")!) {
                img = NSWorkspace.shared.icon(forFile: browser.path)
            } else {
                img = tile("globe", (NSColor(srgbRed: 0.40, green: 0.75, blue: 1, alpha: 1), NSColor(srgbRed: 0.12, green: 0.48, blue: 0.95, alpha: 1)))
            }
        case .action(let a): img = glyph(a.symbol)
        case .answer(let a): img = tile(a.symbol, a.colors)
        case .file(let url): img = NSWorkspace.shared.icon(forFile: url.path)
        case .emoji(let e):
            img = NSImage(size: NSSize(width: 60, height: 60), flipped: false) { r in
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40)]
                let sz = (e as NSString).size(withAttributes: a)
                (e as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
                return true
            }
        }
        switch item.kind { case .calc, .answer: break; default: iconCache[item.id] = img }
        return img
    }

    /// Rounded gradient tile with a white SF Symbol, sized like an app icon's visible body.
    private func tile(_ symbol: String, _ colors: (NSColor, NSColor)) -> NSImage {
        NSImage(size: NSSize(width: 60, height: 60), flipped: false) { r in
            let body = r.insetBy(dx: 6, dy: 6)
            let path = NSBezierPath(roundedRect: body, xRadius: 12, yRadius: 12)
            NSGradient(starting: colors.0, ending: colors.1)?.draw(in: path, angle: -90)
            NSColor.white.withAlphaComponent(0.25).setStroke(); path.lineWidth = 1; path.stroke()
            if let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 24, weight: .semibold).applying(.init(paletteColors: [.white]))) {
                let sz = s.size
                s.draw(in: NSRect(x: body.midX - sz.width / 2, y: body.midY - sz.height / 2, width: sz.width, height: sz.height))
            }
            return true
        }
    }

    private func glyph(_ symbol: String) -> NSImage {
        NSImage(size: NSSize(width: 60, height: 60), flipped: false) { r in
            if let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 34, weight: .regular).applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.9)]))) {
                let sz = s.size
                s.draw(in: NSRect(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2, width: sz.width, height: sz.height))
            }
            return true
        }
    }

    // MARK: Build

    private func build() {
        let panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.headerH),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.delegate = self
        panel.animationBehavior = .none

        // Clear Liquid Glass does not blur in the key window (it turns into a sharp lens), and the launcher has to be key to take
        // typing. So a behind-window blur sits under the clear glass: the blur keeps text behind unreadable, the glass on top
        // gives the switcher's edge light. Nothing above the glass is transformed (a parent transform also drops its blur).
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        body = LauncherBody()
        body.owner = self
        body.wantsLayer = true
        let host = NSView(frame: panel.contentLayoutRect)
        host.autoresizingMask = [.width, .height]
        let blur = NSVisualEffectView(frame: host.bounds)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = Self.radius
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        blur.autoresizingMask = [.width, .height]
        host.addSubview(blur)
        backdropBlur = blur
        if #available(macOS 26, *) {
            let g = NSGlassEffectView(frame: host.bounds)
            g.style = reduce ? .regular : .clear
            g.cornerRadius = Self.radius
            g.tintColor = NSColor.black.withAlphaComponent(0.10)
            g.contentView = body
            glass = g
        } else {
            body.frame = host.bounds; body.autoresizingMask = [.width, .height]
            glass = body
        }
        glass.autoresizingMask = [.width, .height]
        host.addSubview(glass)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)

        magnifier = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 19, weight: .medium))!)
        magnifier.contentTintColor = NSColor.white.withAlphaComponent(0.75)
        body.addSubview(magnifier)

        field = LauncherField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22)
        field.textColor = .white
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: "Search apps and commands…", attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.42), .font: NSFont.systemFont(ofSize: 22)])
        field.delegate = self
        body.addSubview(field)

        modeLabel = NSTextField(labelWithString: "")
        modeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        modeLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        modeLabel.alignment = .right
        body.addSubview(modeLabel)

        separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        body.addSubview(separator)

        listClip = LauncherFlippedView()
        listClip.wantsLayer = true
        listClip.layer?.masksToBounds = true
        body.addSubview(listClip)

        lensRim = LauncherRimView()
        if #available(macOS 26, *) {
            let l = NSGlassEffectView()
            l.style = .clear
            l.tintColor = NSColor.white.withAlphaComponent(0.03)
            l.cornerRadius = 15
            l.contentView = lensRim
            lens = l
        } else {
            lens = lensRim
        }
        listClip.addSubview(lens)
        for _ in 0..<Self.maxRows {
            let r = LauncherRowView(frame: .zero)
            listClip.addSubview(r)
            rows.append(r)
        }
        emojiGrid = LauncherEmojiGrid(frame: .zero)
        emojiGrid.isHidden = true
        listClip.addSubview(emojiGrid)
        footerLabel = NSTextField(labelWithString: "")
        footerLabel.font = .systemFont(ofSize: 13, weight: .medium)
        footerLabel.textColor = NSColor.white.withAlphaComponent(0.7)
        footerLabel.lineBreakMode = .byTruncatingTail
        body.addSubview(footerLabel)
        pill = LauncherActionPill(frame: .zero)
        body.addSubview(pill)
        for _ in 0..<6 {
            let v = NSImageView()
            v.imageScaling = .scaleNone
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            v.layer?.cornerRadius = 11
            v.layer?.cornerCurve = .continuous
            v.layer?.borderWidth = 0.5
            v.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
            v.isHidden = true
            body.addSubview(v)
            pinViews.append(v)
        }
        self.panel = panel
    }

    // MARK: Show / dismiss

    func show() {
        if panel == nil { build() }
        guard let panel else { return }
        heightTimer?.invalidate(); heightTimer = nil
        closing = false
        frontmost = NSWorkspace.shared.frontmostApplication
        let apps = NSWorkspace.shared.runningApplications
        running = Set(apps.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        anyRunning = Set(apps.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        if Date().timeIntervalSince(indexedAt) > 60 { reindex() }
        actionMode = nil
        endInput(restore: false)
        emojiMode = false
        stopFileQuery(); fileMode = false
        // Raycast had Emoji & Symbols pinned: start with it as a favorite (only the very first time)
        if UserDefaults.standard.object(forKey: "glassLauncherFavorites") == nil { favorites = ["cmd.emoji"] }
        emojiStore.load {}   // warm up in the background
        field.stringValue = ""
        expanded = false
        emojiDirect = false
        rootFiles = []; rootFilesQuery = ""
        results = search("")   // nothing: it opens as the compact bar
        selected = 0; offset = 0
        zoomTimer?.invalidate(); zoomTimer = nil
        body.layer?.sublayerTransform = CATransform3DIdentity

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        topY = vf.maxY - (vf.height * 0.2).rounded()
        centreX = vf.midX.rounded()
        logicalH = targetHeight()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        applyZoom(reduceMotion ? 1 : 0.97)
        layout()
        panel.alphaValue = 0
        // Become the active app like Raycast does: the Emoji & Symbols picker (⌃⌘Space, 🌐E), dictation and input methods
        // only talk to the active app. Closing hands activation back to the app that was in front.
        if testMode {   // harness: invisible, never key, never active, so it can't take the user's keyboard
            panel.orderFrontRegardless()
            panel.makeFirstResponder(field)
            installKeyMonitor()
            return
        }
        // Ask to activate first, then take key: taking key first and activating after left the window server sending
        // keystrokes elsewhere (the panel said it was key, typing never arrived). If activation is refused, the checks
        // below still make the panel key as a non-activating panel.
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        keysLogged = 0
        // macOS can refuse or delay the activation; make sure the panel still ends up holding the keyboard.
        for delay in [0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                if delay > 0.3 { mtlog("launcher: +\(delay)s open=\(self.isOpen) key=\(panel.isKeyWindow) active=\(NSApp.isActive) appKey=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil") responder=\(panel.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")") }
                // activation arriving after the panel took key can leave the field's input context inactive: typing then vanishes
                if self.isOpen, panel.isKeyWindow, let tv = self.field.currentEditor() as? NSTextView { tv.inputContext?.activate() }
                guard self.isOpen, self.pickerWatch == nil, !panel.isKeyWindow else { return }
                mtlog("launcher: not key after \(delay)s (active=\(NSApp.isActive)), taking key")
                panel.makeKeyAndOrderFront(nil)
                if self.field.currentEditor() == nil { panel.makeFirstResponder(self.field) }
                (self.field.currentEditor() as? NSTextView)?.insertionPointColor = .white
            }
        }
        (field.currentEditor() as? NSTextView)?.insertionPointColor = .white
        installKeyMonitor()
        lastMouse = NSEvent.mouseLocation

        // open: fade in while settling from 97 % to full size; fast in, slow out, no overshoot
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = launcherEase
            panel.animator().alphaValue = 1
        }
        if !reduceMotion { runZoom(from: 0.97, to: 1, duration: 0.25) }
    }

    // Zoom = the window's own frame scaled around the panel's centre (so the glass itself shrinks and keeps its blur),
    // with the content scaled to match by the body's sublayer transform. Content is always laid out at full size.
    private var topY: CGFloat = 0
    private var centreX: CGFloat = 0
    private var logicalH: CGFloat = headerH
    private var zoom: CGFloat = 1
    private var zoomTimer: Timer?

    private var logicalFrame: NSRect { NSRect(x: centreX - Self.width / 2, y: topY - logicalH, width: Self.width, height: logicalH) }

    private func applyZoom(_ z: CGFloat) {
        guard let panel else { return }
        zoom = z
        let f = logicalFrame
        let w = f.width * z, h = f.height * z
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.midY - h / 2, width: w, height: h), display: true)
        if #available(macOS 26, *), let g = glass as? NSGlassEffectView { g.cornerRadius = Self.radius * z }
        backdropBlur?.layer?.cornerRadius = Self.radius * z
        body.frame = NSRect(x: 0, y: 0, width: w, height: h)
        body.layer?.sublayerTransform = z == 1 ? CATransform3DIdentity : CATransform3DMakeScale(z, z, 1)
    }

    private func runZoom(from: CGFloat, to: CGFloat, duration: CFTimeInterval, done: (() -> Void)? = nil) {
        zoomTimer?.invalidate()
        let began = CACurrentMediaTime()
        let tick = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let p = min(1, CGFloat((CACurrentMediaTime() - began) / duration))
            self.applyZoom(from + (to - from) * easeOut(p))
            if p >= 1 { t.invalidate(); self.zoomTimer = nil; done?() }
        }
        RunLoop.main.add(tick, forMode: .common)
        zoomTimer = tick
        tick.fire()
    }

    /// cancel: soft zoom-out (6 %) + fade, the fade finished by ~75 % of 0.16 s. commit: quick fade.
    func dismiss(cancel: Bool, reactivate: Bool = true) {
        guard let panel, panel.isVisible, !closing else { return }
        closing = true
        pickerWatch?.invalidate(); pickerWatch = nil
        endInput(restore: false)
        stopFileQuery()
        stopRootQuery()
        heightTimer?.invalidate(); heightTimer = nil
        removeKeyMonitor()
        // give activation back to the app that was in front, unless the user clicked elsewhere or the action opens something
        if reactivate, !testMode, NSApp.isActive, let prev = frontmost, prev.processIdentifier != ProcessInfo.processInfo.processIdentifier, !prev.isTerminated {
            prev.activate()
        }
        let duration: CFTimeInterval = cancel ? 0.16 : 0.15
        if cancel && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { runZoom(from: zoom, to: 0.94, duration: duration) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration * 0.75
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.closing else { return }
            self.zoomTimer?.invalidate(); self.zoomTimer = nil
            panel.orderOut(nil)
            self.closing = false
        })
    }

    /// Losing key to another app closes the launcher. The Emoji & Symbols picker is the exception: it takes key while our app
    /// stays active, so keep the launcher and take key back once the picker has gone.
    private var pickerWatch: Timer?
    func windowDidResignKey(_ notification: Notification) {
        guard isOpen else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen, let panel = self.panel, !panel.isKeyWindow else { return }
            if NSApp.isActive && NSApp.keyWindow == nil {
                mtlog("launcher: key went to a helper (emoji picker), staying open")
                self.pickerWatch?.invalidate()
                self.pickerWatch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
                    guard let self, self.isOpen, let panel = self.panel else { t.invalidate(); return }
                    if panel.isKeyWindow { t.invalidate(); self.pickerWatch = nil; return }
                    if !NSApp.isActive { t.invalidate(); self.pickerWatch = nil; self.dismiss(cancel: true, reactivate: false); return }
                    if NSApp.keyWindow == nil && !self.helperWindowOnScreen() {
                        t.invalidate(); self.pickerWatch = nil
                        panel.makeKeyAndOrderFront(nil)
                        if self.field.currentEditor() == nil { panel.makeFirstResponder(self.field) }
                    }
                }
            } else {
                self.dismiss(cancel: true, reactivate: false)
            }
        }
    }
    /// Is a window of another process (the emoji picker) floating above normal windows right now?
    private func helperWindowOnScreen() -> Bool {
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            return (w[kCGWindowOwnerPID as String] as? Int) != me && layer > 0 && layer < 1000
                && (owner.localizedCaseInsensitiveContains("emoji") || owner.localizedCaseInsensitiveContains("character")
                    || owner.localizedCaseInsensitiveContains("TextInput") || owner.localizedCaseInsensitiveContains("Input"))
        }
    }

    // MARK: Layout

    private var visibleRows: Int { min(results.count, Self.maxRows) }

    private func targetHeight() -> CGFloat {
        if showingGrid {
            let gridH = min(CGFloat(Self.maxRows) * Self.rowH, max(120, emojiGrid.contentH))
            return Self.headerH + 1 + 8 + gridH + 8 + Self.footerH - 8
        }
        guard visibleRows > 0 else { return Self.headerH }
        return Self.headerH + 1 + 8 + CGFloat(visibleRows) * Self.rowH + 8 + Self.footerH - 8
    }

    private func layout() {
        guard panel != nil else { return }
        let w = Self.width, h = logicalH
        magnifier.frame = NSRect(x: 24, y: (Self.headerH - 24) / 2, width: 24, height: 24)
        modeLabel.frame = NSRect(x: w - 290, y: (Self.headerH - 16) / 2, width: 266, height: 16)
        modeLabel.lineBreakMode = .byTruncatingHead
        let fieldH = field.intrinsicContentSize.height
        let pinsW = layoutPins()
        field.frame = NSRect(x: 58, y: (Self.headerH - fieldH) / 2, width: w - 58 - (actionMode == nil && inputMode == nil ? 24 + pinsW : 300), height: fieldH)
        separator.frame = NSRect(x: 20, y: Self.headerH, width: w - 40, height: 1)
        separator.isHidden = h <= Self.headerH + 2
        let listTop = Self.headerH + 1 + 8
        let listH = CGFloat(Self.maxRows) * Self.rowH
        listClip.frame = NSRect(x: 0, y: listTop, width: w, height: max(0, min(listH, h - listTop - Self.footerH + 8)))
        let pillW = pill.fittingWidth, pillH: CGFloat = 32
        pill.frame = NSRect(x: w - 12 - pillW, y: h - 10 - pillH, width: pillW, height: pillH)
        pill.isHidden = h < Self.headerH + 40
        emojiGrid.frame = listClip.bounds
        footerLabel.frame = NSRect(x: 24, y: h - 10 - pillH + (pillH - 18) / 2, width: max(0, pill.frame.minX - 40), height: 18)
        layoutRows(animated: false)
    }

    /// Pinned items as icons at the right end of the bar, in their order, while the bar is empty. Returns the width they take.
    @discardableResult
    private func layoutPins() -> CGFloat {
        let show = field.stringValue.isEmpty && !emojiMode && !fileMode && actionMode == nil && inputMode == nil
        pinItems = show ? Array(favorites.compactMap(item(for:)).prefix(pinViews.count)) : []
        let size: CGFloat = 40, gap: CGFloat = 8
        let total = pinItems.isEmpty ? 0 : CGFloat(pinItems.count) * size + CGFloat(pinItems.count - 1) * gap + 12
        var x = Self.width - 12 - (total == 0 ? 0 : total - 12)
        for (i, v) in pinViews.enumerated() {
            guard i < pinItems.count else { v.isHidden = true; continue }
            v.image = pinImage(pinItems[i])
            v.toolTip = pinItems[i].title + (i < 9 ? "  ⌘\(i + 1)" : "")
            v.frame = NSRect(x: x, y: (Self.headerH - size) / 2, width: size, height: size)
            v.isHidden = false
            x += size + gap
        }
        return total
    }

    /// The chip's picture: Emoji & Symbols shows a real emoji, everything else its own icon.
    private func pinImage(_ item: LauncherItem) -> NSImage? {
        let side: CGFloat = 24
        if item.id == "cmd.emoji" {
            return NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
                let s = NSAttributedString(string: "😀", attributes: [.font: NSFont.systemFont(ofSize: 20)])
                let z = s.size()
                s.draw(at: NSPoint(x: (r.width - z.width) / 2, y: (r.height - z.height) / 2))
                return true
            }
        }
        guard let img = image(for: item)?.copy() as? NSImage else { return nil }
        img.size = NSSize(width: side, height: side)
        return img
    }

    private func openPin(_ i: Int) {
        guard pinItems.indices.contains(i) else { return }
        let it = pinItems[i]
        execute(it.primary, on: it)
    }

    private func layoutRows(animated: Bool) {
        let w = Self.width
        let table = aliases, favs = Set(favorites)
        emojiGrid.isHidden = !showingGrid
        footerLabel.isHidden = !showingGrid
        if showingGrid {
            rows.forEach { $0.isHidden = true }
            let flat = emojiGrid.flat
            lens.isHidden = flat.isEmpty
            if flat.isEmpty { footerLabel.stringValue = "" }
            if !flat.isEmpty {
                emojiSel = max(0, min(emojiSel, flat.count - 1))
                emojiGrid.ensureVisible(emojiSel)
                let r = emojiGrid.cellRect(emojiSel).insetBy(dx: 2, dy: 2)
                lensRim.radius = 14
                if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.16; ctx.timingFunction = launcherEase; ctx.allowsImplicitAnimation = true
                        lens.animator().frame = r
                    }
                } else { lens.frame = r }
                let n = flat[emojiSel].name
                footerLabel.stringValue = n.prefix(1).uppercased() + n.dropFirst()
            }
            pill.setPrimary("Paste Emoji")
            modeLabel.stringValue = "Emoji & Symbols"
            pill.needsLayout = true
            let pillW = pill.fittingWidth
            pill.frame = NSRect(x: w - 12 - pillW, y: logicalH - 10 - 32, width: pillW, height: 32)
            return
        }
        for (i, row) in rows.enumerated() {
            let index = offset + i
            row.frame = NSRect(x: 12, y: CGFloat(i) * Self.rowH, width: w - 24, height: Self.rowH)
            guard index < results.count else { row.isHidden = true; continue }
            row.isHidden = false
            let item = results[index]
            var isRunning = false
            if case .app(let url) = item.kind { isRunning = running.contains(url.resolvingSymlinksInPath().path) }
            var caps: [String] = []
            var accessoryText: String?
            if case .action(let a) = item.kind {
                caps = a.shortcut
            } else {
                caps = hotKeyCaps(item.id)
                if let alias = table[item.id], !alias.isEmpty { caps.insert(alias, at: 0) }
                if !field.stringValue.isEmpty, favs.contains(item.id) { accessoryText = "★  " + item.accessory }
            }
            row.show(item, image: image(for: item), running: isRunning, selected: index == selected, caps: caps, accessoryText: accessoryText)
        }
        lens.isHidden = results.isEmpty
        let target = NSRect(x: 12, y: CGFloat(selected - offset) * Self.rowH, width: w - 24, height: Self.rowH)
        lensRim.radius = 15
        if animated && !lens.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = launcherEase
                ctx.allowsImplicitAnimation = true
                lens.animator().frame = target
            }
        } else {
            lens.frame = target
        }
        if results.indices.contains(selected) {
            var t = results[selected].primary.title
            if case .file = results[selected].kind { t = "Open File" }
            pill.setPrimary(actionMode == nil ? t : "Run Action")
        }
        modeLabel.stringValue = inputNote ?? actionMode.map { "Actions · \($0.item.title)" } ?? (fileMode ? "Search Files" : "")
        pill.needsLayout = true
        let pillW = pill.fittingWidth
        pill.frame = NSRect(x: w - 12 - pillW, y: logicalH - 10 - 32, width: pillW, height: 32)
    }

    /// Height follows the result count with the same ease; the top edge stays put.
    private func animateHeight() {
        guard panel != nil else { return }
        let goal = targetHeight()
        let start = logicalH
        guard abs(goal - start) > 0.5 else { layout(); return }
        heightTimer?.invalidate()
        let began = CACurrentMediaTime()
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
        let tick = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] t in
            guard let self, self.panel != nil else { t.invalidate(); return }
            let p = duration == 0 ? 1 : min(1, CGFloat((CACurrentMediaTime() - began) / duration))
            self.logicalH = (start + (goal - start) * easeOut(p)).rounded()
            self.applyZoom(self.zoom)
            self.layout()
            if p >= 1 { t.invalidate(); self.heightTimer = nil }
        }
        RunLoop.main.add(tick, forMode: .common)
        heightTimer = tick
        tick.fire()
    }

    private func refresh() {
        guard actionMode == nil else { return }
        results = search(field.stringValue)
        selected = 0; offset = 0
        layoutRows(animated: false)
        animateHeight()
        scheduleSmart()
        scheduleRootFiles()
    }

    /// Files whose name has every typed word, newest-used first, words-at-the-start first; up to 6 join the results.
    private func scheduleRootFiles() {
        rootWork?.cancel()
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2, q != rootFilesQuery, LauncherCalc.evaluate(q) == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.startRootQuery(q) }
        rootWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func stopRootQuery() {
        rootWork?.cancel(); rootWork = nil
        rootQuery?.stop(); rootQuery = nil
        if let o = rootObserver { NotificationCenter.default.removeObserver(o) }; rootObserver = nil
    }

    private func startRootQuery(_ q: String) {
        stopRootQuery()
        guard isOpen, !fileMode, !emojiMode else { return }
        let words = q.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let mq = NSMetadataQuery()
        mq.searchScopes = [NSMetadataQueryUserHomeScope]
        mq.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: words.map { NSPredicate(format: "kMDItemFSName LIKE[cd] %@", "*" + $0 + "*") }
            + [NSPredicate(format: "NOT (kMDItemContentType == 'com.apple.application-bundle')")])
        mq.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        rootObserver = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: mq, queue: .main) { [weak self] _ in
            self?.rootResultsArrived(mq, q, words)
        }
        rootQuery = mq
        mq.start()
    }

    private func rootResultsArrived(_ mq: NSMetadataQuery, _ q: String, _ words: [String]) {
        guard mq === rootQuery else { return }
        mq.disableUpdates()
        var found: [(rank: Int, order: Int, item: LauncherItem)] = []
        let lw = words.map { fold($0) }
        for i in 0..<min(mq.resultCount, 400) {
            guard let r = mq.result(at: i) as? NSMetadataItem, let path = r.value(forAttribute: NSMetadataItemPathKey) as? String,
                  LauncherFiles.wanted(path) else { continue }
            let url = URL(fileURLWithPath: path)
            let name = fold(url.deletingPathExtension().lastPathComponent)
            let parts = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            // 0: the name starts with the text, 1: every word starts a word of the name, 2: inside a word
            let rank = name.hasPrefix(lw.joined(separator: " ")) || name.hasPrefix(lw[0]) && lw.count == 1 ? 0
                : lw.allSatisfy { w in parts.contains { $0.hasPrefix(w) } } ? 1 : 2
            let opened = r.value(forAttribute: "kMDItemLastUsedDate") != nil   // files the user actually opened beat generated ones
            let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                .replacingOccurrences(of: "~/Library/Mobile Documents/com~apple~CloudDocs", with: "iCloud Drive")
            found.append((rank * 2 + (opened ? 0 : 1), i, LauncherItem(id: "file." + path, title: url.lastPathComponent, subtitle: parent, accessory: (r.value(forAttribute: "kMDItemContentType") as? String) == "public.folder" ? "Folder" : "File", kind: .file(url))))
        }
        stopRootQuery()
        rootFilesQuery = q
        var seenNames = Set<String>()
        rootFiles = found.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.order < $1.order }
            .filter { seenNames.insert($0.item.title.lowercased()).inserted }.prefix(6).map { $0.item }
        guard isOpen, !fileMode, !emojiMode, actionMode == nil, inputMode == nil,
              field.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
        let keep = selected > 0 && results.indices.contains(selected) ? results[selected].id : nil
        results = search(field.stringValue)
        selected = keep.flatMap { id in results.firstIndex { $0.id == id } } ?? 0
        if selected < offset || selected >= offset + Self.maxRows { offset = max(0, selected - Self.maxRows + 1) }
        offset = max(0, min(offset, max(0, results.count - Self.maxRows)))
        layoutRows(animated: false)
        animateHeight()
    }

    private func scheduleSmart() {
        smartWork?.cancel()
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard Feature.on("launcherWeb"), !q.isEmpty, q != smartQuery, LauncherCalc.evaluate(q) == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            LauncherSmart.fetch(q, localAnswer: self.lastLocalAnswer, strongLocal: self.lastStrongLocal) { [weak self] answers, sugg in
                guard let self, self.isOpen, !self.emojiMode, self.actionMode == nil, self.inputMode == nil,
                      self.field.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
                self.smartQuery = q; self.smartAnswers = answers; self.smartSuggestions = sugg
                let keep = self.selected > 0 && self.results.indices.contains(self.selected) ? self.results[self.selected].id : nil
                self.results = self.search(self.field.stringValue)
                self.selected = keep.flatMap { id in self.results.firstIndex { $0.id == id } } ?? 0
                if self.selected < self.offset || self.selected >= self.offset + Self.maxRows { self.offset = max(0, self.selected - Self.maxRows + 1) }
                self.offset = max(0, min(self.offset, max(0, self.results.count - Self.maxRows)))
                self.layoutRows(animated: false)
                self.animateHeight()
            }
        }
        smartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func controlTextDidChange(_ obj: Notification) {
        if inputMode != nil { return }   // typing an alias, not a search
        if emojiMode { if actionMode != nil { actionMode = nil }; refreshEmoji(); return }
        if fileMode { actionMode = nil; runFileSearch(); return }
        actionMode = nil   // typing leaves the actions list and searches the new text
        if field.stringValue.isEmpty { expanded = false }
        refresh()
    }

    // MARK: Emoji & Symbols

    private func enterEmoji() {
        emojiSavedQuery = field.stringValue
        actionMode = nil
        emojiMode = true
        field.stringValue = ""
        field.placeholderAttributedString = placeholder("Search Emoji & Symbols…")
        emojiSel = 0
        emojiStore.load { [weak self] in self?.refreshEmoji() }
        refreshEmoji()
    }

    private func exitEmoji() {
        emojiMode = false
        field.placeholderAttributedString = placeholder("Search apps and commands…")
        field.stringValue = emojiSavedQuery
        field.currentEditor()?.selectedRange = NSRange(location: (emojiSavedQuery as NSString).length, length: 0)
        refreshKeeping("cmd.emoji")
    }

    private func refreshEmoji() {
        guard emojiMode else { return }
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !emojiStore.loaded {
            emojiGrid.set([]); emojiGrid.emptyText = "Loading emoji…"
        } else if q.isEmpty {
            let freq = emojiStore.frequent()
            emojiGrid.set((freq.isEmpty ? [] : [("Frequently Used", freq)]) + emojiStore.sections)
        } else {
            let local = emojiStore.search(q)
            let strong = emojiStore.lastTopScore >= 8   // the name, an Apple keyword or the slang table matched outright
            var list = local
            if !strong {
                if let ai = emojiAICache[q.lowercased()] {
                    var seen = Set(ai.map { LauncherEmojiStore.norm($0.emoji) })
                    list = ai + local.filter { seen.insert(LauncherEmojiStore.norm($0.emoji)).inserted }
                } else if emojiStore.allowsAISuggestion, LauncherEmojiAI.available {
                    scheduleEmojiAI(q)
                }
            }
            emojiGrid.set([("Results", list)])
            emojiGrid.emptyText = !strong && emojiStore.allowsAISuggestion &&
                emojiAICache[q.lowercased()] == nil && LauncherEmojiAI.available
                ? "Thinking…" : "No emoji for “\(q)”"
        }
        emojiSel = 0
        layout()
        animateHeight()
    }

    /// Ask the on-device model once typing pauses; the answer joins the grid (first when nothing matched outright).
    private func scheduleEmojiAI(_ q: String) {
        emojiAIWork?.cancel()
        let key = q.lowercased()
        let work = DispatchWorkItem { [weak self] in
            LauncherEmojiAI.suggest(q) { [weak self] text in
                guard let self else { return }
                self.emojiAICache[key] = self.emojiStore.entries(fromSuggestion: text)
                guard self.emojiMode, self.field.stringValue.trimmingCharacters(in: .whitespaces).lowercased() == key else { return }
                let keep = self.emojiGrid.flat.indices.contains(self.emojiSel) && self.emojiSel > 0 ? self.emojiGrid.flat[self.emojiSel].emoji : nil
                self.refreshEmoji()
                if let keep, let i = self.emojiGrid.flat.firstIndex(where: { $0.emoji == keep }) { self.emojiSel = i; self.layoutRows(animated: false) }
            }
        }
        emojiAIWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private var selectedEmojiItem: LauncherItem? {
        let flat = emojiGrid.flat
        guard flat.indices.contains(emojiSel) else { return nil }
        let e = flat[emojiSel]
        return LauncherItem(id: "emoji." + e.emoji, title: e.emoji + "  " + e.name, accessory: "", kind: .emoji(e.emoji))
    }

    // MARK: Search Files

    private func enterFiles() {
        fileSavedQuery = field.stringValue
        actionMode = nil
        fileMode = true
        field.stringValue = ""
        field.placeholderAttributedString = placeholder("Search files…")
        results = []; selected = 0; offset = 0
        layout()
        runFileSearch()
    }

    private func exitFiles() {
        stopFileQuery()
        fileMode = false
        field.placeholderAttributedString = placeholder("Search apps and commands…")
        field.stringValue = fileSavedQuery
        field.currentEditor()?.selectedRange = NSRange(location: (fileSavedQuery as NSString).length, length: 0)
        refreshKeeping("cmd.searchFiles")
    }

    private func runFileSearch() {
        fileWork?.cancel()
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        let work = DispatchWorkItem { [weak self] in self?.startFileQuery(q) }
        fileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (q.isEmpty ? 0 : 0.15), execute: work)
    }

    private func stopFileQuery() {
        fileWork?.cancel(); fileWork = nil
        fileQuery?.stop(); fileQuery = nil
        fileObservers.forEach { NotificationCenter.default.removeObserver($0) }; fileObservers = []
    }

    /// Spotlight's index, newest-used first: an empty bar lists files used in the last two weeks.
    private func startFileQuery(_ q: String) {
        stopFileQuery()
        guard fileMode else { return }
        let mq = NSMetadataQuery()
        mq.searchScopes = [NSMetadataQueryUserHomeScope]
        if q.isEmpty {
            mq.predicate = NSPredicate(format: "kMDItemLastUsedDate >= %@ AND kMDItemContentTypeTree != 'public.folder'", Date().addingTimeInterval(-14 * 86400) as NSDate)
        } else {
            mq.predicate = NSPredicate(format: "kMDItemFSName LIKE[cd] %@", "*" + q + "*")
        }
        mq.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        let handler: (Notification) -> Void = { [weak self] _ in self?.fileResultsArrived(mq, q) }
        fileObservers.append(NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: mq, queue: .main, using: handler))
        fileQuery = mq
        mq.start()
    }

    private func fileResultsArrived(_ mq: NSMetadataQuery, _ q: String) {
        guard fileMode, mq === fileQuery, field.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
        mq.disableUpdates()
        var items: [LauncherItem] = []
        let lq = q.lowercased()
        for i in 0..<mq.resultCount {
            guard let r = mq.result(at: i) as? NSMetadataItem, let path = r.value(forAttribute: NSMetadataItemPathKey) as? String,
                  LauncherFiles.wanted(path) else { continue }
            let url = URL(fileURLWithPath: path)
            let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            items.append(LauncherItem(id: "file." + path, title: url.lastPathComponent, subtitle: parent, accessory: "", kind: .file(url)))
            if items.count >= 60 { break }
        }
        mq.stop()
        if !lq.isEmpty {   // names that start with the text first, then the rest (each newest-used first)
            items = items.enumerated().sorted { a, b in
                let pa = a.element.title.lowercased().hasPrefix(lq), pb = b.element.title.lowercased().hasPrefix(lq)
                return pa != pb ? pa : a.offset < b.offset
            }.map { $0.element }
        }
        results = Array(items.prefix(40))
        selected = 0; offset = 0
        layout()
        animateHeight()
    }

    private func moveEmoji(dx: Int, dy: Int) {
        let next = emojiGrid.move(from: emojiSel, dx: dx, dy: dy)
        guard next != emojiSel else { return }
        emojiSel = next
        layoutRows(animated: true)
    }

    /// Re-run the search but keep the same item selected (after pinning, reordering, setting an alias or hotkey).
    private func refreshKeeping(_ id: String) {
        actionMode = nil
        results = search(field.stringValue)
        selected = results.firstIndex { $0.id == id } ?? min(selected, max(0, results.count - 1))
        if selected < offset { offset = selected }
        if selected >= offset + Self.maxRows { offset = selected - Self.maxRows + 1 }
        offset = max(0, min(offset, max(0, results.count - Self.maxRows)))
        layout()
        animateHeight()
    }

    // MARK: Alias / hotkey entry

    private enum InputMode { case alias(LauncherItem), hotkey(LauncherItem) }
    private var inputMode: InputMode?
    private var inputNote: String?
    private var inputSaved: (query: String, id: String)?

    private func beginInput(_ mode: InputMode) {
        let item: LauncherItem
        switch mode { case .alias(let i), .hotkey(let i): item = i }
        inputSaved = (actionMode.map { _ in field.stringValue } ?? field.stringValue, item.id)
        actionMode = nil
        inputMode = mode
        results = []; selected = 0; offset = 0
        switch mode {
        case .alias:
            field.placeholderAttributedString = placeholder("Alias for \(item.title)")
            field.stringValue = aliases[item.id] ?? ""
            inputNote = "↩ Save  ·  esc Cancel"
            field.currentEditor()?.selectAll(nil)
        case .hotkey:
            field.placeholderAttributedString = placeholder("Press a hotkey for \(item.title)")
            field.stringValue = ""
            inputNote = "⌫ Remove  ·  esc Cancel"
            // our own Carbon keys would swallow the combo before we can record it
            hotKey.unregister(id: 1); hotKey.unregisterAll(from: 100)
        }
        layout()
        animateHeight()
    }

    private func endInput(restore: Bool) {
        guard let mode = inputMode else { return }
        inputMode = nil
        inputNote = nil
        if case .hotkey = mode, enabled { registerHotKey() }
        field.placeholderAttributedString = placeholder("Search apps and commands…")
        let saved = inputSaved
        inputSaved = nil
        guard restore, let saved else { return }
        field.stringValue = saved.query
        field.currentEditor()?.selectedRange = NSRange(location: (saved.query as NSString).length, length: 0)
        refreshKeeping(saved.id)
    }

    private func placeholder(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.42), .font: NSFont.systemFont(ofSize: 22)])
    }

    private func saveAlias() {
        guard case .alias(let item) = inputMode else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        var table = aliases
        // one alias points at one item
        for (k, v) in table where k != item.id && fold(v) == fold(text) { table[k] = nil }
        table[item.id] = text.isEmpty ? nil : text
        aliases = table
        endInput(restore: true)
    }

    /// Hotkey recording: any key with ⌘, ⌥ or ⌃ (or a function key on its own). ⌫ removes, esc cancels.
    private func recordHotKey(_ e: NSEvent) {
        guard case .hotkey(let item) = inputMode else { return }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(e.keyCode)
        if code == kVK_Escape && mods.isEmpty { endInput(restore: true); return }
        if (code == kVK_Delete || code == kVK_ForwardDelete) && mods.isEmpty {
            var all = itemHotKeys; all[item.id] = nil; itemHotKeys = all
            endInput(restore: true); return
        }
        let fKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                     kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        guard !mods.intersection([.command, .option, .control]).isEmpty || fKeys.contains(code) else {
            inputNote = "Use ⌘, ⌥ or ⌃ with a key"; layoutRows(animated: false); NSSound.beep(); return
        }
        var carbon = 0, label = ""
        if mods.contains(.control) { carbon |= controlKey; label += "⌃" }
        if mods.contains(.option) { carbon |= optionKey; label += "⌥" }
        if mods.contains(.shift) { carbon |= shiftKey; label += "⇧" }
        if mods.contains(.command) { carbon |= cmdKey; label += "⌘" }
        label += Self.keyName(code, e)
        if UInt32(code) == hotKeyCode && UInt32(carbon) == hotKeyMods {
            inputNote = "\(label) opens the launcher itself"; layoutRows(animated: false); NSSound.beep(); return
        }
        var all = itemHotKeys
        for (k, v) in all where k != item.id && (v["key"] as? Int) == code && (v["mods"] as? Int) == carbon { all[k] = nil }
        all[item.id] = ["key": code, "mods": carbon, "label": label]
        itemHotKeys = all
        endInput(restore: true)   // re-registers every key
        if !hotKeyCapsRegistered(item.id) {
            var undo = itemHotKeys; undo[item.id] = nil; itemHotKeys = undo
            registerItemHotKeys()
            inputNote = "\(label) is taken by macOS or another app"; layoutRows(animated: false); NSSound.beep()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, self.inputMode == nil else { return }
                self.inputNote = nil; self.layoutRows(animated: false)
            }
        }
    }
    private func hotKeyCapsRegistered(_ id: String) -> Bool {
        guard let n = itemHotKeys.keys.sorted().firstIndex(of: id) else { return false }
        return launcherHotKeyHandlers[UInt32(100 + n)] != nil
    }
    static func keyName(_ code: Int, _ e: NSEvent) -> String {
        let names: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
            kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
        if let n = names[code] { return n }
        return (e.charactersIgnoringModifiers ?? "?").uppercased()
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if case .alias = inputMode {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)): saveAlias(); return true
            case #selector(NSResponder.cancelOperation(_:)): endInput(restore: true); return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)): return true
            default: return false
            }
        }
        if showingGrid {
            switch sel {
            case #selector(NSResponder.moveDown(_:)): moveEmoji(dx: 0, dy: 1); return true
            case #selector(NSResponder.moveUp(_:)): moveEmoji(dx: 0, dy: -1); return true
            case #selector(NSResponder.moveLeft(_:)): moveEmoji(dx: -1, dy: 0); return true
            case #selector(NSResponder.moveRight(_:)): moveEmoji(dx: 1, dy: 0); return true
            case #selector(NSResponder.insertNewline(_:)): if let it = selectedEmojiItem { execute(.pasteEmoji, on: it) }; return true
            case #selector(NSResponder.cancelOperation(_:)): if emojiDirect { dismiss(cancel: true) } else { exitEmoji() }; return true
            default: return false
            }
        }
        if sel == #selector(NSResponder.moveDown(_:)), !expanded, !fileMode, actionMode == nil, field.stringValue.isEmpty, !favorites.isEmpty {
            expanded = true; refresh(); return true
        }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.insertNewline(_:)): runSelected(nil); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if actionMode != nil { exitActions() } else if fileMode { exitFiles() } else { dismiss(cancel: true) }
            return true
        default: return false
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isOpen else { return e }
            if self.keysLogged < 2 { self.keysLogged += 1; mtlog("launcher: key \(e.keyCode) reached app, window=\(e.window === self.panel ? "launcher" : String(describing: e.window.map { type(of: $0) }))") }
            guard e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
    }

    /// Keys the launcher handles itself; everything else goes on to the search field. Returns true when consumed.
    private func handleKey(_ e: NSEvent) -> Bool {
        do {
            if case .hotkey = self.inputMode { self.recordHotKey(e); return true }
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            let code = Int(e.keyCode)

            // Text editing. Mac Tweaks has no Edit menu, so the standard keys are routed to the field by hand.
            let edit: [Int: Selector] = [kVK_ANSI_A: #selector(NSText.selectAll(_:)), kVK_ANSI_C: #selector(NSText.copy(_:)),
                                         kVK_ANSI_V: #selector(NSText.paste(_:)), kVK_ANSI_X: #selector(NSText.cut(_:)),
                                         kVK_ANSI_Z: Selector(("undo:"))]
            let editor = self.field.currentEditor() as? NSTextView
            if mods == .command, code == kVK_ANSI_Z { editor?.undoManager?.undo(); return true }
            if mods == [.command, .shift], code == kVK_ANSI_Z { editor?.undoManager?.redo(); return true }
            if mods == .command, let sel = edit[code] { if let editor { _ = editor.tryToPerform(sel, with: self.field) }; return true }
            if mods == [.command, .control], code == kVK_Space { NSApp.orderFrontCharacterPalette(self.field); return true }   // Emoji & Symbols
            if mods == .command, code == kVK_ANSI_W { self.dismiss(cancel: true); return true }
            if emojiShortcutEnabled, mods == [.command, .option], code == kVK_ANSI_E { self.toggleEmoji(); return true }
            if self.inputMode != nil { return false }

            if mods == .command, code == kVK_ANSI_K { self.toggleActions(); return true }
            let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            if mods == .command, let n = digits.firstIndex(of: code), !self.pinItems.isEmpty { self.openPin(n); return true }
            if mods == .control, code == kVK_ANSI_N { self.move(1); return true }
            if mods == .control, code == kVK_ANSI_P { self.move(-1); return true }
            // action shortcuts work straight from the list too (Raycast's keys)
            guard let item = self.actionTarget else { return false }
            let wanted: LauncherAction?
            switch (mods, code) {
            case (.command, kVK_Return): wanted = self.emojiMode ? .copyEmoji : .showInFinder
            case ([.command, .shift], kVK_ANSI_C): wanted = .copyPath
            case (.command, kVK_ANSI_Y): wanted = .quickLook
            case ([.command, .shift], kVK_ANSI_F): wanted = self.favorites.contains(item.id) ? .unfavorite : .favorite
            case ([.command, .option], kVK_UpArrow): wanted = .moveUp
            case ([.command, .option], kVK_DownArrow): wanted = .moveDown
            default: wanted = nil
            }
            guard let wanted else { return false }
            if self.actions(for: item).contains(wanted) { self.execute(wanted, on: item) } else { NSSound.beep() }
            return true
        }
    }

    /// The item an action applies to: the selected result, or the item whose actions list is open.
    private var actionTarget: LauncherItem? {
        if let m = actionMode { return m.item }
        if emojiMode { return selectedEmojiItem }
        return results.indices.contains(selected) ? results[selected] : nil
    }
    private func removeKeyMonitor() { if let m = keyMonitor { NSEvent.removeMonitor(m) }; keyMonitor = nil }

    private func move(_ d: Int) {
        guard !results.isEmpty else { return }
        selected = (selected + d + results.count) % results.count
        let jumped = selected < offset || selected >= offset + Self.maxRows
        if selected < offset { offset = selected }
        if selected >= offset + Self.maxRows { offset = selected - Self.maxRows + 1 }
        layoutRows(animated: !jumped)
    }

    // MARK: Mouse

    private func rowIndex(at p: NSPoint) -> Int? {
        let local = NSPoint(x: p.x - listClip.frame.minX, y: p.y - listClip.frame.minY)
        guard listClip.bounds.contains(local) else { return nil }
        let i = offset + Int(local.y / Self.rowH)
        return results.indices.contains(i) && Int(local.y / Self.rowH) < visibleRows ? i : nil
    }

    private func gridIndex(at p: NSPoint) -> Int? {
        guard showingGrid else { return nil }
        let local = NSPoint(x: p.x - listClip.frame.minX, y: p.y - listClip.frame.minY)
        guard listClip.bounds.contains(local) else { return nil }
        return emojiGrid.index(at: local)
    }

    func hover(_ p: NSPoint) {
        let m = NSEvent.mouseLocation
        guard hypot(m.x - lastMouse.x, m.y - lastMouse.y) > 1 else { return }   // a list moving under a still pointer is not a hover
        lastMouse = m
        if showingGrid { if let i = gridIndex(at: p), i != emojiSel { emojiSel = i; layoutRows(animated: true) }; return }
        if let i = rowIndex(at: p), i != selected { selected = i; layoutRows(animated: true) }
    }

    func click(_ p: NSPoint) {
        if let i = pinViews.firstIndex(where: { !$0.isHidden && $0.frame.insetBy(dx: -5, dy: -8).contains(p) }) { openPin(i); return }
        if !pill.isHidden, pill.frame.contains(p) {
            let local = NSPoint(x: p.x - pill.frame.minX, y: p.y - pill.frame.minY)
            if pill.actionsRect.contains(local) { toggleActions() } else { runSelected(nil) }
            return
        }
        if showingGrid { if let i = gridIndex(at: p) { emojiSel = i; layoutRows(animated: false); runSelected(nil) }; return }
        if let i = rowIndex(at: p) { selected = i; layoutRows(animated: false); runSelected(nil) }
    }

    func scroll(_ dy: CGFloat, precise: Bool) {
        if showingGrid {
            emojiGrid.scroll(by: precise ? dy : dy * 20)
            // keep the lens on a visible cell
            let r = emojiGrid.cellRect(emojiSel)
            if r.minY < 0 || r.maxY > emojiGrid.bounds.height, let i = emojiGrid.index(at: NSPoint(x: r.midX, y: r.minY < 0 ? LauncherEmojiGrid.headerH + 4 : emojiGrid.bounds.height - 8)) { emojiSel = i }
            lens.frame = emojiGrid.cellRect(emojiSel).insetBy(dx: 2, dy: 2)
            let n = emojiGrid.flat.indices.contains(emojiSel) ? emojiGrid.flat[emojiSel].name : ""
            footerLabel.stringValue = n.prefix(1).uppercased() + n.dropFirst()
            return
        }
        guard results.count > Self.maxRows else { return }
        let step = precise ? Int((dy / Self.rowH).rounded(.towardZero)) : (dy > 0 ? 1 : (dy < 0 ? -1 : 0))
        guard step != 0 else { return }
        offset = max(0, min(results.count - Self.maxRows, offset - step))
        selected = max(offset, min(offset + Self.maxRows - 1, selected))
        layoutRows(animated: false)
    }

    // MARK: Actions

    private func actions(for item: LauncherItem) -> [LauncherAction] {
        var a: [LauncherAction]
        switch item.kind {
        case .app(let url):
            a = [.open, .showInFinder]
            let path = url.resolvingSymlinksInPath().path
            if running.contains(path) { a.append(.hide) }
            if anyRunning.contains(path) { a.append(.quit) }
            a.append(.copyPath)
        case .command: a = [.run]
        case .calc: return [.copyAnswer]
        case .web: return [.searchWeb]
        case .action: return []
        case .emoji: return [.pasteEmoji, .copyEmoji]
        case .file: return [.open, .showInFinder, .quickLook, .copyPath]
        case .answer(let a): return [a.copy != nil ? LauncherAction.copyAnswer : nil, a.url != nil ? LauncherAction.openLink : nil].compactMap { $0 }
        }
        let favs = favorites
        if let i = favs.firstIndex(of: item.id) {
            a.append(.unfavorite)
            if i > 0 { a.append(.moveUp) }
            if i < favs.count - 1 { a.append(.moveDown) }
        } else {
            a.append(.favorite)
        }
        a += [.setHotkey, .setAlias]
        if boost(item.id) > 0 { a.append(.resetRanking) }
        return a
    }

    private func toggleActions() {
        if actionMode != nil { exitActions(); return }
        guard let item = emojiMode ? selectedEmojiItem : (results.indices.contains(selected) ? results[selected] : nil) else { return }
        actionMode = (item, results, selected, offset)
        results = actions(for: item).map { a in
            var title = a.title
            if a == .setHotkey, !hotKeyCaps(item.id).isEmpty { title = "Change Hotkey…" }
            if a == .setAlias, aliases[item.id] != nil { title = "Change Alias…" }
            if a == .open, case .file = item.kind { title = "Open File" }
            return LauncherItem(id: "action.\(a)", title: title, accessory: "", kind: .action(a))
        }
        selected = 0; offset = 0
        layout()
        animateHeight()
    }

    private func exitActions() {
        guard let m = actionMode else { return }
        actionMode = nil
        results = m.saved; selected = m.savedSelected; offset = m.savedOffset
        layout()
        animateHeight()
    }

    private func runSelected(_ forced: LauncherAction?) {
        if let m = actionMode {
            guard results.indices.contains(selected), case .action(let a) = results[selected].kind else { return }
            execute(a, on: m.item)
        } else if emojiMode {
            if let it = selectedEmojiItem { execute(forced ?? .pasteEmoji, on: it) }
        } else {
            guard results.indices.contains(selected) else { return }
            let target = results[selected]
            execute(forced ?? target.primary, on: target)
        }
    }

    private func execute(_ action: LauncherAction, on target: LauncherItem) {
        switch action {
        case .favorite:
            var f = favorites
            if !f.contains(target.id) { f.append(target.id) }
            favorites = f
            refreshKeeping(target.id)
        case .unfavorite:
            favorites = favorites.filter { $0 != target.id }
            refreshKeeping(target.id)
        case .moveUp, .moveDown:
            var f = favorites
            if let i = f.firstIndex(of: target.id) {
                let j = action == .moveUp ? i - 1 : i + 1
                if f.indices.contains(j) { f.swapAt(i, j); favorites = f }
            }
            refreshKeeping(target.id)
        case .resetRanking:
            var all = UserDefaults.standard.dictionary(forKey: "glassLauncherUse") ?? [:]
            all[target.id] = nil
            UserDefaults.standard.set(all, forKey: "glassLauncherUse")
            refreshKeeping(target.id)
        case .setAlias: beginInput(.alias(target))
        case .setHotkey: beginInput(.hotkey(target))
        case .run where target.id == "cmd.emoji":
            recordUse(target.id)
            enterEmoji()
        case .run where target.id == "cmd.searchFiles":
            recordUse(target.id)
            enterFiles()
        default:
            if case .emoji(let e) = target.kind { emojiStore.recordUse(e) } else { recordUse(target.id) }
            let front = frontmost
            var targetIsFront = false
            if case .app(let url) = target.kind, let fu = front?.bundleURL {
                targetIsFront = fu.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
            }
            // these hand activation to something else; everything else gives it back to the app that was in front
            let handsOff = [.open, .showInFinder, .searchWeb, .hide, .quickLook, .openLink].contains(action) || (action == .quit && targetIsFront)
            dismiss(cancel: false, reactivate: !handsOff)
            perform(action, on: target, frontmost: front)
        }
    }

    private func perform(_ action: LauncherAction, on target: LauncherItem, frontmost front: NSRunningApplication?) {
        if testMode { testPerformed.append("\(action) \(target.title)"); return }
        switch (action, target.kind) {
        case (.open, .app(let url)):
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in if let err { mtlog("launcher: open failed \(err)") } }
        case (.showInFinder, .app(let url)), (.showInFinder, .file(let url)): NSWorkspace.shared.activateFileViewerSelecting([url])
        case (.open, .file(let url)): NSWorkspace.shared.open(url)
        case (.copyPath, .file(let url)): NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string)
        case (.quickLook, .file(let url)):
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage"); p.arguments = ["-p", url.path]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run()
        case (.quit, .app(let url)): NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }.forEach { $0.terminate() }
        case (.hide, .app(let url)): NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }.forEach { $0.hide() }
        case (.copyPath, .app(let url)): NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string)
        case (.copyAnswer, .calc(let s)): NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
        case (.searchWeb, .web(let q)):
            var c = URLComponents(string: "https://www.google.com/search")!
            c.queryItems = [URLQueryItem(name: "q", value: q)]
            if let u = c.url { NSWorkspace.shared.open(u) }
        case (.run, .command(let cmd)): run(cmd, frontmost: front)
        case (.copyAnswer, .answer(let a)):
            if let c = a.copy { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
        case (.openLink, .answer(let a)): if let u = a.url { NSWorkspace.shared.open(u) }
        case (.copyEmoji, .emoji(let e)):
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e, forType: .string)
        case (.pasteEmoji, .emoji(let e)):
            // Raycast's Paste: put it on the clipboard, ⌘V into the app that was in front, then give the old clipboard back
            let pb = NSPasteboard.general
            let saved = pb.pasteboardItems?.map { item -> [(NSPasteboard.PasteboardType, Data)] in
                item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } } ?? []
            pb.clearContents(); pb.setString(e, forType: .string)
            guard let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier, !front.isTerminated else { return }
            let change = pb.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let src = CGEventSource(stateID: .combinedSessionState)
                for down in [true, false] {
                    let ev = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
                    ev?.flags = .maskCommand
                    ev?.post(tap: .cghidEventTap)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    guard pb.changeCount == change, !saved.isEmpty else { return }
                    pb.clearContents()
                    pb.writeObjects(saved.map { pairs -> NSPasteboardItem in let i = NSPasteboardItem(); pairs.forEach { i.setData($0.1, forType: $0.0) }; return i })
                }
            }
        default: break
        }
    }

    private func run(_ cmd: LauncherCommand, frontmost front: NSRunningApplication?) {
        let me = ProcessInfo.processInfo.processIdentifier
        switch cmd {
        case .emoji, .searchFiles: break   // open inside the launcher, see execute
        case .lock:
            // the system Lock Screen shortcut (⌃⌘Q), posted after the panel has gone
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let src = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: down)
                    e?.flags = [.maskCommand, .maskControl]
                    e?.post(tap: .cghidEventTap)
                }
            }
        case .sleep:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["sleepnow"]; try? p.run()
            }
        case .darkMode:
            DispatchQueue.global().async {
                var err: NSDictionary?
                NSAppleScript(source: "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")?.executeAndReturnError(&err)
                if let err { mtlog("launcher: dark mode failed \(err)") }
            }
        case .hideOthers:
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app != front && app.processIdentifier != me { app.hide() }
        case .quitOthers:
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app != front && app.processIdentifier != me
                && app.bundleIdentifier != "com.apple.finder" { app.terminate() }
        case .restartFrontmost:
            guard let app = front, app.processIdentifier != me, let url = app.bundleURL else { return }
            var token: NSKeyValueObservation?
            token = app.observe(\.isTerminated) { a, _ in
                guard a.isTerminated else { return }
                token?.invalidate(); token = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
            }
            objc_setAssociatedObject(app, "mtRestartToken", token, .OBJC_ASSOCIATION_RETAIN)
            app.terminate()
        }
    }

    // MARK: Test hooks (used by the look/feel harness only)

    /// Harness only: the panel stays invisible and never takes the keyboard; actions are recorded instead of run.
    var testMode = false
    var testPerformed: [String] = []
    /// Feed a key event as if typed: launcher keys first, then the field (text, arrows, Enter, Esc).
    func testKey(_ e: NSEvent) {
        if handleKey(e) { return }
        (field.currentEditor() as? NSTextView)?.keyDown(with: e)
    }
    var testField: String { field.stringValue }
    var testSelected: String { results.indices.contains(selected) ? results[selected].title : "-" }
    var testMode2: String { inputMode.map { "\($0)".components(separatedBy: "(").first ?? "" } ?? (actionMode != nil ? "actions" : "search") }
    var testNote: String { modeLabel.stringValue }
    var testIsOpen: Bool { isOpen }
    func testFireItemHotKey(_ n: UInt32) { launcherHotKeyHandlers[100 + n]?() }
    func testReveal(_ on: Bool) { panel?.alphaValue = on ? 1 : 0 }
    var testEmoji: [String] { emojiGrid?.flat.prefix(12).map { $0.emoji } ?? [] }
    var testEmojiSelected: String { emojiGrid.flat.indices.contains(emojiSel) ? emojiGrid.flat[emojiSel].emoji + " " + emojiGrid.flat[emojiSel].name : "-" }
    var testFooter: String { footerLabel?.stringValue ?? "" }
    var testInEmoji: Bool { emojiMode }

    func testType(_ s: String) {
        field.stringValue = s
        field.currentEditor()?.selectedRange = NSRange(location: (s as NSString).length, length: 0)
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }
    var testZoom: CGFloat { zoom }
    var testAlpha: CGFloat { panel?.alphaValue ?? 0 }
    func testMove(_ d: Int) { move(d) }
    func testActions() { toggleActions() }
    var testPanelFrame: NSRect { panel?.frame ?? .zero }
    var testResults: [String] { results.map { $0.title } }
}
