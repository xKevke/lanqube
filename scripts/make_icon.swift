import AppKit

// Renders the Lanqube app icon (1024×1024) into the given PNG path.
let out = CommandLine.arguments[1]
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824pt squircle centred in 1024 canvas
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

ctx.saveGState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 30
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
NSColor.black.setFill()
path.fill()
ctx.restoreGState()

path.addClip()
let bg = NSGradient(colors: [
    NSColor(calibratedRed: 0.02, green: 0.10, blue: 0.28, alpha: 1),
    NSColor(calibratedRed: 0.05, green: 0.32, blue: 0.78, alpha: 1),
    NSColor(calibratedRed: 0.20, green: 0.62, blue: 1.00, alpha: 1),
])!
bg.draw(in: rect, angle: 70)

let c = CGPoint(x: size / 2, y: size / 2 - 10)
// Radar rings
for (i, r) in [120.0, 210.0, 300.0, 390.0].enumerated() {
    let ring = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    ring.lineWidth = 7
    NSColor.white.withAlphaComponent(0.30 - Double(i) * 0.05).setStroke()
    ring.stroke()
}
// Sweep wedge
ctx.saveGState()
let wedge = NSBezierPath()
wedge.move(to: c)
wedge.appendArc(withCenter: c, radius: 400, startAngle: 20, endAngle: 75)
wedge.close()
wedge.addClip()
let sweep = NSGradient(colors: [NSColor.white.withAlphaComponent(0.45), NSColor.white.withAlphaComponent(0.0)])!
sweep.draw(fromCenter: c, radius: 0, toCenter: c, radius: 400, options: [])
ctx.restoreGState()

// Nodes
let nodes: [(CGFloat, CGFloat, CGFloat)] = [(210, 60, 34), (-250, 160, 28), (120, -260, 30), (-150, -200, 24), (300, -120, 22)]
for (dx, dy, r) in nodes {
    let p = CGPoint(x: c.x + dx, y: c.y + dy)
    let line = NSBezierPath()
    line.move(to: c); line.line(to: p)
    line.lineWidth = 6
    NSColor.white.withAlphaComponent(0.35).setStroke()
    line.stroke()
    let glow = NSBezierPath(ovalIn: CGRect(x: p.x - r * 1.8, y: p.y - r * 1.8, width: r * 3.6, height: r * 3.6))
    NSColor(calibratedRed: 0.55, green: 0.95, blue: 1, alpha: 0.18).setFill()
    glow.fill()
    let dot = NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    NSColor.white.setFill()
    dot.fill()
}
// Centre hub
let hubR: CGFloat = 70
let hub = NSBezierPath(ovalIn: CGRect(x: c.x - hubR, y: c.y - hubR, width: hubR * 2, height: hubR * 2))
NSGradient(colors: [NSColor(calibratedRed: 0.45, green: 1, blue: 0.75, alpha: 1), NSColor(calibratedRed: 0.1, green: 0.8, blue: 0.55, alpha: 1)])!
    .draw(in: hub, angle: -90)
NSColor.white.withAlphaComponent(0.9).setStroke()
hub.lineWidth = 10
hub.stroke()

// Glass highlight
let hl = NSBezierPath(roundedRect: CGRect(x: rect.minX, y: rect.midY + 60, width: rect.width, height: rect.height / 2), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor.white.withAlphaComponent(0.14), NSColor.white.withAlphaComponent(0)])!.draw(in: hl, angle: -90)

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
