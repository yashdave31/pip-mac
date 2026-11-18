// Draws the Pip app icon (a small green parrot on a cream squircle) at every size macOS wants.
// Usage: swift make_icon.swift <out.iconset>
// The bird is drawn in a 100x100 design space that matches the bird.svg used on the design canvas.
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

/// Draws the bird into `rect` (square). Shapes are built in SVG space (y down) and flipped into place.
func drawBird(in rect: NSRect) {
    let s = rect.width / 100
    let flip = AffineTransform(translationByX: rect.minX, byY: rect.maxY)
    var scaled = flip; scaled.scale(x: s, y: -s)
    func place(_ p: NSBezierPath) -> NSBezierPath { let c = p.copy() as! NSBezierPath; c.transform(using: scaled); return c }
    func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, rotate: CGFloat = 0) -> NSBezierPath {
        let p = NSBezierPath(ovalIn: NSRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
        var t = AffineTransform(translationByX: cx, byY: cy)
        if rotate != 0 { t.rotate(byDegrees: rotate) }
        p.transform(using: t)
        return place(p)
    }
    func fill(_ p: NSBezierPath, _ c: NSColor) { c.setFill(); p.fill() }
    func gradient(_ p: NSBezierPath, _ top: NSColor, _ bottom: NSColor) { NSGradient(colors: [top, bottom])!.draw(in: p, angle: -90) }

    // ground shadow
    fill(ellipse(50, 90.5, 22, 3), hex(0x16201A, 0.13))

    // feet
    let feet = NSBezierPath()
    for x: CGFloat in [43, 57] { feet.move(to: NSPoint(x: x, y: 83)); feet.line(to: NSPoint(x: x, y: 89)); feet.move(to: NSPoint(x: x - 2.5, y: 89.5)); feet.line(to: NSPoint(x: x + 2.5, y: 89.5)) }
    let f = place(feet); f.lineWidth = 2.6 * s; f.lineCapStyle = .round; hex(0xF2A63B).setStroke(); f.stroke()

    // crest (three little feathers)
    let crest = hex(0x2B7A4F)
    fill(ellipse(50, 24, 3.4, 8.5), crest)
    fill(ellipse(43.5, 26.5, 3.2, 7.5, rotate: -28), crest)
    fill(ellipse(56.5, 26.5, 3.2, 7.5, rotate: 28), crest)

    // wings (behind the body)
    gradient(ellipse(21, 58, 8, 15, rotate: 14), hex(0x2F8A58), hex(0x1B5B3A))
    gradient(ellipse(79, 58, 8, 15, rotate: -14), hex(0x2F8A58), hex(0x1B5B3A))

    // body, belly
    gradient(ellipse(50, 55, 31, 29), hex(0x55BC80), hex(0x2B7A4F))
    fill(ellipse(50, 66, 19, 15), hex(0xDDF0E1))

    // cheeks
    fill(ellipse(30.5, 58, 5.2, 3.3), hex(0xF7A1A8))
    fill(ellipse(69.5, 58, 5.2, 3.3), hex(0xF7A1A8))

    // eyes with sparkles
    for cx: CGFloat in [39, 61] {
        fill(ellipse(cx, 49, 6.4, 6.4), hex(0x16201A))
        fill(ellipse(cx + 2.2, 46.6, 2.4, 2.4), .white)
        fill(ellipse(cx - 1.8, 51.6, 1.1, 1.1), NSColor.white.withAlphaComponent(0.9))
    }

    // beak (two quadratic curves, converted to cubics)
    func quad(_ p: NSBezierPath, from a: NSPoint, ctrl c: NSPoint, to b: NSPoint) {
        p.curve(to: b, controlPoint1: NSPoint(x: a.x + 2 / 3 * (c.x - a.x), y: a.y + 2 / 3 * (c.y - a.y)),
                controlPoint2: NSPoint(x: b.x + 2 / 3 * (c.x - b.x), y: b.y + 2 / 3 * (c.y - b.y)))
    }
    let beak = NSBezierPath()
    beak.move(to: NSPoint(x: 45.8, y: 56))
    quad(beak, from: NSPoint(x: 45.8, y: 56), ctrl: NSPoint(x: 50, y: 53.8), to: NSPoint(x: 54.2, y: 56))
    quad(beak, from: NSPoint(x: 54.2, y: 56), ctrl: NSPoint(x: 53.4, y: 61.6), to: NSPoint(x: 50, y: 63))
    quad(beak, from: NSPoint(x: 50, y: 63), ctrl: NSPoint(x: 46.6, y: 61.6), to: NSPoint(x: 45.8, y: 56))
    beak.close()
    fill(place(beak), hex(0xF2A63B))
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.0977
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.2237, yRadius: rect.width * 0.2237)

    // squircle with a soft drop shadow
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = s * 0.03
    sh.shadowOffset = NSSize(width: 0, height: -s * 0.015); sh.set()
    NSColor.black.setFill(); path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(colors: [hex(0xFFFDF8), hex(0xEDE5CE)])!.draw(in: rect, angle: -90)
    NSGradient(colors: [hex(0xE1EEE4, 0.0), hex(0xCFE3D5, 0.55)])!.draw(in: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.5), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // the bird, centred in the squircle
    let bs = rect.width * 0.8
    drawBird(in: NSRect(x: rect.midX - bs / 2, y: rect.midY - bs / 2 - rect.height * 0.01, width: bs, height: bs))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                              ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
var cache: [Int: Data] = [:]
for (name, px) in sizes {
    let d = cache[px] ?? render(px); cache[px] = d
    try! d.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
