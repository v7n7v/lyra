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
                accentColor: NSColor(isKilled ? StudioPalette.red : accentColor),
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

            label
        }
        .opacity(isKilled ? 0.88 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(formatted)
    }

    private var label: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.84))
                .lineLimit(1)
                .fixedSize()
            if isMIDILearning {
                Text("MIDI")
                    .font(.system(size: 7.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 4.5).padding(.vertical, 1)
                    .background(StudioPalette.amber, in: Capsule())
            }
        }
        .frame(height: 16)
    }
}

// MARK: - The knob itself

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

    // A flat disc with a pointer, in a ring that is filled up to the value. All layers stay as they are; a turn only
    // changes how far the ring is filled and rotates the pointer.
    private let ringLayer = CAShapeLayer()
    private let arcLayer = CAShapeLayer()
    private let middleLayer = CALayer()
    private let capLayer = CALayer()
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

        for ring in [ringLayer, arcLayer] {
            ring.fillColor = nil
            ring.lineCap = .round
            ring.lineWidth = Self.ringWidth
            root.addSublayer(ring)
        }
        ringLayer.strokeColor = NSColor.white.withAlphaComponent(0.10).cgColor

        middleLayer.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
        root.addSublayer(middleLayer)

        capLayer.backgroundColor = NSColor(KeyLook.faceHover).cgColor
        capLayer.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        capLayer.borderWidth = 1
        root.addSublayer(capLayer)

        pointerPivotLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pointerBarLayer.cornerRadius = 1.2
        pointerPivotLayer.addSublayer(pointerBarLayer)
        root.addSublayer(pointerPivotLayer)

        // Pure CALayer floating value readout badge (0 SwiftUI state diffs, 0 CABackdropLayer).
        badgeBgLayer.zPosition = 30
        badgeBgLayer.backgroundColor = NSColor(srgbRed: 0.05, green: 0.055, blue: 0.066, alpha: 1).cgColor
        badgeBgLayer.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        badgeBgLayer.borderWidth = 1
        badgeBgLayer.cornerRadius = KeyLook.smallRadius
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
            layoutKnob(force: true)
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

        layoutKnob(force: false)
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

    private static let ringWidth: CGFloat = 3.5

    private func layoutKnob(force: Bool) {
        let w = bounds.width, h = bounds.height
        guard w > 4, h > 4 else { return }
        let color = accentColor.usingColorSpace(.sRGB) ?? accentColor
        let key = "\(Int(w))x\(Int(h))_\(Int(knobSize))_\(isBipolar)_\(isKilled)_\(isMIDILearning)_\(color.redComponent)_\(color.greenComponent)_\(color.blueComponent)"
        guard force || key != lastStaticKey else { return }
        lastStaticKey = key

        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let radius = knobSize * 0.5
        let capSize = max(knobSize - 13, 18)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ring = CGMutablePath()
        ring.addArc(center: center, radius: radius,
                    startAngle: KnobRingGeometry.startDegrees * .pi / 180,
                    endAngle: (KnobRingGeometry.startDegrees + KnobRingGeometry.sweepDegrees) * .pi / 180, clockwise: false)
        for layer in [ringLayer, arcLayer] {
            layer.frame = bounds
            layer.path = ring
        }
        arcLayer.strokeColor = color.cgColor

        // Where nothing is changed: the middle of a knob that turns both ways.
        middleLayer.isHidden = !isBipolar
        middleLayer.frame = CGRect(x: center.x - 0.75, y: center.y - radius - 3, width: 1.5, height: 6)

        capLayer.frame = CGRect(x: center.x - capSize / 2, y: center.y - capSize / 2, width: capSize, height: capSize)
        capLayer.cornerRadius = capSize / 2
        capLayer.borderColor = (isMIDILearning ? NSColor(StudioPalette.amber) : NSColor.white.withAlphaComponent(0.10)).cgColor

        pointerPivotLayer.bounds = CGRect(x: 0, y: 0, width: capSize, height: capSize)
        pointerPivotLayer.position = center
        pointerBarLayer.frame = CGRect(x: capSize / 2 - 1.25, y: capSize * 0.12, width: 2.5, height: capSize * 0.32)
        pointerBarLayer.backgroundColor = (isKilled ? NSColor(StudioPalette.red) : NSColor.white.withAlphaComponent(0.94)).cgColor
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
        pointerPivotLayer.transform = CATransform3DMakeRotation(angleRad, 0, 0, 1)
        CATransaction.commit()
    }
}
