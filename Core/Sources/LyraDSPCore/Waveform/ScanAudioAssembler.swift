#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

/// Turns what the silent scanner hears into the song's waveform columns, and keeps the audio (in memory only, never
/// on disk) until the whole song is there to measure its beat grid, key and structure.
///
/// The song plays `rate` times faster with its pitch left to rise, so `tapRate` heard frames per second are
/// `tapRate / rate` frames per song second: nothing is stretched, the sound is simply taken as recorded at that lower
/// sample rate. Where each frame belongs in the song comes from the page's clock (`ScanClock`) and from how much
/// earlier the tap hears a sound than the page's clock says (`lead`, `ScanLead`).
///
/// One thread at a time.
public final class ScanAudioAssembler: @unchecked Sendable {
    public struct Columns: Equatable, Sendable {
        /// Index of the first column (150 per song second).
        public var first: Int
        /// `WaveformColumn.bytes` order, 8 per column.
        public var bytes: [UInt8]
        public var count: Int { bytes.count / WaveformData.bytesPerColumn }
    }

    /// A run begins with this much song that only settles the filters (not at the very start of the song).
    public static let settleSeconds = 0.35
    /// Heard frames may drift this far (song seconds) from the clock before they are moved.
    static let slipTolerance = 0.0015
    /// Further than this is not drift: the run is broken.
    static let slipLimit = 0.25

    public let tapRate: Double
    public let rate: Double
    public let duration: Double
    /// Frames per song second.
    public let songRate: Double
    /// Stretches whose columns were made.
    public private(set) var heard = SongSpans()
    /// The run in progress can no longer be placed (a stall, a jump): end it and start another.
    public private(set) var isBroken = false

    // The whole song, for the analysis. Empty for a song too long to analyse.
    private var archive: [Float]
    private var archived = SongSpans()
    // Stereo width of what was heard: the archive is mono, and loudness is measured in stereo.
    private var stereoPower = 0.0
    private var monoPower = 0.0
    private var peak: Float = 0

    // The run in progress.
    private struct Block { var host: Double; var mono: [Float] }
    private var clock: ScanClock
    private var lead = 0.0
    private var pending: [Block] = []
    private var window: [Float] = []
    private var windowBase = 0
    private var nextFrame: Int?
    /// Nothing before this frame belongs to the run in progress.
    private var firstFrame = 0
    private var nextColumn = 0
    private let framesPerColumn: Double
    private let lastFrame: Int

    /// `keepsAudio`: keep the song in memory for `analysis()`.
    public init(tapRate: Double, rate: Double, duration: Double, keepsAudio: Bool) {
        self.tapRate = tapRate
        self.rate = rate
        self.duration = max(0, duration)
        songRate = tapRate / rate
        framesPerColumn = songRate / WaveformData.columnsPerSecond
        lastFrame = Int(self.duration * songRate)
        clock = ScanClock(rate: rate)
        archive = keepsAudio ? [Float](repeating: 0, count: max(0, lastFrame)) : []
    }

    // MARK: A run

    /// The page is about to start at `start`. What the tap hears until then is the page standing still, and not the song
    /// before that place.
    public func beginRun(lead: Double, at start: Double) {
        clock = ScanClock(rate: rate)
        self.lead = lead
        firstFrame = Int((max(0, start) * songRate).rounded())
        pending.removeAll()
        window.removeAll(keepingCapacity: true)
        nextFrame = nil
        isBroken = false
    }

    /// The page said it was at `song` at `host` (seconds on the Mac's clock).
    public func clock(host: Double, song: Double) {
        if clock.add(host: host, song: song) == .broke { isBroken = true }
    }

    /// Frames from the tap, interleaved stereo, the first heard at `host`. `gain`: the page plays far below its own
    /// level, this brings it back.
    public func hear(_ stereo: UnsafeBufferPointer<Float>, host: Double, gain: Float = 1) {
        let frames = stereo.count / 2
        guard frames > 0, let base = stereo.baseAddress, !isBroken else { return }
        var mono = [Float](repeating: 0, count: frames)
        var half: Float = 0.5 * gain
        var top: Float = 0
        mono.withUnsafeMutableBufferPointer { m in
            vDSP_vadd(base, 2, base + 1, 2, m.baseAddress!, 1, vDSP_Length(frames))
            vDSP_vsmul(m.baseAddress!, 1, &half, m.baseAddress!, 1, vDSP_Length(frames))
        }
        vDSP_maxmgv(base, 1, &top, vDSP_Length(frames * 2))
        peak = max(peak, top * gain)
        var both: Float = 0, middle: Float = 0
        vDSP_svesq(base, 1, &both, vDSP_Length(frames * 2))
        vDSP_svesq(mono, 1, &middle, vDSP_Length(frames))
        stereoPower += Double(both) * Double(gain * gain)
        monoPower += 2 * Double(middle)
        pending.append(Block(host: host, mono: mono))
    }

    /// The page's position at `host`, once its clock is steady.
    public func position(atHost host: Double) -> Double? { clock.song(atHost: host) }

    /// Places what can be placed and returns the new columns. While the run goes on, a frame waits until the page's
    /// clock has steadily passed it; `final` (the page was paused on purpose) takes everything heard by then.
    public func advance(final: Bool = false) -> Columns? {
        if let steady = clock.steadyUntil {
            let limit = final && !isBroken ? steady : steady - lead
            var taken = 0
            for block in pending {
                guard block.host + Double(block.mono.count) / tapRate <= limit, place(block) else { break }
                taken += 1
            }
            pending.removeFirst(taken)
        }
        return makeColumns(final: final)
    }

    private func place(_ block: Block) -> Bool {
        guard let page = clock.song(atHost: block.host) else { return false }
        let expected = Int(((page + lead * rate) * songRate).rounded())
        var samples = block.mono[...]
        if let next = nextFrame {
            let slip = expected - next
            if abs(slip) > Int(Self.slipLimit * songRate) {
                isBroken = true
                return false
            }
            if abs(slip) > Int(Self.slipTolerance * songRate) {
                if slip > 0 {
                    append(ArraySlice(repeatElement(window.last ?? 0, count: slip)))
                } else {
                    samples = samples.dropFirst(-slip)
                }
            }
        } else {
            samples = samples.dropFirst(max(0, firstFrame - expected))
            guard !samples.isEmpty else { return true }
            let start = max(firstFrame, expected)
            nextFrame = start
            windowBase = start
            let settled = start == 0 ? 0 : Double(start) / songRate + Self.settleSeconds
            nextColumn = Int((settled * WaveformData.columnsPerSecond).rounded(.up))
        }
        append(samples)
        return true
    }

    private func append(_ samples: ArraySlice<Float>) {
        guard let next = nextFrame else { return }
        let room = max(0, lastFrame - next)
        let taken = samples.prefix(room)
        guard !taken.isEmpty else { return }
        window.append(contentsOf: taken)
        if !archive.isEmpty {
            archive.replaceSubrange(next..<(next + taken.count), with: taken)
            archived.insert(SongSpan(Double(next) / songRate, Double(next + taken.count) / songRate))
        }
        nextFrame = next + taken.count
    }

    private func boundary(_ column: Int) -> Int { Int((Double(column) * framesPerColumn).rounded()) }

    private func makeColumns(final: Bool) -> Columns? {
        guard let end = nextFrame, !window.isEmpty else { return nil }
        var last = Int(Double(end) / framesPerColumn) + 1
        while last > nextColumn, boundary(last) > end { last -= 1 }
        let count = last - nextColumn
        guard count >= (final ? 1 : Self.smallestBatch) else { return nil }
        var bytes = [UInt8](repeating: 0, count: count * WaveformData.bytesPerColumn)
        let first = nextColumn
        window.withUnsafeBufferPointer { audio in
            bytes.withUnsafeMutableBufferPointer { out in
                WaveformAnalyzer.measure(audio.baseAddress!, windowBase: windowBase, windowFrames: audio.count, sampleRate: songRate,
                                         firstColumn: first, columnCount: count, out: out.baseAddress!, parallelism: 1)
            }
        }
        Self.correct(&bytes, rate: rate)
        heard.insert(SongSpan(Double(first) / WaveformData.columnsPerSecond, Double(last) / WaveformData.columnsPerSecond))
        nextColumn = last
        // Keep only what the next columns' filters settle on.
        let keep = max(windowBase, boundary(last) - Int((WaveformColumnEngine.warmUpSeconds + 0.05) * songRate))
        window.removeFirst(min(window.count, keep - windowBase))
        windowBase = keep
        return Columns(first: first, bytes: bytes)
    }

    /// Columns per batch while a run goes on (a fifth of a song second).
    static let smallestBatch = 30

    /// Puts back the average loss of the high band at `rate`, and marks a silent column as heard (a waveform's
    /// all-zero column means "never heard").
    static func correct(_ bytes: inout [UInt8], rate: Double) {
        let share = min(1, max(0, (rate - 1) / (StreamScanRules.rate - 1)))
        let unitsPerDB = 254.0 / 48
        let peak = Int((StreamScanRules.highPeakCorrectionDB * share * unitsPerDB).rounded())
        let rms = Int((StreamScanRules.highRMSCorrectionDB * share * unitsPerDB).rounded())
        for o in stride(from: 0, to: bytes.count, by: WaveformData.bytesPerColumn) {
            if bytes[o + 4] > 0 { bytes[o + 4] = UInt8(min(255, Int(bytes[o + 4]) + peak)) }
            if bytes[o + 5] > 0 { bytes[o + 5] = UInt8(min(Int(bytes[o + 4]), Int(bytes[o + 5]) + rms)) }
            if bytes[o + 6] == 0 { bytes[o + 6] = 1 }
        }
    }

    // MARK: The whole song

    /// Stretches still to hear before `analysis()` can say anything.
    public var missingForAnalysis: [SongSpan] {
        archive.isEmpty ? [] : archived.missing(in: StreamScanRules.whole(duration: duration), minimum: StreamScanRules.smallestHole)
    }

    public var canAnalyse: Bool { !archive.isEmpty && missingForAnalysis.isEmpty }

    /// Beat grid, phrases, key, energy and loudness of the whole song, as for a file. Takes a second or so: call it
    /// off the main thread.
    public func analysis() -> TrackAnalysis? {
        guard canAnalyse else { return nil }
        // The beat tracker times beats in steps of 256 frames: give it the full rate again (nothing above a quarter of
        // the range comes back, but the steps are as fine as for a file).
        let factor = max(1, Int(rate.rounded()))
        let mono = Self.upsample(archive, by: factor)
        var stereo = [Float](repeating: 0, count: mono.count * 2)
        var one: Float = 1
        mono.withUnsafeBufferPointer { m in
            stereo.withUnsafeMutableBufferPointer { s in
                vDSP_vsmul(m.baseAddress!, 1, &one, s.baseAddress!, 2, vDSP_Length(m.count))
                vDSP_vsmul(m.baseAddress!, 1, &one, s.baseAddress! + 1, 2, vDSP_Length(m.count))
            }
        }
        var result = TrackAnalyzer.analyze(interleaved: stereo, frameCount: mono.count, sampleRate: songRate * Double(factor),
                                           bandwidth: songRate / 2)
        result.durationSeconds = duration
        if let grid = result.grid {
            result.grid = BeatSecondOpinion.confirmed(grid, in: mono, sampleRate: songRate * Double(factor))
        }
        if var loudness = result.loudness, monoPower > 0, stereoPower > 0 {
            loudness.integratedLUFS += 10 * log10(stereoPower / monoPower)
            loudness.peakDBFS = 20 * log10(Double(max(peak, 1e-6)))
            result.loudness = loudness
        }
        return result
    }

    /// `x` at `factor` times its sample rate (windowed sinc).
    static func upsample(_ x: [Float], by factor: Int, taps: Int = 32) -> [Float] {
        guard factor > 1, x.count > taps else { return x }
        let half = taps / 2
        // Room for the filter on both sides, so every output has a full set of inputs.
        let padded = [Float](repeating: 0, count: half) + x + [Float](repeating: 0, count: half)
        var y = [Float](repeating: 0, count: x.count * factor)
        var out = [Float](repeating: 0, count: x.count)
        var one: Float = 1
        for phase in 0..<factor {
            var h = [Float](repeating: 0, count: taps)
            var sum: Float = 0
            for k in 0..<taps {
                // Input k of output n sits at n - half + 1 + k; the output at n + phase / factor.
                let t = Double(k - half + 1) - Double(phase) / Double(factor)
                let a = Double.pi * t * 0.95
                let sinc = abs(a) < 1e-9 ? 1 : sin(a) / a
                let fade = 0.5 + 0.5 * cos(Double.pi * t / Double(half + 1))
                h[k] = Float(sinc * max(0, fade))
                sum += h[k]
            }
            for k in 0..<taps { h[k] /= sum }
            padded.withUnsafeBufferPointer { p in
                vDSP_desamp(p.baseAddress! + 1, 1, h, &out, vDSP_Length(x.count), vDSP_Length(taps))
            }
            y.withUnsafeMutableBufferPointer { vDSP_vsmul(out, 1, &one, $0.baseAddress! + phase, factor, vDSP_Length(x.count)) }
        }
        return y
    }
}
