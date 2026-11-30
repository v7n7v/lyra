import Foundation
import LyraCore
import LyraWinAudio
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Waveform/Stage/StageOverviewNSView.swift (+ the scrubber base in WaveformOverviewView.swift). One whole-song
// overview: the song in the waveform colours (RGB / 3-band / Simple, peak outer + RMS body, one column per device pixel),
// the played part dimmed to 40 %, a white 2 dp playhead, hot cue lines, the AI DJ mix window, phrase ticks (projected for
// songs without a phrase map), the magenta end strip (last 30 s) and click / drag to jump with a time tooltip.
//
// The song image is made once on a background queue (`WaveformTileRasterizer.overviewBitmap`), uploaded to one GPU bitmap
// and blitted; only the played overlay and the playhead move. Until the full-resolution waveform exists the old 360-slice
// overview (or the learned slices) is drawn into a bitmap instead.

@MainActor
final class StageOverviewImage {
    nonisolated init() {}
    private(set) var bitmap: GPUBitmap?
    private var key = ""
    private var requested = ""
    private var generation = 0
    private weak var gfx: Graphics?
    private(set) var rasterizedCount = 0
    var onReady: (@MainActor () -> Void)?
    private static let queue = DispatchQueue(label: "lyra.stage.overview", qos: .utility, attributes: .concurrent)
    /// The newest request's ticket: an older job still waiting for a thread is skipped before it rasterises.
    private let newestTicket = JobSerial()
    /// Tests run the rasterizer inline.
    var runsSynchronously = false

    /// Makes (or keeps) the picture of `waveform` at `pixelsWide × pixelsHigh`; the previous one stays until the new one
    /// is ready.
    func update(graphics: Graphics, waveform: WaveformData?, revision: Int, style: WaveformStyle, tint: WaveformRGB,
                pixelsWide: Int, pixelsHigh: Int, scale: Double) {
        guard let waveform, !waveform.isEmpty, pixelsWide > 0, pixelsHigh > 0 else { return }
        let k = "\(pixelsWide)x\(pixelsHigh)|\(revision)|\(style.rawValue)|\(tint.r),\(tint.g),\(tint.b)|\(graphics.epoch)"
        if k == key, bitmap?.isValid ?? false { return }
        guard k != requested || !(bitmap?.isValid ?? false) else { return }
        requested = k
        generation += 1
        let ticket = generation
        newestTicket.value = ticket
        let work: @Sendable () -> WaveformBitmap? = {
            WaveformTileRasterizer.overviewBitmap(data: waveform, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, style: style, tint: tint)
        }
        if runsSynchronously {
            install(work(), key: k, ticket: ticket, graphics: graphics, scale: scale)
            return
        }
        gfx = graphics
        let newest = newestTicket
        Self.queue.async { [weak self] in
            guard newest.value == ticket else { return }   // superseded while it waited
            let made = work()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let graphics = self.gfx else { return }
                    self.install(made, key: k, ticket: ticket, graphics: graphics, scale: scale)
                }
            }
        }
    }

    private func install(_ made: WaveformBitmap?, key k: String, ticket: Int, graphics: Graphics, scale: Double) {
        guard ticket == generation, let made, made.width > 0,
              let uploaded = GPUBitmap(graphics: graphics, pixels: made.pixels, width: made.width, height: made.height, scale: scale) else { return }
        bitmap = uploaded
        key = k
        rasterizedCount += 1
        onReady?()
    }

    /// The legacy 360-slice overview (bars in the three band colours), drawn into a bitmap when the slices or the size change.
    func updateLegacy(graphics: Graphics, slices: [WaveformSlice], size: Size, scale: Double) {
        let checksum = slices.enumerated().reduce(0.0) { $0 + Double($1.element.peak + $1.element.low * 2 + $1.element.mid * 3 + $1.element.high * 5) * Double($1.offset % 97 + 1) }
        let k = "legacy|\(size.width)x\(size.height)|\(scale)|\(slices.count)|\(checksum)|\(graphics.epoch)"
        guard k != key || !(bitmap?.isValid ?? false), size.width > 2, size.height > 2 else { return }
        key = k
        requested = k
        generation += 1
        newestTicket.value = generation
        guard !slices.isEmpty else { bitmap = nil; return }
        let b = GPUBitmap(graphics: graphics, size: size, scale: scale)
        let barWidth = 2.0
        let count = max(Int(size.width / (barWidth + 1)), 1)
        let mid = size.height / 2
        b?.render(clear: .clear) { c in
            for bucket in 0..<count {
                let start = bucket * slices.count / count
                let end = max(start + 1, (bucket + 1) * slices.count / count)
                let slice = slices[start..<min(end, slices.count)].max(by: { $0.peak < $1.peak }) ?? WaveformSlice()
                let x = Double(bucket) * (barWidth + 1)
                let low = Double(min(max(slice.low, 0), 1)) * size.height * 0.48
                let midH = Double(min(max(slice.mid, 0), 1)) * size.height * 0.40
                let high = Double(min(max(slice.high, 0), 1)) * size.height * 0.28
                if low > 0.3 { c.fillRect(Rect(x, mid - low, barWidth, low * 2), Color(hex: 0xFF3A2A, alpha: 0.78)) }
                if midH > 0.3 { c.fillRect(Rect(x, mid - midH, barWidth, midH * 2), Color(hex: 0x2EE270, alpha: 0.86)) }
                if high > 0.3 { c.fillRect(Rect(x + 0.5, mid - high, max(barWidth * 0.5, 0.75), high * 2), Color(hex: 0x4092FF, alpha: 0.88)) }
            }
        }
        bitmap = b
    }
}

public final class StageOverviewView: View {
    public let deck: DeckID
    private(set) var input = StageOverviewInput()
    var onSeek: (@MainActor (Double) -> Void)?
    weak var telemetry: TelemetryStore?
    var accent = Theme.accentA
    var fallbackTime = 0.0

    let image = StageOverviewImage()
    private var waveformRevision = 0
    private var clock = WaveformPlayheadClock()
    /// The playhead drawn this frame (song seconds).
    public private(set) var time = 0.0
    private(set) var seekingFraction: Double?
    private var hoverFraction: Double?
    private let corners = RoundedCorners()

    public init(deck: DeckID) {
        self.deck = deck
        super.init(frame: .zero)
        isDynamic = true
        clipsToBounds = true
        MainActor.assumeIsolated { image.onReady = { [weak self] in self?.setNeedsDisplay() } }
    }

    public override var cursor: Cursor { input.duration > 0 ? .hand : .arrow }

    @MainActor
    func apply(_ new: StageOverviewInput) {
        let old = input
        input = new
        if old.waveform != new.waveform { waveformRevision += 1 }
        if old != new { setNeedsDisplay() }
    }

    /// The fraction of the song the playhead is at, 0...1.
    public var playheadFraction: Double { input.duration > 0 ? min(max(time / input.duration, 0), 1) : 0 }

    public override func prepare(graphics: Graphics, scale: Double) {
        MainActor.assumeIsolated {
            guard bounds.width > 2, bounds.height > 2 else { return }
            corners.prepare(view: self, rect: bounds, radius: 6, graphics: graphics, scale: scale)
            var observed = fallbackTime
            var rate = 1.0
            if let telemetry {
                let p = telemetry.playhead(for: deck)
                if p.currentTime > 0 || p.duration > 0 { observed = p.currentTime }
                rate = telemetry.playbackRate(for: deck)
            }
            time = clock.sample(observed: observed, now: monotonicSeconds(), rate: rate, playing: input.isPlaying).time
            let pw = max(1, Int((bounds.width * scale).rounded())), ph = max(1, Int((bounds.height * scale).rounded()))
            if let data = input.waveform.data, !data.isEmpty {
                image.update(graphics: graphics, waveform: data, revision: waveformRevision, style: input.style, tint: input.tint,
                             pixelsWide: pw, pixelsHigh: ph, scale: scale)
            } else if let slices = input.legacySlices {
                image.updateLegacy(graphics: graphics, slices: slices, size: bounds.size, scale: scale)
            }
            if input.isPlaying { setNeedsDisplay() }
        }
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawOverview(canvas) }
    }

    @MainActor
    private func drawOverview(_ canvas: Canvas) {
        let w = bounds.width, h = bounds.height
        guard w > 2, h > 2 else { return }
        canvas.fillRoundedRect(bounds, radius: 6, Color(0, 0, 0, 0.35))
        corners.push(canvas, bounds, radius: 6)
        let hasFull = !(input.waveform.data?.isEmpty ?? true)
        if let b = image.bitmap, b.isValid { canvas.draw(b, in: bounds) }
        func x(_ seconds: Double) -> Double {
            input.duration > 0 ? min(1, max(0, seconds / input.duration)) * w : 0
        }
        // The played part: one dimming overlay in the waveform look (the legacy look washes it blue); the playhead.
        let playedW = playheadFraction * w
        if input.duration > 0 {
            if hasFull { canvas.fillRect(Rect(0, 0, playedW, h), Color(0, 0, 0, 0.6)) }
            else { canvas.fillRect(Rect(0, 0, playedW, h), Color(0.12, 0.65, 1.0, 0.22)) }
        }
        if input.duration > 0 {
            for window in input.mixWindows {
                let x1 = x(window.startSeconds), x2 = x(window.endSeconds)
                canvas.fillRect(Rect(x1, 0, max(0, x2 - x1), h), Color(1, 1, 1, window.source == .userPoint ? 0.07 : 0.11))
                canvas.fillRect(Rect(x1, 0, 1.5, h), Color(1, 1, 1, 0.5))
                canvas.fillRect(Rect(max(0, x2 - 1), 0, 1, h), Color(1, 1, 1, 0.28))
            }
            for cue in input.hotCues {
                canvas.fillRect(Rect(min(w - 1.5, x(cue.positionSeconds)), 0, 1.5, h), StageCuePalette.rgb(slot: cue.slot).color)
            }
            // Phrase ticks along the bottom edge (real ones brighter, projected ones fainter).
            let phrases = StageGridLines.phraseTimes(grid: input.grid, phrases: input.phrases, duration: input.duration)
            let tick = min(5, h * 0.3)
            let tickColor = Color(1, 1, 1, phrases.projected ? 0.2 : 0.42)
            for t in phrases.times { canvas.fillRect(Rect(x(t), h - tick, 1, tick), tickColor) }
            // The magenta end strip: the last 30 seconds, along the bottom.
            if let strip = StageOverviewMath.endStrip(duration: input.duration) {
                let x1 = x(strip.lowerBound)
                let sh = min(2.5, h * 0.2)
                canvas.fillRect(Rect(x1, h - sh, max(0, w - x1), sh), StageColors.endStrip.color)
            }
        }
        let headX = min(max(0, playedW), w - 2)
        canvas.fillRect(Rect(headX, 0, 2, h), hasFull ? .white : Color(1.0, 0.18, 0.28))
        // The hairline and the time under the pointer (or being dragged to).
        if input.duration > 0, let f = seekingFraction ?? hoverFraction {
            let hx = f * w
            canvas.fillRect(Rect(min(w - 1, max(0, hx)), 0, 1, h), Color(1, 1, 1, 0.4))
            let text = WaveformStageMath.clock(f * input.duration)
            let style = Theme.text(9.5, weight: 700, spacing: 0.3)
            let tw = canvas.graphics.measure(text, style).width.rounded(.up) + 14
            let th = min(15.0, h)
            let left = hx + 8 + tw > w - 2 ? hx - 8 - tw : hx + 8
            let r = Rect(max(2, left), (h - th) / 2, tw, th)
            canvas.fillRoundedRect(r, radius: 5, Color(hex: 0x0C0D10, alpha: 0.85))
            canvas.strokeRoundedRect(r.inset(0.5), radius: 4.5, seekingFraction != nil ? input.tint.color.withAlpha(0.9) : Color(1, 1, 1, 0.16), width: 0.75)
            canvas.text(text, in: r, style: Theme.text(9.5, weight: 700, align: .center), color: Color(hex: 0xECEEF2, alpha: 0.92))
        }
        corners.pop(canvas)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 5.5, Color(1, 1, 1, 0.10), width: 1)
    }

    // MARK: Pointer

    private func fraction(x: Double) -> Double { StageOverviewMath.fraction(x: x, width: bounds.width) }

    public override func mouseMoved(_ e: MouseEvent) {
        hoverFraction = input.duration > 0 ? fraction(x: e.location.x) : nil
        setNeedsDisplay()
    }

    public override func mouseExited() {
        guard seekingFraction == nil else { return }
        hoverFraction = nil
        setNeedsDisplay()
    }

    public override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left, input.duration > 0 else { return }
        seekingFraction = fraction(x: e.location.x)
        setNeedsDisplay()
    }

    public override func mouseDragged(_ e: MouseEvent) {
        guard seekingFraction != nil else { return }
        seekingFraction = fraction(x: e.location.x)
        setNeedsDisplay()
    }

    public override func mouseUp(_ e: MouseEvent) {
        guard seekingFraction != nil else { return }
        seekingFraction = nil
        hoverFraction = input.duration > 0 ? fraction(x: e.location.x) : nil
        if let seconds = StageOverviewMath.seekSeconds(x: e.location.x, width: bounds.width, duration: input.duration) {
            MainActor.assumeIsolated { onSeek?(seconds) }
        }
        setNeedsDisplay()
    }

    public override func mouseCancelled() {
        seekingFraction = nil
        setNeedsDisplay()
    }
}
