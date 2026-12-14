import Cocoa
import QuartzCore

// MARK: - Paste flights
// The picked entries leave the shelf and fly into the caret, drawn in click-through windows above everything.

enum ClipFly {
    static let styles = [("glide", "Glide"), ("arc", "Swoop"), ("funnel", "Funnel"), ("stack", "Stack and shoot"), ("shatter", "Shatter")]
    static let curves = [("fastslow", "Fast in, slow out"), ("snappy", "Snappy"), ("smooth", "Smooth"), ("accelerate", "Accelerate"), ("linear", "Linear")]
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "clipsFly") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "clipsFly") }
    }
    static var style: String {
        get { UserDefaults.standard.string(forKey: "clipsFlyStyle") ?? "glide" }
        set { UserDefaults.standard.set(newValue, forKey: "clipsFlyStyle") }
    }
    static var curve: String {
        get { UserDefaults.standard.string(forKey: "clipsFlyCurve") ?? "fastslow" }
        set { UserDefaults.standard.set(newValue, forKey: "clipsFlyCurve") }
    }

    static func ease(_ x: CGFloat) -> CGFloat {
        let p: (CGFloat, CGFloat, CGFloat, CGFloat)
        switch curve {
        case "linear": return x
        case "snappy": p = (0.2, 0.9, 0.1, 1)
        case "smooth": p = (0.45, 0, 0.25, 1)
        case "accelerate": p = (0.55, 0, 0.85, 0.35)
        default: p = (0.16, 0, 0, 1)
        }
        func bez(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t }
        var lo: CGFloat = 0, hi: CGFloat = 1, t = x
        for _ in 0..<22 { t = (lo + hi) / 2; if bez(t, p.0, p.2) < x { lo = t } else { hi = t } }
        return bez(t, p.1, p.3)
    }

    struct Pose { var c: CGPoint; var sx: CGFloat; var sy: CGFloat; var angle: CGFloat; var alpha: CGFloat }
    private struct Piece { let image: CGImage; let unit: CGRect; let size: CGSize; let pose: (CGFloat) -> Pose }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }

    static var windows: [NSWindow] = []

    /// Starts the flight and returns how long it takes. `frames` and `to` are screen coordinates.
    @discardableResult
    static func run(_ cards: [(image: NSImage, frame: NSRect)], to: NSPoint, offscreen: Bool = false) -> Double {
        let shatter = style == "shatter"
        let duration = style == "stack" ? 0.62 : shatter ? 0.6 : 0.46
        var pieces: [Piece] = []
        for (n, card) in cards.enumerated() {
            guard let cg = card.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let from = CGPoint(x: card.frame.midX, y: card.frame.midY)
            let size = card.frame.size
            let lag = CGFloat(min(n, 6)) * 0.05
            func progress(_ t: CGFloat, _ delay: CGFloat) -> CGFloat { ease(max(0, min(1, (t - delay) / (1 - delay)))) }
            let fade = { (p: CGFloat) -> CGFloat in p < 0.8 ? 1 : max(0, (1 - p) / 0.2) }
            switch style {
            case "arc":
                let lift = CGPoint(x: (from.x + to.x) / 2 + (to.x < from.x ? 90 : -90), y: max(from.y, to.y) + 200)
                let spin: CGFloat = to.x < from.x ? -0.5 : 0.5
                pieces.append(Piece(image: cg, unit: CGRect(x: 0, y: 0, width: 1, height: 1), size: size) { t in
                    let p = progress(t, lag), s = 1 - 0.88 * p
                    return Pose(c: mix(mix(from, lift, p), mix(lift, to, p), p), sx: s, sy: s, angle: spin * sin(.pi * p), alpha: fade(p))
                })
            case "funnel":
                pieces.append(Piece(image: cg, unit: CGRect(x: 0, y: 0, width: 1, height: 1), size: size) { t in
                    let p = progress(t, lag)
                    return Pose(c: mix(from, to, p * p * 0.5 + p * 0.5), sx: max(0.03, pow(1 - p, 2)), sy: max(0.03, (1 - p * p) * (1 + 1.3 * sin(.pi * p))), angle: 0, alpha: fade(p))
                })
            case "stack":
                let first = CGPoint(x: cards[0].frame.midX + (to.x - cards[0].frame.midX) * 0.12, y: cards[0].frame.midY + (to.y - cards[0].frame.midY) * 0.12)
                let tilt = (n == 0 ? 0 : (n % 2 == 0 ? 0.07 : -0.07)) as CGFloat
                pieces.append(Piece(image: cg, unit: CGRect(x: 0, y: 0, width: 1, height: 1), size: size) { t in
                    if t < 0.4 { let p = ease(t / 0.4); return Pose(c: mix(from, first, p), sx: 1 - 0.08 * p, sy: 1 - 0.08 * p, angle: tilt * p, alpha: 1) }
                    let p = ease((t - 0.4) / 0.6), s = 0.92 - 0.8 * p
                    return Pose(c: mix(first, to, p), sx: s, sy: s, angle: tilt * (1 - p), alpha: fade(p))
                })
            case "shatter":
                let cols = 6, rows = max(2, Int(size.height / 26))
                for r in 0..<rows { for c in 0..<cols {
                    let unit = CGRect(x: CGFloat(c) / CGFloat(cols), y: CGFloat(r) / CGFloat(rows), width: 1 / CGFloat(cols), height: 1 / CGFloat(rows))
                    let tile = CGSize(width: size.width / CGFloat(cols), height: size.height / CGFloat(rows))
                    // y of a unit rect counts from the bottom, like the layer it samples
                    let start = CGPoint(x: card.frame.minX + (CGFloat(c) + 0.5) * tile.width, y: card.frame.minY + (CGFloat(r) + 0.5) * tile.height)
                    let jitter = CGFloat((c * 37 + r * 61 + n * 13) % 100) / 100
                    let burst = CGPoint(x: start.x + (start.x - from.x) * 0.35, y: start.y + (start.y - from.y) * 0.9 + jitter * 30)
                    let delay = jitter * 0.3 + lag
                    pieces.append(Piece(image: cg, unit: unit, size: tile) { t in
                        let p = progress(t, delay), s = 1 - 0.7 * p
                        return Pose(c: mix(mix(start, burst, p), mix(burst, to, p), p), sx: s, sy: s, angle: (jitter - 0.5) * 3 * sin(.pi * p), alpha: fade(p))
                    })
                } }
            default:
                pieces.append(Piece(image: cg, unit: CGRect(x: 0, y: 0, width: 1, height: 1), size: size) { t in
                    let p = progress(t, lag), s = 1 - 0.88 * p
                    return Pose(c: mix(from, to, p), sx: s, sy: s, angle: 0, alpha: fade(p))
                })
            }
        }
        guard !pieces.isEmpty else { return 0 }
        // one window per display the flight crosses (a window cannot span displays)
        var box = NSRect(origin: to, size: .zero)
        cards.forEach { box = box.union($0.frame) }
        box = box.insetBy(dx: -260, dy: -260)
        let screens = offscreen ? [box] : NSScreen.screens.map(\.frame).filter { $0.intersects(box) }
        windows.forEach { $0.orderOut(nil) }
        windows = screens.map { frame in
            let w = FlyWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true
            w.animationBehavior = .none
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            let v = NSView(frame: NSRect(origin: .zero, size: frame.size)); v.wantsLayer = true
            w.contentView = v
            w.setFrame(frame, display: false)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for piece in pieces { add(piece, to: v.layer!, origin: frame.origin, duration: duration) }
            CATransaction.commit()
            w.orderFrontRegardless()
            return w
        }
        CATransaction.flush()
        let mine = windows
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1) {
            mine.forEach { $0.orderOut(nil) }
            if windows == mine { windows = [] }
        }
        return duration
    }

    private static func add(_ piece: Piece, to parent: CALayer, origin: NSPoint, duration: Double) {
        let l = CALayer()
        l.contents = piece.image
        l.contentsRect = piece.unit
        l.bounds = CGRect(origin: .zero, size: piece.size)
        let steps = 48
        var pos: [NSValue] = [], tf: [NSValue] = [], alpha: [CGFloat] = []
        for i in 0...steps {
            let s = piece.pose(CGFloat(i) / CGFloat(steps))
            pos.append(NSValue(point: NSPoint(x: s.c.x - origin.x, y: s.c.y - origin.y)))
            var t = CATransform3DMakeRotation(s.angle, 0, 0, 1)
            t = CATransform3DScale(t, s.sx, s.sy, 1)
            tf.append(NSValue(caTransform3D: t))
            alpha.append(s.alpha)
        }
        let anims = [("position", pos as [Any]), ("transform", tf as [Any]), ("opacity", alpha as [Any])].map { key, values in
            let a = CAKeyframeAnimation(keyPath: key); a.values = values; a.calculationMode = .linear; return a
        }
        let g = CAAnimationGroup(); g.animations = anims; g.duration = duration
        g.fillMode = .both; g.isRemovedOnCompletion = false
        l.position = pos[0].pointValue
        l.add(g, forKey: "fly")
        parent.addSublayer(l)
    }
}

final class FlyWindow: NSPanel {
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}
