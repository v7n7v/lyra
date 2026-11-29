import Foundation

// Overhaul ownership: U4 (wave 2). Breakdown tags (waveform plan §2 Markings): a stretch of a song where the bass drops
// out while the music carries on ("BREAKDOWN · NO BASS FOR 3 BARS"), found from the low band of the waveform. Pure and
// run off the main thread by the lane.

public struct WaveformBreakdown: Equatable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double
    /// Whole bars the breakdown lasts when the song has a grid.
    public var bars: Int?

    public init(startSeconds: Double, endSeconds: Double, bars: Int? = nil) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.bars = bars
    }

    /// "BREAKDOWN · NO BASS FOR 3 BARS" (or in seconds without a grid).
    public var tag: String {
        if let bars { return "BREAKDOWN · NO BASS FOR \(bars) BAR\(bars == 1 ? "" : "S")" }
        return "BREAKDOWN · NO BASS FOR \(Int((endSeconds - startSeconds).rounded())) S"
    }
}

public enum BreakdownDetector {
    /// The bass must sit this far (dB) below the song's usual bass level to count as gone ...
    public static let dropDB: Float = 14
    /// ... and come back above this (dB below the usual level) to end the breakdown.
    public static let returnDB: Float = 8
    /// Shortest breakdown, in bars (or seconds without a grid).
    public static let minimumBars = 2
    public static let minimumSeconds: Double = 3
    /// A song whose usual bass is below this (dBFS) has no bass to lose.
    public static let minimumBaseDB: Float = -34
    /// The rest of the music must still be playing: overall RMS above this (dBFS).
    public static let musicFloorDB: Float = -42

    /// Breakdowns in `data`, in order. Looks only between the song's first and last bass-heavy moments, so an intro
    /// without a kick drum or an outro that thins out is not tagged.
    public static func detect(data: WaveformData, grid: BeatGrid?) -> [WaveformBreakdown] {
        guard !data.isEmpty else { return [] }
        // About 19 columns a second is plenty (and cheap): the coarsest mip level with at least 15.
        let level = data.levels.last(where: { $0.columnsPerSecond >= 15 }) ?? data.levels[0]
        let count = level.columnCount
        guard count >= 8, level.columnsPerSecond > 0 else { return [] }
        let rate = level.columnsPerSecond

        var lowPower = [Float](repeating: 0, count: count)
        var musicOn = [Bool](repeating: false, count: count)
        for index in 0..<count {
            let column = level.column(at: index)
            let low = WaveformData.decode(column.lowRMS)
            lowPower[index] = low * low
            musicOn[index] = db(WaveformData.decode(column.rms)) > musicFloorDB
        }
        // Average the bass ENERGY over about half a second (a kick drum decays inside a beat) and read it in dB, so a
        // single missing kick is not a breakdown.
        let window = max(1, Int(rate * 0.5))
        let smooth = movingAverage(lowPower, window: window).map { $0 > 1e-12 ? 10 * log10($0) : -120 }

        // The usual bass level: the 80th percentile of the stretches where the music plays.
        let playing = zip(smooth, musicOn).filter { $0.1 }.map { $0.0 }.sorted()
        guard playing.count >= count / 8, let base = percentile(playing, 0.8), base > minimumBaseDB else { return [] }

        guard let firstBass = smooth.indices.first(where: { smooth[$0] >= base - 6 }),
              let lastBass = smooth.indices.last(where: { smooth[$0] >= base - 6 }), lastBass > firstBass else { return [] }

        let barSeconds: Double? = grid.flatMap { $0.bpm > 0 && $0.bpm.isFinite ? Double($0.beatsPerBar) * 60 / $0.bpm : nil }
        let minimumLength = barSeconds.map { $0 * Double(minimumBars) } ?? minimumSeconds

        var result: [WaveformBreakdown] = []
        var start: Int?
        var index = firstBass
        while index <= lastBass {
            let gone = musicOn[index] && smooth[index] < base - dropDB
            let back = smooth[index] >= base - returnDB || !musicOn[index]
            if start == nil {
                if gone { start = index }
            } else if back, let begin = start {
                append(begin: begin, end: index, rate: rate, grid: grid, barSeconds: barSeconds, minimumLength: minimumLength, to: &result)
                start = nil
            }
            index += 1
        }
        if let begin = start {
            append(begin: begin, end: lastBass, rate: rate, grid: grid, barSeconds: barSeconds, minimumLength: minimumLength, to: &result)
        }
        return result
    }

    // MARK: Helpers

    private static func append(begin: Int, end: Int, rate: Double, grid: BeatGrid?, barSeconds: Double?,
                               minimumLength: Double, to result: inout [WaveformBreakdown]) {
        var startTime = Double(begin) / rate
        var endTime = Double(end) / rate
        // Snap the edges to the nearest bar line so the tag lines up with the bar numbers.
        if let grid, barSeconds != nil {
            startTime = MixWindowPlanner.snappedEdge(seconds: startTime, grid: grid, duration: 0, free: false)
            endTime = MixWindowPlanner.snappedEdge(seconds: endTime, grid: grid, duration: 0, free: false)
        }
        guard endTime - startTime >= minimumLength - 1e-6 else { return }
        let bars = barSeconds.map { max(1, Int(((endTime - startTime) / $0).rounded())) }
        result.append(WaveformBreakdown(startSeconds: startTime, endSeconds: endTime, bars: bars))
    }

    private static func db(_ linear: Float) -> Float {
        linear > 1e-6 ? 20 * log10(linear) : -120
    }

    private static func movingAverage(_ values: [Float], window: Int) -> [Float] {
        guard window > 1, values.count > window else { return values }
        var prefix = [Double](repeating: 0, count: values.count + 1)
        for (i, v) in values.enumerated() { prefix[i + 1] = prefix[i] + Double(v) }
        var result = values
        let half = window / 2
        for i in values.indices {
            let lo = max(0, i - half)
            let hi = min(values.count, i + half + 1)
            result[i] = Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return result
    }

    private static func percentile(_ sorted: [Float], _ p: Double) -> Float? {
        guard !sorted.isEmpty else { return nil }
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[index]
    }
}
