import AppKit
import QuartzCore
import SwiftUI

/// Hardware-VSync 120Hz GPU `CALayer` DJ turntable platter with direct-drive
/// inertia, stationary conical studio sheen, and zero-latency AppKit scrubbing.
@MainActor
public struct SmoothPlatterView: NSViewRepresentable {
    public var artworkImage: NSImage?
    public var isPlaying: Bool
    public var playbackRate: Double
    public var accentColor: NSColor
    public var diameter: CGFloat
    public var onScrubDeltaSeconds: (Double) -> Void

    public init(
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat = 206,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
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
    private let wellLayer = CALayer()
    private let strobeDotsLayer = CALayer()
    private let discContainerLayer = CALayer()
    private let discTextureLayer = CALayer()
    private let specularSheenLayer = CAGradientLayer()
    private let sheenMaskLayer = CAShapeLayer()

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    private var angleDegrees: Double = 0
    private var velocityDegPerSec: Double = 0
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
        displayLink?.invalidate()
        displayLink = nil
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: currentDiameter, height: currentDiameter)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        ensureDisplayLink()
        renderStrobeDots()
        renderDiscTexture()
        updateDisplayLinkPauseState()
    }

    public override func layout() {
        super.layout()
        layoutPlatterLayers()
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: isScrubbing ? .closedHand : .openHand)
    }

    func configure(
        artworkImage: NSImage?,
        isPlaying: Bool,
        playbackRate: Double,
        accentColor: NSColor,
        diameter: CGFloat,
        onScrubDeltaSeconds: @escaping (Double) -> Void
    ) {
        self.onScrubDeltaSeconds = onScrubDeltaSeconds
        self.playbackRate = playbackRate

        let diameterChanged = abs(self.currentDiameter - diameter) > 0.5
        let accentChanged = self.currentAccentColor != accentColor
        let artworkChanged = self.currentArtworkRef !== artworkImage

        self.currentDiameter = diameter
        self.currentAccentColor = accentColor
        self.currentArtworkRef = artworkImage

        if diameterChanged {
            invalidateIntrinsicContentSize()
            layoutPlatterLayers()
            renderStrobeDots()
        }
        if diameterChanged || accentChanged || artworkChanged {
            renderDiscTexture()
        }

        if self.isPlaying != isPlaying {
            self.isPlaying = isPlaying
            lastFrameTimestamp = 0
        }
        updateDisplayLinkPauseState()
    }

    // MARK: - Layer Setup & Layout

    private func setupLayers() {
        guard let root = layer else { return }

        // 1. Deep carved 3D recessed housing well
        wellLayer.backgroundColor = NSColor(calibratedWhite: 0.04, alpha: 0.78).cgColor
        wellLayer.borderWidth = 1.0
        wellLayer.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor
        wellLayer.shadowColor = NSColor.black.cgColor
        wellLayer.shadowOpacity = 0.55
        wellLayer.shadowRadius = 10
        wellLayer.shadowOffset = CGSize(width: 0, height: -3)
        root.addSublayer(wellLayer)

        strobeDotsLayer.contentsGravity = .resizeAspect
        root.addSublayer(strobeDotsLayer)

        // 2. Rotating GPU platter disc container
        discContainerLayer.shadowColor = NSColor.black.cgColor
        discContainerLayer.shadowOpacity = 0.50
        discContainerLayer.shadowRadius = 9
        discContainerLayer.shadowOffset = CGSize(width: 0, height: -4)
        discContainerLayer.addSublayer(discTextureLayer)
        root.addSublayer(discContainerLayer)

        // 3. Stationary conical studio sheen on top of spinning grooves
        specularSheenLayer.type = .conic
        specularSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        specularSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        specularSheenLayer.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.14).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.02).cgColor,
            NSColor.white.withAlphaComponent(0.12).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        specularSheenLayer.locations = [0.0, 0.14, 0.30, 0.50, 0.65, 0.85]
        specularSheenLayer.mask = sheenMaskLayer
        root.addSublayer(specularSheenLayer)

        layoutPlatterLayers()
    }

    private func layoutPlatterLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let side = min(bounds.width > 0 ? bounds.width : currentDiameter, bounds.height > 0 ? bounds.height : currentDiameter)
        let center = CGPoint(
            x: (bounds.width > 0 ? bounds.width : currentDiameter) * 0.5,
            y: (bounds.height > 0 ? bounds.height : currentDiameter) * 0.5
        )
        let wellSize = side - 4
        let discSize = max(80, side - 22)

        wellLayer.bounds = CGRect(x: 0, y: 0, width: wellSize, height: wellSize)
        wellLayer.position = center
        wellLayer.cornerRadius = wellSize * 0.5

        strobeDotsLayer.bounds = CGRect(x: 0, y: 0, width: wellSize, height: wellSize)
        strobeDotsLayer.position = center

        discContainerLayer.bounds = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        discContainerLayer.position = center
        discTextureLayer.frame = discContainerLayer.bounds

        specularSheenLayer.bounds = CGRect(x: 0, y: 0, width: discSize, height: discSize)
        specularSheenLayer.position = center
        sheenMaskLayer.path = CGPath(ellipseIn: specularSheenLayer.bounds, transform: nil)

        applyRotationTransform()
        CATransaction.commit()
    }

    private func applyRotationTransform() {
        let radians = CGFloat(angleDegrees * .pi / 180.0)
        discContainerLayer.transform = CATransform3DMakeRotation(radians, 0, 0, -1)
    }

    // MARK: - High-DPI Cached Textures

    private func renderStrobeDots() {
        let side = max(60, currentDiameter - 4)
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
        let ringRadius = side * 0.5 - 4.0

        for idx in 0..<60 {
            let theta = (Double(idx) / 60.0) * 2.0 * .pi
            let isMajor = idx % 5 == 0
            let dotRadius: CGFloat = isMajor ? 1.35 : 0.8
            let x = cx + CGFloat(cos(theta)) * ringRadius
            let y = cy + CGFloat(sin(theta)) * ringRadius
            ctx.setFillColor(NSColor.white.withAlphaComponent(isMajor ? 0.42 : 0.16).cgColor)
            ctx.fillEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strobeDotsLayer.contentsScale = scale
        strobeDotsLayer.contents = ctx.makeImage()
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

        // Clip entire disc to perfect circle
        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()

        // Base brushed dark vinyl gradient
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(calibratedWhite: 0.15, alpha: 0.96).cgColor,
                NSColor(calibratedWhite: 0.06, alpha: 0.98).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: discSize * 0.08,
                endCenter: center,
                endRadius: discSize * 0.5,
                options: [.drawsAfterEndLocation]
            )
        }

        // Square-cropped circular album art inside the vinyl disc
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
            // Aspect-fill center-crop so 16:9 thumbnails fill the square 100% cleanly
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
            // Subtle machined center emblem when no track art is loaded
            ctx.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 0.9).cgColor)
            ctx.fill(artRect)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: artRect.insetBy(dx: 12, dy: 12))
        }
        ctx.restoreGState()

        // Ultra-fine concentric silver-glass vinyl grooves
        for ring in 0..<5 {
            let inset = CGFloat(ring) * 11.0 + 3.5
            let grooveRect = rect.insetBy(dx: inset, dy: inset)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(ring == 0 ? 0.28 : 0.10).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: grooveRect)
        }

        // Specular outer rim
        ctx.setStrokeColor(currentAccentColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.8, dy: 0.8))

        // Crisp 12 o'clock LED position needle marker
        let markerW: CGFloat = 4.5
        let markerH: CGFloat = 15.0
        let markerRect = CGRect(
            x: center.x - markerW * 0.5,
            y: discSize - markerH - 3.0,
            width: markerW,
            height: markerH
        )
        let markerPath = CGPath(roundedRect: markerRect, cornerWidth: markerW * 0.5, cornerHeight: markerW * 0.5, transform: nil)
        ctx.addPath(markerPath)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.addPath(markerPath)
        ctx.setStrokeColor(currentAccentColor.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(0.9)
        ctx.strokePath()

        ctx.restoreGState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discTextureLayer.contentsScale = scale
        discTextureLayer.contents = ctx.makeImage()
        CATransaction.commit()
    }

    // MARK: - 120Hz CADisplayLink Physics

    private func ensureDisplayLink() {
        guard displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func updateDisplayLinkPauseState() {
        let shouldRun = isPlaying || abs(velocityDegPerSec) >= 0.05 || isScrubbing
        displayLink?.isPaused = !shouldRun
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = now
            return
        }
        let dt = min(0.05, max(0, now - lastFrameTimestamp))
        lastFrameTimestamp = now
        guard dt > 0 else { return }

        if isScrubbing {
            velocityDegPerSec = 0
            return
        }

        let targetVelocity = isPlaying ? (200.0 * playbackRate) : 0.0
        let response = isPlaying ? 18.0 : 11.0
        let alpha = 1.0 - exp(-response * dt)
        velocityDegPerSec += (targetVelocity - velocityDegPerSec) * alpha

        if !isPlaying && abs(velocityDegPerSec) < 0.05 {
            velocityDegPerSec = 0
            updateDisplayLinkPauseState()
            return
        }

        angleDegrees = (angleDegrees + velocityDegPerSec * dt).truncatingRemainder(dividingBy: 360.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyRotationTransform()
        CATransaction.commit()
    }

    // MARK: - Zero-Latency AppKit Scratching / Nudging

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        isScrubbing = true
        velocityDegPerSec = 0
        lastDragAngleRad = atan2(Double(pt.y - center.y), Double(pt.x - center.x))
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()
        updateDisplayLinkPauseState()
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
            // AppKit NSView has +Y up, so clockwise motion decreases atan2 angle.
            var delta = -(currentRad - prev)
            if delta > .pi { delta -= 2 * .pi }
            if delta < -.pi { delta += 2 * .pi }
            clockwiseRad = delta
        } else {
            clockwiseRad = Double(event.deltaX) * 0.02
        }

        lastDragAngleRad = currentRad
        let deltaDeg = clockwiseRad * 180.0 / .pi
        angleDegrees = (angleDegrees + deltaDeg).truncatingRemainder(dividingBy: 360.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyRotationTransform()
        CATransaction.commit()

        let deltaSeconds = (clockwiseRad / (2.0 * .pi)) * 12.0
        if abs(deltaSeconds) > 0.0001 {
            onScrubDeltaSeconds?(deltaSeconds)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        isScrubbing = false
        lastDragAngleRad = nil
        lastFrameTimestamp = 0
        window?.invalidateCursorRects(for: self)
        NSCursor.openHand.set()
        updateDisplayLinkPauseState()
    }
}
