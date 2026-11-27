import AppKit

/// Menu-bar glyph: "M8" in a box. Live = outlined box, muted = filled box with
/// the letters knocked out. Template image, so macOS tints it for any menu bar.
enum MenuBarIcon {
    static let live = make(muted: false)
    static let muted = make(muted: true)

    private static func make(muted: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let box = rect.insetBy(dx: 1, dy: 0.75)
            let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
            let font = NSFont(name: "Big Shoulders", size: 12.5).map {
                NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask)
            } ?? .systemFont(ofSize: 11, weight: .heavy)
            let text = NSAttributedString(string: "M8", attributes: [.font: font, .foregroundColor: NSColor.black])
            let t = text.size()
            let origin = NSPoint(x: rect.midX - t.width / 2, y: rect.midY - t.height / 2 + 0.5)
            if muted {
                NSColor.black.setFill()
                path.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                text.draw(at: origin)
            } else {
                NSColor.black.setStroke()
                path.lineWidth = 1.25
                path.stroke()
                text.draw(at: origin)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = muted ? "Motiv8, muted" : "Motiv8, live"
        return image
    }
}
