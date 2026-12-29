#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

/// Runs every offline analyzer over one decoded track and assembles a `TrackAnalysis`.
///
/// Order: mono mixdown, then the beat grid (everything else depends on it), then
/// phrases, energy, key and loudness concurrently. Pure and thread-safe: call it from
/// any queue. Cost is dominated by the analyzers, not by this glue.
public enum TrackAnalyzer {

    /// Analyzes a whole decoded track.
    ///
    /// - Parameters:
    ///   - interleaved: stereo samples, `L R L R ...`, at least `frameCount * 2` long.
    ///   - frameCount: number of stereo frames.
    ///   - sampleRate: sample rate of `interleaved` (any rate; the analyzers adapt).
    ///   - bandwidth: highest frequency (Hz) the recording holds, when that is less than the sample rate allows.
    /// - Returns: an `.offline` analysis stamped with `TrackAnalysis.currentVersion`.
    ///   Fields the analyzers cannot determine (no stable beat, too short for a key)
    ///   are `nil`; the analysis itself is always returned.
    public static func analyze(interleaved: [Float], frameCount: Int, sampleRate: Double,
                               bandwidth: Double = .infinity) -> TrackAnalysis {
        let frames = max(0, min(frameCount, interleaved.count / 2))
        guard frames > 0, sampleRate > 0, sampleRate.isFinite else {
            return TrackAnalysis(source: .offline, durationSeconds: 0)
        }
        let duration = Double(frames) / sampleRate
        let mono = monoMixdown(interleaved: interleaved, frameCount: frames)

        let grid = BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate)

        // Four independent jobs; results land in distinct slots of a shared box.
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: 4) { job in
            switch job {
            case 0:
                if let grid {
                    results.set(phrases: PhraseDetector.detect(mono: mono, sampleRate: sampleRate, grid: grid))
                }
            case 1:
                results.set(energy: EnergyAnalyzer.analyze(mono: mono, sampleRate: sampleRate, grid: grid, bandwidth: bandwidth))
            case 2:
                results.set(key: KeyDetector.detect(mono: mono, sampleRate: sampleRate))
            default:
                results.set(loudness: LoudnessMeter.measure(interleaved: interleaved, frameCount: frames,
                                                             sampleRate: sampleRate))
            }
        }
        let snapshot = results.snapshot()

        return TrackAnalysis(
            version: TrackAnalysis.currentVersion,
            source: .offline,
            durationSeconds: duration,
            grid: grid,
            phrases: snapshot.phrases,
            key: snapshot.key,
            energy: snapshot.energy,
            loudness: snapshot.loudness
        )
    }

    /// `(L + R) / 2` for each frame.
    static func monoMixdown(interleaved: [Float], frameCount: Int) -> [Float] {
        var mono = [Float](repeating: 0, count: frameCount)
        guard frameCount > 0 else { return mono }
        interleaved.withUnsafeBufferPointer { src in
            mono.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_vadd(s, 2, s + 1, 2, d, 1, vDSP_Length(frameCount))
                var half: Float = 0.5
                vDSP_vsmul(d, 1, &half, d, 1, vDSP_Length(frameCount))
            }
        }
        return mono
    }

    /// Slots for the concurrent jobs. Each job writes exactly one field; the lock keeps
    /// the Swift 6 data-race checker (and the reader) honest.
    private final class Results: @unchecked Sendable {
        struct Snapshot {
            var phrases: PhraseMap?
            var energy: EnergyProfile?
            var key: MusicalKey?
            var loudness: LoudnessInfo?
        }
        private let lock = NSLock()
        private var value = Snapshot()

        func set(phrases: PhraseMap) { lock.lock(); value.phrases = phrases; lock.unlock() }
        func set(energy: EnergyProfile) { lock.lock(); value.energy = energy; lock.unlock() }
        func set(key: MusicalKey?) { lock.lock(); value.key = key; lock.unlock() }
        func set(loudness: LoudnessInfo) { lock.lock(); value.loudness = loudness; lock.unlock() }
        func snapshot() -> Snapshot { lock.lock(); defer { lock.unlock() }; return value }
    }
}
