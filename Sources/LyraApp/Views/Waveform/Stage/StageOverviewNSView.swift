import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). One whole-song overview (waveform plan §2 Overviews): the base scrubber from
// `WaveformOverviewView.swift` (the song in the waveform colours, the played part dimmed, the playhead) with the
// stage's markings on top: hot cue lines, the mix window, phrase ticks (projected for songs that have no phrase map
// yet), the magenta end strip (last 30 seconds), and click / drag to jump (the same behaviour as the deck's progress bar).
//
// All layers are static: they move only when the song, the size or the markings change, never per frame.

@MainActor
final class StageOverviewNSView: NSView {
    private(set) var input = StageOverviewInput()
    var onSeek: @MainActor (Double) -> Void = { _ in }
    weak var telemetry: TelemetryStore? {
        didSet { base.configure(deck: input.deck, telemetry: telemetry, overviewSlices: input.legacySlices,
                                fallbackTime: 0, fallbackDuration: input.duration, isPlaying: input.isPlaying) }
    }

    private let base = SmoothScrubberNSView()
    private let overlay = CALayer()
    private let phraseTicks = CAShapeLayer()
    private let projectedTicks = CAShapeLayer()
    private let endStrip = CALayer()
    private let hoverLine = CALayer()
    private let hoverTag = StageTag()

    @MainActor private final class MixLayers {
        let shade = CALayer()
        let start = CALayer()
        let end = CALayer()
        let window: LaneMixWindow
        init(window: LaneMixWindow) {
            self.window = window
            for layer in [shade, start, end] { layer.actions = StageOverviewNSView.noActions }
            shade.backgroundColor = StageColors.cg(white: 1, alpha: window.source == .userPoint ? 0.07 : 0.11)
            start.backgroundColor = StageColors.cg(white: 1, alpha: 0.5)
            end.backgroundColor = StageColors.cg(white: 1, alpha: 0.28)
        }
    }

    private var mixLayers: [MixLayers] = []
    private var cueLayers: [(layer: CALayer, time: Double)] = []
    private var seekingFraction: Double?
    private var hoverFraction: Double?

    private static let noActions: [String: any CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
        "contents": NSNull(), "backgroundColor": NSNull(), "path": NSNull(), "sublayers": NSNull()
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = true
        addSubview(base)

        overlay.actions = Self.noActions
        overlay.zPosition = 10
        root.addSublayer(overlay)

        for ticks in [phraseTicks, projectedTicks] {
            ticks.actions = Self.noActions
            ticks.lineWidth = 1
            ticks.fillColor = nil
            overlay.addSublayer(ticks)
        }
        phraseTicks.strokeColor = StageColors.cg(white: 1, alpha: 0.42)
        projectedTicks.strokeColor = StageColors.cg(white: 1, alpha: 0.2)
        endStrip.actions = Self.noActions
        endStrip.backgroundColor = StageColors.cg(StageColors.endStrip)
        endStrip.zPosition = 3
        endStrip.isHidden = true
        overlay.addSublayer(endStrip)
        hoverLine.actions = Self.noActions
        hoverLine.backgroundColor = StageColors.cg(white: 1, alpha: 0.4)
        hoverLine.isHidden = true
        hoverLine.zPosition = 6
        overlay.addSublayer(hoverLine)
        overlay.addSublayer(hoverTag.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Input

    func apply(_ new: StageOverviewInput) {
        let old = input
        input = new
        base.configure(deck: new.deck, telemetry: telemetry, overviewSlices: new.legacySlices,
                       fallbackTime: 0, fallbackDuration: new.duration, isPlaying: new.isPlaying)
        base.setWaveform(new.waveform.data, style: new.style, tint: new.tint, playedDimming: 0.4,
                         unknownPlaceholder: new.unknownPlaceholder)
        if old.hotCues != new.hotCues { rebuildCues() }
        if old.mixWindows != new.mixWindows { rebuildMixWindows() }
        relayout()
    }

    override func layout() {
        super.layout()
        base.frame = bounds
        relayout()
    }

    /// A paused deck that was seeked has no running display link: move its playhead now.
    func refreshProgress() { base.refreshProgress() }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func noAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func rebuildCues() {
        for entry in cueLayers { entry.layer.removeFromSuperlayer() }
        cueLayers = input.hotCues.map { cue in
            let layer = CALayer()
            layer.actions = Self.noActions
            layer.backgroundColor = StageColors.cg(StageCuePalette.rgb(slot: cue.slot))
            layer.zPosition = 4
            overlay.addSublayer(layer)
            return (layer, cue.positionSeconds)
        }
    }

    private func rebuildMixWindows() {
        for entry in mixLayers {
            entry.shade.removeFromSuperlayer()
            entry.start.removeFromSuperlayer()
            entry.end.removeFromSuperlayer()
        }
        mixLayers = input.mixWindows.map { window in
            let entry = MixLayers(window: window)
            entry.shade.zPosition = 1
            entry.start.zPosition = 2
            entry.end.zPosition = 2
            overlay.addSublayer(entry.shade)
            overlay.addSublayer(entry.start)
            overlay.addSublayer(entry.end)
            return entry
        }
    }

    /// Places every static layer for the current size and markings.
    private func relayout() {
        let width = bounds.width, height = bounds.height
        guard width > 2, height > 2 else { return }
        let duration = input.duration
        noAnimation {
            overlay.frame = bounds
            func x(_ seconds: Double) -> CGFloat {
                guard duration > 0 else { return 0 }
                return CGFloat(min(1, max(0, seconds / duration))) * width
            }

            for entry in cueLayers {
                entry.layer.frame = CGRect(x: min(width - 1.5, x(entry.time)), y: 0, width: 1.5, height: height)
                entry.layer.isHidden = duration <= 0
            }
            for entry in mixLayers {
                let x1 = x(entry.window.startSeconds), x2 = x(entry.window.endSeconds)
                entry.shade.frame = CGRect(x: x1, y: 0, width: max(0, x2 - x1), height: height)
                entry.start.frame = CGRect(x: x1, y: 0, width: 1.5, height: height)
                entry.end.frame = CGRect(x: max(0, x2 - 1), y: 0, width: 1, height: height)
                entry.shade.isHidden = duration <= 0
                entry.start.isHidden = duration <= 0
                entry.end.isHidden = duration <= 0
            }

            // Phrase ticks along the bottom edge (real ones brighter, projected ones fainter).
            let phrases = StageGridLines.phraseTimes(grid: input.grid, phrases: input.phrases, duration: duration)
            let tickHeight = min(5, height * 0.3)
            let path = CGMutablePath()
            for time in phrases.times {
                let px = x(time)
                path.move(to: CGPoint(x: px, y: 0))
                path.addLine(to: CGPoint(x: px, y: tickHeight))
            }
            phraseTicks.frame = bounds
            projectedTicks.frame = bounds
            phraseTicks.path = phrases.projected ? nil : path
            projectedTicks.path = phrases.projected ? path : nil

            // The magenta end strip: the last 30 seconds.
            if let strip = StageOverviewMath.endStrip(duration: duration) {
                let x1 = x(strip.lowerBound)
                endStrip.frame = CGRect(x: x1, y: 0, width: max(0, width - x1), height: min(2.5, height * 0.2))
                endStrip.isHidden = false
            } else {
                endStrip.isHidden = true
            }
            updateHover()
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) {
        (input.duration > 0 ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    private func fraction(of event: NSEvent) -> Double {
        StageOverviewMath.fraction(x: Double(convert(event.locationInWindow, from: nil).x), width: Double(bounds.width))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        hoverFraction = input.duration > 0 ? fraction(of: event) : nil
        noAnimation { updateHover() }
    }

    override func mouseExited(with event: NSEvent) {
        guard seekingFraction == nil else { return }
        hoverFraction = nil
        noAnimation { updateHover() }
    }

    override func mouseDown(with event: NSEvent) {
        guard input.duration > 0 else { return }
        seekingFraction = fraction(of: event)
        noAnimation { updateHover() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard seekingFraction != nil else { return }
        seekingFraction = fraction(of: event)
        noAnimation { updateHover() }
    }

    override func mouseUp(with event: NSEvent) {
        guard seekingFraction != nil else { return }
        let x = Double(convert(event.locationInWindow, from: nil).x)
        seekingFraction = nil
        hoverFraction = input.duration > 0 ? fraction(of: event) : nil
        if let seconds = StageOverviewMath.seekSeconds(x: x, width: Double(bounds.width), duration: input.duration) {
            onSeek(seconds)
        }
        noAnimation { updateHover() }
    }

    /// The hairline and the time under the pointer (or being dragged to).
    private func updateHover() {
        guard input.duration > 0, let fraction = seekingFraction ?? hoverFraction else {
            hoverLine.isHidden = true
            hoverTag.hide()
            return
        }
        let width = bounds.width
        let x = CGFloat(fraction) * width
        hoverLine.isHidden = false
        hoverLine.frame = CGRect(x: min(width - 1, max(0, x)), y: 0, width: 1, height: bounds.height)
        hoverTag.set(WaveformStageMath.clock(fraction * input.duration), scale: backingScale,
                     accent: seekingFraction != nil ? StageColors.cg(input.tint, alpha: 0.9) : nil)
        let tagWidth = hoverTag.size.width
        let left = x + 8 + tagWidth > width - 2 ? x - 8 - tagWidth : x + 8
        hoverTag.place(x: max(2, left), y: max(0, (bounds.height - StageTag.height) / 2))
        hoverTag.show()
    }
}
