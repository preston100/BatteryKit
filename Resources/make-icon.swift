// Draws the BatteryKit icon from plain shapes (no SF Symbols or other third-party artwork).
// Usage: swift Resources/make-icon.swift   (run from the repository root)
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Background tile
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(tilePath); ctx.setFillColor(NSColor(red: 0.10, green: 0.58, blue: 0.40, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    let colors = [NSColor(red: 0.26, green: 0.80, blue: 0.48, alpha: 1).cgColor,
                  NSColor(red: 0.05, green: 0.47, blue: 0.36, alpha: 1).cgColor] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Battery: outlined body with a terminal on the right
    let white = NSColor.white.cgColor
    let body = CGRect(x: 232, y: 362, width: 500, height: 300)
    ctx.setStrokeColor(white); ctx.setLineWidth(38)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 78, cornerHeight: 78, transform: nil)); ctx.strokePath()
    ctx.setFillColor(white)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 770, y: 452, width: 44, height: 120), cornerWidth: 22, cornerHeight: 22, transform: nil))
    ctx.fillPath()

    // Leaf inside the battery: two arcs meeting at a tip, with a stem and a centre vein
    let base = CGPoint(x: 352, y: 432), tip = CGPoint(x: 612, y: 592)
    let leaf = CGMutablePath()
    leaf.move(to: base)
    leaf.addCurve(to: tip, control1: CGPoint(x: 330, y: 560), control2: CGPoint(x: 480, y: 640))
    leaf.addCurve(to: base, control1: CGPoint(x: 630, y: 470), control2: CGPoint(x: 470, y: 400))
    ctx.addPath(leaf); ctx.fillPath()
    ctx.setLineCap(.round)
    ctx.setStrokeColor(white); ctx.setLineWidth(22)
    ctx.move(to: base); ctx.addLine(to: CGPoint(x: 312, y: 404)); ctx.strokePath()
    ctx.setStrokeColor(NSColor(red: 0.12, green: 0.62, blue: 0.42, alpha: 1).cgColor); ctx.setLineWidth(14)
    ctx.move(to: CGPoint(x: 384, y: 452))
    ctx.addQuadCurve(to: CGPoint(x: 566, y: 566), control: CGPoint(x: 470, y: 486)); ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                              ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
                              ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
for (name, px) in sizes {
    try! draw(px).write(to: URL(fileURLWithPath: "Resources/AppIcon.iconset/\(name).png"))
}
try! draw(1024).write(to: URL(fileURLWithPath: "docs/icon.png"))
print("Icon written.")
