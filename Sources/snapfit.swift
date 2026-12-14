import CoreGraphics

/// What an app did with a resize, and where its window belongs when it won't take the whole size. Pure, so it can be tested.
enum SnapFit {
    static let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    static func same(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3 }
    static func same(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 3 && abs(a.y - b.y) < 3 }
    static func same(_ a: CGRect, _ b: CGRect) -> Bool { same(a.origin, b.origin) && same(a.size, b.size) }

    /// A window that keeps `size` when `to` was asked for: it hugs the screen edge `to` touches, otherwise it is centred in `to`.
    static func placed(_ size: CGSize, in to: CGRect, area: CGRect) -> CGRect {
        func axis(_ len: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ areaLo: CGFloat, _ areaHi: CGFloat) -> CGFloat {
            let low = lo <= areaLo + 3, high = hi >= areaHi - 3
            let v = low == high ? (lo + hi - len) / 2 : high ? hi - len : lo
            return max(areaLo, min(v, areaHi - len)).rounded()
        }
        return CGRect(x: axis(size.width, to.minX, to.maxX, area.minX, area.maxX),
                      y: axis(size.height, to.minY, to.maxY, area.minY, area.maxY), width: size.width, height: size.height)
    }

    /// `goal`: where to send the picture now. `final`: nothing more to wait for. `tries` come every 25 ms.
    static func judge(now: CGRect, before: CGRect, to: CGRect, area: CGRect, limit: CGSize?, tries n: Int) -> (goal: CGRect, final: Bool) {
        if same(now, to) { return (to, true) }
        if same(now.size, to.size) { return (to, n >= 20) }
        let kept = placed(now.size, in: to, area: area)
        if !same(now.size, before.size) { return (kept, n >= 4) }             // took part of the resize: a size limit
        if let l = limit, same(now.size, CGSize(width: min(to.width, l.width), height: min(to.height, l.height))) { return (kept, true) }
        // moved but kept its size: the app is answering and simply won't resize
        if !same(now.origin, before.origin), same(now.origin, to.origin) || same(now.origin, kept.origin) { return (kept, n >= 8) }
        return n >= 20 ? (kept, true) : (to, false)                           // nothing happened yet: a busy app
    }
}
