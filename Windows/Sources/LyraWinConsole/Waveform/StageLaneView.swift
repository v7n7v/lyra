import Foundation
import LyraCore
import LyraWinAudio
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Waveform/Stage/StageLaneNSView.swift (+ the card in WaveformLaneView.swift). One lane of the waveform stage:
// the GPU tile strip underneath, then (waveform plan §2 Layout / Markings, §5 Interaction) the played-part dimming, the
// beat / bar / phrase lines and bar numbers, the loop band, the AI DJ mix window with its tag and draggable start edge, hot
// cue flags, the fixed playhead, breakdown and hover tags, and the in-lane label. Pointer interactions: drag the song
// sideways (local decks follow at 30 Hz, streams seek on release), drag a mix-window edge (snapped to the bar, Alt =
// free), wheel / pinch zoom through 2 · 4 · 8 · 16 bars, double-click resets the zoom, right-click opens the lane menu.
// It is also a drop target for crate songs (`CrateDropReceiver`): the lane's deck loads the song.
//
// Rendering: this view is DYNAMIC (drawn every frame in the toolkit's dynamic pass, never part of the static snapshot).
// What it draws per frame is a handful of bitmap blits (the tiles, the grid bitmap, the live-lane bitmap) and a few
// rectangles; everything made of many parts is drawn once into a bitmap that scrolling only moves.

/// Finds the breakdowns of a waveform off the main thread (`BreakdownDetector` walks the whole song).
@MainActor
final class StageBreakdowns {
    nonisolated init() {}
    private(set) var found: [WaveformBreakdown] = []
    private var generation = 0
    var onChange: (@MainActor () -> Void)?
    private static let queue = DispatchQueue(label: "lyra.stage.breakdowns", qos: .utility)

    func restart(data: WaveformData?, grid: BeatGrid?) {
        generation += 1
        found = []
        guard let data, !data.isEmpty else { return }
        let ticket = generation
        Self.queue.async { [weak self] in
            let result = BreakdownDetector.detect(data: data, grid: grid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == ticket else { return }
                    self.found = result
                    self.onChange?()
                }
            }
        }
    }
}

/// The old live lane for a deck whose full-resolution waveform is still on its way: the last slices of the telemetry
/// ring (or the analysed overview around the playhead) drawn into a bitmap that is made again at most 15 times a second.
@MainActor
final class StageLiveLane {
    nonisolated init() {}
    private(set) var bitmap: GPUBitmap?
    private var key = ""
    private var lastMade = 0.0
    private(set) var renderCount = 0

    func prepare(graphics: Graphics, size: Size, scale: Double, slices: [WaveformSlice], generation: UInt64, now: Double) {
        let k = "\(size.width)x\(size.height)@\(scale)|\(slices.count)|\(generation)"
        guard k != key, now - lastMade >= 1.0 / 15 || bitmap == nil, size.width > 2, size.height > 2 else { return }
        key = k
        lastMade = now
        if bitmap == nil || bitmap!.size != size || bitmap!.scale != scale || !(bitmap?.isValid ?? false) {
            bitmap = GPUBitmap(graphics: graphics, size: size, scale: scale)
        }
        guard let bitmap, !slices.isEmpty else { bitmap?.render(clear: .clear) { _ in }; return }
        let h = size.height, mid = h / 2
        let barWidth = size.width / Double(slices.count)
        bitmap.render(clear: .clear) { c in
            for (i, s) in slices.enumerated() {
                let x = Double(i) * barWidth
                let w = max(1 / scale, barWidth * 0.8)
                let low = Double(min(max(s.low, 0), 1)) * h * 0.48
                let midH = Double(min(max(s.mid, 0), 1)) * h * 0.40
                let high = Double(min(max(s.high, 0), 1)) * h * 0.28
                if low > 0.3 { c.fillRect(Rect(x, mid - low, w, low * 2), Color(hex: 0xFF3A2A, alpha: 0.78)) }
                if midH > 0.3 { c.fillRect(Rect(x, mid - midH, w, midH * 2), Color(hex: 0x2EE270, alpha: 0.86)) }
                if high > 0.3 { c.fillRect(Rect(x, mid - high, w, high * 2), Color(hex: 0x4092FF, alpha: 0.88)) }
            }
        }
        renderCount += 1
    }
}

public final class StageLaneView: View {
    public let deck: DeckID
    private(set) var input = StageLaneInput()
    private(set) var label = StageLaneLabelText(deckLetter: "A", title: "", bpm: nil, key: nil, status: nil, hasTrack: false)
    var actions = StageLaneActions()
    /// A crate song dropped on the lane (the stage wires it to `model.dropOnStageLane`).
    var onDrop: (@MainActor (CrateTrackDrag) -> Void)?
    /// A click on a hot cue flag jumps to the cue (`triggerHotCue`; the stage wires it).
    var onCueClick: (@MainActor (Int) -> Void)?
    weak var telemetry: TelemetryStore?
    var accent = Theme.accentA
    /// Slices for the live lane (the telemetry ring, or the analysed overview).
    var fallbackSlices: [WaveformSlice] = []
    var fallbackGeneration: UInt64 = 0
    var fallbackTime = 0.0

    let strip = WaveformTileStrip()
    let grid = StageGridLayer()
    private let live = StageLiveLane()
    private let corners = RoundedCorners()
    private let breakdowns = StageBreakdowns()
    private var clock = WaveformPlayheadClock()
    /// The playhead time drawn this frame, and whether it is advancing.
    public private(set) var time = 0.0
    public private(set) var isMoving = false
    private var configuredKey = ""
    private var cueTimes: [(slot: Int, time: Double)] = []

    // Interaction.
    enum DragMode {
        case lane(startX: Double, grabbedTime: Double, lastSend: Double, lastTarget: Double, moved: Bool)
        case edge(role: LaneMixWindow.Role, seconds: Double)
    }
    private(set) var drag: DragMode?
    /// The start edge being dragged (or just dropped), by role, in song seconds. Kept a moment after the drop until the
    /// stored point comes back through the input.
    private(set) var mixOverride: [LaneMixWindow.Role: Double] = [:]
    private var mixOverrideExpiry = 0.0
    private(set) var hoverX: Double?
    private var dragReadout: (text: String, x: Double)?
    var zoomAccumulator = ZoomGestureAccumulator()
    private(set) var isDropTargeted = false
    private var lastBlinkPhase = true

    /// Hover readout, for tests: the text under the pointer.
    public var hoverText: String? {
        guard let x = hoverX, input.hasUsableWaveform else { return nil }
        let s = timeAt(x: x)
        guard s >= 0, input.duration <= 0 || s <= input.duration else { return nil }
        return WaveformStageMath.hoverReadout(seconds: s, grid: input.grid)
    }

    public init(deck: DeckID) {
        self.deck = deck
        super.init(frame: .zero)
        isDynamic = true
        clipsToBounds = true
    }

    public override var acceptsFirstResponder: Bool { false }
    public override var cursor: Cursor {
        MainActor.assumeIsolated {
            if let x = hoverX, drag == nil, mixEdge(atX: x) != nil { return .resizeHorizontal }
            if case .edge? = drag { return .resizeHorizontal }
            return input.hasUsableWaveform ? .hand : .arrow
        }
    }

    // MARK: Input

    @MainActor
    func apply(_ new: StageLaneInput, label newLabel: StageLaneLabelText, actions newActions: StageLaneActions) {
        let old = input
        input = new
        label = newLabel
        actions = newActions
        strip.graphicsNeedsFrame = { [weak self] in self?.setNeedsDisplay() }
        strip.setData(new.waveform.data)
        if old.waveform != new.waveform || old.grid != new.grid { breakdowns.restart(data: new.waveform.data, grid: new.grid) }
        breakdowns.onChange = { [weak self] in self?.setNeedsDisplay() }
        if old.mixWindows != new.mixWindows { mixOverride.removeAll() }
        cueTimes = new.hotCues.map { ($0.slot, $0.positionSeconds) }
        if old != new { setNeedsDisplay() }
    }

    // MARK: Geometry

    var secondsPerPoint: Double { input.visibleSongSeconds / max(1, bounds.width) }

    /// x (lane points) of song time `seconds` while the playhead is at `at`.
    func laneX(_ seconds: Double, at t: Double? = nil) -> Double {
        bounds.width / 2 + (seconds - (t ?? time)) / secondsPerPoint
    }

    /// Song time under x (the same maths as `WaveformStageMath.time(atX:…)`).
    func timeAt(x: Double) -> Double {
        WaveformStageMath.time(atX: x, width: bounds.width, currentTime: time, visibleSongSeconds: input.visibleSongSeconds)
    }

    // MARK: Frame

    public override func prepare(graphics: Graphics, scale: Double) {
        MainActor.assumeIsolated { prepareFrame(graphics: graphics, scale: scale) }
    }

    @MainActor
    private func prepareFrame(graphics: Graphics, scale: Double) {
        let size = bounds.size
        guard size.width > 2, size.height > 2 else { return }
        corners.prepare(view: self, rect: bounds, radius: 8, graphics: graphics, scale: scale)
        let now = monotonicSeconds()
        // The playhead: telemetry, extrapolated between reports so the strip glides at the display rate.
        var observed = fallbackTime
        var rate = input.rate
        if let telemetry {
            let p = telemetry.playhead(for: deck)
            if p.currentTime > 0 || p.duration > 0 { observed = p.currentTime }
            rate = telemetry.playbackRate(for: deck)
        }
        let sampled = clock.sample(observed: observed, now: now, rate: rate, playing: input.isPlaying)
        time = sampled.time
        isMoving = sampled.isMoving

        // Geometry: a new epoch only when something that changes the tiles changes.
        let key = "\(size.width)x\(size.height)|\(scale)|\(input.visibleSongSeconds)|\(input.style.rawValue)|\(input.tint.r),\(input.tint.g),\(input.tint.b)|\(graphics.epoch)"
        if key != configuredKey {
            configuredKey = key
            let layout = WaveformTileLayout(widthPoints: size.width, visibleSeconds: input.visibleSongSeconds, scale: scale, playheadFraction: 0.5)
            strip.configure(layout: layout, heightPixels: Int((size.height * scale).rounded()), style: input.style, tint: input.tint,
                            graphics: graphics, time: time)
        }
        strip.update(time: time)

        grid.prepare(graphics: graphics, key: StageGridKey(width: size.width, height: size.height, scale: scale,
                                                           visibleSongSeconds: input.visibleSongSeconds, grid: input.grid,
                                                           phrases: input.phrases, duration: input.duration,
                                                           showBarNumbers: input.showBarNumbers, gpuEpoch: graphics.epoch),
                     time: time, hasUsableWaveform: input.hasUsableWaveform)
        if !input.hasUsableWaveform {
            // Pull the telemetry ring only when it advanced (it holds 240 slices; copying it every frame would be waste).
            if let telemetry, telemetry.sliceGeneration != fallbackGeneration || fallbackSlices.isEmpty {
                fallbackSlices = deck == .a ? telemetry.waveformHistoryA : telemetry.waveformHistoryB
                fallbackGeneration = telemetry.sliceGeneration
            }
            live.prepare(graphics: graphics, size: size, scale: scale, slices: fallbackSlices, generation: fallbackGeneration, now: now)
        }
        if mixOverrideExpiry > 0, now > mixOverrideExpiry { mixOverride.removeAll(); mixOverrideExpiry = 0 }
        // Keep frames coming while the song scrolls, the playhead blinks, or a seek / drag is settling.
        if isMoving || input.isPlaying || drag != nil || !mixOverride.isEmpty { setNeedsDisplay() }
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawLane(canvas) }
    }

    @MainActor
    private func drawLane(_ canvas: Canvas) {
        let w = bounds.width, h = bounds.height
        guard w > 2, h > 2 else { return }
        let radius = 8.0
        canvas.fillRoundedRect(bounds, radius: radius, Color(hex: 0x0C0D10))
        corners.push(canvas, bounds, radius: radius)
        let usable = input.hasUsableWaveform
        let playheadX = (w * 0.5 * canvas.scale).rounded() / canvas.scale
        if !usable, let b = live.bitmap, b.isValid { canvas.draw(b, in: bounds, opacity: 0.9) }
        if usable {
            strip.draw(in: canvas, time: time, laneHeight: h)
            // The played part (left of the playhead), dimmed to 40 %: one overlay whose edge follows the playhead.
            canvas.fillRect(Rect(0, 0, playheadX, h), Color(0, 0, 0, 0.6))
            grid.draw(in: canvas, time: time, laneWidth: w, spp: secondsPerPoint)
            drawLoop(canvas, h: h)
            drawMixWindows(canvas, h: h)
            drawCues(canvas, h: h)
            // Playhead: 2 dp white line, an 8 dp deck-colour triangle on top that blinks in the last 15 s.
            canvas.fillRect(Rect(playheadX - 1, 0, 2, h), .white)
            let blinking = StageOverviewMath.isBlinking(position: time, duration: input.duration, isPlaying: input.isPlaying)
            if !blinking || Int(monotonicSeconds() * 2) % 2 == 0 {
                let tri = Path()
                tri.move(Point(playheadX - 5, 0)).line(Point(playheadX + 5, 0)).line(Point(playheadX, 6)).close()
                canvas.fill(tri, input.tint.color)
            }
            drawTags(canvas, w: w, h: h)
        }
        drawLabel(canvas, w: w)
        corners.pop(canvas)
        // Edge: the hairline, or the drop target (1.5 dp deck colour and the pill).
        if isDropTargeted {
            canvas.strokeRoundedRect(bounds.inset(0.75), radius: radius - 0.75, accent, width: 1.5)
            drawPill("Drop to load Deck \(deck.rawValue)", center: Point(w / 2, h / 2), canvas: canvas, accent: accent)
        } else {
            canvas.strokeRoundedRect(bounds.inset(0.5), radius: radius - 0.5, Color(1, 1, 1, 0.10), width: 1)
        }
    }

    private func drawLoop(_ canvas: Canvas, h: Double) {
        guard let loop = input.loop else { return }
        let x1 = laneX(loop.startSeconds), x2 = laneX(loop.endSeconds)
        guard x2 > 0, x1 < bounds.width else { return }
        let c = input.tint.color
        canvas.fillRect(Rect(x1, 0, max(1, x2 - x1), h), c.withAlpha(0.18))
        canvas.fillRect(Rect(x1, 0, 1.5, h), c.withAlpha(0.7))
        canvas.fillRect(Rect(x2 - 1.5, 0, 1.5, h), c.withAlpha(0.7))
    }

    @MainActor
    private func startSeconds(of window: LaneMixWindow) -> Double { mixOverride[window.role] ?? window.startSeconds }

    @MainActor
    private func drawMixWindows(_ canvas: Canvas, h: Double) {
        for window in input.mixWindows {
            let start = startSeconds(of: window)
            let length = max(0, window.endSeconds - window.startSeconds)
            let x1 = laneX(start), x2 = laneX(start + length)
            guard x2 > 0, x1 < bounds.width else { continue }
            let user = window.source == .userPoint
            canvas.fillRect(Rect(x1, 0, max(0, x2 - x1), h), Color(1, 1, 1, user ? 0.035 : 0.055))
            canvas.fillRect(Rect(x1, 0, 1.5, h), Color(1, 1, 1, 0.55))
            canvas.fillRect(Rect(x2 - 1, 0, 1, h), Color(1, 1, 1, 0.28))
        }
    }

    private func drawCues(_ canvas: Canvas, h: Double) {
        for cue in input.hotCues {
            let x = laneX(cue.positionSeconds)
            guard x > -16, x < bounds.width + 2 else { continue }
            let color = StageCuePalette.rgb(slot: cue.slot).color
            canvas.fillRect(Rect(x, 0, 1.5, h), color)
            let flag = Path()
            flag.move(Point(x, 1)).line(Point(x + 14, 1)).line(Point(x + 11, 6.5)).line(Point(x + 14, 12)).line(Point(x, 12)).close()
            canvas.fill(flag, color)
            canvas.text("\(cue.slot + 1)", in: Rect(x, 1, 11, 11), style: TextStyle(family: Theme.fontFamily, size: 8, weight: 800, align: .center),
                        color: Color(0, 0, 0, 0.82))
        }
    }

    /// A small rounded label (mix window tag, breakdown tag, hover readout): flat, 9.5 / 700, no glow.
    @discardableResult
    private func drawPill(_ text: String, center: Point, canvas: Canvas, accent: Color? = nil) -> Size {
        let style = Theme.text(9.5, weight: 700, spacing: 0.3)
        let tw = canvas.graphics.measure(text, style).width
        let size = Size(tw.rounded(.up) + 14, 15)
        let r = Rect(center.x - size.width / 2, center.y - size.height / 2, size.width, size.height)
        drawPill(text, at: r.origin, canvas: canvas, accent: accent, size: size)
        return size
    }

    private func drawPill(_ text: String, at origin: Point, canvas: Canvas, accent: Color?, size: Size? = nil) {
        let style = Theme.text(9.5, weight: 700, spacing: 0.3)
        let s = size ?? Size(canvas.graphics.measure(text, style).width.rounded(.up) + 14, 15)
        let r = Rect(origin.x, origin.y, s.width, s.height)
        canvas.fillRoundedRect(r, radius: 5, Color(hex: 0x0C0D10, alpha: 0.85))
        canvas.strokeRoundedRect(r.inset(0.5), radius: 4.5, accent ?? Color(1, 1, 1, 0.16), width: 0.75)
        canvas.text(text, in: r.inset(Insets(horizontal: 7, vertical: 0)), style: style, color: Color(hex: 0xECEEF2, alpha: 0.92))
    }

    private func pillWidth(_ text: String, canvas: Canvas) -> Double {
        canvas.graphics.measure(text, Theme.text(9.5, weight: 700, spacing: 0.3)).width.rounded(.up) + 14
    }

    @MainActor
    private func drawTags(_ canvas: Canvas, w: Double, h: Double) {
        let pillH = 15.0
        var placed: [(left: Double, right: Double, level: Int)] = []
        let levels = h >= 64 ? 2 : 1

        func put(_ text: String, desiredLeft: Double) {
            let tw = pillWidth(text, canvas: canvas)
            let left = min(max(desiredLeft, 5), max(5, w - tw - 5))
            let right = left + tw
            var level = 0
            while level < levels {
                if !placed.contains(where: { $0.level == level && left < $0.right + 4 && right > $0.left - 4 }) { break }
                level += 1
            }
            guard level < levels else { return }
            placed.append((left, right, level))
            // Tags sit along the bottom edge, stacked upward.
            drawPill(text, at: Point(left, h - 4 - pillH - Double(level) * (pillH + 3)), canvas: canvas, accent: nil)
        }

        let ordered = input.mixWindows.sorted { startSeconds(of: $0) < startSeconds(of: $1) }
        for window in ordered {
            let start = startSeconds(of: window)
            let length = max(0, window.endSeconds - window.startSeconds)
            let left = laneX(start), right = laneX(start + length)
            guard right > 0, left < w else { continue }
            var shown = window
            shown.startSeconds = start
            shown.endSeconds = start + length
            put(MixWindowPlanner.tag(for: shown, deck: deck, position: time, rate: input.rate), desiredLeft: left + 5)
        }
        let visStart = time - w / 2 * secondsPerPoint, visEnd = time + w / 2 * secondsPerPoint
        if let b = breakdowns.found.first(where: { $0.endSeconds > visStart && $0.startSeconds < visEnd }) {
            put(b.tag, desiredLeft: laneX(b.startSeconds) + 5)
        }
        // Hover or drag readout.
        if let (text, x) = dragReadout {
            canvas.fillRect(Rect(x, 0, 1, h), Color(1, 1, 1, 0.30))
            drawReadout(text, atX: x, canvas: canvas, accent: input.tint.color.withAlpha(0.9))
        } else if drag == nil, let x = hoverX, x >= 0, x <= w, let text = hoverText {
            canvas.fillRect(Rect((x * canvas.scale).rounded() / canvas.scale, 0, 1, h), Color(1, 1, 1, 0.30))
            drawReadout(text, atX: x, canvas: canvas, accent: nil)
        }
    }

    private func drawReadout(_ text: String, atX x: Double, canvas: Canvas, accent: Color?) {
        let tw = pillWidth(text, canvas: canvas)
        let left = x + 10 + tw > bounds.width - 4 ? x - 10 - tw : x + 10
        drawPill(text, at: Point(max(4, left), 18), canvas: canvas, accent: accent)
    }

    /// "A · Flying Temple · 128.0 BPM · 8B" in the deck colour, top right (the compact stage's lanes carry the slim one).
    private func drawLabel(_ canvas: Canvas, w: Double) {
        let dense = label.dense
        let style = Theme.text(dense ? 9 : 10, weight: 700)
        let suffix = label.statusSuffix
        let suffixStyle = Theme.text(dense ? 7.5 : 8.5, weight: 600, spacing: 0.5)
        let g = canvas.graphics
        let suffixW = suffix.map { g.measure($0, suffixStyle).width.rounded(.up) } ?? 0
        let summaryW = min(g.measure(label.summary, style).width.rounded(.up), 440 - suffixW)
        let padding = dense ? 5.0 : 7.0
        let pillW = summaryW + suffixW + 2 * padding
        let pill = Rect(w - label.inset - 2 - pillW, label.inset, pillW, label.height)
        canvas.fillRoundedRect(pill, radius: dense ? 4 : 5, Color(hex: 0x0C0D10, alpha: 0.55))
        let color = accent.withAlpha(label.hasTrack ? 1 : 0.6)
        canvas.text(label.summary, in: Rect(pill.x + padding, pill.y, summaryW, pill.height), style: style, color: color)
        if let suffix {
            canvas.text(suffix, in: Rect(pill.x + padding + summaryW, pill.y, suffixW, pill.height), style: suffixStyle, color: Color(1, 1, 1, 0.45), ellipsis: false)
        }
    }

    // MARK: Pointer

    @MainActor
    func mixEdge(atX x: Double) -> LaneMixWindow? {
        var best: (window: LaneMixWindow, distance: Double)?
        for window in input.mixWindows {
            let d = abs(laneX(startSeconds(of: window)) - x)
            if d <= 8, best == nil || d < best!.distance { best = (window, d) }
        }
        return best?.window
    }

    /// The hot cue whose 14 x 12 flag is under a point (the flags sit at the top, right of their line).
    func cueFlag(at p: Point) -> Int? {
        guard p.y >= 0, p.y <= 13 else { return nil }
        return input.hotCues.first { cue in
            let x = laneX(cue.positionSeconds)
            return p.x >= x && p.x <= x + 14
        }?.slot
    }

    public override func mouseMoved(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            hoverX = e.location.x
            actions.hover(hoverText)
            setNeedsDisplay()
        }
    }

    public override func mouseExited() {
        MainActor.assumeIsolated {
            guard drag == nil else { return }
            hoverX = nil
            actions.hover(nil)
            setNeedsDisplay()
        }
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if e.button == .right { showMenu(at: e.location); return }
            guard e.button == .left else { return }
            if e.clickCount >= 2 { actions.setZoom(nil); return }
            guard input.hasUsableWaveform else { return }
            if let slot = cueFlag(at: e.location) { onCueClick?(slot); return }
            if let window = mixEdge(atX: e.location.x) {
                drag = .edge(role: window.role, seconds: startSeconds(of: window))
            } else {
                drag = .lane(startX: e.location.x, grabbedTime: timeAt(x: e.location.x), lastSend: 0, lastTarget: time, moved: false)
            }
            setNeedsDisplay()
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            switch drag {
            case .lane(let startX, let grabbedTime, let lastSend, let lastTarget, let moved)?:
                let dx = e.location.x - startX
                guard moved || abs(dx) > 2 else { return }
                let width = bounds.width, visible = input.visibleSongSeconds
                var target = lastTarget, sent = lastSend, grabbed = grabbedTime
                if input.isLocal {
                    // The song moves with the pointer: the time under it stays under it however long you held still
                    // or how much played meanwhile (a long hold must not make the first seek jump back).
                    if !moved { grabbed = timeAt(x: e.location.x) }
                    target = WaveformStageMath.grabTarget(grabbedTime: grabbed, x: e.location.x, width: width,
                                                          visibleSongSeconds: visible, duration: input.duration)
                    let now = monotonicSeconds()
                    if now - lastSend >= 1.0 / 30 {            // a local deck follows the drag about 30 times a second
                        actions.seek(target)
                        sent = now
                    }
                } else {
                    // A stream seeks once, when you let go, from the live playhead at that moment.
                    target = WaveformStageMath.releaseTarget(currentTime: time, dx: dx, width: width,
                                                             visibleSongSeconds: visible, duration: input.duration)
                }
                drag = .lane(startX: startX, grabbedTime: grabbed, lastSend: sent, lastTarget: target, moved: true)
                dragReadout = (input.isLocal ? WaveformStageMath.clock(target) : "→ " + WaveformStageMath.clock(target), e.location.x)
            case .edge(let role, _)?:
                let snapped = MixWindowPlanner.snappedEdge(seconds: timeAt(x: e.location.x), grid: input.grid,
                                                           duration: input.duration, free: e.modifiers.contains(.alt))
                drag = .edge(role: role, seconds: snapped)
                mixOverride[role] = snapped
                dragReadout = ((role == .outgoing ? "MIX OUT " : "MIX IN ") + WaveformStageMath.clock(snapped), e.location.x)
            case nil:
                break
            }
            setNeedsDisplay()
        }
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            let finished = drag
            drag = nil
            dragReadout = nil
            switch finished {
            case .lane(let startX, _, _, let target, let moved)?:
                if moved {
                    if input.isLocal {
                        actions.seek(target)
                    } else {
                        actions.seek(WaveformStageMath.releaseTarget(currentTime: time, dx: e.location.x - startX, width: bounds.width,
                                                                     visibleSongSeconds: input.visibleSongSeconds, duration: input.duration))
                    }
                }
            case .edge(let role, let seconds)?:
                if let window = input.mixWindows.first(where: { $0.role == role }), abs(seconds - window.startSeconds) > 0.01 {
                    actions.setMixPoint(role, seconds)
                    // Keep the dropped position on screen until the stored point comes back through the input; drop it
                    // anyway after a moment if the point was refused.
                    mixOverrideExpiry = monotonicSeconds() + 1.2
                } else {
                    mixOverride.removeAll()
                }
            case nil:
                break
            }
            setNeedsDisplay()
        }
    }

    public override func mouseCancelled() {
        MainActor.assumeIsolated {
            drag = nil
            dragReadout = nil
            mixOverride.removeAll()
            setNeedsDisplay()
        }
    }

    // MARK: Zoom

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        MainActor.assumeIsolated {
            guard abs(e.dy) >= abs(e.dx), e.dy != 0 else { return false }
            let now = monotonicSeconds()
            // A precision touchpad's pinch arrives as Ctrl + wheel: treat it as the pinch gesture (one step per 18 %).
            let steps = e.modifiers.contains(.control)
                ? zoomAccumulator.magnify(delta: e.dy * ZoomGestureAccumulator.pinchThreshold, now: now)
                : zoomAccumulator.scroll(delta: e.dy, precise: false, now: now)
            applyZoom(steps)
            return true
        }
    }

    @MainActor
    func applyZoom(_ steps: Int) {
        guard steps != 0 else { return }
        let next = input.zoom.stepped(by: steps)
        if next != input.zoom { actions.setZoom(next) }
    }

    // MARK: Right-click menu

    /// The lane's menu for a point: header "At 1:42 · bar 57", hot cue / mix point entries, zoom, style and the two toggles.
    @MainActor
    func menuItems(atX x: Double) -> [FlatMenuItem] {
        let upper = input.duration > 0 ? input.duration : Double.greatestFiniteMagnitude
        let seconds = min(max(0, timeAt(x: x)), upper)
        let hasTrack = input.duration > 0
        let actions = self.actions
        var items: [FlatMenuItem] = [.header("At " + WaveformStageMath.hoverReadout(seconds: seconds, grid: input.grid))]
        let cues = (0..<4).map { slot -> FlatMenuItem in
            let existing = input.hotCues.first { $0.slot == slot }
            let title = "Hot cue \(slot + 1)" + (existing.map { " (now \(WaveformStageMath.clock($0.positionSeconds)))" } ?? "")
            return .item(title) { actions.setHotCue(slot, seconds) }
        }
        items.append(.submenu("Set hot cue here", enabled: hasTrack, cues))
        items.append(.item("Set mix-out here", enabled: hasTrack) { actions.setMixPoint(.outgoing, seconds) })
        items.append(.item("Set mix-in here", enabled: hasTrack) { actions.setMixPoint(.incoming, seconds) })
        if actions.hasMixPoints { items.append(.item("Clear mix points") { actions.clearMixPoints() }) }
        items.append(.separator)
        var zoom = WaveformZoom.allCases.map { option -> FlatMenuItem in
            .item("\(option.rawValue) bars", checked: option == input.zoom) { actions.setZoom(option) }
        }
        zoom.append(.separator)
        zoom.append(.item("Reset zoom") { actions.setZoom(nil) })
        items.append(.submenu("Zoom", zoom))
        items.append(.submenu("Waveform style", WaveformStyle.allCases.map { style in
            .item(style.displayName, checked: style == actions.style) { actions.setStyle(style) }
        }))
        items.append(.item("Show bar numbers", checked: actions.showBarNumbers) { actions.toggleBarNumbers() })
        items.append(.item("Show AI DJ mix window", checked: actions.showMixWindow) { actions.toggleMixWindow() })
        return items
    }

    @MainActor
    private func showMenu(at local: Point) {
        guard let window else { return }
        FlatMenuHost.present(menuItems(atX: local.x), at: convertToWindow(local), in: window)
    }

}

extension StageLaneView: CrateDropReceiver {

    @MainActor
    public func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool {
        if !isDropTargeted { isDropTargeted = true; setNeedsDisplay() }
        return payload.first != nil
    }

    @MainActor
    public func crateDragExit() {
        if isDropTargeted { isDropTargeted = false; setNeedsDisplay() }
    }

    @MainActor
    public func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
        isDropTargeted = false
        setNeedsDisplay()
        guard let first = payload.first else { return false }
        onDrop?(first)
        return true
    }
}

extension WaveformRGB {
    /// As a toolkit colour (the waveform colour types are LyraCore's plain data).
    var color: Color { Color(Double(r), Double(g), Double(b)) }
}
