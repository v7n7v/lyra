import XCTest
import LyraCore
@testable import LyraDSPCore

/// The second opinion on the beats of a whole song: it confirms beats that are right in a song that drifts, and only those.
final class BeatSecondOpinionTests: XCTestCase {
    private let sampleRate = 22_050.0
    private let seconds = 45.0

    // MARK: Made-up songs

    /// Beats of a band around `bpm` that gets up to `sway` (a share) faster and slower again.
    private func beats(_ bpm: Double, sway: Double = 0) -> [Double] {
        var times = [0.3]
        while let last = times.last, last < seconds {
            times.append(last + 60 / (bpm * (1 + sway * sin(last / seconds * 2 * .pi))))
        }
        return times
    }

    /// A kick on every beat, a noisy snare on every other one, and a quiet hat in between.
    private func drums(on beats: [Double]) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * sampleRate))
        var noise = Noise()
        func hit(at time: Double, length: Double, _ sample: (Double) -> Double) {
            let start = Int(time * sampleRate)
            for k in 0..<Int(length * sampleRate) where start + k < out.count {
                out[start + k] += Float(sample(Double(k) / sampleRate))
            }
        }
        for (k, time) in beats.enumerated() {
            hit(at: time, length: 0.15) { 0.8 * exp(-$0 / 0.05) * sin(2 * .pi * 55 * $0) }
            if k % 2 == 1 { hit(at: time, length: 0.08) { 0.3 * exp(-$0 / 0.03) * noise.next() } }
            if k + 1 < beats.count { hit(at: (time + beats[k + 1]) / 2, length: 0.02) { 0.08 * exp(-$0 / 0.005) * noise.next() } }
        }
        return out
    }

    private struct Noise {
        var state: UInt64 = 0x9E37_79B9
        mutating func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state % 2_000_001) / 1_000_000 - 1
        }
    }

    /// A grid the whole-song analysis was unsure of.
    private func unsure(_ beats: [Double], bpm: Double, follows: Bool = true) -> BeatGrid {
        BeatGrid(bpm: bpm, firstBeatSeconds: beats[0], confidence: 0.2, beatTimes: follows ? beats : nil)
    }

    private func judged(_ grid: BeatGrid, _ song: [Float]) -> Double {
        BeatSecondOpinion.confirmed(grid, in: song, sampleRate: sampleRate).confidence
    }

    // MARK: Tests

    func testBeatsThatAreRightAreConfirmed() {
        let steady = beats(104)
        XCTAssertGreaterThan(judged(unsure(steady, bpm: 104, follows: false), drums(on: steady)), 0.75)
        let band = beats(104, sway: 0.03), song = drums(on: band)
        XCTAssertGreaterThan(judged(unsure(band, bpm: 104), song), 0.75, "it follows the band")
        XCTAssertLessThan(judged(unsure(band, bpm: 104, follows: false), song), 0.6, "an even grid does not fit this song")
    }

    func testHalfAndDoubleTimeAreTheSameBeats() {
        let all = beats(120), song = drums(on: all)
        let half = all.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        XCTAssertGreaterThan(judged(unsure(half, bpm: 60), song), 0.75)
        let double = zip(all, all.dropFirst()).flatMap { [$0, ($0 + $1) / 2] }
        XCTAssertGreaterThan(judged(unsure(double, bpm: 240), song), 0.75)
    }

    func testBeatsThatAreWrongAreNot() {
        let right = beats(104), song = drums(on: right)
        XCTAssertEqual(judged(unsure(right.map { $0 + 0.19 }, bpm: 104), song), 0.2, accuracy: 0.01, "between the beats")
        XCTAssertEqual(judged(unsure(beats(112), bpm: 112), song), 0.2, accuracy: 0.01, "another tempo")
        XCTAssertEqual(judged(unsure(beats(156), bpm: 156), song), 0.2, accuracy: 0.01, "three beats for two")
        var noise = Noise()
        let hiss = song.map { _ in Float(0.2 * noise.next()) }
        XCTAssertEqual(judged(unsure(right, bpm: 104), hiss), 0.2, accuracy: 0.01, "no beat at all")
    }

    func testAGridThatIsSureStaysAsItIs() {
        let sure = BeatGrid(bpm: 90, firstBeatSeconds: 0, confidence: 0.7)
        XCTAssertEqual(BeatSecondOpinion.confirmed(sure, in: drums(on: beats(120)), sampleRate: sampleRate), sure)
    }
}
