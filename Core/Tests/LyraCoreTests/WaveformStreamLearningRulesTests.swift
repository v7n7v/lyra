import XCTest
import LyraCore

/// Where drained columns belong on a stream's timeline (`StreamLearningRules`, applied by the view model).
@MainActor
final class StreamLearningRulesTests: XCTestCase {
    private typealias R = StreamLearningRules

    func testTheFirstDrainOfATrackIsDropped() {
        XCTAssertNil(R.place(pending: 40, secondsSinceLastDrain: nil, playhead: 30, rate: 1))
    }

    #if os(Windows)
    func testColumnsEndAtThePlayhead() async throws {
        let p = try XCTUnwrap(R.place(pending: 15, secondsSinceLastDrain: 0.1, playhead: 42.0, rate: 1))
        XCTAssertEqual(p.keepNewest, 15)
        XCTAssertEqual(p.startSeconds, 42.0 - 15.0 / 150, accuracy: 1e-9)
    }
    #else
    func testColumnsEndAtThePlayhead() throws {
        let p = try XCTUnwrap(R.place(pending: 15, secondsSinceLastDrain: 0.1, playhead: 42.0, rate: 1))
        XCTAssertEqual(p.keepNewest, 15)
        XCTAssertEqual(p.startSeconds, 42.0 - 15.0 / 150, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testABatchLargerThanTheElapsedTimeKeepsOnlyTheNewest() async throws {
        let p = try XCTUnwrap(R.place(pending: 300, secondsSinceLastDrain: 0.2, playhead: 10, rate: 1))
        XCTAssertEqual(p.keepNewest, 34)                    // 0.2 s = 30 columns + 4 of slack
        XCTAssertEqual(p.startSeconds, 10 - 34.0 / 150, accuracy: 1e-9)
    }
    #else
    func testABatchLargerThanTheElapsedTimeKeepsOnlyTheNewest() throws {
        let p = try XCTUnwrap(R.place(pending: 300, secondsSinceLastDrain: 0.2, playhead: 10, rate: 1))
        XCTAssertEqual(p.keepNewest, 34)                    // 0.2 s = 30 columns + 4 of slack
        XCTAssertEqual(p.startSeconds, 10 - 34.0 / 150, accuracy: 1e-9)
    }
    #endif

    func testAfterAPauseNothingOldIsPlacedAtTheNewPlayhead() {
        XCTAssertNil(R.place(pending: 900, secondsSinceLastDrain: 6, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 5, secondsSinceLastDrain: R.staleGapSeconds + 0.01, playhead: 10, rate: 1))
        XCTAssertNotNil(R.place(pending: 5, secondsSinceLastDrain: R.staleGapSeconds, playhead: 10, rate: 1))
    }

    func testAStreamIsLearnedAtAnyTempoADeckPlays() {
        for rate in [0.5, 0.84, 0.9, 1.02, 1.1, 1.16, 1.5] {
            XCTAssertNotNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: rate), "\(rate)")
        }
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: 0.3))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: 2))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: .nan))
    }

    func testAStreamPlayedFarOffSpeedLearnsWithNoHolesAndNoDrift() async throws {
        for rate in [0.84, 1.16, 1.4] { try assertOffSpeedRunIsClean(rate: rate) }
    }

    #if os(Windows)
    func testStartNeverGoesBeforeTheSongStarts() async throws {
        let p = try XCTUnwrap(R.place(pending: 30, secondsSinceLastDrain: 0.2, playhead: 0.05, rate: 1))
        XCTAssertEqual(p.startSeconds, 0)
    }
    #else
    func testStartNeverGoesBeforeTheSongStarts() throws {
        let p = try XCTUnwrap(R.place(pending: 30, secondsSinceLastDrain: 0.2, playhead: 0.05, rate: 1))
        XCTAssertEqual(p.startSeconds, 0)
    }
    #endif

    func testBadNumbersAreRefused() {
        XCTAssertNil(R.place(pending: 0, secondsSinceLastDrain: 0.1, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: .nan, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: -1, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: -0.1, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: .infinity, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: .nan))
    }

    func testThePlayheadIsExtrapolatedFromTheLastReportOnlyWhileItIsFresh() {
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: 0.4), 52.4, accuracy: 1e-9)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: R.maximumExtrapolationSeconds + 0.1), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: nil, stampRate: nil, age: nil), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: -1), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: .nan, stampRate: 1, age: 0.1), 50)
    }

    func testPublishingIsRateLimited() {
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: nil))
        XCTAssertFalse(R.publishIsDue(secondsSinceLastPublish: 0.3))
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: 0.5))
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: .nan))
        // The 360-slice summary reads the whole song: it keeps the 2.5 s cadence.
        XCTAssertTrue(R.summaryIsDue(secondsSinceLastSummary: nil))
        XCTAssertFalse(R.summaryIsDue(secondsSinceLastSummary: 1.0))
        XCTAssertTrue(R.summaryIsDue(secondsSinceLastSummary: 2.5))
    }

    // MARK: Column cursor (batches laid end to end)

    /// A deterministic jitter in columns, in -amplitude...amplitude.
    private struct Jitter {
        var state: UInt64 = 0x9E3779B97F4A7C15
        mutating func next(_ amplitude: Double) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Double(state >> 33) / Double(1 << 31) * 2 - 1) * amplitude
        }
    }

    private func audioColumn(_ i: Int) -> WaveformColumn {
        WaveformColumn(lowPeak: UInt8(i % 250 + 1), midPeak: UInt8(i / 250 % 250 + 1), peak: 200, rms: 100)
    }

    /// The audio index a learned column holds (the inverse of `audioColumn`).
    private func audioIndex(of column: WaveformColumn) -> Int {
        (Int(column.midPeak) - 1) * 250 + Int(column.lowPeak) - 1
    }

    /// The real pipeline: the capture worker makes columns every 30 ms, the telemetry tick drains them 60 times a
    /// second, the playhead is reported with jitter. `seek` jumps the playhead at a time. Every column is audible.
    private func simulate(seconds: Double, startSong: Double = 100, jitterColumns: Double = 3, rate: Double = 1,
                          seek: (at: Double, toSong: Double)? = nil) -> (learner: WaveformStreamLearner, droppedAudio: Set<Int>) {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "sim", duration: 600, existing: nil)
        var cursor = R.ColumnCursor()
        var jitter = Jitter()
        var produced = 0                 // audio columns the worker has made so far
        var ring: [Int] = []             // audio indices waiting to be drained
        var lastDrain: Double?
        var dropped = Set<Int>()
        var song = startSong
        var seekDone = false
        var t = 0.0
        var workerAt = 0.03
        while t < seconds {
            t += 1.0 / 60
            if let seek, !seekDone, t >= seek.at { song = seek.toSong; seekDone = true }
            else { song += rate / 60 }
            while workerAt <= t {
                let target = Int(workerAt * WaveformData.columnsPerSecond)
                ring.append(contentsOf: produced..<target)
                produced = max(produced, target)
                workerAt += 0.03
            }
            let reported = song + jitter.next(jitterColumns) / WaveformData.columnsPerSecond
            let batch = ring
            ring = []
            let gap = lastDrain.map { t - $0 }
            lastDrain = t
            guard let p = cursor.place(pending: batch.count, secondsSinceLastDrain: gap, playhead: reported, rate: rate) else {
                dropped.formUnion(batch)
                continue
            }
            let kept = R.resample(batch.suffix(p.keepNewest).map(audioColumn), to: p.spanColumns)
            learner.record(columns: kept, startingAt: p.startSeconds)
        }
        return (learner, dropped)
    }

    /// The learned columns as (column index, audio index), in order.
    private func learnedPairs(_ learner: WaveformStreamLearner) throws -> [(column: Int, audio: Int)] {
        let level = try XCTUnwrap(learner.current?.levels.first)
        return (0..<level.columnCount).compactMap { j in
            let c = level.column(at: j)
            return c == .silent ? nil : (j, audioIndex(of: c))
        }
    }

    #if os(Windows)
    func testBatchesFromAThirtyMillisecondWorkerLeaveNoHolesAndNoJitter() async throws {
        let run = simulate(seconds: 18)
        let pairs = try learnedPairs(run.learner)
        XCTAssertGreaterThan(pairs.count, 2400)
        // No silent column between the first and the last learned one.
        let first = try XCTUnwrap(pairs.first).column, last = try XCTUnwrap(pairs.last).column
        XCTAssertEqual(pairs.count, last - first + 1, "interior columns are silent")
        // One constant offset between where the audio was and where it was put: no wobble.
        XCTAssertEqual(Set(pairs.map { $0.column - $0.audio }).count, 1)
        // Placed in order: every learned audio index follows its predecessor.
        for (a, b) in zip(pairs, pairs.dropFirst()) { XCTAssertEqual(b.audio, a.audio + 1) }
    }
    #else
    func testBatchesFromAThirtyMillisecondWorkerLeaveNoHolesAndNoJitter() throws {
        let run = simulate(seconds: 18)
        let pairs = try learnedPairs(run.learner)
        XCTAssertGreaterThan(pairs.count, 2400)
        // No silent column between the first and the last learned one.
        let first = try XCTUnwrap(pairs.first).column, last = try XCTUnwrap(pairs.last).column
        XCTAssertEqual(pairs.count, last - first + 1, "interior columns are silent")
        // One constant offset between where the audio was and where it was put: no wobble.
        XCTAssertEqual(Set(pairs.map { $0.column - $0.audio }).count, 1)
        // Placed in order: every learned audio index follows its predecessor.
        for (a, b) in zip(pairs, pairs.dropFirst()) { XCTAssertEqual(b.audio, a.audio + 1) }
    }
    #endif

    /// Streams played a little off speed (AI DJ tempo matching keeps them 1 to 3 percent off) must learn a waveform
    /// with no holes, no re-anchoring and a bounded offset from where the audio was heard.
    private func assertOffSpeedRunIsClean(rate: Double, startSong: Double = 40) throws {
        let run = simulate(seconds: 65, startSong: startSong, rate: rate)
        XCTAssertTrue(run.droppedAudio.isEmpty, "batches were dropped at rate \(rate): \(run.droppedAudio.count) columns")
        let pairs = try learnedPairs(run.learner)
        let first = try XCTUnwrap(pairs.first).column, last = try XCTUnwrap(pairs.last).column
        XCTAssertEqual(pairs.count, last - first + 1, "holes at rate \(rate)")
        // The song span covered matches the playhead's travel (rate seconds of song per second of audio; the run lasts 65 s).
        XCTAssertEqual(Double(last - first) / WaveformData.columnsPerSecond, 65 * rate, accuracy: 3)
        // Audio index i was heard at song column start + i * rate; the offset never grows with time.
        let startColumn = startSong * WaveformData.columnsPerSecond
        var worst = 0.0
        for pair in pairs {
            worst = max(worst, abs(Double(pair.column) - (startColumn + Double(pair.audio) * rate)))
        }
        XCTAssertLessThanOrEqual(worst, 14, "placement drifted by \(worst) columns at rate \(rate)")
        // Placed in order.
        for (a, b) in zip(pairs, pairs.dropFirst()) { XCTAssertGreaterThanOrEqual(b.audio, a.audio) }
    }

    #if os(Windows)
    func testAStreamPlayedThreePercentFastLearnsWithNoHolesAndNoDrift() async throws { try assertOffSpeedRunIsClean(rate: 1.03) }
    #else
    func testAStreamPlayedThreePercentFastLearnsWithNoHolesAndNoDrift() throws { try assertOffSpeedRunIsClean(rate: 1.03) }
    #endif
    #if os(Windows)
    func testAStreamPlayedThreePercentSlowLearnsWithNoHolesAndNoDrift() async throws { try assertOffSpeedRunIsClean(rate: 0.97) }
    #else
    func testAStreamPlayedThreePercentSlowLearnsWithNoHolesAndNoDrift() throws { try assertOffSpeedRunIsClean(rate: 0.97) }
    #endif
    #if os(Windows)
    func testAStreamPlayedTwoPercentFastLearnsWithNoHolesAndNoDrift() async throws { try assertOffSpeedRunIsClean(rate: 1.02) }
    #else
    func testAStreamPlayedTwoPercentFastLearnsWithNoHolesAndNoDrift() throws { try assertOffSpeedRunIsClean(rate: 1.02) }
    #endif

    #if os(Windows)
    func testTheCursorMovesByTheSongTimeEachColumnCovers() async throws {
        var c = R.ColumnCursor()
        _ = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1.02))
        let anchor = try XCTUnwrap(c.next)
        let p = try XCTUnwrap(c.place(pending: 10, secondsSinceLastDrain: 1.0 / 60, playhead: 10.07, rate: 1.02))
        XCTAssertEqual(try XCTUnwrap(c.next), anchor + 10.2, accuracy: 1e-9)
        XCTAssertEqual(p.startSeconds, anchor.rounded() / 150, accuracy: 1e-9)
        XCTAssertEqual(p.keepNewest, 10)
        XCTAssertEqual(p.spanColumns, Int((anchor + 10.2).rounded() - anchor.rounded()))
    }
    #else
    func testTheCursorMovesByTheSongTimeEachColumnCovers() throws {
        var c = R.ColumnCursor()
        _ = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1.02))
        let anchor = try XCTUnwrap(c.next)
        let p = try XCTUnwrap(c.place(pending: 10, secondsSinceLastDrain: 1.0 / 60, playhead: 10.07, rate: 1.02))
        XCTAssertEqual(try XCTUnwrap(c.next), anchor + 10.2, accuracy: 1e-9)
        XCTAssertEqual(p.startSeconds, anchor.rounded() / 150, accuracy: 1e-9)
        XCTAssertEqual(p.keepNewest, 10)
        XCTAssertEqual(p.spanColumns, Int((anchor + 10.2).rounded() - anchor.rounded()))
    }
    #endif

    func testResampleStretchesAndSqueezesWithoutSilentColumns() {
        let cols = (1...5).map { audioColumn($0) }
        XCTAssertEqual(R.resample(cols, to: 5), cols)
        let stretched = R.resample(cols, to: 8)
        XCTAssertEqual(stretched.count, 8)
        XCTAssertFalse(stretched.contains(.silent))
        XCTAssertEqual(stretched.first, cols.first)
        XCTAssertEqual(stretched.last, cols.last)
        let squeezed = R.resample(cols, to: 3)
        XCTAssertEqual(squeezed.count, 3)
        XCTAssertEqual(squeezed.first, cols.first)
        XCTAssertTrue(R.resample(cols, to: 0).isEmpty)
        XCTAssertTrue(R.resample([], to: 4).isEmpty)
    }

    #if os(Windows)
    func testTheOffsetStaysSmallAgainstThePlayhead() async throws {
        let run = simulate(seconds: 10, startSong: 40)
        let pairs = try learnedPairs(run.learner)
        let pair = try XCTUnwrap(pairs.first)
        // The audio index i played at song time 40 + i / 150; the column sits within the jitter plus the worker's
        // 30 ms (4.5 columns) of where it was heard.
        let heard = Int((40 * WaveformData.columnsPerSecond).rounded()) + pair.audio
        XCTAssertLessThanOrEqual(abs(pair.column - heard), 12)
    }
    #else
    func testTheOffsetStaysSmallAgainstThePlayhead() throws {
        let run = simulate(seconds: 10, startSong: 40)
        let pairs = try learnedPairs(run.learner)
        let pair = try XCTUnwrap(pairs.first)
        // The audio index i played at song time 40 + i / 150; the column sits within the jitter plus the worker's
        // 30 ms (4.5 columns) of where it was heard.
        let heard = Int((40 * WaveformData.columnsPerSecond).rounded()) + pair.audio
        XCTAssertLessThanOrEqual(abs(pair.column - heard), 12)
    }
    #endif

    #if os(Windows)
    func testASeekDropsThePreSeekAudioAndAnchorsAgainWithNoHoles() async throws {
        let run = simulate(seconds: 12, seek: (at: 5, toSong: 400))
        let pairs = try learnedPairs(run.learner)
        let after = pairs.filter { $0.column >= Int(399 * WaveformData.columnsPerSecond) }
        XCTAssertGreaterThan(after.count, 800)
        let first = try XCTUnwrap(after.first).column, last = try XCTUnwrap(after.last).column
        XCTAssertEqual(after.count, last - first + 1, "holes after the seek")
        XCTAssertEqual(Set(after.map { $0.column - $0.audio }).count, 1)
        // The batch drained at the seek held audio from before it: none of it is at the new position.
        XCTAssertTrue(run.droppedAudio.count > 0)
        for pair in after { XCTAssertFalse(run.droppedAudio.contains(pair.audio)) }
        // And the part before the seek is still one clean run.
        let before = pairs.filter { $0.column < Int(399 * WaveformData.columnsPerSecond) }
        XCTAssertEqual(before.count, (before.last?.column ?? 0) - (before.first?.column ?? 0) + 1)
    }
    #else
    func testASeekDropsThePreSeekAudioAndAnchorsAgainWithNoHoles() throws {
        let run = simulate(seconds: 12, seek: (at: 5, toSong: 400))
        let pairs = try learnedPairs(run.learner)
        let after = pairs.filter { $0.column >= Int(399 * WaveformData.columnsPerSecond) }
        XCTAssertGreaterThan(after.count, 800)
        let first = try XCTUnwrap(after.first).column, last = try XCTUnwrap(after.last).column
        XCTAssertEqual(after.count, last - first + 1, "holes after the seek")
        XCTAssertEqual(Set(after.map { $0.column - $0.audio }).count, 1)
        // The batch drained at the seek held audio from before it: none of it is at the new position.
        XCTAssertTrue(run.droppedAudio.count > 0)
        for pair in after { XCTAssertFalse(run.droppedAudio.contains(pair.audio)) }
        // And the part before the seek is still one clean run.
        let before = pairs.filter { $0.column < Int(399 * WaveformData.columnsPerSecond) }
        XCTAssertEqual(before.count, (before.last?.column ?? 0) - (before.first?.column ?? 0) + 1)
    }
    #endif

    #if os(Windows)
    func testTheCursorAnchorsToThePlayheadAndThenFollowsTheColumns() async throws {
        var c = R.ColumnCursor()
        XCTAssertNil(c.next)
        // First drain: nothing is known about its age.
        XCTAssertNil(c.place(pending: 5, secondsSinceLastDrain: nil, playhead: 10, rate: 1))
        let anchor = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1))
        XCTAssertEqual(anchor.keepNewest, 5)
        XCTAssertEqual(anchor.startSeconds, (1500.0 - 5) / 150, accuracy: 1e-9)
        XCTAssertEqual(c.next, 1500)
        // The next batch goes right after it, whatever the playhead says within the tolerance.
        let second = try XCTUnwrap(c.place(pending: 4, secondsSinceLastDrain: 1.0 / 60, playhead: 10.02, rate: 1))
        XCTAssertEqual(second.startSeconds, 1500.0 / 150, accuracy: 1e-9)
        XCTAssertEqual(second.keepNewest, 4)
        XCTAssertEqual(c.next, 1504)
        // An empty drain changes nothing.
        XCTAssertNil(c.place(pending: 0, secondsSinceLastDrain: 1.0 / 60, playhead: 10.03, rate: 1))
        XCTAssertEqual(c.next, 1504)
    }
    #else
    func testTheCursorAnchorsToThePlayheadAndThenFollowsTheColumns() throws {
        var c = R.ColumnCursor()
        XCTAssertNil(c.next)
        // First drain: nothing is known about its age.
        XCTAssertNil(c.place(pending: 5, secondsSinceLastDrain: nil, playhead: 10, rate: 1))
        let anchor = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1))
        XCTAssertEqual(anchor.keepNewest, 5)
        XCTAssertEqual(anchor.startSeconds, (1500.0 - 5) / 150, accuracy: 1e-9)
        XCTAssertEqual(c.next, 1500)
        // The next batch goes right after it, whatever the playhead says within the tolerance.
        let second = try XCTUnwrap(c.place(pending: 4, secondsSinceLastDrain: 1.0 / 60, playhead: 10.02, rate: 1))
        XCTAssertEqual(second.startSeconds, 1500.0 / 150, accuracy: 1e-9)
        XCTAssertEqual(second.keepNewest, 4)
        XCTAssertEqual(c.next, 1504)
        // An empty drain changes nothing.
        XCTAssertNil(c.place(pending: 0, secondsSinceLastDrain: 1.0 / 60, playhead: 10.03, rate: 1))
        XCTAssertEqual(c.next, 1504)
    }
    #endif

    #if os(Windows)
    func testAJumpDropsTheBatchAndTheNextOneAnchorsAgain() async throws {
        var c = R.ColumnCursor()
        _ = c.place(pending: 5, secondsSinceLastDrain: nil, playhead: 10, rate: 1)
        _ = c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
        XCTAssertNil(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 60, rate: 1))
        XCTAssertNil(c.next)
        let again = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 60.03, rate: 1))
        XCTAssertEqual(again.startSeconds, (Double(Int((60.03 * 150).rounded())) - 5) / 150, accuracy: 1e-9)
        // A jump just inside the tolerance is followed, not treated as a seek.
        var d = R.ColumnCursor()
        _ = d.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
        let near = Double(R.reanchorToleranceColumns - 1) / 150
        XCTAssertNotNil(d.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10 + near + 5.0 / 150, rate: 1))
    }
    #else
    func testAJumpDropsTheBatchAndTheNextOneAnchorsAgain() throws {
        var c = R.ColumnCursor()
        _ = c.place(pending: 5, secondsSinceLastDrain: nil, playhead: 10, rate: 1)
        _ = c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
        XCTAssertNil(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 60, rate: 1))
        XCTAssertNil(c.next)
        let again = try XCTUnwrap(c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 60.03, rate: 1))
        XCTAssertEqual(again.startSeconds, (Double(Int((60.03 * 150).rounded())) - 5) / 150, accuracy: 1e-9)
        // A jump just inside the tolerance is followed, not treated as a seek.
        var d = R.ColumnCursor()
        _ = d.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
        let near = Double(R.reanchorToleranceColumns - 1) / 150
        XCTAssertNotNil(d.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10 + near + 5.0 / 150, rate: 1))
    }
    #endif

    func testAPauseAStallOrAnOffSpeedPlayResetsTheCursor() {
        for (gap, rate) in [(R.staleGapSeconds + 0.1, 1.0), (1.0 / 60, 2.5), (-1, 1.0)] {
            var c = R.ColumnCursor()
            _ = c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
            XCTAssertNotNil(c.next)
            XCTAssertNil(c.place(pending: 5, secondsSinceLastDrain: gap, playhead: 10.1, rate: rate))
            XCTAssertNil(c.next)
        }
        // A stale gap with nothing drained still forgets the position (the playhead moved while paused).
        var c = R.ColumnCursor()
        _ = c.place(pending: 5, secondsSinceLastDrain: 1.0 / 60, playhead: 10, rate: 1)
        XCTAssertNil(c.place(pending: 0, secondsSinceLastDrain: 5, playhead: 40, rate: 1))
        XCTAssertNil(c.next)
        c.reset()
        XCTAssertNil(c.next)
    }

    #if os(Windows)
    func testTheCursorNeverStartsBeforeTheSong() async throws {
        var c = R.ColumnCursor()
        let p = try XCTUnwrap(c.place(pending: 6, secondsSinceLastDrain: 1.0 / 60, playhead: 0.01, rate: 1))
        XCTAssertEqual(p.startSeconds, 0)
        XCTAssertEqual(c.next, 6)
    }
    #else
    func testTheCursorNeverStartsBeforeTheSong() throws {
        var c = R.ColumnCursor()
        let p = try XCTUnwrap(c.place(pending: 6, secondsSinceLastDrain: 1.0 / 60, playhead: 0.01, rate: 1))
        XCTAssertEqual(p.startSeconds, 0)
        XCTAssertEqual(c.next, 6)
    }
    #endif
}
