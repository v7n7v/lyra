import AVFoundation
import Foundation
import JavaScriptCore
import XCTest
import LyraCore
@testable import LyraDSP
@testable import LyraDSPCore
@testable import LyraStreamingAdapters

/// Audit fixes on the Mac side: #8 a normal stop of the `MixRecorder` with the Mac's AVAudioFile writer, and #7
/// bounded media tracking in `ServiceAdapterJS.mediaTracker` (JavaScriptCore). The ring and write-failure tests are
/// in Core's LyraDSPCoreTests.
final class DSPHygieneAuditTests: XCTestCase {

    // MARK: - #8 MixRecorder with the AVAudioFile writer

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

    func testMixRecorderNormalStopReportsNoFailure() throws {
        let directory = try makeTempDirectory()
        let recorder = MixRecorder(sampleRate: 48000, recordingsDirectory: directory, fileWriter: AVAudioFileRecordingWriter())
        let url = try recorder.startRecording()
        enqueue(recorder, frames: 4800)
        XCTAssertEqual(recorder.stopRecording(), url)
        XCTAssertNil(recorder.takeFailure())
        XCTAssertEqual(Int(try AVAudioFile(forReading: url).length), 4800)
    }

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
}
