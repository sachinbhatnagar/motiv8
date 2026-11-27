import AppKit
import CoreText

let font = "/Users/sachinbhatnagar/coding/motiv8/apps/Motiv8/Resources/Fonts/BigShoulders.ttf"
CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: font) as CFURL, .process, nil)
let out = CommandLine.arguments[1]
let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
// macOS icon grid: 824pt tile inset 100pt, continuous corner radius ~185.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.30).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor(srgbRed: 0x17/255, green: 0x19/255, blue: 0x1F/255, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()
// Subtle top-to-bottom tonal shift inside the tile.
ctx.saveGState(); ctx.addPath(path); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [NSColor.white.withAlphaComponent(0.10).cgColor, NSColor.black.withAlphaComponent(0.12).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
// The M8 wordmark.
let desc = NSFontDescriptor(fontAttributes: [.family: "Big Shoulders"]).addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.black]])
let f = NSFont(descriptor: desc, size: 470) ?? NSFont.systemFont(ofSize: 470, weight: .black)
let str = NSAttributedString(string: "M8", attributes: [.font: f, .foregroundColor: NSColor(srgbRed: 0x2F/255, green: 0xE0/255, blue: 0x6B/255, alpha: 1), .kern: -8])
let line = CTLineCreateWithAttributedString(str)
let b = CTLineGetImageBounds(line, ctx)
ctx.textPosition = CGPoint(x: tile.midX - b.width / 2 - b.minX, y: tile.midY - b.height / 2 - b.minY - 22)
CTLineDraw(line, ctx)
// On-air tally.
ctx.setFillColor(NSColor(srgbRed: 1, green: 0x44/255, blue: 0x33/255, alpha: 1).cgColor)
ctx.fill(CGRect(x: tile.maxX - 170, y: tile.maxY - 170, width: 74, height: 74))
ctx.restoreGState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
