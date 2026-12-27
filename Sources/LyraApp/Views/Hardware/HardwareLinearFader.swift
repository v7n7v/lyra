import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

/// What a fader shows on its track.
public enum HardwareLinearFaderKind: Equatable {
    /// From nothing to full (a volume): filled up to the cap.
    case level(NSColor)
    /// Around a middle (the speed, the loudness): filled from the middle to the cap. The middle holds the cap a little.
    case balance
    /// Between the two decks: each half in its deck's colour. The middle holds the cap a little.
    case crossfader(NSColor, NSColor)
}

@MainActor
public struct HardwareLinearFader: NSViewRepresentable {
    public var kind: HardwareLinearFaderKind
    public var value: Float
    public var range: ClosedRange<Float>
    public var defaultValue: Float
    /// > 0: external value changes glide over this long on the render server (used while a transition
    /// drives the fader at 15 Hz, so the cap moves smoothly without per-frame CPU work).
    public var glideSeconds: Double
    public var onLiveChange: (Float, Bool) -> Void

    public init(
        kind: HardwareLinearFaderKind,
        value: Float,
        range: ClosedRange<Float>,
        defaultValue: Float,
        glideSeconds: Double = 0,
        onLiveChange: @escaping (Float, Bool) -> Void
    ) {
        self.kind = kind
        self.value = value
        self.range = range
        self.defaultValue = defaultValue
        self.glideSeconds = glideSeconds
        self.onLiveChange = onLiveChange
    }

    public func makeNSView(context: Context) -> HardwareLinearFaderNSView {
        let view = HardwareLinearFaderNSView(kind: kind, range: range, defaultValue: defaultValue)
        view.onLiveChange = onLiveChange
        view.syncExternalValue(value)
        return view
    }

    public func updateNSView(_ nsView: HardwareLinearFaderNSView, context: Context) {
        nsView.kind = kind
        nsView.range = range
        nsView.defaultValue = defaultValue
        nsView.onLiveChange = onLiveChange
        if !nsView.isDragging && !nsView.isScrolling {
            nsView.syncExternalValue(value, glideSeconds: glideSeconds)
        }
    }
}

@MainActor
public final class HardwareLinearFaderNSView: NSView {
    var kind: HardwareLinearFaderKind { didSet { if kind != oldValue { needsLayout = true } } }
    var range: ClosedRange<Float>
    var defaultValue: Float
    var onLiveChange: ((Float, Bool) -> Void)?

    private(set) var isDragging = false
    var isScrolling: Bool { scrollFinalizeTimer != nil }
    private var currentValue: Float
    private var lastDetentSide: Int = 0
    private var scrollFinalizeTimer: Timer?

    private let trackLayer = CALayer()
    /// The left and the right half of a crossfader's track; the other kinds fill only the first.
    private let fillLayerA = CALayer()
    private let fillLayerB = CALayer()
    private let middleLayer = CALayer()
    private let capLayer = HardwareFaderCapLayer()

    private var holdsMiddle: Bool { if case .level = kind { false } else { true } }

    init(kind: HardwareLinearFaderKind, range: ClosedRange<Float>, defaultValue: Float) {
        self.kind = kind
        self.range = range
        self.defaultValue = defaultValue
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

    public override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = scale
        for sub in [trackLayer, fillLayerA, fillLayerB, middleLayer] {
            sub.contentsScale = scale
        }
    }

    private func setupLayers() {
        guard let root = layer else { return }
        root.masksToBounds = false

        trackLayer.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        middleLayer.backgroundColor = NSColor.white.withAlphaComponent(0.45).cgColor
        for sub in [trackLayer, fillLayerA, fillLayerB, middleLayer, capLayer] { root.addSublayer(sub) }

        updateBackingScale()
    }

    public override func layout() {
        super.layout()
        updateBackingScale()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutTrack()
        layoutPosition()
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
        layoutPosition()
        CATransaction.commit()
    }

    private static let trackHeight: CGFloat = 5

    private var capSize: CGSize {
        let room = max(1, bounds.height)
        if case .crossfader = kind { return CGSize(width: 20, height: min(34, room)) }
        return CGSize(width: 14, height: min(22, room))
    }

    private func layoutTrack() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        let track = CGRect(x: 0, y: b.midY - Self.trackHeight / 2, width: b.width, height: Self.trackHeight)
        trackLayer.frame = track
        for layer in [trackLayer, fillLayerA, fillLayerB] { layer.cornerRadius = Self.trackHeight / 2 }
        middleLayer.isHidden = !holdsMiddle
        middleLayer.frame = CGRect(x: b.midX - 0.5, y: b.midY - 7, width: 1, height: 14)
        capLayer.configure(size: capSize, scale: layer?.contentsScale ?? 2)

        switch kind {
        case .level(let color): fillLayerA.backgroundColor = color.cgColor
        case .balance: fillLayerA.backgroundColor = NSColor(KeyLook.amber).cgColor
        case .crossfader(let a, let b):
            fillLayerA.backgroundColor = a.withAlphaComponent(0.6).cgColor
            fillLayerB.backgroundColor = b.withAlphaComponent(0.6).cgColor
            fillLayerA.frame = CGRect(x: track.minX, y: track.minY, width: track.width / 2, height: track.height)
            fillLayerB.frame = CGRect(x: track.midX, y: track.minY, width: track.width / 2, height: track.height)
        }
        if case .crossfader = kind { fillLayerB.isHidden = false } else { fillLayerB.isHidden = true }
    }

    private func layoutPosition() {
        let b = bounds
        guard b.width > 1, b.height > 1 else { return }
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let norm = Double(min(1, max(0, (currentValue - range.lowerBound) / span)))
        let cap = capSize
        let middle = CGFloat(FaderTravel.capOrigin(norm: norm, trackLength: Double(b.width), capLength: Double(cap.width))) + cap.width / 2
        switch kind {
        case .level: fillLayerA.frame = CGRect(x: 0, y: b.midY - Self.trackHeight / 2, width: middle, height: Self.trackHeight)
        case .balance: fillLayerA.frame = CGRect(x: min(middle, b.midX), y: b.midY - Self.trackHeight / 2, width: abs(middle - b.midX), height: Self.trackHeight)
        case .crossfader: break
        }
        capLayer.position = CGPoint(x: middle, y: b.midY)
    }

    // MARK: - Zero-Latency AppKit Mouse & Scroll Handling

    public override func mouseDown(with event: NSEvent) {
        scrollFinalizeTimer?.invalidate()
        scrollFinalizeTimer = nil
        if event.clickCount == 2 {
            applyInteractiveValue(defaultValue, isFinal: true, forceHaptic: holdsMiddle)
            return
        }
        isDragging = true
        NSCursor.closedHand.set()
        applyPointerEvent(event, isFinal: false)
    }

    public override func mouseDragged(with event: NSEvent) {
        applyPointerEvent(event, isFinal: false)
    }

    public override func mouseUp(with event: NSEvent) {
        isDragging = false
        NSCursor.openHand.set()
        onLiveChange?(currentValue, true)
    }

    public override func scrollWheel(with event: NSEvent) {
        let rawDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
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
        let norm = Float(FaderTravel.norm(forPointer: Double(loc.x), trackLength: Double(bounds.width), capLength: Double(capSize.width)))
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let rawVal = range.lowerBound + norm * span
        applyInteractiveValue(rawVal, isFinal: isFinal, forceHaptic: false)
    }

    private func applyInteractiveValue(_ rawVal: Float, isFinal: Bool, forceHaptic: Bool) {
        var nextVal = clamp(rawVal)
        if holdsMiddle && abs(nextVal - defaultValue) < (range.upperBound - range.lowerBound) * 0.0125 {
            nextVal = defaultValue
        }

        let side = detentSide(for: nextVal)
        if forceHaptic || (holdsMiddle && side != lastDetentSide && (side == 0 || lastDetentSide != 0)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastDetentSide = side
        currentValue = nextVal

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPosition()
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
