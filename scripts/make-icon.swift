// Draws the Lean app icon and writes it as a 1024 px PNG.
// Usage: scripts/make-icon.sh   (runs this and packs Resources/Lean.icns)
import AppKit

func hex(_ s: String, _ alpha: CGFloat = 1) -> NSColor {
    let v = UInt32(s, radix: 16)!
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
}

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Body: the macOS icon shape, 824 px on a 1024 px canvas.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: hex("000000", 0.45).cgColor)
hex("282828").setFill()
shape.fill()
ctx.restoreGState()

ctx.saveGState()
shape.addClip()
NSGradient(starting: hex("3c3836"), ending: hex("1d2021"))!.draw(in: body, angle: -90)

// Nothing but a thin L leaning hard to the right, and a block cursor.
// The mark is about 410 x 440 units including the lean and the cursor. Scaled to about 70 % of the
// body's height, the share most app icons give their glyph, and centred on the body.
let scale: CGFloat = 1.3
let t: CGFloat = 84   // stroke thickness of the L and width of the cursor
ctx.translateBy(x: 512 - 410 * scale / 2, y: 512 - 440 * scale / 2)
ctx.scaleBy(x: scale, y: scale)
ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: 0.52, d: 1, tx: 0, ty: 0))
let l = NSBezierPath()
l.move(to: NSPoint(x: 0, y: 0))
l.line(to: NSPoint(x: 236, y: 0))
l.line(to: NSPoint(x: 236, y: t))
l.line(to: NSPoint(x: t, y: t))
l.line(to: NSPoint(x: t, y: 440))
l.line(to: NSPoint(x: 0, y: 440))
l.close()
NSGradient(starting: hex("fe8019"), ending: hex("d65d0e"))!.draw(in: l, angle: -90)
hex("b8bb26").setFill()
NSRect(x: 268, y: 0, width: t, height: 112).fill()
ctx.restoreGState()

// Thin light edge on top, as on system icons.
hex("ffffff", 0.10).setStroke()
let edge = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
edge.lineWidth = 4
edge.stroke()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
