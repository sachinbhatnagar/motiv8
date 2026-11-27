import AppKit

/// Menu-bar glyph: "M8" with the mark's small square at top left.
/// Live: solid square. Muted: hollow square and dimmed letters.
enum MenuBarIcon {
    static let live = make(muted: false)
    static let muted = make(muted: true)

    private static func make(muted: Bool) -> NSImage {
        let base = NSFont(name: "Big Shoulders", size: 15) ?? .systemFont(ofSize: 13, weight: .heavy)
        let font = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        let width = ceil(NSAttributedString(string: "M8", attributes: [.font: font]).size().width) + 7
        let size = NSSize(width: width, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let ink = NSColor.black.withAlphaComponent(muted ? 0.45 : 1)
            let text = NSAttributedString(string: "M8", attributes: [.font: font, .foregroundColor: ink])
            let t = text.size()

            let side: CGFloat = 3.5
            let square = NSRect(x: 1, y: rect.maxY - side - 1.5, width: side, height: side)
            if muted {
                NSColor.black.setStroke()
                let p = NSBezierPath(rect: square.insetBy(dx: 0.5, dy: 0.5)); p.lineWidth = 1; p.stroke()
            } else {
                NSColor.black.setFill(); square.fill()
            }
            text.draw(at: NSPoint(x: square.maxX + 1.5, y: rect.midY - t.height / 2))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = muted ? "Motiv8, muted" : "Motiv8, live"
        return image
    }
}
