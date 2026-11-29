#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
import Synchronization
import XCTest
import LyraCore
@testable import LyraDSP
#if canImport(LyraAgent)
@testable import LyraAgent
#endif

/// Audit fixes: #6 consumer-safe `SPSCRingBuffer.clear()`, #8 `MixRecorder` write-failure
/// surfacing, #7 bounded media tracking in `ServiceAdapterJS.mediaTracker`.
final class DSPHygieneAuditTests: XCTestCase {

    // MARK: - #6 SPSCRingBuffer.clear() vs a concurrent producer

    private final class Shared: Sendable {
        let produced = Atomic<Int>(0)
        let done = Atomic<Bool>(false)
    }

    /// Writes frames `[seq, -seq]` with contiguous sequence numbers until `total` are in.
    private static func startProducer(ring: SPSCRingBuffer, shared: Shared, total: Int) -> Thread {
        let thread = Thread {
            let chunk = 37
            var buffer = [Float](repeating: 0, count: chunk * 2)
            var seq = 0
            while seq < total, !shared.done.load(ordering: .relaxed) {
                let n = min(chunk, total - seq)
                for i in 0..<n {
                    buffer[i * 2] = Float(seq + i)
                    buffer[i * 2 + 1] = -Float(seq + i)
                }
                let written = buffer.withUnsafeBufferPointer { ring.writeInterleaved($0.baseAddress!, frameCount: n) }
                seq += written
                shared.produced.store(seq, ordering: .releasing)
                if written == 0 { sched_yield() }
            }
            shared.done.store(true, ordering: .releasing)
        }
        thread.start()
        return thread
    }

    /// Reads one chunk and checks it: coherent L/R, contiguous inside the read, strictly after
    /// `last`, and at or past `floor`. Returns the last sequence number read (or `last`).
    private static func readAndCheck(
        ring: SPSCRingBuffer, out: inout [Float], last: Int, floor: Int, total: Int
    ) -> (last: Int, error: String?) {
        let request = out.count / 2
        let read = out.withUnsafeMutableBufferPointer { ring.readInterleaved(into: $0.baseAddress!, frameCount: request) }
        guard read >= 0, read <= request else { return (last, "read returned \(read) for \(request)") }
        var previous = last
        for i in 0..<read {
            let left = out[i * 2], right = out[i * 2 + 1]
            guard right == -left else { return (previous, "torn frame \(left)/\(right)") }
            let seq = Int(left)
            guard seq >= 0, seq < total else { return (previous, "out-of-range seq \(seq)") }
            guard seq > previous else { return (previous, "stale/out-of-order seq \(seq) after \(previous)") }
            if i > 0, seq != previous + 1 { return (previous, "gap inside one read: \(previous) -> \(seq)") }
            guard seq >= floor else { return (previous, "stale seq \(seq) read after clear at \(floor)") }
            previous = seq
        }
        for i in read..<request {
            guard out[i * 2] == 0, out[i * 2 + 1] == 0 else { return (previous, "tail not zero-filled") }
        }
        return (previous, nil)
    }

    func testConsumerClearDuringConcurrentWritesNeverYieldsStaleFrames() {
        let ring = SPSCRingBuffer(capacityFrames: 256)
        let shared = Shared()
        let total = 1_500_000
        let producer = Self.startProducer(ring: ring, shared: shared, total: total)
        defer { shared.done.store(true, ordering: .relaxed); while producer.isExecuting { sched_yield() } }

        var out = [Float](repeating: 0, count: 53 * 2)
        var last = -1
        var floor = 0
        var clears = 0
        var iteration = 0
        while !shared.done.load(ordering: .acquiring) || ring.availableToReadFrames > 0 {
            iteration += 1
            let available = ring.availableToReadFrames
            if available < 0 || available > ring.capacityFrames {
                return XCTFail("availableToReadFrames out of range: \(available)")
            }
            if iteration % 7 == 0 {
                // Everything published before this point is gone after clear().
                floor = shared.produced.load(ordering: .acquiring)
                ring.clear()
                clears += 1
            }
            let result = Self.readAndCheck(ring: ring, out: &out, last: last, floor: floor, total: total)
            if let error = result.error { return XCTFail(error) }
            last = result.last
        }
        XCTAssertGreaterThan(clears, 100)
        XCTAssertGreaterThan(last, 0, "the consumer read live frames")
    }

    func testClearFromAThirdThreadKeepsReadsOrderedAndInRange() {
        let ring = SPSCRingBuffer(capacityFrames: 128)
        let shared = Shared()
        let total = 1_000_000
        let producer = Self.startProducer(ring: ring, shared: shared, total: total)
        let clearer = Thread {
            while !shared.done.load(ordering: .relaxed) {
                ring.clear()
                for _ in 0..<50 { sched_yield() }
            }
        }
        clearer.start()
        defer {
            shared.done.store(true, ordering: .relaxed)
            while producer.isExecuting || clearer.isExecuting { sched_yield() }
        }

        var out = [Float](repeating: 0, count: 29 * 2)
        var last = -1
        var reads = 0
        while !shared.done.load(ordering: .acquiring) {
            let result = Self.readAndCheck(ring: ring, out: &out, last: last, floor: 0, total: total)
            if let error = result.error { return XCTFail(error) }
            if result.last > last { reads += 1 }
            last = result.last
            if reads % 11 == 0 { _ = ring.discard(frames: 3) } // discard races clear() too
        }
        XCTAssertGreaterThan(reads, 0)
    }

    func testClearNeverTouchesFramesWrittenAfterIt() {
        let ring = SPSCRingBuffer(capacityFrames: 64)
        var data = [Float](repeating: 0, count: 40 * 2)
        for f in 0..<40 { data[f * 2] = Float(f); data[f * 2 + 1] = -Float(f) }
        _ = data.withUnsafeBufferPointer { ring.writeInterleaved($0.baseAddress!, frameCount: 40) }
        ring.clear()
        XCTAssertEqual(ring.availableToReadFrames, 0)
        ring.clear() // idempotent, never moves the read side backwards
        XCTAssertEqual(ring.availableToReadFrames, 0)

        for f in 0..<40 { data[f * 2] = Float(100 + f); data[f * 2 + 1] = -Float(100 + f) }
        XCTAssertEqual(data.withUnsafeBufferPointer { ring.writeInterleaved($0.baseAddress!, frameCount: 40) }, 40,
                       "after clear the producer sees the whole ring free")
        var out = [Float](repeating: 0, count: 40 * 2)
        XCTAssertEqual(out.withUnsafeMutableBufferPointer { ring.readInterleaved(into: $0.baseAddress!, frameCount: 40) }, 40)
        XCTAssertEqual(out[0], 100)
        XCTAssertEqual(out[39 * 2], 139)
    }

    // MARK: - #8 MixRecorder write failure

    private final class WriteCounter: Sendable {
        let calls = Atomic<Int>(0)
    }

    private struct DiskFull: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyraDSPHygiene-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func enqueue(_ recorder: MixRecorder, frames: Int) {
        let left = [Float](repeating: 0.25, count: frames)
        let right = [Float](repeating: -0.25, count: frames)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                recorder.enqueueMasterFrames(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
    }

    func testMixRecorderWriteFailureStopsRecordingAndReportsIt() throws {
        let directory = try makeTempDirectory()
        let counter = WriteCounter()
        let recorder = MixRecorder(sampleRate: 48000, recordingsDirectory: directory) { file, buffer in
            // Two chunks land on disk, then the "disk fills up".
            if counter.calls.add(1, ordering: .relaxed).newValue > 2 { throw DiskFull() }
            try file.write(from: buffer)
        }
        let url = try recorder.startRecording()
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        XCTAssertTrue(recorder.isRecording)
        XCTAssertNil(recorder.takeFailure())

        // 5 x 4096 frames needs at least 5 drain chunks (4096 max each), so the 3rd write throws.
        for _ in 0..<5 { enqueue(recorder, frames: 4096) }

        let deadline = Date().addingTimeInterval(5)
        while recorder.isRecording, Date() < deadline { usleep(10_000) }
        XCTAssertFalse(recorder.isRecording, "a write failure stops recording (no silent REC)")

        let failure = try XCTUnwrap(recorder.takeFailure())
        XCTAssertTrue(failure.message.contains("Recording stopped"), failure.message)
        XCTAssertTrue(failure.message.contains("The disk is full."), failure.message)
        XCTAssertEqual(failure.fileURL, url)
        XCTAssertNil(recorder.takeFailure(), "the failure is reported once")
        XCTAssertNil(recorder.currentFileURL)
        XCTAssertNil(recorder.stopRecording(), "already stopped")

        // The file was closed cleanly: it opens and holds exactly the frames written before the error.
        let written = Int((recorder.recordedDuration * recorder.sampleRate).rounded())
        XCTAssertGreaterThan(written, 0)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Int(file.length), written)
        XCTAssertEqual(file.fileFormat.channelCount, 2)

        // Later blocks are ignored (the render feed checks the recording flag).
        let callsAfterFailure = counter.calls.load(ordering: .relaxed)
        enqueue(recorder, frames: 4096)
        usleep(150_000)
        XCTAssertEqual(counter.calls.load(ordering: .relaxed), callsAfterFailure)
    }

    func testMixRecorderNormalStopReportsNoFailure() throws {
        let directory = try makeTempDirectory()
        let recorder = MixRecorder(sampleRate: 48000, recordingsDirectory: directory, chunkWriter: nil)
        let url = try recorder.startRecording()
        enqueue(recorder, frames: 4800)
        XCTAssertEqual(recorder.stopRecording(), url)
        XCTAssertNil(recorder.takeFailure())
        XCTAssertEqual(Int(try AVAudioFile(forReading: url).length), 4800)
    }

    func testEngineExposesNoRecordingFailureByDefault() {
        XCTAssertNil(DualDeckAudioEngine().takeRecordingFailure())
    }

#if os(Windows)
// The media-tracker script tests need JavaScriptCore and the LyraAgent target (Mac-only until phase P2).
#else
    // MARK: - #7 mediaTracker keeps a bounded set

    func testMediaTrackerScriptPrunesDetachedIdleElements() {
        let script = ServiceAdapterJS.mediaTracker
        XCTAssertTrue(script.contains("WeakRef"))
        XCTAssertTrue(script.contains("isConnected"))
        XCTAssertTrue(script.contains("MAX_TRACKED = 8"))
        XCTAssertFalse(script.contains("new Set();"), "no unbounded strong Set of every element")
    }

    /// A fake page: `HTMLMediaElement` / `Document` prototypes the tracker hooks, detached elements.
    private func trackerContext(weakRef: Bool) throws -> (JSContext, () -> String?) {
        let context = try XCTUnwrap(JSContext())
        let box = ErrorBox()
        context.exceptionHandler = { _, exception in box.message = exception?.toString() }
        context.evaluateScript("""
        var window = this;
        \(weakRef ? "" : "WeakRef = undefined;")
        function HTMLMediaElement() {}
        HTMLMediaElement.prototype.play = function () { this.paused = false; return 'played'; };
        function Document() {}
        Document.prototype.createElement = function (tag) {
          var el = new HTMLMediaElement();
          el.tag = tag; el.paused = true; el.ended = false; el.currentTime = 0; el.isConnected = false;
          return el;
        };
        var document = new Document();
        var domMedia = [];
        document.querySelectorAll = function () { return domMedia; };
        var keep = [];
        function make(n) { for (var i = 0; i < n; i++) keep.push(document.createElement('audio')); return keep[keep.length - 1]; }
        """)
        context.evaluateScript(ServiceAdapterJS.mediaTracker)
        return (context, { box.message })
    }

    private final class ErrorBox: @unchecked Sendable { var message: String? }

    func testMediaTrackerBoundsDetachedElementsAndKeepsTheActiveOne() throws {
        for weakRef in [true, false] {
            let (context, failure) = try trackerContext(weakRef: weakRef)
            let label = weakRef ? "WeakRef" : "no WeakRef"
            XCTAssertNil(failure(), "\(label): tracker threw: \(failure() ?? "")")

            // A detached element that is playing (Spotify-style) survives any amount of churn.
            context.evaluateScript("var live = make(1); live.play(); make(40);")
            XCTAssertLessThanOrEqual(context.evaluateScript("__lyraAllMedia().length").toInt32(), 8, label)
            XCTAssertTrue(context.evaluateScript("__lyraAllMedia().indexOf(live) >= 0").toBool(), label)
            XCTAssertTrue(context.evaluateScript("__lyraAllMedia().indexOf(keep[keep.length - 1]) >= 0").toBool(),
                          "\(label): the newest element is never evicted")
            XCTAssertTrue(context.evaluateScript("__lyraActiveMedia() === live").toBool(), label)

            // Paused mid-track and detached: kept over never-played churn, and still the active one.
            context.evaluateScript("live.paused = true; live.currentTime = 42; make(25);")
            XCTAssertLessThanOrEqual(context.evaluateScript("__lyraAllMedia().length").toInt32(), 8, label)
            XCTAssertTrue(context.evaluateScript("__lyraActiveMedia() === live").toBool(), label)

            // DOM elements still come first and are never subject to the cap.
            context.evaluateScript("var inDom = document.createElement('video'); inDom.isConnected = true; inDom.paused = false; domMedia = [inDom];")
            XCTAssertTrue(context.evaluateScript("__lyraAllMedia()[0] === inDom").toBool(), label)
            XCTAssertTrue(context.evaluateScript("__lyraActiveMedia() === inDom").toBool(), label)

            // Same lookup when nothing played yet: falls back to the most recent element.
            context.evaluateScript("domMedia = []; inDom.paused = true; inDom.isConnected = false; live.currentTime = 0; var newest = make(1);")
            XCTAssertTrue(context.evaluateScript("__lyraActiveMedia() === newest").toBool(), label)
            XCTAssertNil(failure(), "\(label): tracker threw: \(failure() ?? "")")
        }
    }
#endif
}
