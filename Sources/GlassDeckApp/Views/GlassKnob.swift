import SwiftUI
import AppKit
import QuartzCore

@MainActor
public struct GlassKnob: View {
    public let title: String
    @Binding public var value: Float
    public var range: ClosedRange<Float> = 0...1
    public var defaultValue: Float = 0.5
    public var isBipolar: Bool = false
    public var accentColor: Color = GlassPalette.deckA
    public var size: CGFloat = 46
    public var isKilled: Bool = false
    public var onToggleKill: (() -> Void)? = nil
    public var isMIDILearning: Bool = false
    public var valueFormatter: ((Float) -> String)? = nil

    @State private var isHovering = false
    @State private var isInteracting = false

    public init(
        title: String,
        value: Binding<Float>,
        range: ClosedRange<Float> = 0...1,
        defaultValue: Float = 0.5,
        isBipolar: Bool = false,
        accentColor: Color = GlassPalette.deckA,
        size: CGFloat = 46,
        isKilled: Bool = false,
        onToggleKill: (() -> Void)? = nil,
        isMIDILearning: Bool = false,
        valueFormatter: ((Float) -> String)? = nil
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
                accentColor: NSColor(isKilled ? GlassPalette.ledRed : accentColor),
                size: size,
                isKilled: isKilled,
                isMIDILearning: isMIDILearning,
                onValueChange: { newValue in
                    value = newValue
                },
                onHoverChange: { hovering in
                    if isHovering != hovering { isHovering = hovering }
                },
                onInteractingChange: { interacting in
                    if isInteracting != interacting { isInteracting = interacting }
                }
            )
            .frame(width: size + 8, height: size + 8)
            .help(formatted)
            .overlay(alignment: .top) {
                if isHovering || isInteracting {
                    Text(formatted)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .liquidGlassPill(interactive: false)
                        .offset(y: -20)
                        .allowsHitTesting(false)
                }
            }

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
                            .fill(isKilled ? GlassPalette.ledRed : Color.white.opacity(0.18))
                            .frame(width: 5, height: 5)
                            .shadow(color: isKilled ? GlassPalette.ledRed.opacity(0.95) : .clear, radius: 3)
                        Text(title)
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.4)
                            .foregroundStyle(isKilled ? .white : Color.white.opacity(0.84))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule()
                            .fill(isKilled ? GlassPalette.ledRed.opacity(0.28) : Color.black.opacity(0.42))
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isKilled ? GlassPalette.ledRed.opacity(0.90) : Color.white.opacity(0.14),
                                        lineWidth: 0.75
                                    )
                            }
                    }
                    .shadow(color: isKilled ? GlassPalette.ledRed.opacity(0.55) : .clear, radius: 4)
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
                    .background(GlassPalette.ledAmber, in: Capsule())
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
    var onValueChange: (Float) -> Void
    var onHoverChange: (Bool) -> Void
    var onInteractingChange: (Bool) -> Void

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
            onValueChange: onValueChange,
            onHoverChange: onHoverChange,
            onInteractingChange: onInteractingChange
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
            onValueChange: onValueChange,
            onHoverChange: onHoverChange,
            onInteractingChange: onInteractingChange
        )
    }
}

@MainActor
private final class HardwareKnobNSView: NSView {
    private var currentValue: Float = 0.5
    private var range: ClosedRange<Float> = 0...1
    private var defaultValue: Float = 0.5
    private var isBipolar: Bool = false
    private var accentColor: NSColor = NSColor(GlassPalette.deckA)
    private var knobSize: CGFloat = 46
    private var isKilled: Bool = false
    private var isMIDILearning: Bool = false

    private var onValueChange: ((Float) -> Void)?
    private var onHoverChange: ((Bool) -> Void)?
    private var onInteractingChange: ((Bool) -> Void)?

    private var isDragging = false
    private var dragStartPoint: NSPoint = .zero
    private var dragStartValue: Float = 0.5
    private var scrollIdleTask: Task<Void, Never>?
    private var trackingAreaRef: NSTrackingArea?

    // Cached CALayer hierarchy (0.0 ms updates, explicit shadowPath).
    private let socketLayer = CALayer()
    private let arcGlowLayer = CAShapeLayer()
    private let arcLayer = CAShapeLayer()
    private let capShadowLayer = CALayer()
    private let capBodyLayer = CALayer()
    private let pointerPivotLayer = CALayer()
    private let pointerBarLayer = CALayer()

    private var lastStaticKey: String = ""
    private var lastLayoutSize: CGSize = .zero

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

        arcGlowLayer.fillColor = nil
        arcGlowLayer.lineCap = .round
        root.addSublayer(arcGlowLayer)

        arcLayer.fillColor = nil
        arcLayer.lineCap = .round
        root.addSublayer(arcLayer)

        capShadowLayer.backgroundColor = NSColor.clear.cgColor
        capShadowLayer.shadowColor = NSColor.black.cgColor
        capShadowLayer.shadowOpacity = 0.72
        capShadowLayer.shadowRadius = 4.5
        capShadowLayer.shadowOffset = CGSize(width: 0, height: 3)
        root.addSublayer(capShadowLayer)

        root.addSublayer(capBodyLayer)

        pointerPivotLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pointerBarLayer.cornerRadius = 1.2
        pointerPivotLayer.addSublayer(pointerBarLayer)
        root.addSublayer(pointerPivotLayer)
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
        onValueChange: @escaping (Float) -> Void,
        onHoverChange: @escaping (Bool) -> Void,
        onInteractingChange: @escaping (Bool) -> Void
    ) {
        self.range = range
        self.defaultValue = defaultValue
        self.isBipolar = isBipolar
        self.accentColor = accentColor
        self.knobSize = size
        self.isKilled = isKilled
        self.isMIDILearning = isMIDILearning
        self.onValueChange = onValueChange
        self.onHoverChange = onHoverChange
        self.onInteractingChange = onInteractingChange

        if !isDragging {
            self.currentValue = clamped(value)
        }

        rebuildStaticTexturesIfNeeded(force: false)
        updateDynamicLayers()
    }

    // MARK: - Native AppKit Interaction (0.0 ms latency, zero global monitors)

    override func mouseEntered(with event: NSEvent) {
        NSCursor.openHand.set()
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging {
            NSCursor.arrow.set()
        }
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let prev = currentValue
            let next = clamped(defaultValue)
            currentValue = next
            updateDynamicLayers()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            if next != prev {
                onValueChange?(next)
            }
            return
        }
        isDragging = true
        dragStartPoint = convert(event.locationInWindow, from: nil)
        dragStartValue = currentValue
        NSCursor.closedHand.set()
        onInteractingChange?(true)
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
        if next != prev {
            onValueChange?(next)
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
        onInteractingChange?(false)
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
        currentValue = next
        updateDynamicLayers()
        if next != prev {
            onValueChange?(next)
        }

        onInteractingChange?(true)
        scrollIdleTask?.cancel()
        scrollIdleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.onInteractingChange?(false)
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

        // 270° arc path: 135° (7:30) clockwise through 270° (12:00) to 405° (4:30) in flipped coords.
        let arcPath = CGMutablePath()
        arcPath.addArc(
            center: center,
            radius: arcRadius,
            startAngle: 135.0 * .pi / 180.0,
            endAngle: 405.0 * .pi / 180.0,
            clockwise: false
        )

        arcGlowLayer.frame = bounds
        arcGlowLayer.path = arcPath
        arcGlowLayer.lineWidth = 6.2
        arcGlowLayer.strokeColor = rgb.withAlphaComponent(isKilled ? 0.36 : 0.24).cgColor

        arcLayer.frame = bounds
        arcLayer.path = arcPath
        arcLayer.lineWidth = 3.1
        arcLayer.strokeColor = rgb.cgColor

        capShadowLayer.frame = bounds
        capShadowLayer.shadowPath = CGPath(ellipseIn: capRect, transform: nil)

        capBodyLayer.frame = capRect
        capBodyLayer.contentsScale = scale
        capBodyLayer.contents = renderCapImage(diameter: capSize, scale: scale)

        pointerPivotLayer.bounds = CGRect(x: 0, y: 0, width: capSize, height: capSize)
        pointerPivotLayer.position = center

        let needleW: CGFloat = 2.4
        let needleH: CGFloat = capSize * 0.35
        pointerBarLayer.frame = CGRect(
            x: (capSize - needleW) * 0.5,
            y: capSize * 0.08,
            width: needleW,
            height: needleH
        )
        pointerBarLayer.backgroundColor = (isKilled ? NSColor(GlassPalette.ledRed) : NSColor.white).cgColor
        pointerBarLayer.shadowColor = rgb.cgColor
        pointerBarLayer.shadowOpacity = 0.85
        pointerBarLayer.shadowRadius = 2.5
        pointerBarLayer.shadowOffset = .zero
        pointerBarLayer.shadowPath = CGPath(
            roundedRect: pointerBarLayer.bounds,
            cornerWidth: 1.2,
            cornerHeight: 1.2,
            transform: nil
        )

        CATransaction.commit()
    }

    private func updateDynamicLayers() {
        let norm = CGFloat(normalized)
        let startFrac: CGFloat
        let endFrac: CGFloat
        if isBipolar {
            if norm >= 0.5 {
                startFrac = 0.5
                endFrac = max(norm, 0.503)
            } else {
                startFrac = min(norm, 0.497)
                endFrac = 0.5
            }
        } else {
            startFrac = 0.0
            endFrac = max(norm, 0.004)
        }

        let angleRad = CGFloat((-135.0 + normalized * 270.0) * .pi / 180.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arcGlowLayer.strokeStart = startFrac
        arcGlowLayer.strokeEnd = endFrac
        arcLayer.strokeStart = startFrac
        arcLayer.strokeEnd = endFrac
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

        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let socketRadius = knobSize * 0.5 + 2.0
        let socketRect = CGRect(
            x: center.x - socketRadius,
            y: center.y - socketRadius,
            width: socketRadius * 2,
            height: socketRadius * 2
        )

        // Recessed dark circular well.
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.62).cgColor)
        ctx.fillEllipse(in: socketRect)

        // Subtle socket bevel rim.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.9)
        ctx.strokeEllipse(in: socketRect.insetBy(dx: 0.5, dy: 0.5))

        // 11 radial tick marks around 270° sweep.
        let tickRadius = knobSize * 0.5 + 1.5
        for step in 0..<11 {
            let frac = Double(step) / 10.0
            let deg = 135.0 + frac * 270.0
            let rad = CGFloat(deg * .pi / 180.0)
            let isMajor = step == 0 || step == 5 || step == 10
            let len: CGFloat = isMajor ? 3.8 : 2.4
            let r0 = tickRadius - len * 0.5
            let r1 = tickRadius + len * 0.5
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(isMajor ? 0.42 : 0.18).cgColor)
            ctx.setLineWidth(isMajor ? 1.3 : 0.9)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: center.x + cos(rad) * r0, y: center.y + sin(rad) * r0))
            ctx.addLine(to: CGPoint(x: center.x + cos(rad) * r1, y: center.y + sin(rad) * r1))
            ctx.strokePath()
        }

        // 270° dark recessed arc track.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(3.0)
        ctx.setLineCap(.round)
        ctx.addArc(
            center: center,
            radius: knobSize * 0.5,
            startAngle: 135.0 * .pi / 180.0,
            endAngle: 405.0 * .pi / 180.0,
            clockwise: false
        )
        ctx.strokePath()

        if isBipolar {
            // 12 o'clock center detent mark.
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(2.0)
            let topY = center.y - knobSize * 0.5
            ctx.move(to: CGPoint(x: center.x, y: topY - 2.2))
            ctx.addLine(to: CGPoint(x: center.x, y: topY + 2.2))
            ctx.strokePath()
        }

        if isKilled {
            let capR = max(knobSize - 10, 20) * 0.5 + 1.5
            let killRect = CGRect(x: center.x - capR, y: center.y - capR, width: capR * 2, height: capR * 2)
            ctx.setStrokeColor(NSColor(GlassPalette.ledRed).cgColor)
            ctx.setLineWidth(1.75)
            ctx.strokeEllipse(in: killRect)
        }

        if isMIDILearning {
            let midiR = knobSize * 0.5 + 3.0
            let midiRect = CGRect(x: center.x - midiR, y: center.y - midiR, width: midiR * 2, height: midiR * 2)
            ctx.setStrokeColor(NSColor(GlassPalette.ledAmber).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.strokeEllipse(in: midiRect)
        }

        return ctx.makeImage()
    }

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

        // Outer metallic chamfer ring.
        ctx.saveGState()
        ctx.addEllipse(in: fullRect)
        ctx.clip()
        if let chamferGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.white.withAlphaComponent(0.36).cgColor,
                NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0).cgColor,
                NSColor.black.withAlphaComponent(0.80).cgColor
            ] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawLinearGradient(
                chamferGrad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: diameter, y: diameter),
                options: []
            )
        }
        ctx.restoreGState()

        // Inner domed brushed gunmetal cap face.
        let innerRect = fullRect.insetBy(dx: 1.4, dy: 1.4)
        ctx.saveGState()
        ctx.addEllipse(in: innerRect)
        ctx.clip()
        if let bodyGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(srgbRed: 0.27, green: 0.29, blue: 0.35, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 1.0).cgColor,
                NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                bodyGrad,
                startCenter: CGPoint(x: diameter * 0.36, y: diameter * 0.32),
                startRadius: 1,
                endCenter: center,
                endRadius: diameter * 0.55,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Top-left specular crescent rim.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.34).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: innerRect.insetBy(dx: 0.4, dy: 0.4))

        // Center machined dimple.
        let dimpleR: CGFloat = 2.0
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - dimpleR, y: center.y - dimpleR, width: dimpleR * 2, height: dimpleR * 2))

        return ctx.makeImage()
    }
}
