import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E5 (wave 1). The channel / crossfader / master fader drawing and interaction (moved out of MixerCenterView in C0). See docs/plans/overhaul-ownership.md.

// MARK: - Native 120Hz CALayer Hardware Linear Fader (AppKit)

public enum HardwareLinearFaderOrientation: Sendable {
    case vertical
    case horizontal
}

@MainActor
public struct HardwareLinearFader: NSViewRepresentable {
    public var orientation: HardwareLinearFaderOrientation
    public var value: Float
    public var range: ClosedRange<Float>
    public var defaultValue: Float
    public var enableCenterDetent: Bool
    /// > 0: external value changes glide over this long on the render server (used while a transition
    /// drives the fader at 15 Hz, so the cap moves smoothly without per-frame CPU work).
    public var glideSeconds: Double
    public var onLiveChange: (Float, Bool) -> Void

    public init(
        orientation: HardwareLinearFaderOrientation,
        value: Float,
        range: ClosedRange<Float>,
        defaultValue: Float,
        enableCenterDetent: Bool,
        glideSeconds: Double = 0,
        onLiveChange: @escaping (Float, Bool) -> Void
    ) {
        self.orientation = orientation
        self.value = value
        self.range = range
        self.defaultValue = defaultValue
        self.enableCenterDetent = enableCenterDetent
        self.glideSeconds = glideSeconds
        self.onLiveChange = onLiveChange
    }

    public func makeNSView(context: Context) -> HardwareLinearFaderNSView {
        let view = HardwareLinearFaderNSView(
            orientation: orientation,
            range: range,
            defaultValue: defaultValue,
            enableCenterDetent: enableCenterDetent
        )
        view.onLiveChange = onLiveChange
        view.syncExternalValue(value)
        return view
    }

    public func updateNSView(_ nsView: HardwareLinearFaderNSView, context: Context) {
        nsView.orientation = orientation
        nsView.range = range
        nsView.defaultValue = defaultValue
        nsView.enableCenterDetent = enableCenterDetent
        nsView.onLiveChange = onLiveChange
        if !nsView.isDragging && !nsView.isScrolling {
            nsView.syncExternalValue(value, glideSeconds: glideSeconds)
        }
    }
}

@MainActor
public final class HardwareLinearFaderNSView: NSView {
    var orientation: HardwareLinearFaderOrientation
    var range: ClosedRange<Float>
    var defaultValue: Float
    var enableCenterDetent: Bool
    var onLiveChange: ((Float, Bool) -> Void)?

    private(set) var isDragging = false
    var isScrolling: Bool { scrollFinalizeTimer != nil }
    private var currentValue: Float
    private var lastDetentSide: Int = 0
    private var scrollFinalizeTimer: Timer?

    private let ticksLayer = CAShapeLayer()
    private let centerNotchLayer = CALayer()
    private let slotLayer = CALayer()
    private let fillLayerA = CALayer()
    private let fillLayerB = CALayer()
    private let capShadowLayer = CALayer()
    private let capLayer = CAGradientLayer()
    private let stripeLayer = CALayer()

    private static let ledBlueCG = NSColor(srgbRed: 0.12, green: 0.65, blue: 1.0, alpha: 1.0).cgColor
    private static let ledAmberCG = NSColor(srgbRed: 1.0, green: 0.56, blue: 0.12, alpha: 1.0).cgColor
    private static let ledGreenCG = NSColor(srgbRed: 0.08, green: 0.92, blue: 0.46, alpha: 1.0).cgColor

    /// Horizontal faders without a centre detent behave as level controls.
    private var isLevelStyle: Bool { orientation == .horizontal && !enableCenterDetent }

    init(
        orientation: HardwareLinearFaderOrientation,
        range: ClosedRange<Float>,
        defaultValue: Float,
        enableCenterDetent: Bool
    ) {
        self.orientation = orientation
        self.range = range
        self.defaultValue = defaultValue
        self.enableCenterDetent = enableCenterDetent
        self.currentValue = defaultValue
        super.init(frame: .zero)

        wantsLayer = true
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = scale
        for sub in [ticksLayer, centerNotchLayer, slotLayer, fillLayerA, fillLayerB, capShadowLayer, capLayer, stripeLayer] {
            sub.contentsScale = scale
        }
    }

    private func setupLayers() {
        guard let root = layer else { return }
        root.masksToBounds = false

        ticksLayer.fillColor = nil
        ticksLayer.strokeColor = NSColor.white.withAlphaComponent(0.24).cgColor
        ticksLayer.lineWidth = 1.0
        root.addSublayer(ticksLayer)

        centerNotchLayer.backgroundColor = NSColor.white.withAlphaComponent(0.62).cgColor
        root.addSublayer(centerNotchLayer)

        slotLayer.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        slotLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        slotLayer.borderWidth = 0.75
        root.addSublayer(slotLayer)

        fillLayerA.backgroundColor = Self.ledBlueCG
        root.addSublayer(fillLayerA)

        fillLayerB.backgroundColor = Self.ledAmberCG
        root.addSublayer(fillLayerB)

        capShadowLayer.backgroundColor = NSColor.clear.cgColor
        capShadowLayer.shadowColor = NSColor.black.cgColor
        capShadowLayer.shadowOpacity = 0.62
        capShadowLayer.shadowRadius = 4.0
        capShadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        root.addSublayer(capShadowLayer)

        capLayer.colors = [
            NSColor(srgbRed: 0.24, green: 0.26, blue: 0.31, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.13, green: 0.14, blue: 0.18, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.19, green: 0.21, blue: 0.26, alpha: 1.0).cgColor
        ]
        capLayer.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
        capLayer.borderWidth = 0.85
        capLayer.masksToBounds = true
        root.addSublayer(capLayer)

        stripeLayer.backgroundColor = Self.ledAmberCG
        capLayer.addSublayer(stripeLayer)

        updateBackingScale()
    }

    public override func layout() {
        super.layout()
        updateBackingScale()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutStaticTrack()
        layoutDynamicPosition()
        CATransaction.commit()
    }

    func syncExternalValue(_ newValue: Float, glideSeconds: Double = 0) {
        let clamped = clamp(newValue)
        guard abs(clamped - currentValue) > 0.0001 else { return }
        currentValue = clamped
        updateDetentSide(for: clamped)
        CATransaction.begin()
        if glideSeconds > 0 {
            CATransaction.setAnimationDuration(glideSeconds)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        } else {
            CATransaction.setDisableActions(true)
        }
        layoutDynamicPosition()
        CATransaction.commit()
    }

    private func layoutStaticTrack() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }

        switch orientation {
        case .vertical:
            let capH: CGFloat = 20
            let halfCap = capH * 0.5
            let path = CGMutablePath()
            for i in 0..<11 {
                let t = CGFloat(i) / 10.0
                let y = halfCap + t * max(1, b.height - capH)
                let tickW: CGFloat = (i == 5) ? 9 : 6
                path.move(to: CGPoint(x: 3, y: y))
                path.addLine(to: CGPoint(x: 3 + tickW, y: y))
                path.move(to: CGPoint(x: b.width - 3 - tickW, y: y))
                path.addLine(to: CGPoint(x: b.width - 3, y: y))
            }
            ticksLayer.frame = b
            ticksLayer.path = path
            centerNotchLayer.isHidden = true

            let slotW: CGFloat = 8
            slotLayer.frame = CGRect(x: (b.width - slotW) * 0.5, y: 0, width: slotW, height: b.height)
            slotLayer.cornerRadius = slotW * 0.5

            fillLayerA.opacity = 1.0
            fillLayerB.isHidden = true

            capLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
            capLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
            capLayer.cornerRadius = 5

        case .horizontal:
            let capW: CGFloat = 28
            let halfCap = capW * 0.5
            let path = CGMutablePath()
            for i in 0..<9 {
                if i == 4 { continue }
                let t = CGFloat(i) / 8.0
                let x = halfCap + t * max(1, b.width - capW)
                path.move(to: CGPoint(x: x, y: b.midY - 9))
                path.addLine(to: CGPoint(x: x, y: b.midY + 9))
            }
            ticksLayer.frame = b
            ticksLayer.path = path

            centerNotchLayer.isHidden = !enableCenterDetent
            centerNotchLayer.frame = CGRect(x: b.midX - 0.75, y: b.midY - 12, width: 1.5, height: 24)

            let slotH: CGFloat = 10
            slotLayer.frame = CGRect(x: 0, y: b.midY - slotH * 0.5, width: b.width, height: slotH)
            slotLayer.cornerRadius = slotH * 0.5

            if isLevelStyle {
                // Level fader (e.g. master volume): one LED fill from zero to the cap.
                fillLayerA.isHidden = false
                fillLayerA.opacity = 0.9
                fillLayerA.backgroundColor = Self.ledGreenCG
                fillLayerB.isHidden = true
                capLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
                capLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
                capLayer.cornerRadius = 5
                return
            }

            let guideH: CGFloat = 4
            let halfTrackW = max(1, (b.width - 8) * 0.5)
            fillLayerA.isHidden = false
            fillLayerA.opacity = 0.55
            fillLayerA.frame = CGRect(x: 4, y: b.midY - guideH * 0.5, width: halfTrackW, height: guideH)
            fillLayerA.cornerRadius = guideH * 0.5

            fillLayerB.isHidden = false
            fillLayerB.opacity = 0.55
            fillLayerB.frame = CGRect(x: b.midX, y: b.midY - guideH * 0.5, width: halfTrackW, height: guideH)
            fillLayerB.cornerRadius = guideH * 0.5

            capLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
            capLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
            capLayer.cornerRadius = 6
        }
    }

    private func layoutDynamicPosition() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let norm = CGFloat(min(1, max(0, (currentValue - range.lowerBound) / span)))

        switch orientation {
        case .vertical:
            let capW: CGFloat = 34
            let capH: CGFloat = 20
            let travel = max(1, b.height - capH)
            let capY = norm * travel
            let capRect = CGRect(x: (b.width - capW) * 0.5, y: capY, width: capW, height: capH)

            let barW: CGFloat = 3.5
            let barH = max(4, b.height * norm)
            fillLayerA.isHidden = false
            fillLayerA.frame = CGRect(x: (b.width - barW) * 0.5, y: 0, width: barW, height: barH)
            fillLayerA.cornerRadius = barW * 0.5

            capShadowLayer.frame = capRect
            capShadowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: capRect.size), cornerWidth: 5, cornerHeight: 5, transform: nil)
            capLayer.frame = capRect
            stripeLayer.frame = CGRect(x: (capW - 24) * 0.5, y: (capH - 2.5) * 0.5, width: 24, height: 2.5)
            stripeLayer.cornerRadius = 1.25

        case .horizontal:
            let capW: CGFloat = isLevelStyle ? 20 : 28
            let capH: CGFloat = min(36, b.height)
            let travel = max(1, b.width - capW)
            let capX = norm * travel
            let capRect = CGRect(x: capX, y: (b.height - capH) * 0.5, width: capW, height: capH)
            if isLevelStyle {
                let guideH: CGFloat = 4
                fillLayerA.frame = CGRect(x: 4, y: b.midY - guideH * 0.5, width: max(0, capX + capW * 0.5 - 4), height: guideH)
                fillLayerA.cornerRadius = guideH * 0.5
            }

            capShadowLayer.frame = capRect
            capShadowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: capRect.size), cornerWidth: 6, cornerHeight: 6, transform: nil)
            capLayer.frame = capRect
            let stripeH = min(22, capH - 10)
            stripeLayer.frame = CGRect(x: (capW - 2.5) * 0.5, y: (capH - stripeH) * 0.5, width: 2.5, height: stripeH)
            stripeLayer.cornerRadius = 1.25
        }
    }

    // MARK: - Zero-Latency AppKit Mouse & Scroll Handling

    public override func mouseDown(with event: NSEvent) {
        scrollFinalizeTimer?.invalidate()
        scrollFinalizeTimer = nil
        if event.clickCount == 2 {
            applyInteractiveValue(defaultValue, isFinal: true, forceHaptic: enableCenterDetent)
            return
        }
        isDragging = true
        applyPointerEvent(event, isFinal: false)
    }

    public override func mouseDragged(with event: NSEvent) {
        applyPointerEvent(event, isFinal: false)
    }

    public override func mouseUp(with event: NSEvent) {
        isDragging = false
        onLiveChange?(currentValue, true)
    }

    public override func scrollWheel(with event: NSEvent) {
        let rawDelta: CGFloat
        switch orientation {
        case .vertical:
            rawDelta = event.scrollingDeltaY
        case .horizontal:
            rawDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        }
        guard rawDelta != 0 else { return }
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let fine: Float = event.modifierFlags.contains(.option) ? 0.25 : 1.0
        let step = Float(rawDelta) * span * 0.0025 * fine
        applyInteractiveValue(currentValue + step, isFinal: false, forceHaptic: false)

        scrollFinalizeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.16, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scrollFinalizeTimer = nil
                self.onLiveChange?(self.currentValue, true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollFinalizeTimer = timer
    }

    private func applyPointerEvent(_ event: NSEvent, isFinal: Bool) {
        let loc = convert(event.locationInWindow, from: nil)
        let norm: Float
        switch orientation {
        case .vertical:
            let capH: CGFloat = 20
            let travel = max(1, bounds.height - capH)
            norm = Float(min(1, max(0, (loc.y - capH * 0.5) / travel)))
        case .horizontal:
            let capW: CGFloat = 28
            let travel = max(1, bounds.width - capW)
            norm = Float(min(1, max(0, (loc.x - capW * 0.5) / travel)))
        }
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let rawVal = range.lowerBound + norm * span
        applyInteractiveValue(rawVal, isFinal: isFinal, forceHaptic: false)
    }

    private func applyInteractiveValue(_ rawVal: Float, isFinal: Bool, forceHaptic: Bool) {
        var nextVal = clamp(rawVal)
        if enableCenterDetent && abs(nextVal - defaultValue) < 0.025 {
            nextVal = defaultValue
        }

        let side = detentSide(for: nextVal)
        if forceHaptic || (enableCenterDetent && side != lastDetentSide && (side == 0 || lastDetentSide != 0)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastDetentSide = side
        currentValue = nextVal

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutDynamicPosition()
        CATransaction.commit()

        onLiveChange?(nextVal, isFinal)
    }

    isolated deinit {
        scrollFinalizeTimer?.invalidate()
    }

    private func updateDetentSide(for value: Float) {
        lastDetentSide = detentSide(for: value)
    }

    private func detentSide(for value: Float) -> Int {
        if value < defaultValue - 0.001 { return -1 }
        if value > defaultValue + 0.001 { return 1 }
        return 0
    }

    private func clamp(_ value: Float) -> Float {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
