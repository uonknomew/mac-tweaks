import AppKit

/// The ⌘Tab window previews: one card per window (title above a large thumbnail), rows centred.
enum SwitcherPreviews {
    static let pad: CGFloat = 12, gap: CGFloat = 8, inset: CGFloat = 8, titleRoom: CGFloat = 24

    /// Card frames (bottom-left origin) for windows of the given width/height ratios, as large as fits.
    static func layout(aspects: [CGFloat], maxWidth: CGFloat, maxHeight: CGFloat) -> (size: NSSize, cards: [NSRect]) {
        var thumb: CGFloat = 230
        while true {
            let widths = aspects.map { min(maxWidth - 2 * pad, min(380, max(150, thumb * $0)) + 2 * inset) }
            var rows: [[Int]] = [[]], used: CGFloat = 0
            for (i, w) in widths.enumerated() {
                if !rows[rows.count - 1].isEmpty, used + gap + w > maxWidth - 2 * pad { rows.append([]); used = 0 }
                used += (rows[rows.count - 1].isEmpty ? 0 : gap) + w
                rows[rows.count - 1].append(i)
            }
            let cardHeight = thumb + titleRoom + 2 * inset
            let height = 2 * pad + CGFloat(rows.count) * cardHeight + CGFloat(rows.count - 1) * gap
            if height > maxHeight, thumb > 70 { thumb -= 10; continue }
            let rowWidths = rows.map { row in row.reduce(CGFloat(0)) { $0 + widths[$1] } + CGFloat(max(0, row.count - 1)) * gap }
            let width = (rowWidths.max() ?? 0) + 2 * pad
            var cards = [NSRect](repeating: .zero, count: aspects.count)
            for (r, row) in rows.enumerated() {
                var x = (width - rowWidths[r]) / 2
                let y = height - pad - CGFloat(r + 1) * cardHeight - CGFloat(r) * gap
                for i in row { cards[i] = NSRect(x: x, y: y, width: widths[i], height: cardHeight).integral; x += widths[i] + gap }
            }
            return (NSSize(width: ceil(width), height: ceil(height)), cards)
        }
    }

    static func show(_ image: NSImage, in view: NSImageView) {
        guard let card = view.superview else { return }
        view.frame = NSRect(x: inset, y: inset, width: card.frame.width - 2 * inset, height: card.frame.height - 2 * inset - titleRoom)
        view.image = image
    }

    /// One card; the returned image view shows `image` until a fresh capture replaces it.
    static func card(frame: NSRect, title: String, image: NSImage?, icon: NSImage?, minimized: Bool) -> (NSView, NSImageView) {
        let card = NSView(frame: frame)
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        let label = NSTextField(labelWithString: minimized ? "\(title)  (minimized)" : title)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.wantsLayer = true
        label.shadow = NSShadow()
        label.layer?.shadowColor = NSColor.black.cgColor
        label.layer?.shadowOpacity = 0.6
        label.layer?.shadowRadius = 3
        label.layer?.shadowOffset = .zero
        label.frame = NSRect(x: inset, y: frame.height - inset - 18, width: frame.width - 2 * inset, height: 18)
        card.addSubview(label)
        let area = NSRect(x: inset, y: inset, width: frame.width - 2 * inset, height: frame.height - 2 * inset - titleRoom)
        let thumb = NSImageView(frame: image == nil ? area.insetBy(dx: area.width * 0.3, dy: area.height * 0.2) : area)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.shadowOpacity = 0.35
        thumb.layer?.shadowRadius = 7
        thumb.layer?.shadowOffset = CGSize(width: 0, height: -3)
        thumb.image = image ?? icon
        card.addSubview(thumb)
        return (card, thumb)
    }
}
