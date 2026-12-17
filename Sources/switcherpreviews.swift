import AppKit

/// The ⌘Tab window previews: one card per window (title above a large thumbnail), rows centred.
enum SwitcherPreviews {
    static let pad: CGFloat = 12, gap: CGFloat = 8, inset: CGFloat = 8, titleRoom: CGFloat = 28

    static let thumbHeight: CGFloat = 300

    /// Card frames (bottom-left origin) for windows of the given width/height ratios: always one row, and the sheet
    /// is always the same height; too many windows make the cards smaller, never the sheet taller or shorter.
    static func layout(aspects: [CGFloat], maxWidth: CGFloat, maxHeight: CGFloat) -> (size: NSSize, cards: [NSRect]) {
        let full = min(thumbHeight, max(70, maxHeight - 2 * pad - titleRoom - 2 * inset))
        var thumb = full
        while true {
            let widths = aspects.map { max(min(220, thumb * 1.2), min(600, thumb * $0)) + 2 * inset }
            let width = widths.reduce(0, +) + CGFloat(max(0, aspects.count - 1)) * gap + 2 * pad
            if width > maxWidth, thumb > 110 { thumb -= 10; continue }
            let height = 2 * pad + full + titleRoom + 2 * inset
            let cardHeight = thumb + titleRoom + 2 * inset
            var x = pad
            let cards = widths.map { w -> NSRect in
                defer { x += w + gap }
                return NSRect(x: x, y: (height - cardHeight) / 2, width: w, height: cardHeight).integral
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
        label.frame = NSRect(x: inset, y: frame.height - inset - 20, width: frame.width - 2 * inset, height: 20)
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
