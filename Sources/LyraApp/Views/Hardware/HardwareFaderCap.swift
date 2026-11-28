import AppKit
import QuartzCore
import LyraCore

// Overhaul ownership: E5 (hardware feel, plan C5). The fader cap shared by the channel faders, the crossfader,
// the master level fader and the tempo fader, built from CALayers after Mixxx's LateNight skin:
//   three contact shadows (15 %, 50 %, 80 %, each a little tighter and lower),
//   a two-triangle chamfer (top-left edge #444444, bottom-right edge #1a1a1a),
//   an inset face #262626 one chamfer inside,
//   grip lines (a dark groove with a one-pixel lit lip),
//   a two-tone indicator line (dark channel with the amber line in it),
//   and, on the crossfader, one half of the face darkened so the cap reads as a cylinder.
// Every layer is static and the whole cap is rasterized once per size and scale; only this layer's position
// moves, so dragging costs no drawing. LIGHT RULE: there is no glow, halo or wash anywhere on the cap.

final class HardwareFaderCapLayer: CALayer {

    enum Grip {
        /// No grooves.
        case none
        /// Grooves run across a cap that travels vertically (the channel fader).
        case acrossVerticalTravel
        /// Grooves run across a cap that travels horizontally (crossfader, tempo, master level).
        case acrossHorizontalTravel
    }

    struct Style: Equatable {
        var isHorizontalTravel: Bool
        var grip: Grip
        var gripPerSide: Int
        /// Darken one half of the face (the crossfader's cylinder look).
        var halfDarkened: Bool
        var indicator: NSColor
    }

    // Mixxx LateNight colours.
    private static let edgeLight = NSColor(srgbRed: 0x44 / 255.0, green: 0x44 / 255.0, blue: 0x44 / 255.0, alpha: 1)
    private static let edgeDark = NSColor(srgbRed: 0x1a / 255.0, green: 0x1a / 255.0, blue: 0x1a / 255.0, alpha: 1)
    private static let faceColor = NSColor(srgbRed: 0x26 / 255.0, green: 0x26 / 255.0, blue: 0x26 / 255.0, alpha: 1)

    private let shadowLayers: [CALayer] = FaderCapGeometry.contactShadows.map { _ in CALayer() }
    private let bodyLayer = CALayer()
    private let lightTriangle = CAShapeLayer()
    private let darkTriangle = CAShapeLayer()
    private let faceLayer = CAGradientLayer()
    private let halfShadeLayer = CALayer()
    private let gripDarkLayer = CAShapeLayer()
    private let gripLitLayer = CAShapeLayer()
    private let indicatorChannelLayer = CALayer()
    private let indicatorLayer = CALayer()

    private var lastKey = ""

    override init() {
        super.init()
        build()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        masksToBounds = false
        for shadow in shadowLayers { addSublayer(shadow) }

        bodyLayer.masksToBounds = true
        bodyLayer.borderColor = NSColor.black.withAlphaComponent(0.55).cgColor
        bodyLayer.borderWidth = 0.5
        lightTriangle.fillColor = Self.edgeLight.cgColor
        darkTriangle.fillColor = Self.edgeDark.cgColor
        bodyLayer.addSublayer(darkTriangle)
        bodyLayer.addSublayer(lightTriangle)
        addSublayer(bodyLayer)

        faceLayer.masksToBounds = true
        faceLayer.startPoint = CGPoint(x: 0.5, y: 1)
        faceLayer.endPoint = CGPoint(x: 0.5, y: 0)
        faceLayer.colors = [
            Self.faceColor.blended(withFraction: 0.07, of: .white)?.cgColor ?? Self.faceColor.cgColor,
            Self.faceColor.cgColor
        ]
        halfShadeLayer.backgroundColor = NSColor.black.withAlphaComponent(0.26).cgColor
        faceLayer.addSublayer(halfShadeLayer)
        addSublayer(faceLayer)

        gripDarkLayer.fillColor = nil
        gripDarkLayer.strokeColor = NSColor.black.withAlphaComponent(0.72).cgColor
        gripLitLayer.fillColor = nil
        gripLitLayer.strokeColor = NSColor.white.withAlphaComponent(0.11).cgColor
        faceLayer.addSublayer(gripLitLayer)
        faceLayer.addSublayer(gripDarkLayer)

        indicatorChannelLayer.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        faceLayer.addSublayer(indicatorChannelLayer)
        faceLayer.addSublayer(indicatorLayer)

        // The cap never redraws: it is composited from this cached bitmap while it moves.
        shouldRasterize = true
    }

    /// Builds (or rebuilds) the cap's layers. Cheap when nothing changed. Sets the layer's size; the owner sets
    /// `position` (the cap's centre) to move it.
    func configure(size: CGSize, style: Style, scale: CGFloat) {
        let key = "\(Int(size.width * 100))x\(Int(size.height * 100))|\(style.isHorizontalTravel)|\(style.grip)|\(style.gripPerSide)|\(style.halfDarkened)|\(style.indicator.hashValue)|\(Int(scale * 10))"
        guard key != lastKey, size.width > 2, size.height > 2 else { return }
        lastKey = key

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        rasterizationScale = scale
        contentsScale = scale
        for sub in sublayers ?? [] { sub.contentsScale = scale }
        bounds = CGRect(origin: .zero, size: size)

        let g = FaderCapGeometry(width: Double(size.width), height: Double(size.height), isHorizontalTravel: style.isHorizontalTravel)
        let w = size.width, h = size.height
        let radius = CGFloat(g.cornerRadius)
        let full = CGRect(origin: .zero, size: size)

        // Three contact shadows. Layer space is y-up, so "below the cap" is negative y.
        for (layer, spec) in zip(shadowLayers, FaderCapGeometry.contactShadows) {
            let spread = CGFloat(spec.spread)
            layer.frame = full.insetBy(dx: -spread, dy: -spread).offsetBy(dx: 0, dy: -CGFloat(spec.drop))
            layer.cornerRadius = radius + spread
            layer.backgroundColor = NSColor.black.withAlphaComponent(spec.opacity).cgColor
        }

        // Chamfer: two triangles split along the bottom-left to top-right diagonal, clipped to the body.
        bodyLayer.frame = full
        bodyLayer.cornerRadius = radius
        let light = CGMutablePath()
        light.move(to: CGPoint(x: 0, y: 0)); light.addLine(to: CGPoint(x: 0, y: h)); light.addLine(to: CGPoint(x: w, y: h)); light.closeSubpath()
        let dark = CGMutablePath()
        dark.move(to: CGPoint(x: 0, y: 0)); dark.addLine(to: CGPoint(x: w, y: 0)); dark.addLine(to: CGPoint(x: w, y: h)); dark.closeSubpath()
        for layer in [lightTriangle, darkTriangle] { layer.frame = full }
        lightTriangle.path = light
        darkTriangle.path = dark

        // Inset face.
        let inset = CGFloat(g.faceInset)
        let faceRect = full.insetBy(dx: inset, dy: inset)
        faceLayer.frame = faceRect
        faceLayer.cornerRadius = max(0, radius - inset * 0.6)
        let faceSize = faceRect.size

        // Cylinder look on the crossfader: the half away from the light is darker.
        halfShadeLayer.isHidden = !style.halfDarkened
        if style.isHorizontalTravel {
            halfShadeLayer.frame = CGRect(x: faceSize.width * 0.5, y: 0, width: faceSize.width * 0.5, height: faceSize.height)
        } else {
            halfShadeLayer.frame = CGRect(x: 0, y: 0, width: faceSize.width, height: faceSize.height * 0.5)
        }

        // Grip lines and their lit lips, one device pixel thick.
        let px = 1 / scale
        gripDarkLayer.frame = CGRect(origin: .zero, size: faceSize)
        gripLitLayer.frame = CGRect(origin: .zero, size: faceSize)
        gripDarkLayer.lineWidth = px
        gripLitLayer.lineWidth = px
        let darkPath = CGMutablePath(), litPath = CGMutablePath()
        if style.grip != .none {
            let centre = CGPoint(x: faceSize.width * 0.5, y: faceSize.height * 0.5)
            let length = CGFloat(g.gripLength)
            for offset in g.gripOffsets(perSide: style.gripPerSide) {
                let d = CGFloat(offset)
                if style.isHorizontalTravel {
                    // Vertical grooves; the lit lip is on the side that faces the light (right of each groove).
                    let x = snap(centre.x + d, scale: scale)
                    darkPath.move(to: CGPoint(x: x, y: centre.y - length * 0.5)); darkPath.addLine(to: CGPoint(x: x, y: centre.y + length * 0.5))
                    litPath.move(to: CGPoint(x: x + px, y: centre.y - length * 0.5)); litPath.addLine(to: CGPoint(x: x + px, y: centre.y + length * 0.5))
                } else {
                    // Horizontal grooves; the lit lip is under each groove.
                    let y = snap(centre.y + d, scale: scale)
                    darkPath.move(to: CGPoint(x: centre.x - length * 0.5, y: y)); darkPath.addLine(to: CGPoint(x: centre.x + length * 0.5, y: y))
                    litPath.move(to: CGPoint(x: centre.x - length * 0.5, y: y - px)); litPath.addLine(to: CGPoint(x: centre.x + length * 0.5, y: y - px))
                }
            }
        }
        gripDarkLayer.path = darkPath
        gripLitLayer.path = litPath

        // Two-tone indicator: a dark channel with the amber line in it.
        let indicatorLength = CGFloat(g.indicatorLength)
        let channelThickness: CGFloat = 4, lineThickness: CGFloat = 2
        indicatorLayer.backgroundColor = style.indicator.cgColor
        if style.isHorizontalTravel {
            indicatorChannelLayer.frame = CGRect(x: (faceSize.width - channelThickness) * 0.5, y: (faceSize.height - indicatorLength) * 0.5, width: channelThickness, height: indicatorLength)
            indicatorLayer.frame = CGRect(x: (faceSize.width - lineThickness) * 0.5, y: (faceSize.height - indicatorLength) * 0.5 + 1, width: lineThickness, height: max(0, indicatorLength - 2))
        } else {
            indicatorChannelLayer.frame = CGRect(x: (faceSize.width - indicatorLength) * 0.5, y: (faceSize.height - channelThickness) * 0.5, width: indicatorLength, height: channelThickness)
            indicatorLayer.frame = CGRect(x: (faceSize.width - indicatorLength) * 0.5 + 1, y: (faceSize.height - lineThickness) * 0.5, width: max(0, indicatorLength - 2), height: lineThickness)
        }
        indicatorChannelLayer.cornerRadius = 1
        indicatorLayer.cornerRadius = 0.5
    }

    private func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale + 0.5 / scale
    }
}

extension HardwareFaderCapLayer.Style {
    static let amber = NSColor(srgbRed: 1.0, green: 0.56, blue: 0.12, alpha: 1.0)

    /// Channel fader: a wide cap travelling up and down with grooves across it.
    static let channel = HardwareFaderCapLayer.Style(isHorizontalTravel: false, grip: .acrossVerticalTravel, gripPerSide: 3, halfDarkened: false, indicator: amber)
    /// Crossfader: portrait cap with one half darkened.
    static let crossfader = HardwareFaderCapLayer.Style(isHorizontalTravel: true, grip: .acrossHorizontalTravel, gripPerSide: 2, halfDarkened: true, indicator: amber)
    /// Master level fader: portrait cap, grooved, no darkened half.
    static let level = HardwareFaderCapLayer.Style(isHorizontalTravel: true, grip: .acrossHorizontalTravel, gripPerSide: 2, halfDarkened: false, indicator: amber)
    /// The small tempo-fader thumb: one groove each side.
    static let tempo = HardwareFaderCapLayer.Style(isHorizontalTravel: true, grip: .acrossHorizontalTravel, gripPerSide: 1, halfDarkened: false, indicator: amber)
}
