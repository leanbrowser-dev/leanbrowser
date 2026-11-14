// Draws the profile picture for places that crop to their own shape (GitHub, Ko-fi and the like):
// the mark of the app icon on a full square, with no rounded body, shadow or transparency.
// Usage: swift scripts/make-avatar.swift site/brand/avatar.png
import AppKit

func hex(_ s: String, _ alpha: CGFloat = 1) -> NSColor {
    let v = UInt32(s, radix: 16)!
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                   blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
}

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 32)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

let all = NSRect(x: 0, y: 0, width: size, height: size)
NSGradient(starting: hex("3c3836"), ending: hex("1d2021"))!.draw(in: all, angle: -90)

// The same L and cursor as in make-icon.swift (410 x 440 units with the lean), larger: the picture
// is shown at 20 to 40 px in lists, and a circle crop must not touch the mark.
let scale: CGFloat = 1.42
let t: CGFloat = 84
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

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
