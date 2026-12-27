import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). One lane of the waveform stage (waveform plan §2 Layout / Markings / Zoom, §5
// Interaction): E4's tile lane underneath, and on top of it the marking layers (beat, bar and phrase lines with bar
// numbers, hot cue flags, the loop band, the AI DJ mix window with its tag, breakdown tags), the fixed playhead and the
// pointer interactions.
//
// Nothing here draws per frame. The marking layers live in one container whose position is set from the same display-link
// turn as the waveform strip (`WaveformTileLaneNSView.onFrame`); lines and flags are plain `CALayer`s created or recycled
// only when the visible range, zoom or data change. Light rule: no glow, bloom, halo or shadow anywhere: the lines are
// thin flat fills and the flags are flat colour.

/// A small rounded label on the lane (mix window tag, breakdown tag, hover readout).
@MainActor
final class StageTag {
    let layer = CALayer()
    private let text = CATextLayer()
    private(set) var size: CGSize = .zero
    private var current = ""
    private var currentScale: CGFloat = 0
    private var currentAccent: CGColor?

    static let height: CGFloat = 17
    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

    init() {
        layer.cornerRadius = 4
        layer.borderWidth = 0.75
        layer.zPosition = 30
        layer.isHidden = true
        layer.actions = StageTag.noActions
        text.alignmentMode = .left
        text.truncationMode = .none
        text.isWrapped = false
        text.actions = StageTag.noActions
        layer.addSublayer(text)
    }

    private static let noActions: [String: any CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
        "contents": NSNull(), "string": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull()
    ]

    /// Sets the text (and re-measures) only when it changed.
    func set(_ string: String, scale: CGFloat, accent: CGColor? = nil) {
        guard string != current || scale != currentScale || accent != currentAccent else { return }
        current = string
        currentScale = scale
        currentAccent = accent
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: NSColor(white: 1, alpha: 0.92)
        ]
        let width = ceil((string as NSString).size(withAttributes: attributes).width)
        size = CGSize(width: width + 12, height: Self.height)
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.backgroundColor = StageColors.cg(white: 0, alpha: 0.8)
        layer.borderColor = accent ?? StageColors.cg(white: 1, alpha: 0.16)
        layer.contentsScale = scale
        text.contentsScale = scale
        text.frame = CGRect(x: 6, y: 1.5, width: width + 4, height: 14)
        text.string = NSAttributedString(string: string, attributes: attributes)
    }

    func place(x: CGFloat, y: CGFloat) {
        layer.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    func hide() { if !layer.isHidden { layer.isHidden = true } }
    func show() { if layer.isHidden { layer.isHidden = false } }
}

@MainActor
final class StageLaneNSView: NSView {
    // MARK: Public

    private(set) var input = StageLaneInput()
    var actions = StageLaneActions()
    weak var telemetry: TelemetryStore? {
        didSet { tileLane.telemetry = telemetry }
    }

    let tileLane: WaveformTileLaneNSView

    /// Carries the marking layers. A view of its own over the waveform: a view that draws itself into a picture ignores the
    /// layers' `zPosition` and would put the waveform over them.
    private final class MarksView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private let marks = MarksView()

    // MARK: Layers

    /// Moves with the song (strip coordinates, origin at `base`).
    private let container = CALayer()
    /// Fixed to the lane: playhead, tags, hover.
    private let pinned = CALayer()
    private let playheadLine = CALayer()
    private let playheadTriangle = CAShapeLayer()
    private let hoverLine = CALayer()
    private let hoverTag = StageTag()
    private let breakdownTag = StageTag()
    private let loopBand = CALayer()
    private let loopEdgeIn = CALayer()
    private let loopEdgeOut = CALayer()

    @MainActor final class LineEntry {
        let layer = CALayer()
        let number = CATextLayer()
        var kind: StageLineKind = .beat
        var numberText: String?
        init() {
            layer.actions = StageLaneNSView.noActions
            number.actions = StageLaneNSView.noActions
            number.alignmentMode = .left
            number.isWrapped = false
            number.truncationMode = .none
            number.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
            number.fontSize = 9
            number.foregroundColor = StageColors.cg(white: 1, alpha: 0.52)
            layer.addSublayer(number)
        }
    }

    @MainActor final class CueEntry {
        let line = CALayer()
        let flag = CAShapeLayer()
        let number = CATextLayer()
        let slot: Int
        let time: Double
        init(slot: Int, time: Double, color: WaveformRGB) {
            self.slot = slot
            self.time = time
            let cgColor = StageColors.cg(color)
            line.backgroundColor = cgColor
            line.actions = StageLaneNSView.noActions
            flag.actions = StageLaneNSView.noActions
            flag.fillColor = cgColor
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 14, y: 0))
            path.addLine(to: CGPoint(x: 11, y: 5.5))
            path.addLine(to: CGPoint(x: 14, y: 11))
            path.addLine(to: CGPoint(x: 0, y: 11))
            path.closeSubpath()
            flag.path = path
            number.actions = StageLaneNSView.noActions
            number.string = "\(slot + 1)"
            number.font = NSFont.systemFont(ofSize: 8, weight: .heavy)
            number.fontSize = 8
            number.foregroundColor = StageColors.cg(white: 0, alpha: 0.82)
            number.alignmentMode = .center
            number.frame = CGRect(x: 0, y: 0.5, width: 11, height: 10)
            flag.addSublayer(number)
        }
    }

    @MainActor final class MixEntry {
        let role: LaneMixWindow.Role
        var window: LaneMixWindow
        let shade = CALayer()
        let startEdge = CALayer()
        let endEdge = CALayer()
        /// Joins the two edges along the bottom, where the label sits.
        let bar = CALayer()
        let tag = StageTag()

        var layers: [CALayer] { [shade, bar, startEdge, endEdge] }
        init(window: LaneMixWindow) {
            self.role = window.role
            self.window = window
            for layer in layers { layer.actions = StageLaneNSView.noActions }
        }
    }

    static let noActions: [String: any CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
        "contents": NSNull(), "string": NSNull(), "backgroundColor": NSNull(), "path": NSNull(), "sublayers": NSNull()
    ]

    // MARK: State

    private var lineEntries: [Int: LineEntry] = [:]
    private var freeLines: [LineEntry] = []
    private var cueEntries: [CueEntry] = []
    private var mixEntries: [LaneMixWindow.Role: MixEntry] = [:]
    /// The start edge being dragged (or just dropped), by role, in song seconds.
    var mixOverride: [LaneMixWindow.Role: Double] = [:]
    private var breakdowns: [WaveformBreakdown] = []
    private var breakdownTask: Task<Void, Never>?

    /// Song time at the strip origin (re-based like the tile strip so coordinates stay small).
    private var base: Double = 0
    private var coverCenter: Double?
    var lastTime: Double = 0
    private var tileLayout = WaveformTileLayout(widthPoints: 1, visibleSeconds: 16)
    private var geometryKey = ""
    private var lastTagSecond = Int.min
    private var isBlinking = false
    var hoverX: CGFloat?
    var zoomAccumulator = ZoomGestureAccumulator()

    // Interaction state (see StageLaneNSView+Interaction.swift).
    enum DragMode {
        case lane(startX: CGFloat, grabbedTime: Double, lastSend: CFTimeInterval, lastTarget: Double, moved: Bool)
        case edge(role: LaneMixWindow.Role, seconds: Double)
        /// The edge of a mix that is on.
        case fixedEdge
    }
    var drag: DragMode?

    // MARK: Init

    init(deck: DeckID, telemetry: TelemetryStore?) {
        self.tileLane = WaveformTileLaneNSView(deck: deck, telemetry: telemetry)
        self.telemetry = telemetry
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = true
        root.actions = StageLaneNSView.noActions
        addSubview(tileLane)
        marks.wantsLayer = true
        marks.layerContentsRedrawPolicy = .never
        marks.layer?.actions = StageLaneNSView.noActions
        addSubview(marks)

        container.anchorPoint = .zero
        container.actions = StageLaneNSView.noActions
        container.zPosition = 20
        marks.layer?.addSublayer(container)
        for layer in [loopBand, loopEdgeIn, loopEdgeOut] {
            layer.actions = StageLaneNSView.noActions
            layer.isHidden = true
            container.addSublayer(layer)
        }

        pinned.anchorPoint = .zero
        pinned.actions = StageLaneNSView.noActions
        pinned.zPosition = 40
        marks.layer?.addSublayer(pinned)

        playheadLine.backgroundColor = StageColors.cg(white: 1, alpha: 1)
        playheadLine.actions = StageLaneNSView.noActions
        playheadLine.zPosition = 5
        playheadTriangle.actions = StageLaneNSView.noActions
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: 0, y: 6))
        triangle.addLine(to: CGPoint(x: 10, y: 6))
        triangle.addLine(to: CGPoint(x: 5, y: 0))
        triangle.closeSubpath()
        playheadTriangle.path = triangle
        playheadTriangle.zPosition = 6
        hoverLine.backgroundColor = StageColors.cg(white: 1, alpha: 0.30)
        hoverLine.actions = StageLaneNSView.noActions
        hoverLine.isHidden = true
        pinned.addSublayer(hoverLine)
        pinned.addSublayer(playheadLine)
        pinned.addSublayer(playheadTriangle)
        pinned.addSublayer(breakdownTag.layer)
        pinned.addSublayer(hoverTag.layer)

        tileLane.onFrame = { [weak self] time, moving in
            MainActor.assumeIsolated { self?.tickFrame(time: time, moving: moving) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        breakdownTask?.cancel()
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Input

    func apply(_ new: StageLaneInput) {
        let old = input
        input = new
        tileLane.setPlayback(isPlaying: new.isPlaying, fallbackTime: 0, playheadFraction: 0.5)
        tileLane.setUnknownPlaceholder(new.presentation.showsUnknownPlaceholder)
        tileLane.update(data: new.waveform.data, style: new.style, tint: new.tint,
                        visibleSeconds: new.visibleSongSeconds, playedDimming: 0.4)

        // Only a change of grid, phrases, duration, bar-number setting or waveform availability invalidates the line
        // layers. A zoom or rate change (visibleSongSeconds) just moves them: lines are keyed by beat index, so the
        // existing layers (and their already rendered bar numbers) are repositioned, never recycled.
        var linesChanged = false
        if old.grid != new.grid || old.phrases != new.phrases || old.duration != new.duration
            || old.showBarNumbers != new.showBarNumbers
            || old.showsMarkings != new.showsMarkings || old.hasSong != new.hasSong {
            linesChanged = true
        }
        if old.waveform != new.waveform || old.grid != new.grid { restartBreakdownDetection() }
        if linesChanged { clearLines() }
        if old.hotCues != new.hotCues { rebuildCues() }
        if old.mixWindows != new.mixWindows {
            mixOverride.removeAll()
            rebuildMixWindows()
        }
        if case .edge(let role, _)? = drag, let entry = mixEntries[role], isFixed(entry) {
            // The mix began while you were moving it.
            drag = .fixedEdge
            mixOverride.removeAll()
            showDragReadout(ConsoleWords.mixIsOn, atX: hoverLine.frame.minX)
        }
        if old.loop != new.loop { rebuildLoop() }
        playheadTriangle.fillColor = StageColors.cg(new.tint)
        reconfigureGeometry(force: linesChanged)
        tickFrame(time: lastTime, moving: false)
    }

    // MARK: Geometry

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }
    private var secondsPerPoint: Double { input.visibleSongSeconds / Double(max(1, bounds.width)) }

    override func layout() {
        super.layout()
        tileLane.frame = bounds
        marks.frame = bounds
        reconfigureGeometry(force: false)
        tickFrame(time: lastTime, moving: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reconfigureGeometry(force: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reconfigureGeometry(force: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Re-places everything that depends on the lane size, zoom or screen scale.
    private func reconfigureGeometry(force: Bool) {
        let size = bounds.size
        guard size.width > 2, size.height > 2 else { return }
        let scale = backingScale
        let key = "\(size.width)x\(size.height)|\(scale)|\(input.visibleSongSeconds)"
        guard force || key != geometryKey else { return }
        geometryKey = key
        tileLayout = WaveformTileLayout(widthPoints: Double(size.width), visibleSeconds: input.visibleSongSeconds,
                                        scale: Double(scale), playheadFraction: 0.5)
        noAnimation {
            container.bounds = CGRect(origin: .zero, size: size)
            pinned.frame = bounds
            let x = (size.width * 0.5 * scale).rounded() / scale
            playheadLine.frame = CGRect(x: x - 1, y: 0, width: 2, height: size.height)
            playheadTriangle.frame = CGRect(x: x - 5, y: size.height - 6, width: 10, height: 6)
            for entry in lineEntries.values { entry.layer.contentsScale = scale; entry.number.contentsScale = scale }
            repositionAll()
        }
    }

    private func snap(_ value: Double) -> CGFloat {
        let scale = backingScale
        return CGFloat((value * Double(scale)).rounded() / Double(scale))
    }

    /// x (strip coordinates) of song time `seconds`.
    private func stripX(_ seconds: Double) -> Double { (seconds - base) / secondsPerPoint }

    /// x (lane coordinates) of song time `seconds` while the playhead is at `time`.
    func laneX(_ seconds: Double, time: Double? = nil) -> CGFloat {
        let t = time ?? lastTime
        return bounds.width / 2 + CGFloat((seconds - t) / secondsPerPoint)
    }

    func time(atX x: CGFloat) -> Double {
        WaveformStageMath.time(atX: Double(x), width: Double(bounds.width), currentTime: lastTime,
                               visibleSongSeconds: input.visibleSongSeconds)
    }

    // MARK: Frame

    /// Called by the tile lane in its display-link turn: moves the marking container and updates the pinned layers.
    private func tickFrame(time: Double, moving: Bool) {
        lastTime = time
        guard bounds.width > 2, bounds.height > 2 else { return }
        noAnimation {
            if tileLayout.needsRebase(time: time, base: base) {
                base = time
                coverCenter = nil
                repositionAll()
            }
            if coverCenter == nil || abs(time - (coverCenter ?? time)) > 0.5 * input.visibleSongSeconds {
                layoutLines(around: time)
            }
            container.position = CGPoint(x: tileLayout.stripOrigin(atTime: time, base: base), y: 0)
            // While the old live lane stands in (its time axis differs) the markings wait; a stream not learned yet
            // shows them over the placeholder line.
            container.isHidden = !input.showsMarkings
            playheadLine.isHidden = !input.showsPlayhead
            playheadTriangle.isHidden = !input.showsPlayhead
            updatePinned(time: time)
        }
    }

    // MARK: Lines

    private func clearLines() {
        for entry in lineEntries.values { recycle(entry) }
        lineEntries.removeAll()
        coverCenter = nil
    }

    private func recycle(_ entry: LineEntry) {
        entry.layer.removeFromSuperlayer()
        entry.numberText = nil
        freeLines.append(entry)
    }

    private func color(for kind: StageLineKind) -> CGColor {
        switch kind {
        case .beat: return StageColors.cg(white: 1, alpha: 0.07)
        case .bar: return StageColors.cg(white: 1, alpha: 0.18)
        case .phrase: return StageColors.cg(white: 1, alpha: 0.30)
        }
    }

    private func layoutLines(around time: Double) {
        guard bounds.width > 2 else { return }
        guard input.showsMarkings else {
            for entry in lineEntries.values { recycle(entry) }
            lineEntries.removeAll()
            coverCenter = time
            return
        }
        let visible = input.visibleSongSeconds
        let range = (time - 1.5 * visible)...(time + 1.5 * visible)
        coverCenter = time
        let scale = backingScale
        let height = bounds.height
        let hairline = 1 / scale
        var needed = Set<Int>()

        func entry(for key: Int) -> LineEntry {
            if let existing = lineEntries[key] { return existing }
            let new = freeLines.popLast() ?? LineEntry()
            new.layer.contentsScale = scale
            new.number.contentsScale = scale
            container.insertSublayer(new.layer, at: 0)
            lineEntries[key] = new
            return new
        }

        func place(_ entry: LineEntry, kind: StageLineKind, time lineTime: Double, number: String?) {
            if entry.kind != kind || entry.layer.backgroundColor == nil {
                entry.kind = kind
                entry.layer.backgroundColor = color(for: kind)
            }
            let x = snap(stripX(lineTime))
            entry.layer.frame = CGRect(x: x, y: 0, width: hairline, height: height)
            if let number, input.showBarNumbers {
                if entry.numberText != number {
                    entry.numberText = number
                    entry.number.string = number
                }
                entry.number.frame = CGRect(x: 4, y: height - 13, width: 30, height: 11)
                entry.number.isHidden = false
            } else {
                entry.numberText = nil
                entry.number.isHidden = true
            }
        }

        if let grid = input.grid, grid.bpm > 0, grid.bpm.isFinite {
            let beatPoints = grid.secondsPerBeat / max(secondsPerPoint, 1e-9)
            let barPoints = beatPoints * Double(grid.beatsPerBar)
            var labelStride = 1
            while labelStride < 16, barPoints * Double(labelStride) < 34 { labelStride *= 2 }
            let lines = StageGridLines.lines(grid: grid, phrases: input.phrases, range: range, duration: input.duration)
            for line in lines {
                if line.kind == .beat, beatPoints < 4 { continue }
                needed.insert(line.beatIndex)
                var number: String?
                if let bar = line.barNumber, (bar - 1) % labelStride == 0 { number = "\(bar)" }
                place(entry(for: line.beatIndex), kind: line.kind, time: line.time, number: number)
            }
        } else if input.duration > 0 {
            let ticks = StageGridLines.timeTicks(range: range, visibleSeconds: visible, duration: input.duration)
            for tick in ticks {
                let key = 1_000_000_000 + tick.index
                needed.insert(key)
                place(entry(for: key), kind: tick.isMajor ? .bar : .beat, time: tick.time, number: tick.label)
            }
        }
        for (key, entry) in lineEntries where !needed.contains(key) {
            recycle(entry)
            lineEntries[key] = nil
        }
    }

    // MARK: Cues, loop, mix window

    private func rebuildCues() {
        for entry in cueEntries {
            entry.line.removeFromSuperlayer()
            entry.flag.removeFromSuperlayer()
        }
        cueEntries = input.hotCues.map { cue in
            let entry = CueEntry(slot: cue.slot, time: cue.positionSeconds, color: StageCuePalette.rgb(slot: cue.slot))
            entry.line.zPosition = 3
            entry.flag.zPosition = 4
            container.addSublayer(entry.line)
            container.addSublayer(entry.flag)
            entry.number.contentsScale = backingScale
            return entry
        }
        noAnimation { positionCues() }
    }

    private func positionCues() {
        let height = bounds.height
        let scale = backingScale
        for entry in cueEntries {
            let x = snap(stripX(entry.time))
            entry.line.frame = CGRect(x: x, y: 0, width: 1.5, height: height)
            entry.flag.frame = CGRect(x: x, y: height - 12, width: 14, height: 11)
            entry.number.contentsScale = scale
        }
    }

    private func rebuildLoop() {
        let visible = input.loop != nil
        for layer in [loopBand, loopEdgeIn, loopEdgeOut] { layer.isHidden = !visible }
        let tint = StageColors.cg(input.tint, alpha: 0.18)
        loopBand.backgroundColor = tint
        loopEdgeIn.backgroundColor = StageColors.cg(input.tint, alpha: 0.7)
        loopEdgeOut.backgroundColor = StageColors.cg(input.tint, alpha: 0.7)
        noAnimation { positionLoop() }
    }

    private func positionLoop() {
        guard let loop = input.loop else { return }
        let x1 = snap(stripX(loop.startSeconds)), x2 = snap(stripX(loop.endSeconds))
        loopBand.frame = CGRect(x: x1, y: 0, width: max(1, x2 - x1), height: bounds.height)
        loopEdgeIn.frame = CGRect(x: x1, y: 0, width: 1.5, height: bounds.height)
        loopEdgeOut.frame = CGRect(x: x2 - 1.5, y: 0, width: 1.5, height: bounds.height)
    }

    private func rebuildMixWindows() {
        for entry in mixEntries.values {
            entry.layers.forEach { $0.removeFromSuperlayer() }
            entry.tag.layer.removeFromSuperlayer()
        }
        mixEntries.removeAll()
        for window in input.mixWindows {
            let entry = MixEntry(window: window)
            // Clear at a glance: a light veil with a bar under it. A place the user set for some later mix is quieter.
            let userPoint = window.source == .userPoint
            entry.shade.backgroundColor = StageColors.cg(white: 1, alpha: userPoint ? 0.07 : 0.13)
            entry.bar.backgroundColor = StageColors.cg(white: 1, alpha: userPoint ? 0.45 : 0.85)
            entry.startEdge.backgroundColor = StageColors.cg(white: 1, alpha: userPoint ? 0.6 : 0.85)
            entry.endEdge.backgroundColor = StageColors.cg(white: 1, alpha: userPoint ? 0.35 : 0.6)
            entry.shade.zPosition = 1
            for layer in [entry.bar, entry.startEdge, entry.endEdge] { layer.zPosition = 2 }
            entry.layers.forEach(container.addSublayer)
            pinned.addSublayer(entry.tag.layer)
            mixEntries[window.role] = entry
        }
        lastTagSecond = Int.min
        noAnimation { positionMixWindows() }
    }

    /// The start of a window as drawn: the dragged value while dragging.
    func startSeconds(of entry: MixEntry) -> Double { mixOverride[entry.role] ?? entry.window.startSeconds }

    func positionMixWindows() {
        let height = bounds.height
        for entry in mixEntries.values {
            let start = startSeconds(of: entry)
            let length = max(0, entry.window.endSeconds - entry.window.startSeconds)
            let x1 = snap(stripX(start)), x2 = snap(stripX(start + length))
            entry.shade.frame = CGRect(x: x1, y: 0, width: max(0, x2 - x1), height: height)
            entry.bar.frame = CGRect(x: x1, y: 0, width: max(0, x2 - x1), height: 3)
            entry.startEdge.frame = CGRect(x: x1, y: 0, width: 1.5, height: height)
            entry.endEdge.frame = CGRect(x: x2 - 1, y: 0, width: 1, height: height)
        }
    }

    private func repositionAll() {
        positionCues()
        positionLoop()
        positionMixWindows()
        let scale = backingScale
        for (_, entry) in lineEntries { entry.layer.contentsScale = scale }
        // Lines are keyed by beat index; their x depends on the base and the zoom. Re-place the existing entries
        // (frames only, no text re-rendering) and let layoutLines recycle the keys that are no longer needed.
        coverCenter = nil
        if lastTime.isFinite { layoutLines(around: lastTime) }
    }

    // MARK: Breakdowns

    private func restartBreakdownDetection() {
        breakdownTask?.cancel()
        breakdowns = []
        guard let data = input.waveform.data, !data.isEmpty else { return }
        let grid = input.grid
        breakdownTask = Task.detached(priority: .utility) { [weak self] in
            let found = BreakdownDetector.detect(data: data, grid: grid)
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                self?.breakdowns = found
            }
        }
    }

    // MARK: Pinned layers

    private func updatePinned(time: Double) {
        let width = bounds.width
        let height = bounds.height
        let scale = backingScale

        // Tags: the mix windows first, then the breakdown, never on top of each other.
        guard input.showsMarkings else {
            for entry in mixEntries.values { entry.tag.hide() }
            breakdownTag.hide()
            hoverLine.isHidden = true
            hoverTag.hide()
            return
        }
        let second = Int((time * 2).rounded(.down))
        let refreshText = second != lastTagSecond
        if refreshText { lastTagSecond = second }
        var placed: [(left: CGFloat, right: CGFloat, level: Int)] = []
        let levels = height >= 64 ? 2 : 1

        func put(_ tag: StageTag, desiredLeft: CGFloat) {
            let tagWidth = tag.size.width
            let left = min(max(desiredLeft, 5), max(5, width - tagWidth - 5))
            let right = left + tagWidth
            var level = 0
            while level < levels {
                let clash = placed.contains { $0.level == level && left < $0.right + 4 && right > $0.left - 4 }
                if !clash { break }
                level += 1
            }
            guard level < levels else { tag.hide(); return }
            placed.append((left, right, level))
            tag.place(x: left, y: 4 + CGFloat(level) * (StageTag.height + 3))
            tag.show()
        }

        let orderedMix = mixEntries.values.sorted { startSeconds(of: $0) < startSeconds(of: $1) }
        for entry in orderedMix {
            let start = startSeconds(of: entry)
            let length = max(0, entry.window.endSeconds - entry.window.startSeconds)
            let left = laneX(start, time: time)
            let right = laneX(start + length, time: time)
            var isDragged = false   // the readout at the pointer says where it goes
            if case .edge(entry.role, _)? = drag { isDragged = true }
            guard right > 0, left < width, !isDragged else { entry.tag.hide(); continue }
            if refreshText || entry.tag.layer.isHidden || mixOverride[entry.role] != nil {
                var shown = entry.window
                shown.startSeconds = start
                shown.endSeconds = start + length
                let text = ConsoleWords.mixTag(for: shown, deck: input.deck, position: time, rate: input.rate)
                entry.tag.set(text, scale: scale)
            }
            put(entry.tag, desiredLeft: left + 5)
        }

        // The breakdown tag follows the first breakdown that is on screen.
        let visibleStart = time - Double(width) / 2 * secondsPerPoint
        let visibleEnd = time + Double(width) / 2 * secondsPerPoint
        if let breakdown = breakdowns.first(where: { $0.endSeconds > visibleStart && $0.startSeconds < visibleEnd }) {
            breakdownTag.set(ConsoleWords.breakdownTag(breakdown), scale: scale)
            put(breakdownTag, desiredLeft: laneX(breakdown.startSeconds, time: time) + 5)
        } else {
            breakdownTag.hide()
        }

        // The playhead triangle blinks in the last 15 seconds.
        let blink = StageOverviewMath.isBlinking(position: time, duration: input.duration, isPlaying: input.isPlaying)
        if blink != isBlinking {
            isBlinking = blink
            if blink {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 1
                animation.toValue = 0.1
                animation.duration = 0.45
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                playheadTriangle.add(animation, forKey: "blink")
            } else {
                playheadTriangle.removeAnimation(forKey: "blink")
            }
        }

        updateHover(time: time)
    }

    private func updateHover(time: Double) {
        guard drag == nil, let x = hoverX, x >= 0, x <= bounds.width else {
            if drag == nil, !hoverLine.isHidden { hoverLine.isHidden = true; hoverTag.hide() }
            return
        }
        hoverLine.isHidden = false
        hoverLine.frame = CGRect(x: snap(Double(x)), y: 0, width: 1 / backingScale, height: bounds.height)
        let seconds = self.time(atX: x)
        guard seconds >= 0, input.duration <= 0 || seconds <= input.duration else { hoverTag.hide(); return }
        hoverTag.set(WaveformStageMath.hoverReadout(seconds: seconds, grid: input.grid), scale: backingScale)
        let tagWidth = hoverTag.size.width
        let left = x + 10 + tagWidth > bounds.width - 4 ? x - 10 - tagWidth : x + 10
        hoverTag.place(x: max(4, left), y: max(4, bounds.height - StageTag.height - 18))
        hoverTag.show()
    }

    /// Shows or moves the readout while a drag is in progress (the hover tag doubles as the drag readout).
    func showDragReadout(_ text: String, atX x: CGFloat) {
        noAnimation {
            hoverLine.isHidden = false
            hoverLine.frame = CGRect(x: snap(Double(x)), y: 0, width: 1 / backingScale, height: bounds.height)
            hoverTag.set(text, scale: backingScale, accent: StageColors.cg(input.tint, alpha: 0.9))
            let tagWidth = hoverTag.size.width
            let left = x + 10 + tagWidth > bounds.width - 4 ? min(x - 10, bounds.width - 4) - tagWidth : x + 10
            hoverTag.place(x: max(4, left), y: max(4, bounds.height - StageTag.height - 18))
            hoverTag.show()
        }
    }

    func clearDragReadout() {
        noAnimation {
            hoverLine.isHidden = true
            hoverTag.hide()
        }
    }

    // MARK: Pointer

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func updateCursor(at point: CGPoint) {
        if let entry = mixEdge(atX: point.x) {
            (isFixed(entry) ? NSCursor.operationNotAllowed : .resizeLeftRight).set()
        } else if input.showsMarkings {
            (drag == nil ? NSCursor.openHand : NSCursor.closedHand).set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverX = point.x
        updateCursor(at: point)
        let seconds = time(atX: point.x)
        if seconds >= 0, input.duration <= 0 || seconds <= input.duration, input.showsMarkings {
            actions.hover(WaveformStageMath.hoverReadout(seconds: seconds, grid: input.grid))
        } else {
            actions.hover(nil)
        }
        noAnimation { updatePinned(time: lastTime) }
    }

    override func mouseExited(with event: NSEvent) {
        guard drag == nil else { return }
        hoverX = nil
        actions.hover(nil)
        noAnimation { updatePinned(time: lastTime) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount >= 2 {
            actions.setZoom(nil)
            return
        }
        guard input.showsMarkings else { return }
        if let entry = mixEdge(atX: point.x), isFixed(entry) {
            drag = .fixedEdge
            showDragReadout(ConsoleWords.mixIsOn, atX: point.x)
        } else if let entry = mixEdge(atX: point.x) {
            drag = .edge(role: entry.role, seconds: startSeconds(of: entry))
            NSCursor.resizeLeftRight.set()
        } else {
            drag = .lane(startX: point.x, grabbedTime: time(atX: point.x), lastSend: 0, lastTarget: lastTime, moved: false)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .lane(let startX, let grabbedTime, let lastSend, let lastTarget, let moved)?:
            let dx = point.x - startX
            guard moved || abs(dx) > 2 else { return }
            let width = Double(bounds.width)
            let visible = input.visibleSongSeconds
            var target = lastTarget
            var sent = lastSend
            var grabbed = grabbedTime
            if input.isLocal {
                // The song moves with the pointer: the time under it stays under it however long you held still or
                // how much played meanwhile. On the first move past the threshold the grab is re-taken at the pointer
                // now, so a long hold does not make the first seek jump back.
                if !moved { grabbed = time(atX: point.x) }
                target = WaveformStageMath.grabTarget(grabbedTime: grabbed, x: Double(point.x), width: width,
                                                      visibleSongSeconds: visible, duration: input.duration)
                // A local deck follows the drag (about 30 times a second).
                let now = CACurrentMediaTime()
                if now - lastSend >= 1.0 / 30 {
                    actions.seek(target)
                    sent = now
                }
            } else {
                // A stream seeks once, when you let go, from the live playhead at that moment.
                target = WaveformStageMath.releaseTarget(currentTime: lastTime, dx: Double(dx), width: width,
                                                         visibleSongSeconds: visible, duration: input.duration)
            }
            drag = .lane(startX: startX, grabbedTime: grabbed, lastSend: sent, lastTarget: target, moved: true)
            showDragReadout(input.isLocal ? WaveformStageMath.clock(target) : "→ " + WaveformStageMath.clock(target), atX: point.x)
        case .edge(let role, _)?:
            let snapped = MixWindowPlanner.snappedEdge(seconds: time(atX: point.x), grid: input.grid, duration: input.duration,
                                                       free: event.modifierFlags.contains(.option))
            drag = .edge(role: role, seconds: snapped)
            previewEdge(role, seconds: snapped)
            showDragReadout(ConsoleWords.ownMixPlace(role, at: snapped), atX: point.x)
        case .fixedEdge?:
            showDragReadout(ConsoleWords.mixIsOn, atX: point.x)
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = nil
        clearDragReadout()
        switch finished {
        case .lane(let startX, _, _, let target, let moved)?:
            if moved {
                if input.isLocal {
                    actions.seek(target)
                } else {
                    let dx = convert(event.locationInWindow, from: nil).x - startX
                    actions.seek(WaveformStageMath.releaseTarget(currentTime: lastTime, dx: Double(dx), width: Double(bounds.width),
                                                                 visibleSongSeconds: input.visibleSongSeconds,
                                                                 duration: input.duration))
                }
            }
        case .edge(let role, let seconds)?:
            if let entry = mixEntries[role], abs(seconds - entry.window.startSeconds) > 0.01 {
                actions.setMixPoint(role, seconds)
                commitEdgePreview()
            } else {
                clearEdgePreview()
            }
        case .fixedEdge?, nil:
            break
        }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Zoom

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin { zoomAccumulator.endGesture() }
        // A trackpad fling keeps sending momentum events: ignore them so one swipe is one step.
        if !event.momentumPhase.isEmpty { return }
        guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return }
        let steps = zoomAccumulator.scroll(delta: Double(event.scrollingDeltaY), precise: event.hasPreciseScrollingDeltas,
                                           now: CACurrentMediaTime())
        if event.phase == .ended || event.phase == .cancelled { zoomAccumulator.endGesture() }
        applyZoom(steps)
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began { zoomAccumulator.endGesture() }
        let steps = zoomAccumulator.magnify(delta: Double(event.magnification), now: CACurrentMediaTime())
        if event.phase == .ended || event.phase == .cancelled { zoomAccumulator.endGesture() }
        applyZoom(steps)
    }

    private func applyZoom(_ steps: Int) {
        guard steps != 0 else { return }
        let next = input.zoom.stepped(by: steps)
        if next != input.zoom { actions.setZoom(next) }
    }

    // MARK: Right-click menu

    @MainActor final class MenuHandler: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc private func runMenuHandler(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuHandler)?.run()
    }

    private func menuItem(_ title: String, checked: Bool = false, enabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runMenuHandler(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = MenuHandler(run)
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        return item
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let upper = input.duration > 0 ? input.duration : Double.greatestFiniteMagnitude
        let seconds = min(max(0, time(atX: point.x)), upper)
        let hasTrack = input.duration > 0
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "At " + WaveformStageMath.hoverReadout(seconds: seconds, grid: input.grid), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let cues = NSMenu()
        cues.autoenablesItems = false
        for slot in 0..<4 {
            let existing = input.hotCues.first { $0.slot == slot }
            let title = "Spot \(slot + 1)" + (existing.map { " (now \(WaveformStageMath.clock($0.positionSeconds)))" } ?? "")
            cues.addItem(menuItem(title) { [weak self] in self?.actions.setHotCue(slot, seconds) })
        }
        let cueItem = NSMenuItem(title: "Save This Spot As", action: nil, keyEquivalent: "")
        cueItem.submenu = cues
        cueItem.isEnabled = hasTrack
        menu.addItem(cueItem)
        menu.addItem(menuItem(ConsoleWords.MixPlace.start.menuTitle, enabled: hasTrack) { [weak self] in
            self?.actions.setMixPoint(.incoming, seconds)
        })
        menu.addItem(menuItem(ConsoleWords.MixPlace.leave.menuTitle, enabled: hasTrack) { [weak self] in
            self?.actions.setMixPoint(.outgoing, seconds)
        })
        if actions.hasMixPoints {
            menu.addItem(menuItem(ConsoleWords.MixPlace.automatic.menuTitle) { [weak self] in self?.actions.clearMixPoints() })
        }
        menu.addItem(.separator())

        let zoom = NSMenu()
        zoom.autoenablesItems = false
        for option in WaveformZoom.allCases {
            zoom.addItem(menuItem("\(option.rawValue) bars", checked: option == input.zoom) { [weak self] in self?.actions.setZoom(option) })
        }
        zoom.addItem(.separator())
        zoom.addItem(menuItem("Usual Zoom") { [weak self] in self?.actions.setZoom(nil) })
        let zoomItem = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        zoomItem.submenu = zoom
        menu.addItem(zoomItem)

        let styles = NSMenu()
        styles.autoenablesItems = false
        for style in WaveformStyle.allCases {
            styles.addItem(menuItem(style.displayName, checked: style == actions.style) { [weak self] in self?.actions.setStyle(style) })
        }
        let styleItem = NSMenuItem(title: "Colors", action: nil, keyEquivalent: "")
        styleItem.submenu = styles
        menu.addItem(styleItem)
        menu.addItem(menuItem("Bar Numbers", checked: actions.showBarNumbers) { [weak self] in self?.actions.toggleBarNumbers() })
        menu.addItem(menuItem("Show Where the Next Mix Happens", checked: actions.showMixWindow) { [weak self] in
            self?.actions.toggleMixWindow()
        })
        return menu
    }

    // MARK: Hit tests used by the interactions

    /// The mix window whose start edge is within a few points of `x`.
    func mixEdge(atX x: CGFloat) -> MixEntry? {
        var best: (entry: MixEntry, distance: CGFloat)?
        for entry in mixEntries.values {
            let edge = laneX(startSeconds(of: entry))
            let distance = abs(edge - x)
            if distance <= 6, best == nil || distance < best!.distance { best = (entry, distance) }
        }
        return best?.entry
    }

    /// The planned mix is on: its place is settled. (A place you chose for later mixes can always be moved.)
    private func isFixed(_ entry: MixEntry) -> Bool { entry.window.source == .plan && input.isMixOn }

    #if DEBUG || LYRA_DEV_HOOKS
    /// Where a test grabs the start of the mix area, in the window's coordinates; nil when it is out of view.
    var mixEdgeForTests: NSPoint? {
        let visible = bounds.insetBy(dx: 8, dy: 0)
        return mixEntries.values.map { NSPoint(x: laneX(startSeconds(of: $0)), y: bounds.midY) }
            .first { visible.contains($0) }.map { convert($0, to: nil) }
    }
    #endif

    func previewEdge(_ role: LaneMixWindow.Role, seconds: Double) {
        mixOverride[role] = seconds
        noAnimation {
            positionMixWindows()
            updatePinned(time: lastTime)
        }
    }

    func commitEdgePreview() {
        let pending = mixOverride
        // Keep the dropped position on screen until the stored point comes back through the input; drop it anyway
        // after a moment if the point was refused.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.mixOverride == pending else { return }
            self.mixOverride.removeAll()
            self.noAnimation { self.positionMixWindows(); self.updatePinned(time: self.lastTime) }
        }
    }

    func clearEdgePreview() {
        mixOverride.removeAll()
        noAnimation { positionMixWindows(); updatePinned(time: lastTime) }
    }

    func noAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
