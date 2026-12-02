// Draws the ClaudeBar app icon into AppIcon.iconset (run by build.sh when AppIcon.icns is missing).
import AppKit

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}
func line(_ pts: [CGPoint], _ w: CGFloat, _ c: NSColor) {
    let p = NSBezierPath(); p.move(to: pts[0]); pts.dropFirst().forEach { p.line(to: $0) }
    p.lineWidth = w; p.lineCapStyle = .round; p.lineJoinStyle = .round; c.setStroke(); p.stroke()
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // body (macOS icon grid: 824pt square, 100pt margin)
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = hex(0, 0.4); sh.shadowBlurRadius = 26; sh.shadowOffset = NSSize(width: 0, height: -12); sh.set()
    NSGradient(starting: hex(0x2b3050), ending: hex(0x14151f))!.draw(in: body, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    hex(0xffffff, 0.09).setStroke(); body.lineWidth = 4; body.stroke()

    // prompt: › and cursor
    line([CGPoint(x: 245, y: 735), CGPoint(x: 370, y: 640), CGPoint(x: 245, y: 545)], 52, hex(0x7aa2f7))
    let cursor = NSBezierPath(roundedRect: NSRect(x: 410, y: 520, width: 190, height: 50), xRadius: 25, yRadius: 25)
    hex(0xc0caf5).setFill(); cursor.fill()

    // spark ✳
    let c = CGPoint(x: 718, y: 668), r: CGFloat = 92
    for i in 0..<4 {
        let a = CGFloat(i) * .pi / 4
        line([CGPoint(x: c.x - r * cos(a), y: c.y - r * sin(a)), CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))], 38, hex(0xe0af68))
    }

    // mini Touch Bar with the three status marks
    let strip = NSBezierPath(roundedRect: NSRect(x: 180, y: 225, width: 664, height: 150), xRadius: 75, yRadius: 75)
    hex(0x0b0c12).setFill(); strip.fill()
    hex(0xffffff, 0.12).setStroke(); strip.lineWidth = 4; strip.stroke()
    let y: CGFloat = 300
    let ring = NSBezierPath()   // busy: spinner arc
    ring.appendArc(withCenter: CGPoint(x: 300, y: y), radius: 40, startAngle: 120, endAngle: 120 - 270, clockwise: true)
    ring.lineWidth = 18; ring.lineCapStyle = .round; hex(0x7aa2f7).setStroke(); ring.stroke()
    hex(0xff9e64).setFill()     // waiting: dot
    NSBezierPath(ovalIn: NSRect(x: 512 - 42, y: y - 42, width: 84, height: 84)).fill()
    hex(0x9ece6a).setFill()     // done: check
    NSBezierPath(ovalIn: NSRect(x: 724 - 46, y: y - 46, width: 92, height: 92)).fill()
    line([CGPoint(x: 700, y: y + 2), CGPoint(x: 718, y: y - 18), CGPoint(x: 750, y: y + 20)], 14, hex(0x14151f))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
