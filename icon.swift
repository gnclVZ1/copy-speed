// Draws the icon (a speedometer) at every iconset size.
import AppKit
let output = CommandLine.arguments[1]
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = CGFloat(px), m = s * 0.1, f = NSRect(x: m, y: m, width: s - 2 * m, height: s - 2 * m)
    NSColor(srgbRed: 0.10, green: 0.13, blue: 0.20, alpha: 1).setFill()
    NSBezierPath(roundedRect: f, xRadius: f.width * 0.225, yRadius: f.width * 0.225).fill()
    let c = NSPoint(x: s / 2, y: s * 0.44), radius = s * 0.25
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let a = NSBezierPath(); a.appendArc(withCenter: c, radius: radius, startAngle: from, endAngle: to, clockwise: true)
        a.lineWidth = s * 0.065; a.lineCapStyle = .round; color.setStroke(); a.stroke()
    }
    arc(205, -25, NSColor(white: 1, alpha: 0.22))
    arc(205, 50, NSColor(srgbRed: 0.30, green: 0.75, blue: 1, alpha: 1))
    let g = CGFloat(50) * .pi / 180, n = NSBezierPath()
    n.move(to: c); n.line(to: NSPoint(x: c.x + cos(g) * radius * 0.72, y: c.y + sin(g) * radius * 0.72))
    n.lineWidth = s * 0.045; n.lineCapStyle = .round; NSColor.white.setStroke(); n.stroke()
    NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - s * 0.04, y: c.y - s * 0.04, width: s * 0.08, height: s * 0.08)).fill()
    return r.representation(using: .png, properties: [:])!
}
for b in [16, 32, 128, 256, 512] {
    try! draw(b).write(to: URL(fileURLWithPath: "\(output)/icon_\(b)x\(b).png"))
    try! draw(b * 2).write(to: URL(fileURLWithPath: "\(output)/icon_\(b)x\(b)@2x.png"))
}
