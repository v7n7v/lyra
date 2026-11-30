import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: the beat / bar / phrase line layers of `StageLaneNSView` (`layoutLines`). Instead of one CALayer per line, the
// lines and their bar numbers are drawn ONCE into a single GPU bitmap that covers up to three lane-widths of song time
// around the playhead; while the song scrolls the bitmap is only blitted (at a whole device pixel, so the 1 px lines stay
// crisp). It is drawn again when the zoom, size, grid, bar-number setting or screen scale changes, or when the playhead
// has travelled half the slack the bitmap leaves on each side (about every 3 lane widths of playing time).

/// Everything the grid bitmap's pixels depend on. Equal keys draw equal bitmaps.
struct StageGridKey: Equatable {
    var width: Double
    var height: Double
    var scale: Double
    var visibleSongSeconds: Double
    var grid: BeatGrid?
    var phrases: PhraseMap?
    var duration: Double
    var showBarNumbers: Bool
    var gpuEpoch: UInt64
}

/// The line colours (Mac `color(for:)`): beat 7 %, bar 18 %, phrase 30 % white.
enum StageLineStyle {
    static func color(_ kind: StageLineKind) -> Color {
        switch kind {
        case .beat: return Color(1, 1, 1, 0.07)
        case .bar: return Color(1, 1, 1, 0.18)
        case .phrase: return Color(1, 1, 1, 0.30)
        }
    }
    /// Bar numbers: 9 dp mono, quiet.
    static var numberStyle: TextStyle { TextStyle(family: Graphics.numeralFamily, size: 9, weight: 500) }
    static var numberColor: Color { Color(1, 1, 1, 0.52) }

    /// Show every n-th bar number so two numbers never get closer than 34 points (Mac: `labelStride`).
    static func labelStride(barPoints: Double) -> Int {
        var stride = 1
        while stride < 16, barPoints * Double(stride) < 34 { stride *= 2 }
        return stride
    }
}

@MainActor
final class StageGridLayer {
    nonisolated init() {}
    private(set) var bitmap: GPUBitmap?
    private(set) var key: StageGridKey?
    /// Song time at the middle of the bitmap.
    private(set) var coverCenter = 0.0
    /// Song seconds the bitmap covers each side of its centre.
    private(set) var halfCoverSeconds = 0.0
    private(set) var renderCount = 0
    private(set) var lineCount = 0

    /// Widest the bitmap may be in device pixels (a Direct2D bitmap tops out at 16384).
    static let maxBitmapPixels = 15_000.0

    func invalidate() { key = nil }

    /// Whether the bitmap has to be drawn again for `time`.
    func needsRender(key new: StageGridKey, time: Double, bitmapValid: Bool) -> Bool {
        guard bitmapValid, key == new else { return true }
        let slack = halfCoverSeconds - 0.5 * new.visibleSongSeconds
        return abs(time - coverCenter) > max(0.25 * new.visibleSongSeconds, slack * 0.5)
    }

    /// Draws the lines around `time` if needed (outside the frame's draw session). Returns true when it drew.
    @discardableResult
    func prepare(graphics: Graphics, key new: StageGridKey, time: Double, hasUsableWaveform: Bool) -> Bool {
        guard new.width > 2, new.height > 2 else { bitmap = nil; key = nil; return false }
        guard needsRender(key: new, time: time, bitmapValid: bitmap?.isValid ?? false) else { return false }
        let visible = new.visibleSongSeconds
        let spp = visible / new.width                                   // song seconds per point
        let factor = min(3, max(1.5, Self.maxBitmapPixels / (new.width * new.scale)))
        let half = factor / 2 * visible
        let widthPoints = factor * new.width
        if bitmap == nil || bitmap!.size != Size(widthPoints, new.height) || bitmap!.scale != new.scale || !(bitmap?.isValid ?? false) {
            bitmap = GPUBitmap(graphics: graphics, size: Size(widthPoints, new.height), scale: new.scale)
        }
        guard let bitmap else { return false }
        coverCenter = time
        halfCoverSeconds = half
        key = new
        let left = time - half
        let range = left...(time + half)
        let hairline = 1 / new.scale
        let height = new.height
        func snap(_ v: Double) -> Double { (v * new.scale).rounded() / new.scale }
        var drawn = 0
        let ok = bitmap.render(clear: .clear) { c in
            guard hasUsableWaveform else { return }
            if let grid = new.grid, grid.bpm > 0, grid.bpm.isFinite {
                let beatPoints = grid.secondsPerBeat / max(spp, 1e-9)
                let barPoints = beatPoints * Double(grid.beatsPerBar)
                let stride = StageLineStyle.labelStride(barPoints: barPoints)
                let lines = StageGridLines.lines(grid: grid, phrases: new.phrases, range: range, duration: new.duration)
                for line in lines {
                    if line.kind == .beat, beatPoints < 4 { continue }
                    let x = snap((line.time - left) / spp)
                    c.fillRect(Rect(x, 0, hairline, height), StageLineStyle.color(line.kind))
                    drawn += 1
                    if new.showBarNumbers, let bar = line.barNumber, (bar - 1) % stride == 0 {
                        c.text("\(bar)", at: Point(x + 4, 3), style: StageLineStyle.numberStyle, color: StageLineStyle.numberColor)
                    }
                }
            } else if new.duration > 0 {
                for tick in StageGridLines.timeTicks(range: range, visibleSeconds: visible, duration: new.duration) {
                    let x = snap((tick.time - left) / spp)
                    c.fillRect(Rect(x, 0, hairline, height), StageLineStyle.color(tick.isMajor ? .bar : .beat))
                    drawn += 1
                    if new.showBarNumbers, let label = tick.label {
                        c.text(label, at: Point(x + 4, 3), style: StageLineStyle.numberStyle, color: StageLineStyle.numberColor)
                    }
                }
            }
        }
        lineCount = drawn
        if ok { renderCount += 1 } else { self.key = nil }
        return ok
    }

    /// Blits the bitmap with the playhead at `time` and the lane `laneWidth` points wide.
    func draw(in canvas: Canvas, time: Double, laneWidth: Double, spp: Double) {
        guard let bitmap, bitmap.isValid, spp > 0 else { return }
        let left = coverCenter - halfCoverSeconds
        let x = laneWidth / 2 + (left - time) / spp
        canvas.draw(bitmap, at: Point(x, 0))
    }
}
