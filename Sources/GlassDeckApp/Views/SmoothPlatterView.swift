import AppKit
import GlassDeckCore
import QuartzCore
import SwiftUI

/// Out-of-process WindowServer `CABasicAnimation` DJ turntable platter:
/// - Steady rotation runs on WindowServer's real-time Metal thread (never slows
///   or stalls during button holds, menus, or SwiftUI layout)
/// - Exact wrap-safe `CAMediaTiming` phase anchoring across play/pause/rate/scrub
/// - Static pre-pathed shadows (0.00 ms GPU shadow cost during rotation)
/// - 48 outer architectural bezel ticks + 60 strobe dots cached in a static bitmap
/// - Internal non-rotating 3D `CALayer` center hub + `CATextLayer` HUD updated
///   via a lightweight 10 Hz `.common`-mode Timer ONLY while playing (0% idle CPU)
@MainActor
public struct SmoothPlatterView: NSViewRepresentable {
    public var deck: DeckID
    public var telemetry: TelemetryStore?
    public var fallbackCurrentTime: Double
    public var fallbackDuration: Double
    public var artworkImage: NSImage?
    public var isPlaying: Bool
    public var playbackRate: Double
    public var accentColor: NSColor
    public var diameter: CGFloat
    public var onScrubDeltaSeconds: (Double) -> Void

    public init(
        deck: DeckID = .a,
        telemetry: TelemetryStore? = nil,
        fallbackCurrentTime: Double = 0,
        fallbackDuration: Double = 0,
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat = 206,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
        self.deck = deck
        self.telemetry = telemetry
        self.fallbackCurrentTime = fallbackCurrentTime
        self.fallbackDuration = fallbackDuration
        self.artworkImage = artworkImage
        self.isPlaying = isPlaying
        self.playbackRate = playbackRate
        self.accentColor = accentColor
        self.diameter = diameter
        self.onScrubDeltaSeconds = onScrubDeltaSeconds
    }

    public func makeNSView(context: Context) -> SmoothPlatterNSView {
        let view = SmoothPlatterNSView(diameter: diameter)
        view.configure(
            deck: deck,
            telemetry: telemetry,
            fallbackCurrentTime: fallbackCurrentTime,
            fallbackDuration: fallbackDuration,
            artworkImage: artworkImage,
            isPlaying: isPlaying,
            playbackRate: playbackRate,
            accentColor: accentColor,
            diameter: diameter,
            onScrubDeltaSeconds: onScrubDeltaSeconds
        )
        return view
    }

    public func updateNSView(_ nsView: SmoothPlatterNSView, context: Context) {
        nsView.configure(
            deck: deck,
            telemetry: telemetry,
            fallbackCurrentTime: fallbackCurrentTime,
            fallbackDuration: fallbackDuration,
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

    // Static housing, bezel ticks & shadow layers (explicit shadowPath = 0ms GPU cost)
    private let wellLayer = CALayer()
    private let strobeDotsLayer = CALayer()
    private let strobeRimRingLayer = CAShapeLayer()
    private let discShadowLayer = CALayer()

    // Rotating platter disc driven out-of-process by WindowServer CABasicAnimation
    private let discContainerLayer = CALayer()
    private let discTextureLayer = CALayer()

    // Stationary dual-cone studio sheen on top of spinning grooves
    private let specularSheenLayer = CAGradientLayer()
    private let sheenMaskLayer = CAShapeLayer()

    // Non-rotating 94pt 3D Center Hub + Progress Ring + CATextLayer HUD
    private let hubLayer = CALayer()
    private let hubSurfaceLayer = CALayer()
    private let progressTrackLayer = CAShapeLayer()
    private let progressRingLayer = CAShapeLayer()
    private let elapsedTextLayer = CATextLayer()
    private let remainingTextLayer = CATextLayer()

    // Lightweight 10 Hz Timer active ONLY while playing
    private var telemetryTimer: Timer?

    // CAMediaTiming wrap-safe phase anchor state
    private var anchorRootTime: CFTimeInterval = 0
    private var anchorOffset: CFTimeInterval = 0
    private var appliedSpeed: Double = 0

    private var deck: DeckID = .a
    private weak var telemetry: TelemetryStore?
    private var fallbackCurrentTime: Double = 0
    private var fallbackDuration: Double = 0

    private var isPlaying: Bool = false
    private var playbackRate: Double = 1.0
    private var isScrubbing: Bool = false
    private var lastDragAngleRad: Double? = nil

    private var lastDisplayedElapsedSec: Int = -1
    private var lastDisplayedRemainingSec: Int = -1
    private var lastProgressEnd: CGFloat = -1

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
        renderStrobeDots()
        renderDiscTexture()
        renderHubTexture()
        updateTextScale()
        ensureSpinAnimation()
        applyMotorSpeed(desiredMotorSpeed, force: true)
        refreshTimeHUD(force: true)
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
        fallbackCurrentTime: Double,
        fallbackDuration: Double,
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
        self.deck = deck
        self.telemetry = telemetry
        self.fallbackCurrentTime = fallbackCurrentTime
        self.fallbackDuration = fallbackDuration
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
            renderStrobeDots()
        }
        if diameterChanged || accentChanged || artworkChanged {
            renderDiscTexture()
        }
        if diameterChanged || accentChanged {
            renderHubTexture()
            updateAccentRingColors(energy: 0)
        } else if playingChanged {
            updateAccentRingColors(energy: 0)
        }

        if window != nil {
            ensureSpinAnimation()
            applyMotorSpeed(desiredMotorSpeed, force: false)
            updateTelemetryTimerState()
        }

        refreshTimeHUD(force: false)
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
        refreshTimeHUD(force: false)
        if isPlaying && !isScrubbing {
            applyMotorSpeed(effectivePlaybackRate, force: false)
        }
        if let meter = telemetry?.meter(for: deck) {
            let energy = Double(min(1, max(0, meter.lowEnergy * 0.5 + meter.midEnergy * 0.3 + meter.highEnergy * 0.2)))
            updateAccentRingColors(energy: energy)
        }
    }

    // MARK: - Layer Setup & Layout

    private func setupLayers() {
        guard let root = layer else { return }

        // 1. Deep carved 3D recessed housing well with explicit shadowPath
        wellLayer.backgroundColor = NSColor(calibratedWhite: 0.04, alpha: 0.80).cgColor
        wellLayer.borderWidth = 1.0
        wellLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor
        wellLayer.shadowColor = NSColor.black.cgColor
        wellLayer.shadowOpacity = 0.55
        wellLayer.shadowRadius = 10
        wellLayer.shadowOffset = CGSize(width: 0, height: -3)
        root.addSublayer(wellLayer)

        strobeDotsLayer.contentsGravity = .resizeAspect
        root.addSublayer(strobeDotsLayer)

        // Glowing LED strobe rim ring around outer housing
        strobeRimRingLayer.fillColor = nil
        strobeRimRingLayer.lineWidth = 1.3
        root.addSublayer(strobeRimRingLayer)

        // 2. Static non-rotating pre-pathed shadow behind the spinning disc (0.00ms during rotation)
        discShadowLayer.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        discShadowLayer.shadowColor = NSColor.black.cgColor
        discShadowLayer.shadowOpacity = 0.55
        discShadowLayer.shadowRadius = 9
        discShadowLayer.shadowOffset = CGSize(width: 0, height: -4)
        root.addSublayer(discShadowLayer)

        // 3. Rotating GPU platter disc container (ZERO shadow on this layer!)
        discContainerLayer.shadowOpacity = 0
        discContainerLayer.speed = 0
        discContainerLayer.beginTime = 0
        discContainerLayer.timeOffset = Self.revolutionDuration
        discContainerLayer.addSublayer(discTextureLayer)
        root.addSublayer(discContainerLayer)

        // 4. Stationary dual-cone studio specular reflection sheen on top of spinning grooves
        specularSheenLayer.type = .conic
        specularSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        specularSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        specularSheenLayer.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.16).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.01).cgColor,
            NSColor.white.withAlphaComponent(0.14).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        specularSheenLayer.locations = [0.0, 0.14, 0.29, 0.50, 0.64, 0.82]
        specularSheenLayer.mask = sheenMaskLayer
        root.addSublayer(specularSheenLayer)

        // 5. Non-rotating 94pt 3D Center Hub + Progress Ring + CATextLayer HUD
        hubLayer.shadowColor = NSColor.black.cgColor
        hubLayer.shadowOpacity = 0.55
        hubLayer.shadowRadius = 7
        hubLayer.shadowOffset = CGSize(width: 0, height: -2)
        hubLayer.addSublayer(hubSurfaceLayer)

        progressTrackLayer.fillColor = nil
        progressTrackLayer.strokeColor = NSColor.white.withAlphaComponent(0.12).cgColor
        progressTrackLayer.lineWidth = 2.4
        hubLayer.addSublayer(progressTrackLayer)

        progressRingLayer.fillColor = nil
        progressRingLayer.lineWidth = 2.4
        progressRingLayer.lineCap = .round
        progressRingLayer.strokeStart = 0
        progressRingLayer.strokeEnd = 0
        hubLayer.addSublayer(progressRingLayer)

        elapsedTextLayer.alignmentMode = .center
        elapsedTextLayer.foregroundColor = NSColor.white.cgColor
        elapsedTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold)
        elapsedTextLayer.fontSize = 20
        elapsedTextLayer.string = "00:00"
        hubLayer.addSublayer(elapsedTextLayer)

        remainingTextLayer.alignmentMode = .center
        remainingTextLayer.foregroundColor = NSColor.white.withAlphaComponent(0.68).cgColor
        remainingTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        remainingTextLayer.fontSize = 12
        remainingTextLayer.string = "-00:00"
        hubLayer.addSublayer(remainingTextLayer)

        root.addSublayer(hubLayer)

        updateTextScale()
        updateAccentRingColors(energy: 0)
        layoutPlatterLayers()
        ensureSpinAnimation()
    }

    private func updateTextScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        elapsedTextLayer.contentsScale = scale
        remainingTextLayer.contentsScale = scale
    }

    private func updateAccentRingColors(energy: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isScrubbing {
            strobeRimRingLayer.strokeColor = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.16, alpha: 0.88).cgColor
            strobeRimRingLayer.lineWidth = 2.0
        } else if isPlaying {
            let alpha = CGFloat(0.28 + min(1, max(0, energy)) * 0.42)
            strobeRimRingLayer.strokeColor = currentAccentColor.withAlphaComponent(alpha).cgColor
            strobeRimRingLayer.lineWidth = 1.4
        } else {
            strobeRimRingLayer.strokeColor = currentAccentColor.withAlphaComponent(0.16).cgColor
            strobeRimRingLayer.lineWidth = 1.0
        }
        progressRingLayer.strokeColor = currentAccentColor.withAlphaComponent(0.92).cgColor
        CATransaction.commit()
    }

    private func layoutPlatterLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let side = min(
            bounds.width > 0 ? bounds.width : currentDiameter,
            bounds.height > 0 ? bounds.height : currentDiameter
        )
        let center = CGPoint(
            x: (bounds.width > 0 ? bounds.width : currentDiameter) * 0.5,
            y: (bounds.height > 0 ? bounds.height : currentDiameter) * 0.5
        )
        let wellSize = side - 4
        let discSize = max(80, side - 22)
        let hubSize = min(94, discSize * 0.52)

        wellLayer.bounds = CGRect(x: 0, y: 0, width: wellSize, height: wellSize)
        wellLayer.position = center
        wellLayer.cornerRadius = wellSize * 0.5
        wellLayer.shadowPath = CGPath(ellipseIn: wellLayer.bounds, transform: nil)

        strobeDotsLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        strobeDotsLayer.position = center

        strobeRimRingLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        strobeRimRingLayer.position = center
        strobeRimRingLayer.path = CGPath(ellipseIn: strobeRimRingLayer.bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)

        discShadowLayer.bounds = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        discShadowLayer.position = center
        discShadowLayer.cornerRadius = discSize * 0.5
        discShadowLayer.shadowPath = CGPath(ellipseIn: discShadowLayer.bounds, transform: nil)

        discContainerLayer.bounds = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        discContainerLayer.position = center
        discTextureLayer.frame = discContainerLayer.bounds

        specularSheenLayer.bounds = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        specularSheenLayer.position = center
        sheenMaskLayer.path = CGPath(ellipseIn: specularSheenLayer.bounds, transform: nil)

        hubLayer.bounds = CGRect(x: 0, y: 0, width: hubSize, height: hubSize)
        hubLayer.position = center
        hubLayer.shadowPath = CGPath(ellipseIn: hubLayer.bounds, transform: nil)
        hubSurfaceLayer.frame = hubLayer.bounds

        let hubCenter = CGPoint(x: hubSize * 0.5, y: hubSize * 0.5)
        let ringRadius = hubSize * 0.5 - 2.2
        let arcPath = CGMutablePath()
        arcPath.addArc(
            center: hubCenter,
            radius: ringRadius,
            startAngle: .pi * 0.5,
            endAngle: .pi * 0.5 - 2.0 * .pi,
            clockwise: true
        )
        progressTrackLayer.frame = hubLayer.bounds
        progressTrackLayer.path = arcPath
        progressRingLayer.frame = hubLayer.bounds
        progressRingLayer.path = arcPath

        elapsedTextLayer.frame = CGRect(x: 4, y: hubSize * 0.5 - 2, width: hubSize - 8, height: 25)
        remainingTextLayer.frame = CGRect(x: 4, y: hubSize * 0.5 - 19, width: hubSize - 8, height: 16)

        CATransaction.commit()
    }

    // MARK: - High-DPI Cached Static Bitmaps

    private func renderStrobeDots() {
        let side = max(60, currentDiameter)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelSide = Int(ceil(side * scale))
        guard pixelSide > 0,
              let ctx = CGContext(
                  data: nil,
                  width: pixelSide,
                  height: pixelSide,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return }

        ctx.scaleBy(x: scale, y: scale)
        let cx = side * 0.5
        let cy = side * 0.5

        // 48 outer architectural bezel ticks (replaces SwiftUI PlatterBezelTelemetryHost)
        let tickOuter = side * 0.5 - 2.5
        let tickInner = tickOuter - 4.5
        let tickCount = 48
        for idx in 0..<tickCount {
            let theta = (Double(idx) / Double(tickCount)) * 2.0 * .pi - .pi * 0.5
            let isMajor = idx % 4 == 0
            let r0 = isMajor ? tickInner - 1.5 : tickInner
            let cosT = CGFloat(cos(theta))
            let sinT = CGFloat(sin(theta))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(isMajor ? 0.28 : 0.12).cgColor)
            ctx.setLineWidth(isMajor ? 1.0 : 0.6)
            ctx.move(to: CGPoint(x: cx + cosT * r0, y: cy + sinT * r0))
            ctx.addLine(to: CGPoint(x: cx + cosT * tickOuter, y: cy + sinT * tickOuter))
            ctx.strokePath()
        }

        // 60 precision turntable strobe dots inside the rim
        let dotRingRadius = side * 0.5 - 8.5
        for idx in 0..<60 {
            let theta = (Double(idx) / 60.0) * 2.0 * .pi
            let isMajor = idx % 5 == 0
            let dotRadius: CGFloat = isMajor ? 1.2 : 0.7
            let x = cx + CGFloat(cos(theta)) * dotRingRadius
            let y = cy + CGFloat(sin(theta)) * dotRingRadius
            ctx.setFillColor(NSColor.white.withAlphaComponent(isMajor ? 0.42 : 0.16).cgColor)
            ctx.fillEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strobeDotsLayer.contentsScale = scale
        strobeDotsLayer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    private func renderHubTexture() {
        let discSize = max(80, currentDiameter - 22)
        let hubSize = min(94, discSize * 0.52)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelSide = Int(ceil(hubSize * scale))
        guard pixelSide > 0,
              let ctx = CGContext(
                  data: nil,
                  width: pixelSide,
                  height: pixelSide,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return }

        ctx.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: 0, y: 0, width: hubSize, height: hubSize)
        let center = CGPoint(x: hubSize * 0.5, y: hubSize * 0.5)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()

        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 0.96).cgColor,
                NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.08, alpha: 0.98).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: center.x - hubSize * 0.14, y: center.y + hubSize * 0.18),
                startRadius: 2,
                endCenter: center,
                endRadius: hubSize * 0.55,
                options: [.drawsAfterEndLocation]
            )
        }

        if let sheen = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.white.withAlphaComponent(0.16).cgColor,
                NSColor.white.withAlphaComponent(0.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                sheen,
                start: CGPoint(x: center.x, y: hubSize),
                end: CGPoint(x: center.x, y: hubSize * 0.45),
                options: []
            )
        }

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))

        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: rect.insetBy(dx: 4.5, dy: 4.5))

        ctx.restoreGState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hubSurfaceLayer.contentsScale = scale
        hubSurfaceLayer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    private func renderDiscTexture() {
        let discSize = max(80, currentDiameter - 22)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelSide = Int(ceil(discSize * scale))
        guard pixelSide > 0,
              let ctx = CGContext(
                  data: nil,
                  width: pixelSide,
                  height: pixelSide,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return }

        ctx.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        let center = CGPoint(x: discSize * 0.5, y: discSize * 0.5)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()

        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(calibratedWhite: 0.16, alpha: 0.98).cgColor,
                NSColor(calibratedWhite: 0.08, alpha: 0.99).cgColor,
                NSColor(calibratedWhite: 0.04, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 0.65, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: discSize * 0.10,
                endCenter: center,
                endRadius: discSize * 0.5,
                options: [.drawsAfterEndLocation]
            )
        }

        let artSize = currentDiameter * 0.69
        let artRect = CGRect(
            x: center.x - artSize * 0.5,
            y: center.y - artSize * 0.5,
            width: artSize,
            height: artSize
        )
        ctx.saveGState()
        ctx.addEllipse(in: artRect)
        ctx.clip()

        if let artwork = currentArtworkRef,
           let cgArt = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let imgW = CGFloat(cgArt.width)
            let imgH = CGFloat(cgArt.height)
            if imgW > 0, imgH > 0 {
                let scaleFactor = max(artRect.width / imgW, artRect.height / imgH)
                let drawW = imgW * scaleFactor
                let drawH = imgH * scaleFactor
                let drawRect = CGRect(
                    x: artRect.midX - drawW * 0.5,
                    y: artRect.midY - drawH * 0.5,
                    width: drawW,
                    height: drawH
                )
                ctx.setAlpha(0.88)
                ctx.draw(cgArt, in: drawRect)
                ctx.setAlpha(1.0)
            }
        } else {
            ctx.setFillColor(NSColor(calibratedWhite: 0.11, alpha: 0.94).cgColor)
            ctx.fill(artRect)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: artRect.insetBy(dx: 12, dy: 12))
        }
        ctx.restoreGState()

        // 24 ultra-fine harmonic vinyl micro-grooves
        let grooveCount = 24
        let minInset: CGFloat = 3.0
        let maxInset: CGFloat = discSize * 0.24
        for idx in 0..<grooveCount {
            let t = CGFloat(idx) / CGFloat(max(1, grooveCount - 1))
            let inset = minInset + t * (maxInset - minInset)
            let isHarmonic = idx % 6 == 0
            let alpha: CGFloat = isHarmonic ? 0.18 : (idx % 2 == 0 ? 0.08 : 0.04)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(isHarmonic ? 0.75 : 0.45)
            ctx.strokeEllipse(in: rect.insetBy(dx: inset, dy: inset))
        }

        // Specular outer rim bevel
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.26).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))
        ctx.setStrokeColor(currentAccentColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: rect.insetBy(dx: 1.8, dy: 1.8))

        // Razor-sharp luminous 12 o'clock turntable needle marker
        let markerW: CGFloat = 4.5
        let markerH: CGFloat = 17.0
        let markerRect = CGRect(
            x: center.x - markerW * 0.5,
            y: discSize - markerH - 2.5,
            width: markerW,
            height: markerH
        )
        let markerPath = CGPath(roundedRect: markerRect, cornerWidth: markerW * 0.5, cornerHeight: markerW * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 4.0, color: currentAccentColor.withAlphaComponent(0.9).cgColor)
        ctx.addPath(markerPath)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(markerPath)
        ctx.setStrokeColor(currentAccentColor.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokePath()

        ctx.restoreGState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discTextureLayer.contentsScale = scale
        discTextureLayer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    // MARK: - Live CATextLayer HUD (1Hz integer-second updates + smooth progress arc)

    private func refreshTimeHUD(force: Bool) {
        let currentTime: Double
        let duration: Double
        if let telemetry {
            let live = telemetry.playhead(for: deck)
            currentTime = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : fallbackCurrentTime
            duration = live.duration > 0 ? live.duration : fallbackDuration
        } else {
            currentTime = fallbackCurrentTime
            duration = fallbackDuration
        }

        let safeElapsed = currentTime.isFinite && currentTime >= 0 ? currentTime : 0
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0
        let safeRemaining = max(0, safeDuration - safeElapsed)

        let elapsedSec = Int(safeElapsed)
        let remainingSec = Int(safeRemaining)
        let progress: CGFloat = safeDuration > 0 ? CGFloat(min(1, max(0, safeElapsed / safeDuration))) : 0

        let textChanged = force || elapsedSec != lastDisplayedElapsedSec || remainingSec != lastDisplayedRemainingSec
        let progressChanged = force || abs(progress - lastProgressEnd) > 0.001

        guard textChanged || progressChanged else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if textChanged {
            lastDisplayedElapsedSec = elapsedSec
            lastDisplayedRemainingSec = remainingSec
            elapsedTextLayer.string = Self.formatTime(elapsedSec)
            remainingTextLayer.string = "-\(Self.formatTime(remainingSec))"
        }
        if progressChanged {
            lastProgressEnd = progress
            progressRingLayer.strokeEnd = progress
        }
        CATransaction.commit()
    }

    private static func formatTime(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    // MARK: - Zero-Latency AppKit Scratching / Nudging

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        isScrubbing = true
        lastDragAngleRad = atan2(Double(pt.y - center.y), Double(pt.x - center.x))
        applyMotorSpeed(0, force: true)
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()
        updateAccentRingColors(energy: 0)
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
        if dist > 18.0, let prev = lastDragAngleRad {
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
            refreshTimeHUD(force: false)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        isScrubbing = false
        lastDragAngleRad = nil
        applyMotorSpeed(desiredMotorSpeed, force: true)
        window?.invalidateCursorRects(for: self)
        NSCursor.openHand.set()
        updateAccentRingColors(energy: 0)
    }
}
