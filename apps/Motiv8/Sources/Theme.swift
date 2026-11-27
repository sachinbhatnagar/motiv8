import SwiftUI
import AppKit

/// Design tokens from design/motiv8.pen (brand "motiv8"), resolved per appearance.
enum Palette {
    static let ground = dyn(0x17191F, 0xF1F2F5)
    static let surface = dyn(0x1D2027, 0xFFFFFF)
    static let well = dyn(0x121419, 0xE6E8EE)
    static let knob = dyn(0x343946, 0xFFFFFF)
    static let seam = dyn(0x2D313C, 0xD7DAE2)
    static let ink = dyn(0xF4F5F8, 0x0C0D11)
    static let ink2 = dyn(0xA3A9B7, 0x4A5061)
    static let ink3 = dyn(0x80879A, 0x6B7184)
    static let live = dyn(0x2FE06B, 0x12A150)   // MV7 LED green
    static let liveInk = Color(hex: 0x0C0D11)    // black ink on both bands
    static let liveInk2 = Color(hex: 0x0C0D11).opacity(0.62)
    /// The headliner band: vivid green, deeper at the foot so white type holds.
    static let bandTop = Color(hex: 0x00CC55)
    static let bandFoot = Color(hex: 0x008A38)
    static let bandInk = Color.white
    static let bandInk2 = Color.white.opacity(0.86)
    /// Tonal well cut into the band: same hue, a step deeper.
    static let bandButton = Color.black.opacity(0.2)
    static let muted = dyn(0xFF4433, 0xEE3424)
    static let mutedInk2 = Color.white.opacity(0.86)
    static let pick = dyn(0xFFE23A, 0xFFD60A)
    static let pickInk = Color(hex: 0x0C0D11)
    static let signal = live
    static let ledOff = dyn(0x272B35, 0xDCDFE6)
    static let link = dyn(0x5FE893, 0x0B7A3B)

    private static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

/// Light / Dark / System. Set on NSApp rather than with SwiftUI's preferredColorScheme:
/// returning that modifier to nil leaves windows stuck on the last forced scheme.
enum AppAppearance {
    @MainActor static func apply(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil   // follow macOS, including Auto switching
        }
    }
}

enum Radius {
    static let control: CGFloat = 6
}

/// Bundled faces: Big Shoulders (headliner, readouts) and Archivo (UI).
enum Typeface {
    static func head(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font {
        .custom("Big Shoulders", size: size).weight(weight)
    }

    static func ui(_ size: CGFloat = 13, _ weight: Font.Weight = .regular) -> Font {
        .custom("Archivo", size: size).weight(weight)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
