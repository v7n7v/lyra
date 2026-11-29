#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore
import Synchronization

/// What a stream deck's live key/energy analysis has found so far.
public struct LiveKeyEnergyResult: Equatable, Sendable {
    /// Detected key (confidence 0...1), nil until enough tonal audio was heard.
    public var key: MusicalKey?
    /// Energy 1...10 on `EnergyAnalyzer`'s scale, from the audio heard so far (nil until `minimumSeconds`).
    public var energyScore: Double?
    /// Seconds of program material (audible audio only) the result is based on.
    public var analyzedSeconds: Double

    public init(key: MusicalKey? = nil, energyScore: Double? = nil, analyzedSeconds: Double = 0) {
        self.key = key
        self.energyScore = energyScore
        self.analyzedSeconds = analyzedSeconds
    }
}

/// Rules for folding a live key/energy result into a track's stored analysis. Pure, so it is unit-tested.
public enum LiveAnalysisMerge {
    /// A live key is trusted from this detector confidence (KeyDetector's best-vs-second margin scaled to 0...1).
    public static let minimumKeyConfidence = 0.5
    /// Audio needed before anything is merged (KeyDetector itself needs 20 s).
    public static let minimumSeconds = 30.0

    /// True when `result` may be merged at all.
    public static func isConfident(_ result: LiveKeyEnergyResult?) -> Bool {
        guard let result, result.analyzedSeconds >= minimumSeconds else { return false }
        if let key = result.key, key.confidence >= minimumKeyConfidence { return true }
        return result.energyScore != nil
    }

    /// `analysis` with the live key and energy folded in, or `analysis` unchanged.
    ///
    /// - An analysis made from the whole decoded file (`.offline`) or entered by the user (`.manual`) is never
    ///   touched: it is better than anything heard live.
    /// - A live key replaces a stored live key only when it is confident and at least as confident as the stored
    ///   one; with no stored key it needs only to be confident.
    /// - Live energy fills a missing energy, or replaces a stored live one (longer listening is better).
    ///   It is a score only: the curve and vocal estimate stay empty because the first minute is not the track.
    public static func merging(_ result: LiveKeyEnergyResult?, into analysis: TrackAnalysis) -> TrackAnalysis {
        guard let result, result.analyzedSeconds >= minimumSeconds,
              analysis.source == .live else { return analysis }
        var merged = analysis
        if let key = result.key, key.confidence >= minimumKeyConfidence,
           analysis.key == nil || key.confidence >= (analysis.key?.confidence ?? 0) {
            merged.key = key
        }
        if let score = result.energyScore, score.isFinite {
            merged.energy = EnergyProfile(score: score, curve: [], vocalPresence: [], curveIsPerBar: false)
        }
        return merged
    }
}

/// Key and energy of a streaming track, measured while it plays (AI DJ, B6).
///
/// The tap audio is copied on the audio thread into a preallocated single-producer ring buffer (`process`: no
/// locks, allocation, Objective-C or Swift-runtime calls). A background timer drains the ring, keeps the first
/// `analysisSeconds` of audible audio (silence and a paused deck do not count) in a preallocated mono buffer and,
/// at two checkpoints (`checkpointSeconds` and `analysisSeconds`), runs `KeyDetector` (chroma from a vDSP FFT,
/// correlated with the Krumhansl-Kessler / Temperley profiles) and `EnergyAnalyzer` on it, publishing a
/// `LiveKeyEnergyResult`.
///
/// Limits worth knowing: only the first minute is heard, so energy is the energy of the opening (usually a little
/// below the track's average) and a key change later in the song is not seen; a stream played through
/// EQ/filter/FX before the tap point is analysed as modified.
///
/// Pre-scan (feature/prescan): nothing here depends on the audio being real time. During a silent pre-scan the tap
/// plays the song at 2x with its pitch preserved, so the chroma (key) and the loudness-based energy are the same;
/// the buffer simply holds up to two minutes of song in its one minute of audio, and `analyzedSeconds` stays in
/// seconds of tap audio, which `AnalysisService` already compares with the position divided by the deck's rate.
///
/// Threading: `process` is called by one audio thread. `drain`, `result` and `reset` may be called from any
/// thread (`drain` is serialised internally). `reset` only raises a flag and is handled at the next drain.
public final class LiveKeyEnergyAnalyzer: @unchecked Sendable {
    public let sampleRate: Double
    public let checkpointSeconds: Double
    public let analysisSeconds: Double

    private let ring: SPSCRingBuffer
    /// Audio thread only: interleaves a left/right pair into the ring in bounded pieces.
    private let producerScratch: UnsafeMutablePointer<Float>
    private static let producerChunkFrames = 1024

    /// Raised by the consumer when the mono buffer is full (the audio thread then skips the copy) and lowered by a reset.
    private let collecting = Atomic<Bool>(true)
    private let resetRequested = Atomic<UInt64>(0)
    private let enabled = Atomic<Bool>(true)

    // Consumer state (guarded by `consumerLock`).
    private let consumerLock = NSLock()
    private var resetHandled: UInt64 = 0
    private let mono: UnsafeMutablePointer<Float>
    private let monoCapacity: Int
    private var monoCount = 0
    private let drainScratch: UnsafeMutablePointer<Float>
    private static let drainFrames = 4096
    private var checkpointsDone = 0
    /// Frames of silence seen since the last audible block (not yet written to `mono`).
    private var silentRun = 0
    private var timer: DispatchSourceTimer?

    private let resultLock = NSLock()
    private var published: LiveKeyEnergyResult?

    /// RMS below which a block is treated as silence (about -66 dBFS).
    static let silenceRMS: Float = 5e-4
    /// A gap of silence up to this long is a rest in the music and stays in the analysed audio (it carries the
    /// rhythm); a longer one is a paused deck and is dropped.
    static let maximumRestSeconds = 1.0

    public init(sampleRate: Double = 48_000, checkpointSeconds: Double = 30, analysisSeconds: Double = 60) {
        let rate = sampleRate.isFinite && sampleRate >= 8_000 ? sampleRate : 48_000
        self.sampleRate = rate
        self.analysisSeconds = max(KeyDetector.minimumSeconds + 1, analysisSeconds)
        self.checkpointSeconds = min(self.analysisSeconds, max(KeyDetector.minimumSeconds + 1, checkpointSeconds))
        ring = SPSCRingBuffer(capacityFrames: Int(rate * 2))
        producerScratch = .allocate(capacity: Self.producerChunkFrames * 2)
        producerScratch.initialize(repeating: 0, count: Self.producerChunkFrames * 2)
        monoCapacity = Int(self.analysisSeconds * rate)
        mono = .allocate(capacity: monoCapacity)
        mono.initialize(repeating: 0, count: monoCapacity)
        drainScratch = .allocate(capacity: Self.drainFrames * 2)
        drainScratch.initialize(repeating: 0, count: Self.drainFrames * 2)
    }

    deinit {
        timer?.cancel()
        producerScratch.deallocate()
        mono.deallocate()
        drainScratch.deallocate()
    }

    // MARK: - Audio thread

    /// Copies a block into the ring. Real-time safe; drops audio when the ring is full or analysis is complete.
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, collecting.load(ordering: .relaxed), enabled.load(ordering: .relaxed) else { return }
        var done = 0
        while done < frameCount {
            let chunk = min(Self.producerChunkFrames, frameCount - done)
            for i in 0..<chunk {
                producerScratch[2 * i] = left[done + i]
                producerScratch[2 * i + 1] = right[done + i]
            }
            ring.writeInterleaved(producerScratch, frameCount: chunk)
            done += chunk
        }
    }

    // MARK: - Control

    /// Pauses or resumes collection (a local deck has its offline analysis and need not be listened to).
    public var isEnabled: Bool {
        get { enabled.load(ordering: .relaxed) }
        set { enabled.store(newValue, ordering: .relaxed) }
    }

    /// Forgets everything heard (a new track loaded). Any thread; handled at the next drain.
    public func reset() {
        _ = resetRequested.add(1, ordering: .releasing)
        resultLock.lock()
        published = nil
        resultLock.unlock()
    }

    /// Frames written by the audio thread and not yet drained (diagnostics and tests).
    public var pendingFrames: Int { ring.availableToReadFrames }

    /// The latest result, nil until the first checkpoint.
    public var result: LiveKeyEnergyResult? {
        resultLock.lock()
        defer { resultLock.unlock() }
        return published
    }

    /// Starts the background drain (every 0.5 s on a utility queue). Idempotent.
    public func startPolling() {
        consumerLock.lock()
        defer { consumerLock.unlock() }
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.lyra.live-key-energy", qos: .utility))
        source.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
        timer = source
    }

    public func stopPolling() {
        consumerLock.lock()
        timer?.cancel()
        timer = nil
        consumerLock.unlock()
    }

    /// Moves audio from the ring into the analysis buffer and runs a due checkpoint. Called by the timer; tests call
    /// it directly. Never call it from the audio thread.
    public func drain() {
        consumerLock.lock()
        defer { consumerLock.unlock() }

        let requested = resetRequested.load(ordering: .acquiring)
        if requested != resetHandled {
            resetHandled = requested
            monoCount = 0
            checkpointsDone = 0
            silentRun = 0
            ring.discard(frames: ring.availableToReadFrames)
            collecting.store(true, ordering: .relaxed)
            return
        }

        while monoCount < monoCapacity {
            let want = min(Self.drainFrames, monoCapacity - monoCount, ring.availableToReadFrames)
            if want <= 0 { break }
            let got = ring.readInterleaved(into: drainScratch, frameCount: want)
            if got <= 0 { break }
            // Mono mix of the chunk; blocks that are (nearly) silent do not count as program material.
            var sumSquares: Float = 0
            for i in 0..<got {
                let m = 0.5 * (drainScratch[2 * i] + drainScratch[2 * i + 1])
                drainScratch[i] = m
                sumSquares += m * m
            }
            guard (sumSquares / Float(got)).squareRoot() >= Self.silenceRMS else {
                silentRun += got
                continue
            }
            if silentRun > 0 {
                // A short rest before this block stays (as zeros); a long gap was a pause.
                if Double(silentRun) <= Self.maximumRestSeconds * sampleRate {
                    let rest = min(silentRun, monoCapacity - monoCount)
                    (mono + monoCount).update(repeating: 0, count: rest)
                    monoCount += rest
                }
                silentRun = 0
            }
            let room = min(got, monoCapacity - monoCount)
            (mono + monoCount).update(from: drainScratch, count: room)
            monoCount += room
        }
        if monoCount >= monoCapacity {
            collecting.store(false, ordering: .relaxed)
            ring.discard(frames: ring.availableToReadFrames)   // nothing more is wanted: do not let it back up
        }

        let seconds = Double(monoCount) / sampleRate
        let due: Bool
        switch checkpointsDone {
        case 0: due = seconds >= checkpointSeconds
        case 1: due = monoCount >= monoCapacity
        default: due = false
        }
        guard due else { return }
        checkpointsDone += 1
        let analysed = analyseHeardAudio()
        resultLock.lock()
        // A reset that arrived while analysing wins.
        if resetRequested.load(ordering: .acquiring) == resetHandled { published = analysed }
        resultLock.unlock()
    }

    // MARK: - Analysis

    private func analyseHeardAudio() -> LiveKeyEnergyResult {
        let samples = Array(UnsafeBufferPointer(start: mono, count: monoCount))
        let seconds = Double(monoCount) / sampleRate
        let key = KeyDetector.detect(mono: samples, sampleRate: sampleRate)
        let energy = EnergyAnalyzer.analyze(mono: samples, sampleRate: sampleRate, grid: nil)
        return LiveKeyEnergyResult(key: key, energyScore: energy.score, analyzedSeconds: seconds)
    }
}
