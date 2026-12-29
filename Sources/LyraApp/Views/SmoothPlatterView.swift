import AppKit
import LyraCore
import QuartzCore
import SwiftUI

/// The deck's platter: the song's picture on a small spinning record. Drag it to move through the song.
/// - The rotation is a `CABasicAnimation` on the render server: it never slows during button holds, menus or layout.
/// - Its phase is anchored through play, pause, a new tempo and a drag, so the record never jumps.
/// - The picture, the well and the rim are bitmaps and fixed shapes, drawn once. A 10 Hz timer follows the tempo and the
///   level (the rim's line), only while the deck plays.
@MainActor
public struct SmoothPlatterView: NSViewRepresentable {
    public var deck: DeckID
    public var telemetry: TelemetryStore?
    public var artworkImage: NSImage?
    public var isPlaying: Bool
    public var playbackRate: Double
    public var accentColor: NSColor
    public var diameter: CGFloat
    public var onScrubDeltaSeconds: (Double) -> Void

    public init(
        deck: DeckID = .a,
        telemetry: TelemetryStore? = nil,
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
        self.deck = deck
        self.telemetry = telemetry
        self.artworkImage = artworkImage
        self.isPlaying = isPlaying
        self.playbackRate = playbackRate
        self.accentColor = accentColor
        self.diameter = diameter
        self.onScrubDeltaSeconds = onScrubDeltaSeconds
    }

    public func makeNSView(context: Context) -> SmoothPlatterNSView {
        let view = SmoothPlatterNSView(diameter: diameter)
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ nsView: SmoothPlatterNSView, context: Context) {
        nsView.configure(
            deck: deck,
            telemetry: telemetry,
            artworkImage: artworkImage,
            isPlaying: isPlaying,
            playbackRate: playbackRate,
            accentColor: accentColor,
            diameter: diameter,
            onScrubDeltaSeconds: onScrubDeltaSeconds
        )
    }
}

@MainActor
public final class SmoothPlatterNSView: NSView {
    private static let revolutionDuration: CFTimeInterval = 1.8 // 33.333 RPM = 200 deg/s
    private static let spinAnimationKey = "platterSpin"

    // The well, its rim line and the record's shadow (fixed shapes: no cost while it spins)
    private let wellLayer = CALayer()
    private let rimLayer = CAShapeLayer()
    private let discShadowLayer = CALayer()

    // Rotating platter disc driven out-of-process by WindowServer CABasicAnimation
    private let discContainerLayer = CALayer()
    private let discTextureLayer = CALayer()

    // The light on the record stays put while the record turns
    private let specularSheenLayer = CAGradientLayer()
    private let sheenMaskLayer = CAShapeLayer()

    // Lightweight 10 Hz Timer active ONLY while playing
    private var telemetryTimer: Timer?

    // CAMediaTiming wrap-safe phase anchor state
    private var anchorRootTime: CFTimeInterval = 0
    private var anchorOffset: CFTimeInterval = 0
    private var appliedSpeed: Double = 0

    private var deck: DeckID = .a
    private weak var telemetry: TelemetryStore?
    private var isPlaying: Bool = false
    private var playbackRate: Double = 1.0
    private var isScrubbing: Bool = false
    private var lastDragAngleRad: Double? = nil

    private var currentDiameter: CGFloat
    private var currentAccentColor: NSColor = .systemBlue
    private var currentArtworkRef: NSImage?
    private var onScrubDeltaSeconds: ((Double) -> Void)?

    public init(diameter: CGFloat) {
        self.currentDiameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: currentDiameter, height: currentDiameter)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopTelemetryTimer()
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        renderDiscTexture()
        ensureSpinAnimation()
        applyMotorSpeed(desiredMotorSpeed, force: true)
        updateTelemetryTimerState()
    }

    public override func layout() {
        super.layout()
        layoutPlatterLayers()
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: isScrubbing ? .closedHand : .openHand)
    }

    func configure(
        deck: DeckID,
        telemetry: TelemetryStore?,
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
        self.deck = deck
        self.telemetry = telemetry
        self.onScrubDeltaSeconds = onScrubDeltaSeconds
        self.playbackRate = playbackRate

        let diameterChanged = abs(self.currentDiameter - diameter) > 0.5
        let accentChanged = self.currentAccentColor != accentColor
        let artworkChanged = self.currentArtworkRef !== artworkImage
        let playingChanged = self.isPlaying != isPlaying

        self.currentDiameter = diameter
        self.currentAccentColor = accentColor
        self.currentArtworkRef = artworkImage
        self.isPlaying = isPlaying

        if diameterChanged {
            invalidateIntrinsicContentSize()
            layoutPlatterLayers()
        }
        if diameterChanged || accentChanged || artworkChanged {
            renderDiscTexture()
        }
        if diameterChanged || accentChanged || playingChanged {
            updateRimColor(energy: 0)
        }

        if window != nil {
            ensureSpinAnimation()
            applyMotorSpeed(desiredMotorSpeed, force: false)
            updateTelemetryTimerState()
        }
    }

    // MARK: - Out-of-Process CABasicAnimation Motor Control

    private var effectivePlaybackRate: Double {
        let rate = telemetry?.playbackRate(for: deck) ?? playbackRate
        return max(0, rate.isFinite ? rate : playbackRate)
    }

    private var desiredMotorSpeed: Double {
        (isPlaying && !isScrubbing) ? effectivePlaybackRate : 0.0
    }

    private static func positiveMod(_ value: Double, _ period: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: period)
        return r < 0 ? r + period : r
    }

    private func currentRootTime() -> CFTimeInterval {
        discContainerLayer.superlayer?.convertTime(CACurrentMediaTime(), from: nil) ?? CACurrentMediaTime()
    }

    private func ensureSpinAnimation() {
        guard discContainerLayer.animation(forKey: Self.spinAnimationKey) == nil else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0.0
        anim.toValue = -2.0 * Double.pi
        anim.duration = Self.revolutionDuration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.beginTime = 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discContainerLayer.add(anim, forKey: Self.spinAnimationKey)
        CATransaction.commit()

        applyMotorSpeed(desiredMotorSpeed, force: true)
    }

    private func applyMotorSpeed(_ requestedSpeed: Double, force: Bool = false) {
        if discContainerLayer.animation(forKey: Self.spinAnimationKey) == nil {
            let anim = CABasicAnimation(keyPath: "transform.rotation.z")
            anim.fromValue = 0.0
            anim.toValue = -2.0 * Double.pi
            anim.duration = Self.revolutionDuration
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
            anim.beginTime = 0
            discContainerLayer.add(anim, forKey: Self.spinAnimationKey)
        }

        let newSpeed = requestedSpeed > 0.0001 ? requestedSpeed : 0.0
        if !force && abs(newSpeed - appliedSpeed) <= 0.0002 {
            return
        }

        let rootNow = currentRootTime()
        let elapsed = appliedSpeed > 0.0001 ? max(0, rootNow - anchorRootTime) * appliedSpeed : 0.0
        let offsetNow = Self.positiveMod(anchorOffset + elapsed, Self.revolutionDuration)

        anchorOffset = offsetNow
        anchorRootTime = rootNow
        appliedSpeed = newSpeed

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if newSpeed <= 0.0001 {
            discContainerLayer.speed = 0
            discContainerLayer.beginTime = 0
            discContainerLayer.timeOffset = offsetNow + Self.revolutionDuration
        } else {
            discContainerLayer.timeOffset = offsetNow + Self.revolutionDuration
            discContainerLayer.beginTime = rootNow
            discContainerLayer.speed = Float(newSpeed)
        }
        CATransaction.commit()
    }

    // MARK: - Lightweight 10Hz Telemetry Timer (Active ONLY While Playing)

    private func updateTelemetryTimerState() {
        if isPlaying && window != nil {
            if telemetryTimer == nil {
                let timer = Timer(timeInterval: 0.10, target: self, selector: #selector(onTelemetryTimer), userInfo: nil, repeats: true)
                RunLoop.main.add(timer, forMode: .common)
                telemetryTimer = timer
            }
        } else {
            stopTelemetryTimer()
        }
    }

    private func stopTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    @objc private func onTelemetryTimer() {
        if isPlaying && !isScrubbing {
            applyMotorSpeed(effectivePlaybackRate, force: false)
        }
        if let meter = telemetry?.meter(for: deck) {
            let energy = Double(min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2)))
            updateRimColor(energy: energy)
        }
    }

    // MARK: - Layers

    private func setupLayers() {
        guard let root = layer else { return }

        wellLayer.backgroundColor = NSColor(calibratedWhite: 0.04, alpha: 0.85).cgColor
        wellLayer.shadowColor = NSColor.black.cgColor
        wellLayer.shadowOpacity = 0.5
        wellLayer.shadowRadius = 5
        wellLayer.shadowOffset = CGSize(width: 0, height: -2)
        root.addSublayer(wellLayer)

        // The rim: a crisp line in the deck's colour, no glow.
        rimLayer.fillColor = nil
        root.addSublayer(rimLayer)

        discShadowLayer.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        discShadowLayer.shadowColor = NSColor.black.cgColor
        discShadowLayer.shadowOpacity = 0.55
        discShadowLayer.shadowRadius = 4
        discShadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        root.addSublayer(discShadowLayer)

        // The spinning layer carries no shadow of its own.
        discContainerLayer.shadowOpacity = 0
        discContainerLayer.speed = 0
        discContainerLayer.beginTime = 0
        discContainerLayer.timeOffset = Self.revolutionDuration
        discContainerLayer.addSublayer(discTextureLayer)
        root.addSublayer(discContainerLayer)

        specularSheenLayer.type = .conic
        specularSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        specularSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        specularSheenLayer.colors = [0.0, 0.12, 0.0, 0.01, 0.10, 0.0].map { NSColor.white.withAlphaComponent($0).cgColor }
        specularSheenLayer.locations = [0.0, 0.14, 0.29, 0.50, 0.64, 0.82]
        specularSheenLayer.mask = sheenMaskLayer
        root.addSublayer(specularSheenLayer)

        updateRimColor(energy: 0)
        layoutPlatterLayers()
        ensureSpinAnimation()
    }

    private func updateRimColor(energy: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isScrubbing {
            rimLayer.strokeColor = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.16, alpha: 0.9).cgColor
        } else if isPlaying {
            rimLayer.strokeColor = currentAccentColor.withAlphaComponent(CGFloat(0.5 + min(1, max(0, energy)) * 0.45)).cgColor
        } else {
            rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.14).cgColor
        }
        CATransaction.commit()
    }

    /// The record's diameter inside the well.
    private static func discSize(side: CGFloat) -> CGFloat { max(24, side - 8) }

    private func layoutPlatterLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let width = bounds.width > 0 ? bounds.width : currentDiameter
        let height = bounds.height > 0 ? bounds.height : currentDiameter
        let side = min(width, height)
        let center = CGPoint(x: width * 0.5, y: height * 0.5)
        let disc = Self.discSize(side: side)

        wellLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        wellLayer.position = center
        wellLayer.cornerRadius = side * 0.5
        wellLayer.shadowPath = CGPath(ellipseIn: wellLayer.bounds, transform: nil)

        rimLayer.bounds = wellLayer.bounds
        rimLayer.position = center
        rimLayer.lineWidth = 1.5
        rimLayer.path = CGPath(ellipseIn: rimLayer.bounds.insetBy(dx: 1, dy: 1), transform: nil)

        discShadowLayer.bounds = CGRect(x: 0, y: 0, width: disc, height: disc)
        discShadowLayer.position = center
        discShadowLayer.cornerRadius = disc * 0.5
        discShadowLayer.shadowPath = CGPath(ellipseIn: discShadowLayer.bounds, transform: nil)

        discContainerLayer.bounds = discShadowLayer.bounds
        discContainerLayer.position = center
        discTextureLayer.frame = discContainerLayer.bounds

        specularSheenLayer.bounds = discShadowLayer.bounds
        specularSheenLayer.position = center
        sheenMaskLayer.path = CGPath(ellipseIn: specularSheenLayer.bounds, transform: nil)
    }

    // MARK: - The record

    /// Draws the record once: the song's picture over the whole disc, or plain vinyl with a label in the deck's colour.
    private func renderDiscTexture() {
        let size = Self.discSize(side: currentDiameter)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixels = Int(ceil(size * scale))
        guard pixels > 0,
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let center = CGPoint(x: size * 0.5, y: size * 0.5)

        func circle(_ radius: CGFloat) -> CGRect {
            CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
        func ring(_ radius: CGFloat, white: CGFloat, alpha: CGFloat, width: CGFloat) {
            ctx.setStrokeColor(NSColor(calibratedWhite: white, alpha: alpha).cgColor)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: circle(radius))
        }

        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        ctx.setFillColor(NSColor(calibratedWhite: 0.075, alpha: 1).cgColor)
        ctx.fill(rect)

        let picture = currentArtworkRef?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if let picture, picture.width > 0, picture.height > 0 {
            let fill = max(size / CGFloat(picture.width), size / CGFloat(picture.height))
            let drawn = CGSize(width: CGFloat(picture.width) * fill, height: CGFloat(picture.height) * fill)
            ctx.draw(picture, in: CGRect(x: center.x - drawn.width * 0.5, y: center.y - drawn.height * 0.5,
                                         width: drawn.width, height: drawn.height))
            // Two fine grooves near the edge: a picture record.
            ring(size * 0.5 - 4, white: 0, alpha: 0.28, width: 0.75)
            ring(size * 0.5 - 7, white: 1, alpha: 0.10, width: 0.5)
        } else {
            for step in 0..<9 {
                ring(size * (0.47 - CGFloat(step) * 0.028), white: 1, alpha: step % 3 == 0 ? 0.13 : 0.06, width: 0.5)
            }
            ctx.setFillColor(currentAccentColor.withAlphaComponent(0.34).cgColor)
            ctx.fillEllipse(in: circle(size * 0.19))
        }

        // The spindle.
        ctx.setFillColor(NSColor(calibratedWhite: 0.05, alpha: 1).cgColor)
        ctx.fillEllipse(in: circle(size * 0.045))
        ring(size * 0.045, white: 1, alpha: 0.35, width: 0.75)
        // The edge catches the light.
        ring(size * 0.5 - 0.75, white: 1, alpha: 0.24, width: 1)

        // The marker at the top shows the turning. A crisp mark, no glow.
        let marker = CGPath(roundedRect: CGRect(x: center.x - 1.5, y: size - 11, width: 3, height: 9),
                            cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        ctx.addPath(marker)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.addPath(marker)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.6)
        ctx.strokePath()
        ctx.restoreGState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discTextureLayer.contentsScale = scale
        discTextureLayer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    // MARK: - Dragging the record

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        isScrubbing = true
        lastDragAngleRad = atan2(Double(pt.y - center.y), Double(pt.x - center.x))
        applyMotorSpeed(0, force: true)
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()
        updateRimColor(energy: 0)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isScrubbing else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let dx = Double(pt.x - center.x)
        let dy = Double(pt.y - center.y)
        let dist = hypot(dx, dy)
        let currentRad = atan2(dy, dx)

        let clockwiseRad: Double
        // Near the spindle the angle jumps about: a sideways drag counts there.
        if dist > 8.0, let prev = lastDragAngleRad {
            var delta = -(currentRad - prev)
            if delta > .pi { delta -= 2 * .pi }
            if delta < -.pi { delta += 2 * .pi }
            clockwiseRad = delta
        } else {
            clockwiseRad = Double(event.deltaX) * 0.02
        }

        lastDragAngleRad = currentRad
        anchorOffset = Self.positiveMod(
            anchorOffset + (clockwiseRad / (2.0 * .pi)) * Self.revolutionDuration,
            Self.revolutionDuration
        )
        anchorRootTime = currentRootTime()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discContainerLayer.timeOffset = anchorOffset + Self.revolutionDuration
        CATransaction.commit()

        let deltaSeconds = (clockwiseRad / (2.0 * .pi)) * 12.0
        if abs(deltaSeconds) > 0.0001 {
            onScrubDeltaSeconds?(deltaSeconds)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        isScrubbing = false
        lastDragAngleRad = nil
        applyMotorSpeed(desiredMotorSpeed, force: true)
        window?.invalidateCursorRects(for: self)
        NSCursor.openHand.set()
        updateRimColor(energy: 0)
    }
}
