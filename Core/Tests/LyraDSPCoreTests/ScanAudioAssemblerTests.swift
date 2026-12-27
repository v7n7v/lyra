import XCTest
import LyraCore
@testable import LyraDSPCore

/// The scanner's ear, with a pretend page: a song played four times too fast, heard by the tap a quarter of a second
/// before the page's clock says so.
final class ScanAudioAssemblerTests: XCTestCase {
    private let tapRate = 48_000.0, songRate = 12_000.0, lead = 0.2515

    private func song(_ seconds: Double) -> [Float] {
        let kicks = WaveformTestSignals.kicks(seconds: seconds, rate: songRate)
        return kicks.enumerated().map { i, k in
            let t = Double(i) / songRate
            return k * 0.7 + 0.12 * Float(sin(2 * .pi * 900 * t) * (0.6 + 0.4 * sin(2 * .pi * 0.31 * t)))
                + 0.06 * Float(sin(2 * .pi * 4000 * t) * (sin(2 * .pi * 1.7 * t) > 0 ? 1 : 0.2))
        }
    }

    /// Plays `song` from `start` to `end` into the assembler and returns the columns by index.
    /// `stallAt`: the page stands still for half a second there and the tap hears silence.
    /// `startsAfter`: how long the page takes to start, while the tap already hears its silence.
    private func play(_ song: [Float], into assembler: ScanAudioAssembler, from start: Double, to end: Double, drift: Double = 0,
                      stallAt: Double? = nil, startsAfter: Double = 0, columns: inout [Int: [UInt8]]) {
        assembler.beginRun(lead: lead, at: start)
        let h0 = 500.0 + start   // the page's clock starts moving here
        let speed = 4 * (1 + drift)
        func page(_ host: Double) -> Double {
            let t = start + max(0, host - h0) * speed
            if let stallAt, t > stallAt { return stallAt }
            return t
        }
        var host = h0 - lead - startsAfter, nextReport = h0 - 0.1, jitter = 0.0
        while page(host) < end, !assembler.isBroken {
            let frames = 512
            var block = [Float](repeating: 0, count: frames * 2)
            let first = Int(((start + (host + lead - h0) * speed) * songRate).rounded())
            for i in 0..<frames {
                let k = first + i
                let silent = (stallAt.map { Double(k) / songRate > $0 } ?? false) || (startsAfter > 0 && Double(k) / songRate < start)
                let v = k >= 0 && k < song.count && !silent ? song[k] : 0
                block[2 * i] = v; block[2 * i + 1] = v
            }
            block.withUnsafeBufferPointer { assembler.hear($0, host: host) }
            host += Double(frames) / tapRate
            while nextReport < host {
                jitter = jitter == 0.0015 ? -0.0015 : 0.0015
                assembler.clock(host: nextReport, song: page(nextReport) + (nextReport > h0 ? jitter : 0))
                nextReport += 0.04
            }
            collect(assembler.advance(), into: &columns)
        }
        collect(assembler.advance(final: true), into: &columns)
    }

    private func collect(_ made: ScanAudioAssembler.Columns?, into columns: inout [Int: [UInt8]]) {
        guard let made else { return }
        for c in 0..<made.count { columns[made.first + c] = Array(made.bytes[(c * 8)..<(c * 8 + 8)]) }
    }

    private func reference(_ song: [Float]) -> [UInt8] {
        var bytes = song.withUnsafeBufferPointer { WaveformAnalyzer.analyze(mono: $0, sampleRate: songRate) }.levels[0].bytes
        ScanAudioAssembler.correct(&bytes, rate: 4)
        return bytes
    }

    func testColumnsLandWhereTheSongHasThem() {
        let audio = song(30)
        let expected = reference(audio)
        let assembler = ScanAudioAssembler(tapRate: tapRate, rate: 4, duration: 30, keepsAudio: true)
        var columns: [Int: [UInt8]] = [:]
        play(audio, into: assembler, from: 10, to: 29.55, columns: &columns)
        play(audio, into: assembler, from: 0, to: 11, drift: 0.00006, columns: &columns)
        XCTAssertFalse(assembler.isBroken)
        XCTAssertTrue(StreamScanRules.isComplete(assembler.heard, duration: 30), "\(assembler.heard)")
        var worst = 0
        for (index, bytes) in columns { for b in 0..<8 { worst = max(worst, abs(Int(bytes[b]) - Int(expected[index * 8 + b]))) } }
        // Placed to the sample but for the clock's jitter (1.5 ms of song): columns match closely, loud ones exactly.
        var sum = 0.0
        for (index, bytes) in columns { sum += Double(abs(Int(bytes[7]) - Int(expected[index * 8 + 7]))) }
        XCTAssertLessThan(sum / Double(columns.count), 2.5, "worst \(worst)")
        XCTAssertGreaterThan(columns.count, 4400)
    }

    func testAStallNeverPutsSoundInTheWrongPlace() {
        let audio = song(30)
        let expected = reference(audio)
        let assembler = ScanAudioAssembler(tapRate: tapRate, rate: 4, duration: 30, keepsAudio: false)
        var columns: [Int: [UInt8]] = [:]
        play(audio, into: assembler, from: 0, to: 29, stallAt: 12, columns: &columns)
        XCTAssertTrue(assembler.isBroken)
        let last = columns.keys.max() ?? 0
        XCTAssertGreaterThan(last, 150 * 9, "what was heard before the stall is kept")
        XCTAssertLessThan(last, 150 * 12 + 2)
        for (index, bytes) in columns where index > 5 {
            XCTAssertLessThan(abs(Int(bytes[7]) - Int(expected[index * 8 + 7])), 26, "column \(index)")
        }
        XCTAssertFalse(assembler.canAnalyse)
        XCTAssertNil(assembler.analysis())
    }

    func testAPageThatStartsLateLeavesTheSongBeforeItAlone() {
        let audio = song(20)
        let assembler = ScanAudioAssembler(tapRate: tapRate, rate: 4, duration: 20, keepsAudio: true)
        var columns: [Int: [UInt8]] = [:]
        play(audio, into: assembler, from: 0, to: 12, columns: &columns)
        let before = columns
        // It goes on a little earlier than where it stopped, and the page takes four tenths of a second to start.
        play(audio, into: assembler, from: 11, to: 19.6, startsAfter: 0.4, columns: &columns)
        for index in 0..<(11 * 150) { XCTAssertEqual(columns[index], before[index], "column \(index)") }
        XCTAssertGreaterThan(assembler.heard.fraction(of: SongSpan(0, 19)), 0.99)
    }

    func testTheWholeSongGivesABeatGrid() throws {
        let audio = song(60)
        let assembler = ScanAudioAssembler(tapRate: tapRate, rate: 4, duration: 60, keepsAudio: true)
        var columns: [Int: [UInt8]] = [:]
        play(audio, into: assembler, from: 20, to: 59.6, columns: &columns)
        XCTAssertFalse(assembler.canAnalyse)
        XCTAssertEqual(assembler.missingForAnalysis.first?.start ?? -1, 0, accuracy: 0.01)
        play(audio, into: assembler, from: 0, to: 21, columns: &columns)
        XCTAssertTrue(assembler.canAnalyse)
        let analysis = try XCTUnwrap(assembler.analysis())
        XCTAssertEqual(analysis.source, .offline)
        XCTAssertEqual(analysis.durationSeconds, 60, accuracy: 0.001)
        let grid = try XCTUnwrap(analysis.grid)
        XCTAssertEqual(grid.bpm, 120, accuracy: 0.1)
        let phase = grid.firstBeatSeconds.truncatingRemainder(dividingBy: 0.5)
        XCTAssertLessThan(min(phase, 0.5 - phase), 0.012, "first beat \(grid.firstBeatSeconds)")
        XCTAssertNotNil(analysis.loudness)
    }

    func testUpsamplingKeepsTheSoundInPlace() {
        let x = (0..<2400).map { Float(sin(2 * .pi * 500 * Double($0) / 12_000)) }
        let y = ScanAudioAssembler.upsample(x, by: 4)
        XCTAssertEqual(y.count, 9600)
        for i in stride(from: 400, to: 9200, by: 7) {
            XCTAssertEqual(y[i], Float(sin(2 * .pi * 500 * Double(i) / 48_000)), accuracy: 0.01)
        }
    }

    func testSilenceCountsAsHeard() {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[12] = 100; bytes[13] = 90; bytes[14] = 120; bytes[15] = 110
        ScanAudioAssembler.correct(&bytes, rate: 4)
        XCTAssertEqual(Array(bytes[0..<8]), [0, 0, 0, 0, 0, 0, 1, 0])
        XCTAssertEqual(bytes[12], 123)
        XCTAssertEqual(bytes[13], 102)
        var unchanged: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2]
        ScanAudioAssembler.correct(&unchanged, rate: 1)
        XCTAssertEqual(unchanged, [9, 8, 7, 6, 5, 4, 3, 2])
    }
}
