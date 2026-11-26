// Renders the Lyra app icon (1024 px). Usage: swiftc -O Scripts/render_icon.swift -o /tmp/render_icon && /tmp/render_icon Assets/AppIconSource.png
import AppKit
import CoreGraphics

let size: CGFloat = 1024
let out = CommandLine.arguments[1]
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }

// macOS icon grid: 824pt squircle centred in 1024 canvas.
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Drop shadow under the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: c(0, 0, 0, 0.45))
ctx.addPath(tilePath); ctx.setFillColor(c(0.07, 0.075, 0.09)); ctx.fillPath()
ctx.restoreGState()

// Tile body: graphite gradient.
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0.135, 0.145, 0.175), c(0.060, 0.064, 0.080)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
// Soft ambient glow behind the record (blue left, amber right).
let glowA = CGGradient(colorsSpace: cs, colors: [c(0.22, 0.55, 1.0, 0.22), c(0.22, 0.55, 1.0, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glowA, startCenter: CGPoint(x: 380, y: 560), startRadius: 0, endCenter: CGPoint(x: 380, y: 560), endRadius: 420, options: [])
let glowB = CGGradient(colorsSpace: cs, colors: [c(1.0, 0.62, 0.22, 0.16), c(1.0, 0.62, 0.22, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glowB, startCenter: CGPoint(x: 660, y: 450), startRadius: 0, endCenter: CGPoint(x: 660, y: 450), endRadius: 400, options: [])
// Top sheen.
let sheen = CGGradient(colorsSpace: cs, colors: [c(1, 1, 1, 0.10), c(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.midY + 60), options: [])
ctx.restoreGState()
// Tile edge highlight.
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.setStrokeColor(c(1, 1, 1, 0.10)); ctx.setLineWidth(3); ctx.strokePath()

let center = CGPoint(x: size / 2, y: size / 2)

// Vinyl record.
let discR: CGFloat = 268
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: c(0, 0, 0, 0.6))
ctx.addEllipse(in: CGRect(x: center.x - discR, y: center.y - discR, width: discR * 2, height: discR * 2))
ctx.setFillColor(c(0.025, 0.027, 0.033)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: center.x - discR, y: center.y - discR, width: discR * 2, height: discR * 2)); ctx.clip()
for i in 0..<34 {
    let r = discR - 10 - CGFloat(i) * 4.6
    guard r > 96 else { break }
    ctx.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    ctx.setStrokeColor(c(1, 1, 1, i % 5 == 0 ? 0.07 : 0.03)); ctx.setLineWidth(1.2); ctx.strokePath()
}
// Conic-ish specular sweeps on the vinyl.
for (angle, alpha) in [(CGFloat.pi * 0.25, 0.16), (CGFloat.pi * 1.25, 0.10)] {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle)
    let wedge = CGMutablePath()
    wedge.move(to: .zero); wedge.addArc(center: .zero, radius: discR, startAngle: -0.22, endAngle: 0.22, clockwise: false); wedge.closeSubpath()
    ctx.addPath(wedge); ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: [c(1, 1, 1, 0), c(1, 1, 1, CGFloat(alpha)), c(1, 1, 1, 0)] as CFArray, locations: [0, 0.6, 1])!
    ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 90, endCenter: .zero, endRadius: discR, options: [])
    ctx.restoreGState()
}
ctx.restoreGState()
ctx.addEllipse(in: CGRect(x: center.x - discR + 1, y: center.y - discR + 1, width: discR * 2 - 2, height: discR * 2 - 2))
ctx.setStrokeColor(c(1, 1, 1, 0.16)); ctx.setLineWidth(2); ctx.strokePath()

// Luminous arc ring (blue -> violet -> amber), 300 degrees, with glow.
let ringR: CGFloat = 318
let startA = CGFloat.pi * 0.5 + 0.42      // just right of 12 o'clock going counter-clockwise
let sweep = CGFloat.pi * 2 * (300.0 / 360.0)
let steps = 240
func ringColor(_ t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
    let a: (CGFloat, CGFloat, CGFloat) = (0.25, 0.66, 1.0), m: (CGFloat, CGFloat, CGFloat) = (0.58, 0.45, 1.0), b: (CGFloat, CGFloat, CGFloat) = (1.0, 0.70, 0.30)
    if t < 0.5 { let u = t / 0.5; return (a.0 + (m.0 - a.0) * u, a.1 + (m.1 - a.1) * u, a.2 + (m.2 - a.2) * u) }
    let u = (t - 0.5) / 0.5; return (m.0 + (b.0 - m.0) * u, m.1 + (b.1 - m.1) * u, m.2 + (b.2 - m.2) * u)
}
ctx.setLineCap(.round)
for pass in 0..<2 {
    for i in 0..<steps {
        let t0 = CGFloat(i) / CGFloat(steps), t1 = CGFloat(i + 1) / CGFloat(steps)
        let (r, g, b) = ringColor(t0)
        ctx.saveGState()
        if pass == 0 {
            ctx.setShadow(offset: .zero, blur: 46, color: c(r, g, b, 0.9))
            ctx.setStrokeColor(c(r, g, b, 0.55)); ctx.setLineWidth(30)
        } else {
            ctx.setStrokeColor(c(r, g, b, 1)); ctx.setLineWidth(22)
        }
        ctx.addArc(center: center, radius: ringR, startAngle: startA + sweep * t0, endAngle: startA + sweep * t1 + 0.004, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
// Hot white core along the ring.
ctx.saveGState()
ctx.setStrokeColor(c(1, 1, 1, 0.55)); ctx.setLineWidth(5)
ctx.addArc(center: center, radius: ringR, startAngle: startA + 0.02, endAngle: startA + sweep - 0.02, clockwise: false)
ctx.strokePath()
ctx.restoreGState()
// Playhead LED at the head of the arc.
let head = CGPoint(x: center.x + ringR * cos(startA + sweep), y: center.y + ringR * sin(startA + sweep))
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: c(1.0, 0.78, 0.45, 1))
ctx.addEllipse(in: CGRect(x: head.x - 21, y: head.y - 21, width: 42, height: 42)); ctx.setFillColor(c(1, 0.93, 0.80)); ctx.fillPath()
ctx.restoreGState()

// Centre label with three lyre strings (also reads as audio levels).
let labelR: CGFloat = 92
let lg = CGGradient(colorsSpace: cs, colors: [c(0.17, 0.18, 0.22), c(0.09, 0.095, 0.115)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: center.x - labelR, y: center.y - labelR, width: labelR * 2, height: labelR * 2)); ctx.clip()
ctx.drawLinearGradient(lg, start: CGPoint(x: 0, y: center.y + labelR), end: CGPoint(x: 0, y: center.y - labelR), options: [])
ctx.restoreGState()
ctx.addEllipse(in: CGRect(x: center.x - labelR + 1, y: center.y - labelR + 1, width: labelR * 2 - 2, height: labelR * 2 - 2))
ctx.setStrokeColor(c(1, 1, 1, 0.18)); ctx.setLineWidth(2); ctx.strokePath()
let strings: [(CGFloat, CGFloat, (CGFloat, CGFloat, CGFloat))] = [(-34, 70, (0.30, 0.68, 1.0)), (0, 104, (0.62, 0.50, 1.0)), (34, 70, (1.0, 0.72, 0.34))]
for (dx, h, col) in strings {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14, color: c(col.0, col.1, col.2, 0.95))
    ctx.setStrokeColor(c(min(1, col.0 + 0.25), min(1, col.1 + 0.2), min(1, col.2 + 0.1))); ctx.setLineWidth(9); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: center.x + dx, y: center.y - h / 2)); ctx.addLine(to: CGPoint(x: center.x + dx, y: center.y + h / 2)); ctx.strokePath()
    ctx.restoreGState()
}

let img = ctx.makeImage()!
try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
