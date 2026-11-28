import SwiftUI
import AppKit
import QuartzCore
import LyraCore

@MainActor
public struct HardwareKnob: View {
    public let title: String
    @Binding public var value: Float
    public var range: ClosedRange<Float> = 0...1
    public var defaultValue: Float = 0.5
    public var isBipolar: Bool = false
    public var accentColor: Color = StudioPalette.deckA
    public var size: CGFloat = 46
    public var isKilled: Bool = false
    public var onToggleKill: (() -> Void)? = nil
    public var isMIDILearning: Bool = false
    public var valueFormatter: ((Float) -> String)? = nil
    public var onLiveValueChange: ((Float, Bool) -> Void)? = nil

    public init(
        title: String,
        value: Binding<Float>,
        range: ClosedRange<Float> = 0...1,
        defaultValue: Float = 0.5,
        isBipolar: Bool = false,
        accentColor: Color = StudioPalette.deckA,
        size: CGFloat = 46,
        isKilled: Bool = false,
        onToggleKill: (() -> Void)? = nil,
        isMIDILearning: Bool = false,
        valueFormatter: ((Float) -> String)? = nil,
        onLiveValueChange: ((Float, Bool) -> Void)? = nil
    ) {
        self.title = title
        _value = value
        self.range = range
        self.defaultValue = defaultValue
        self.isBipolar = isBipolar
        self.accentColor = accentColor
        self.size = size
        self.isKilled = isKilled
        self.onToggleKill = onToggleKill
        self.isMIDILearning = isMIDILearning
        self.valueFormatter = valueFormatter
        self.onLiveValueChange = onLiveValueChange
    }

    private var formatted: String {
        valueFormatter?(value) ?? String(format: "%.2f", Double(value))
    }

    public var body: some View {
        VStack(spacing: 4) {
            HardwareKnobRepresentable(
                value: value,
                range: range,
                defaultValue: defaultValue,
                isBipolar: isBipolar,
                accentColor: NSColor(isKilled ? StudioPalette.ledRed : accentColor),
                size: size,
                isKilled: isKilled,
                isMIDILearning: isMIDILearning,
                valueFormatter: valueFormatter,
                onValueChange: { newValue, isFinal in
                    if let onLiveValueChange {
                        onLiveValueChange(newValue, isFinal)
                    } else {
                        value = newValue
                    }
                }
            )
            .frame(width: size + 8, height: size + 8)
            .help(formatted)

            label
        }
        .opacity(isKilled ? 0.88 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(formatted)
    }

    private var label: some View {
        HStack(spacing: 4) {
            if let onToggleKill {
                Button(action: onToggleKill) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isKilled ? StudioPalette.ledRed : Color.white.opacity(0.18))
                            .frame(width: 5, height: 5)
                        Text(title)
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.4)
                            .foregroundStyle(isKilled ? .white : Color.white.opacity(0.84))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule()
                            .fill(isKilled ? StudioPalette.ledRed.opacity(0.32) : Color.black.opacity(0.42))
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isKilled ? StudioPalette.ledRed.opacity(0.90) : Color.white.opacity(0.14),
                                        lineWidth: 0.75
                                    )
                            }
                    }
                }
                .buttonStyle(.plain)
                .help(isKilled ? "Restore \(title)" : "Kill \(title)")
            } else {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.84))
            }
            if isMIDILearning {
                Text("MIDI")
                    .font(.system(size: 7.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 4.5).padding(.vertical, 1)
                    .background(StudioPalette.ledAmber, in: Capsule())
            }
        }
        .frame(height: 16)
    }
}

// MARK: - Native 120Hz CALayer Hardware Knob NSView

@MainActor
private struct HardwareKnobRepresentable: NSViewRepresentable {
    var value: Float
    var range: ClosedRange<Float>
    var defaultValue: Float
    var isBipolar: Bool
    var accentColor: NSColor
    var size: CGFloat
    var isKilled: Bool
    var isMIDILearning: Bool
    var valueFormatter: ((Float) -> String)?
    var onValueChange: (Float, Bool) -> Void

    func makeNSView(context: Context) -> HardwareKnobNSView {
        let view = HardwareKnobNSView()
        view.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            isBipolar: isBipolar,
            accentColor: accentColor,
            size: size,
            isKilled: isKilled,
            isMIDILearning: isMIDILearning,
            valueFormatter: valueFormatter,
            onValueChange: onValueChange
        )
        return view
    }

    func updateNSView(_ nsView: HardwareKnobNSView, context: Context) {
        nsView.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            isBipolar: isBipolar,
            accentColor: accentColor,
            size: size,
            isKilled: isKilled,
            isMIDILearning: isMIDILearning,
            valueFormatter: valueFormatter,
            onValueChange: onValueChange
        )
    }
}

@MainActor
private final class HardwareKnobNSView: NSView {
    private var currentValue: Float = 0.5
    private var range: ClosedRange<Float> = 0...1
    private var defaultValue: Float = 0.5
    private var isBipolar: Bool = false
    private var accentColor: NSColor = NSColor(StudioPalette.deckA)
    private var knobSize: CGFloat = 46
    private var isKilled: Bool = false
    private var isMIDILearning: Bool = false
    private var valueFormatter: ((Float) -> String)?

    private var onValueChange: ((Float, Bool) -> Void)?

    private var isHovering = false
    private var isDragging = false
    private var isScrolling = false
    private var dragStartPoint: NSPoint = .zero
    private var dragStartValue: Float = 0.5
    private var scrollIdleTask: Task<Void, Never>?
    private var trackingAreaRef: NSTrackingArea?

    // Cached CALayer hierarchy (0.0 ms updates, explicit shadowPath, zero SwiftUI hover pills).
    // The value ring is an LED strip: the lit arc plus a thin white-hot core inside it. Both stay inside the lens
    // (no bloom, no glow layer behind it).
    private let socketLayer = CALayer()
    private let arcLayer = CAShapeLayer()
    private let arcCoreLayer = CAShapeLayer()
    private let capShadowLayer = CALayer()
    private let capBodyLayer = CALayer()
    private let pointerPivotLayer = CALayer()
    private let pointerBarLayer = CALayer()
    private let badgeBgLayer = CALayer()
    private let badgeTextLayer = CATextLayer()

    private var lastStaticKey: String = ""
    private var lastLayoutSize: CGSize = .zero
    private var lastBadgeText: String = ""

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    isolated deinit {
        scrollIdleTask?.cancel()
    }

    private func setupLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = false

        root.addSublayer(socketLayer)

        arcLayer.fillColor = nil
        arcLayer.lineCap = .round
        root.addSublayer(arcLayer)

        arcCoreLayer.fillColor = nil
        arcCoreLayer.lineCap = .butt
        root.addSublayer(arcCoreLayer)

        // Contact shadow from a fixed shadowPath (set with the static layers): the cap sits on its skirt.
        capShadowLayer.backgroundColor = NSColor.clear.cgColor
        capShadowLayer.shadowColor = NSColor.black.cgColor
        capShadowLayer.shadowOpacity = 0.62
        capShadowLayer.shadowRadius = 3.5
        capShadowLayer.shadowOffset = CGSize(width: 0, height: 2.5)
        root.addSublayer(capShadowLayer)

        root.addSublayer(capBodyLayer)

        pointerPivotLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pointerBarLayer.cornerRadius = 1.2
        pointerPivotLayer.addSublayer(pointerBarLayer)
        root.addSublayer(pointerPivotLayer)

        // Pure CALayer floating value readout badge (0 SwiftUI state diffs, 0 CABackdropLayer).
        badgeBgLayer.zPosition = 30
        badgeBgLayer.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.94).cgColor
        badgeBgLayer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        badgeBgLayer.borderWidth = 0.75
        badgeBgLayer.cornerRadius = 8
        badgeBgLayer.masksToBounds = false
        badgeBgLayer.isHidden = true

        badgeTextLayer.alignmentMode = .center
        badgeTextLayer.foregroundColor = NSColor.white.cgColor
        badgeTextLayer.font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        badgeTextLayer.fontSize = 9.5
        badgeTextLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        badgeBgLayer.addSublayer(badgeTextLayer)
        root.addSublayer(badgeBgLayer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func layout() {
        super.layout()
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            rebuildStaticTexturesIfNeeded(force: true)
            updateDynamicLayers()
            updateBadgeLayer()
        }
    }

    func configure(
        value: Float,
        range: ClosedRange<Float>,
        defaultValue: Float,
        isBipolar: Bool,
        accentColor: NSColor,
        size: CGFloat,
        isKilled: Bool,
        isMIDILearning: Bool,
        valueFormatter: ((Float) -> String)?,
        onValueChange: @escaping (Float, Bool) -> Void
    ) {
        self.range = range
        self.defaultValue = defaultValue
        self.isBipolar = isBipolar
        self.accentColor = accentColor
        self.knobSize = size
        self.isKilled = isKilled
        self.isMIDILearning = isMIDILearning
        self.valueFormatter = valueFormatter
        self.onValueChange = onValueChange

        if !isDragging && !isScrolling {
            self.currentValue = clamped(value)
        }

        rebuildStaticTexturesIfNeeded(force: false)
        updateDynamicLayers()
        updateBadgeLayer()
    }

    // MARK: - Native AppKit Interaction (0.0 ms latency, zero SwiftUI hover/drag churn)

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        NSCursor.openHand.set()
        updateBadgeLayer()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        if !isDragging {
            NSCursor.arrow.set()
        }
        updateBadgeLayer()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let next = clamped(defaultValue)
            currentValue = next
            updateDynamicLayers()
            updateBadgeLayer()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            onValueChange?(next, true)
            return
        }
        isDragging = true
        dragStartPoint = convert(event.locationInWindow, from: nil)
        dragStartValue = currentValue
        NSCursor.closedHand.set()
        updateBadgeLayer()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let prev = currentValue
        let fine: Float = event.modifierFlags.contains(.option) ? 0.25 : 1.0
        let deltaPoints = Float(-(pt.y - dragStartPoint.y) + (pt.x - dragStartPoint.x) * 0.35)
        let next = clamped(dragStartValue + (deltaPoints / 150.0) * span * fine)
        if didCrossDefaultCenter(from: prev, to: next) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        currentValue = next
        updateDynamicLayers()
        updateBadgeLayer()
        if next != prev {
            onValueChange?(next, false)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        onValueChange?(currentValue, true)
        updateBadgeLayer()
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX
        let delta = abs(dy) >= abs(dx) ? dy : dx
        guard delta != 0 else { return }

        let fine: Float = event.modifierFlags.contains(.option) ? 0.25 : 1.0
        let prev = currentValue
        let next = clamped(currentValue + Float(delta) * span * 0.0022 * fine)
        if didCrossDefaultCenter(from: prev, to: next) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        isScrolling = true
        currentValue = next
        updateDynamicLayers()
        updateBadgeLayer()
        if next != prev {
            onValueChange?(next, false)
        }

        scrollIdleTask?.cancel()
        scrollIdleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            self.isScrolling = false
            self.onValueChange?(self.currentValue, true)
            self.updateBadgeLayer()
        }
    }

    // MARK: - Layer Construction & 120Hz Updates

    private var span: Float { max(range.upperBound - range.lowerBound, 0.0001) }
    private var normalized: Double {
        Double(min(max((currentValue - range.lowerBound) / span, 0), 1))
    }

    private func clamped(_ candidate: Float) -> Float {
        min(max(candidate, range.lowerBound), range.upperBound)
    }

    private func didCrossDefaultCenter(from prev: Float, to next: Float) -> Bool {
        (prev < defaultValue && next >= defaultValue) || (prev > defaultValue && next <= defaultValue)
    }

    private func formattedValueString() -> String {
        valueFormatter?(currentValue) ?? String(format: "%.2f", Double(currentValue))
    }

    private func updateBadgeLayer() {
        let visible = isHovering || isDragging || isScrolling
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badgeBgLayer.isHidden = !visible
        guard visible else {
            CATransaction.commit()
            return
        }

        let text = formattedValueString()
        if text != lastBadgeText {
            lastBadgeText = text
            badgeTextLayer.string = text
        }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        badgeTextLayer.contentsScale = scale

        let estWidth = max(36, CGFloat(text.count) * 6.4 + 12)
        let badgeH: CGFloat = 17
        let badgeX = (bounds.width - estWidth) * 0.5
        let badgeY: CGFloat = -19
        badgeBgLayer.frame = CGRect(x: badgeX, y: badgeY, width: estWidth, height: badgeH)
        badgeTextLayer.frame = CGRect(x: 0, y: 2.5, width: estWidth, height: badgeH - 3)
        CATransaction.commit()
    }

    private func rebuildStaticTexturesIfNeeded(force: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 4, h > 4 else { return }

        let rgb = accentColor.usingColorSpace(.sRGB) ?? accentColor
        let key = "\(Int(w))x\(Int(h))_\(Int(knobSize))_\(isBipolar)_\(isKilled)_\(isMIDILearning)_\(Int(rgb.redComponent * 255))_\(Int(rgb.greenComponent * 255))_\(Int(rgb.blueComponent * 255))"
        guard force || key != lastStaticKey else { return }
        lastStaticKey = key

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let arcRadius = knobSize * 0.5
        let capSize = max(knobSize - 10, 20)
        let capRect = CGRect(x: center.x - capSize * 0.5, y: center.y - capSize * 0.5, width: capSize, height: capSize)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        socketLayer.frame = bounds
        socketLayer.contentsScale = scale
        socketLayer.contents = renderSocketImage(size: bounds.size, scale: scale)

        let arcPath = CGMutablePath()
        arcPath.addArc(
            center: center,
            radius: arcRadius,
            startAngle: KnobRingGeometry.startDegrees * .pi / 180.0,
            endAngle: (KnobRingGeometry.startDegrees + KnobRingGeometry.sweepDegrees) * .pi / 180.0,
            clockwise: false
        )

        arcLayer.frame = bounds
        arcLayer.path = arcPath
        arcLayer.lineWidth = 3.1
        arcLayer.strokeColor = rgb.cgColor

        arcCoreLayer.frame = bounds
        arcCoreLayer.path = arcPath
        arcCoreLayer.lineWidth = 1.0
        arcCoreLayer.strokeColor = NSColor.white.withAlphaComponent(isKilled ? 0.25 : 0.38).cgColor

        capShadowLayer.frame = bounds
        capShadowLayer.shadowPath = CGPath(ellipseIn: capRect, transform: nil)

        capBodyLayer.frame = capRect
        capBodyLayer.contentsScale = scale
        capBodyLayer.contents = renderCapImage(diameter: capSize, scale: scale)

        pointerPivotLayer.bounds = CGRect(x: 0, y: 0, width: capSize, height: capSize)
        pointerPivotLayer.position = center

        // The pointer is a stamped line: bright core, a hairline of dark around it, no glow.
        let needleW: CGFloat = 2.2
        let needleH: CGFloat = capSize * 0.30
        pointerBarLayer.frame = CGRect(
            x: (capSize - needleW) * 0.5,
            y: capSize * 0.12,
            width: needleW,
            height: needleH
        )
        pointerBarLayer.backgroundColor = (isKilled ? NSColor(StudioPalette.ledRed) : NSColor.white.withAlphaComponent(0.94)).cgColor
        pointerBarLayer.borderColor = NSColor.black.withAlphaComponent(0.55).cgColor
        pointerBarLayer.borderWidth = 0.5
        pointerBarLayer.shadowOpacity = 0

        CATransaction.commit()
    }

    private func updateDynamicLayers() {
        let lit = KnobRingGeometry.litRange(normalized: normalized, isBipolar: isBipolar)
        let startFrac = CGFloat(lit.start)
        let endFrac = CGFloat(lit.end)

        let angleRad = CGFloat(KnobRingGeometry.pointerDegrees(normalized: normalized) * .pi / 180.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arcLayer.strokeStart = startFrac
        arcLayer.strokeEnd = endFrac
        arcCoreLayer.strokeStart = startFrac
        arcCoreLayer.strokeEnd = endFrac
        pointerPivotLayer.transform = CATransform3DMakeRotation(angleRad, 0, 0, 1)
        CATransaction.commit()
    }

    private func renderSocketImage(size: CGSize, scale: CGFloat) -> CGImage? {
        let pw = max(1, Int((size.width * scale).rounded()))
        let ph = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let socketRadius = knobSize * 0.5 + 2.0
        let socketRect = CGRect(
            x: center.x - socketRadius,
            y: center.y - socketRadius,
            width: socketRadius * 2,
            height: socketRadius * 2
        )
        let rgb = accentColor.usingColorSpace(.sRGB) ?? accentColor

        // The socket is a well cut into the panel: dark floor.
        ctx.setFillColor(NSColor(srgbRed: 0.016, green: 0.018, blue: 0.022, alpha: 0.9).cgColor)
        ctx.fillEllipse(in: socketRect)

        // Its rim: the top-left wall is in shade, the bottom-right lip catches the panel light.
        ctx.saveGState()
        ctx.addEllipse(in: socketRect)
        ctx.addEllipse(in: socketRect.insetBy(dx: 1.0, dy: 1.0))
        ctx.clip(using: .evenOdd)
        if let rim = CGGradient(
            colorsSpace: colorSpace,
            colors: [NSColor.black.withAlphaComponent(0.9).cgColor, NSColor.white.withAlphaComponent(0.04).cgColor, NSColor.white.withAlphaComponent(0.16).cgColor] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(rim, start: CGPoint(x: socketRect.minX, y: socketRect.minY), end: CGPoint(x: socketRect.maxX, y: socketRect.maxY), options: [])
        }
        ctx.restoreGState()

        // Scale marks around the ring.
        let tickRadius = knobSize * 0.5 + 1.5
        for tick in KnobRingGeometry.tickAngles() {
            let rad = CGFloat(tick.degrees * .pi / 180.0)
            let len: CGFloat = tick.isMajor ? 3.8 : 2.4
            let r0 = tickRadius - len * 0.5
            let r1 = tickRadius + len * 0.5
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(tick.isMajor ? 0.42 : 0.18).cgColor)
            ctx.setLineWidth(tick.isMajor ? 1.3 : 0.9)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: center.x + cos(rad) * r0, y: center.y + sin(rad) * r0))
            ctx.addLine(to: CGPoint(x: center.x + cos(rad) * r1, y: center.y + sin(rad) * r1))
            ctx.strokePath()
        }

        // The unlit LED ring: a dark groove with the lens tint of this knob's colour.
        let startRad = KnobRingGeometry.startDegrees * .pi / 180.0
        let endRad = (KnobRingGeometry.startDegrees + KnobRingGeometry.sweepDegrees) * .pi / 180.0
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(4.6)
        ctx.addArc(center: center, radius: knobSize * 0.5, startAngle: startRad, endAngle: endRad, clockwise: false)
        ctx.strokePath()
        ctx.setStrokeColor(rgb.withAlphaComponent(0.17).cgColor)
        ctx.setLineWidth(3.1)
        ctx.addArc(center: center, radius: knobSize * 0.5, startAngle: startRad, endAngle: endRad, clockwise: false)
        ctx.strokePath()

        if isBipolar {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(2.0)
            ctx.setLineCap(.butt)
            let topY = center.y - knobSize * 0.5
            ctx.move(to: CGPoint(x: center.x, y: topY - 2.2))
            ctx.addLine(to: CGPoint(x: center.x, y: topY + 2.2))
            ctx.strokePath()
        }

        if isKilled {
            let capR = max(knobSize - 10, 20) * 0.5 + 1.5
            let killRect = CGRect(x: center.x - capR, y: center.y - capR, width: capR * 2, height: capR * 2)
            ctx.setStrokeColor(NSColor(StudioPalette.ledRed).cgColor)
            ctx.setLineWidth(1.75)
            ctx.strokeEllipse(in: killRect)
        }

        if isMIDILearning {
            let midiR = knobSize * 0.5 + 3.0
            let midiRect = CGRect(x: center.x - midiR, y: center.y - midiR, width: midiR * 2, height: midiR * 2)
            ctx.setStrokeColor(NSColor(StudioPalette.ledAmber).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.strokeEllipse(in: midiRect)
        }

        return ctx.makeImage()
    }

    /// The cap: a chamfered skirt (light on the top-left edge, dark on the bottom-right) and a domed face lit
    /// from the top-left, with its own thin chamfer. Rendered once into a CGImage; the pointer layer turns above it.
    private func renderCapImage(diameter: CGFloat, scale: CGFloat) -> CGImage? {
        let px = max(1, Int((diameter * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: scale, y: -scale)

        let fullRect = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        let center = CGPoint(x: diameter * 0.5, y: diameter * 0.5)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let topLeft = CGPoint(x: diameter * 0.15, y: diameter * 0.15)
        let bottomRight = CGPoint(x: diameter * 0.85, y: diameter * 0.85)

        // Skirt chamfer ring: top-left edge light, bottom-right edge dark.
        ctx.saveGState()
        ctx.addEllipse(in: fullRect)
        ctx.clip()
        if let chamferGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.white.withAlphaComponent(0.36).cgColor,
                NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0).cgColor,
                NSColor.black.withAlphaComponent(0.85).cgColor
            ] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(chamferGrad, start: topLeft, end: bottomRight, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()

        // Skirt body, one chamfer inside.
        let skirtRect = fullRect.insetBy(dx: 1.4, dy: 1.4)
        ctx.saveGState()
        ctx.addEllipse(in: skirtRect)
        ctx.clip()
        if let skirtGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.20, green: 0.21, blue: 0.25, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.095, green: 0.10, blue: 0.125, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(skirtGrad, start: topLeft, end: bottomRight, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()

        // The raised face on the skirt, lit from the top-left.
        let faceRect = fullRect.insetBy(dx: 3.6, dy: 3.6)
        ctx.saveGState()
        ctx.addEllipse(in: faceRect)
        ctx.clip()
        if let bodyGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.30, green: 0.31, blue: 0.37, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.17, green: 0.18, blue: 0.22, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.095, green: 0.10, blue: 0.125, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                bodyGrad,
                startCenter: CGPoint(x: diameter * 0.36, y: diameter * 0.32),
                startRadius: 1,
                endCenter: center,
                endRadius: diameter * 0.52,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // The face's own chamfer: a light edge to the top-left fading to a dark one at the bottom-right.
        ctx.saveGState()
        ctx.addEllipse(in: faceRect)
        ctx.addEllipse(in: faceRect.insetBy(dx: 0.9, dy: 0.9))
        ctx.clip(using: .evenOdd)
        if let edge = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.white.withAlphaComponent(0.34).cgColor,
                NSColor.white.withAlphaComponent(0.05).cgColor,
                NSColor.black.withAlphaComponent(0.55).cgColor
            ] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(edge, start: CGPoint(x: faceRect.minX, y: faceRect.minY), end: CGPoint(x: faceRect.maxX, y: faceRect.maxY), options: [])
        }
        ctx.restoreGState()

        return ctx.makeImage()
    }
}
