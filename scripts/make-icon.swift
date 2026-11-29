// Draws the app icon as a 1024×1024 PNG.
// Usage: swift scripts/make-icon.swift <output.png>

import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: an 824 pt rounded square centred in the 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.3))
ctx.addPath(shape)
ctx.setFillColor(CGColor(gray: 0, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    CGColor(red: 0.36, green: 0.42, blue: 1.0, alpha: 1),
    CGColor(red: 0.10, green: 0.72, blue: 0.98, alpha: 1),
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

// Back "photo" card.
func card(_ rect: CGRect, alpha: CGFloat) {
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 56, cornerHeight: 56, transform: nil))
    ctx.setFillColor(CGColor(gray: 1, alpha: alpha))
    ctx.fillPath()
}
card(CGRect(x: 250, y: 430, width: 430, height: 340), alpha: 0.35)

// Front card with a little landscape.
let front = CGRect(x: 330, y: 280, width: 440, height: 350)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.22))
card(front, alpha: 1)
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(CGPath(roundedRect: front, cornerWidth: 56, cornerHeight: 56, transform: nil))
ctx.clip()
ctx.setFillColor(CGColor(red: 0.36, green: 0.52, blue: 1.0, alpha: 1))
ctx.move(to: CGPoint(x: front.minX, y: front.minY))
ctx.addLine(to: CGPoint(x: front.minX, y: front.minY + 110))
ctx.addLine(to: CGPoint(x: front.minX + 150, y: front.minY + 230))
ctx.addLine(to: CGPoint(x: front.minX + 260, y: front.minY + 130))
ctx.addLine(to: CGPoint(x: front.minX + 330, y: front.minY + 190))
ctx.addLine(to: CGPoint(x: front.maxX, y: front.minY + 90))
ctx.addLine(to: CGPoint(x: front.maxX, y: front.minY))
ctx.closePath()
ctx.fillPath()
ctx.setFillColor(CGColor(red: 1.0, green: 0.76, blue: 0.2, alpha: 1))
ctx.fillEllipse(in: CGRect(x: front.maxX - 130, y: front.maxY - 130, width: 70, height: 70))
ctx.restoreGState()

// "Shrink" arrows pointing inwards.
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
ctx.setLineWidth(34)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
func arrow(from: CGPoint, to: CGPoint) {
    ctx.move(to: from)
    ctx.addLine(to: to)
    ctx.strokePath()
    let dx = to.x - from.x, dy = to.y - from.y
    let length = hypot(dx, dy), ux = dx / length, uy = dy / length
    let head: CGFloat = 62
    ctx.move(to: CGPoint(x: to.x - ux * head, y: to.y))
    ctx.addLine(to: to)
    ctx.addLine(to: CGPoint(x: to.x, y: to.y - uy * head))
    ctx.strokePath()
}
arrow(from: CGPoint(x: 205, y: 205), to: CGPoint(x: 290, y: 290))
arrow(from: CGPoint(x: 819, y: 819), to: CGPoint(x: 734, y: 734))
ctx.restoreGState()

NSGraphicsContext.current = nil
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
