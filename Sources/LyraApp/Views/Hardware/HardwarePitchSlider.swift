import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E5 (wave 1). The deck tempo fader (moved out of DeckView in C0). See docs/plans/overhaul-ownership.md.

// MARK: - Native 120Hz CALayer Pitch Slider (zero NSSliderCell modal tracking loop)

@MainActor
struct HardwarePitchSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double> = 0.85...1.15
    var defaultValue: Double = 1.0
    var accentColor: NSColor
    var onLiveChange: (Double, Bool) -> Void

    func makeNSView(context: Context) -> HardwarePitchSliderNSView {
        let view = HardwarePitchSliderNSView()
        view.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            accentColor: accentColor,
            onLiveChange: onLiveChange
        )
        return view
    }

    func updateNSView(_ nsView: HardwarePitchSliderNSView, context: Context) {
        nsView.configure(
            value: value,
            range: range,
            defaultValue: defaultValue,
            accentColor: accentColor,
            onLiveChange: onLiveChange
        )
    }
}

@MainActor
final class HardwarePitchSliderNSView: NSView {
    // No tick scale here: the tempo fader's `SlotTickScale` is placed beside it by the deck. The centre mark is
    // the 1.000x detent, not a scale.
    private let trackLayer = CALayer()
    private let trackLipLayer = CALayer()
    private let centerTickLayer = CALayer()
    private let fillLayer = CALayer()
    /// The Mixxx-style cap (static layers, rasterized); only its position changes.
    private let thumbLayer = HardwareFaderCapLayer()

    private var value: Double = 1.0
    private var range: ClosedRange<Double> = 0.85...1.15
    private var defaultValue: Double = 1.0
    private var accentColor: NSColor = .systemBlue
    private var onLiveChange: ((Double, Bool) -> Void)?

    private var isDragging: Bool = false
    private var lastSideOfCenter: Int = 0
    private var scrollEndTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        scrollEndTimer?.invalidate()
        scrollEndTimer = nil
    }

    override func layout() {
        super.layout()
        layoutSliderLayers()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
    }

    func configure(
        value: Double,
        range: ClosedRange<Double>,
        defaultValue: Double,
        accentColor: NSColor,
        onLiveChange: @escaping (Double, Bool) -> Void
    ) {
        self.range = range
        self.defaultValue = defaultValue
        self.accentColor = accentColor
        self.onLiveChange = onLiveChange
        if !isDragging {
            self.value = min(range.upperBound, max(range.lowerBound, value))
            self.lastSideOfCenter = sideOfCenter(for: self.value)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.backgroundColor = accentColor.withAlphaComponent(0.85).cgColor
        layoutSliderLayers()
        CATransaction.commit()
    }

    private func setupLayers() {
        guard let root = layer else { return }

        trackLipLayer.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        root.addSublayer(trackLipLayer)

        trackLayer.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        trackLayer.borderWidth = 0.75
        trackLayer.borderColor = NSColor.black.cgColor
        root.addSublayer(trackLayer)

        centerTickLayer.backgroundColor = NSColor.white.withAlphaComponent(0.42).cgColor
        root.addSublayer(centerTickLayer)

        fillLayer.backgroundColor = accentColor.withAlphaComponent(0.85).cgColor
        root.addSublayer(fillLayer)

        root.addSublayer(thumbLayer)
    }

    private func layoutSliderLayers() {
        let w = max(24, bounds.width)
        let h = max(14, bounds.height)
        let thumbW = Self.thumbWidth
        let thumbH: CGFloat = min(h - 2, 16)
        let trackH: CGFloat = 5
        let pad = thumbW * 0.5
        let usableW = max(1, w - thumbW)
        let cy = h * 0.5
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let px = 1 / scale

        trackLayer.frame = CGRect(x: pad, y: cy - trackH * 0.5, width: usableW, height: trackH)
        trackLayer.cornerRadius = trackH * 0.5
        trackLipLayer.frame = trackLayer.frame.offsetBy(dx: px, dy: -px)
        trackLipLayer.cornerRadius = trackH * 0.5

        let span = max(0.0001, range.upperBound - range.lowerBound)
        let centerNorm = CGFloat((defaultValue - range.lowerBound) / span)
        let valNorm = CGFloat((value - range.lowerBound) / span)
        let centerX = pad + centerNorm * usableW
        let thumbX = pad + valNorm * usableW

        centerTickLayer.frame = CGRect(x: centerX - 0.5, y: cy - 6.5, width: 1, height: 13)

        let fillMinX = min(centerX, thumbX)
        let fillW = abs(thumbX - centerX)
        fillLayer.frame = CGRect(x: fillMinX, y: cy - 1.5, width: max(0, fillW), height: 3.0)
        fillLayer.cornerRadius = 1.5

        thumbLayer.configure(size: CGSize(width: thumbW, height: thumbH), style: .tempo, scale: scale)
        thumbLayer.position = CGPoint(x: thumbX, y: cy)
    }

    private static let thumbWidth: CGFloat = 14

    private func sideOfCenter(for v: Double) -> Int {
        if v < defaultValue - 0.002 { return -1 }
        if v > defaultValue + 0.002 { return 1 }
        return 0
    }

    private func applyValue(_ candidate: Double, isFinal: Bool) {
        var clamped = min(range.upperBound, max(range.lowerBound, candidate))
        // Subtle magnetic center snap within ±0.003 of 1.000×
        if abs(clamped - defaultValue) < 0.003 {
            clamped = defaultValue
        }
        let newSide = sideOfCenter(for: clamped)
        if newSide != lastSideOfCenter && (newSide == 0 || (lastSideOfCenter != 0 && newSide == -lastSideOfCenter)) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        lastSideOfCenter = newSide
        value = clamped

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSliderLayers()
        CATransaction.commit()

        onLiveChange?(clamped, isFinal)
    }

    private func valueFromPoint(_ point: NSPoint) -> Double {
        let norm = FaderTravel.norm(forPointer: Double(point.x), trackLength: Double(bounds.width), capLength: Double(Self.thumbWidth))
        return range.lowerBound + norm * (range.upperBound - range.lowerBound)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            applyValue(defaultValue, isFinal: true)
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            return
        }
        isDragging = true
        window?.invalidateCursorRects(for: self)
        NSCursor.closedHand.set()
        let pt = convert(event.locationInWindow, from: nil)
        applyValue(valueFromPoint(pt), isFinal: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        applyValue(valueFromPoint(pt), isFinal: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        window?.invalidateCursorRects(for: self)
        NSCursor.openHand.set()
        applyValue(value, isFinal: true)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            ? Double(event.scrollingDeltaX)
            : Double(event.scrollingDeltaY)
        guard abs(delta) > 0.0001 else { return }
        let step = (range.upperBound - range.lowerBound) * 0.0025
        applyValue(value + delta * step, isFinal: false)
        scrollEndTimer?.invalidate()
        scrollEndTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onLiveChange?(self.value, true)
            }
        }
    }
}
