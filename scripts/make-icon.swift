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
// Flat and sharp: solid graphite tile, no shadow, no gradient.
ctx.addPath(path); ctx.setFillColor(NSColor(srgbRed: 0x17/255, green: 0x19/255, blue: 0x1F/255, alpha: 1).cgColor); ctx.fillPath()
let green = NSColor(srgbRed: 0x2F/255, green: 0xE0/255, blue: 0x6B/255, alpha: 1)
// The M8 wordmark with the tally square at top left of the M, as in the menu-bar glyph.
let desc = NSFontDescriptor(fontAttributes: [.family: "Big Shoulders"]).addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.black]])
let f = NSFont(descriptor: desc, size: 440) ?? NSFont.systemFont(ofSize: 440, weight: .black)
let str = NSAttributedString(string: "M8", attributes: [.font: f, .foregroundColor: green, .kern: -8])
let line = CTLineCreateWithAttributedString(str)
let b = CTLineGetImageBounds(line, ctx)
let side: CGFloat = 64, gap: CGFloat = 26
let groupW = side + gap + b.width
let left = tile.midX - groupW / 2
let baseY = tile.midY - b.height / 2 - b.minY
ctx.setShouldAntialias(true)
ctx.textPosition = CGPoint(x: left + side + gap - b.minX, y: baseY)
CTLineDraw(line, ctx)
ctx.setFillColor(green.cgColor)
ctx.fill(CGRect(x: left, y: baseY + b.maxY - side, width: side, height: side))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
