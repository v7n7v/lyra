import AVFoundation
import Foundation
import XCTest
import LyraCore
@testable import LyraDSP
@testable import LyraDSPCore

/// The Mac implementations behind Core's seams, exercised directly (Core's tests read and write through the portable
/// WAV code instead): what `DualDeckAudioEngine()` wires, the AVAudioFile recording writer, the AVFoundation decoder's
/// stream, refusals and tags, `LocalTrackTagReader` behind `LibraryImportAnalyzer`, and `AnalysisService`'s
/// duration-only path for long files. Nothing here starts an audio device.
final class MacAudioImplementationTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyraMacAudio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Writes `channels` (one array per channel) with `AVAudioFile` as 32-bit float WAV, or 16-bit integer WAV.
    private func writeAVAudioFile(_ channels: [[Float]], rate: Double, to url: URL, float: Bool = true) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: float ? 32 : 16, AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = channels[0].count
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for (c, samples) in channels.enumerated() {
            for i in 0..<frames { buffer.floatChannelData![c][i] = samples[i] }
        }
        try file.write(from: buffer)
    }   // the file is finished when `file` goes out of scope

    private static func sine(_ hz: Double, frames: Int, rate: Double, amplitude: Double = 0.5, phase: Double = 0) -> [Float] {
        (0..<frames).map { Float(amplitude * sin(2 * Double.pi * hz * Double($0) / rate + phase)) }
    }

    /// Reads a whole stream in `chunk`-frame reads.
    private func readAll(_ stream: any AudioFileStream, chunk: Int) throws -> (left: [Float], right: [Float], reads: [Int]) {
        var left: [Float] = [], right: [Float] = [], reads: [Int] = []
        var l = [Float](repeating: 0, count: chunk * 2), r = l
        while true {
            let n = try l.withUnsafeMutableBufferPointer { lp in
                try r.withUnsafeMutableBufferPointer { rp in
                    try stream.read(frameCount: chunk * 2, left: lp.baseAddress!, right: rp.baseAddress!)
                }
            }
            if n == 0 { break }
            reads.append(n)
            left += l[0..<n]
            right += r[0..<n]
        }
        return (left, right, reads)
    }

    private func enqueue(_ recorder: MixRecorder, left: [Float], right: [Float]) {
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                recorder.enqueueMasterFrames(left: l.baseAddress!, right: r.baseAddress!, frameCount: left.count)
            }
        }
    }

    private func waitForFailure(_ recorder: MixRecorder) -> MixRecorder.Failure? {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let failure = recorder.takeFailure() {
                while recorder.isRecording, Date() < deadline { usleep(1_000) }
                return failure
            }
            usleep(10_000)
        }
        return nil
    }

    private struct DiskFull: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    /// Wraps the Mac's writer: its file throws `DiskFull` from write number `failingWrite` on (1-based), or is closed
    /// before the first write when `closeFirst`.
    private final class FailingAVWriter: RecordingFileWriter, @unchecked Sendable {
        let failingWrite: Int
        let closeFirst: Bool
        private let lock = NSLock()
        private(set) var writes = 0

        init(failingWrite: Int = .max, closeFirst: Bool = false) {
            self.failingWrite = failingWrite
            self.closeFirst = closeFirst
        }

        func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile {
            let inner = try AVAudioFileRecordingWriter().createFile(at: url, sampleRate: sampleRate)
            if closeFirst { inner.close() }
            return File(inner: inner, owner: self)
        }

        fileprivate func countWrite() -> Int { lock.withLock { writes += 1; return writes } }

        final class File: RecordingFile {
            let inner: any RecordingFile
            let owner: FailingAVWriter
            init(inner: any RecordingFile, owner: FailingAVWriter) { self.inner = inner; self.owner = owner }
            func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws {
                if owner.countWrite() >= owner.failingWrite { throw DiskFull() }
                try inner.write(interleaved: samples, frameCount: frameCount)
            }
            func close() { inner.close() }
        }
    }

    // MARK: - What the Mac engine wires

    func testTheMacEngineAndDefaultsUseTheAVFoundationPieces() {
        let engine = DualDeckAudioEngine()
        XCTAssertTrue(engine.masterOutput is AVAudioEngineOutputHost)
        XCTAssertTrue(engine.cueOutput is AVAudioEngineOutputHost)
        XCTAssertFalse(engine.masterOutput === engine.cueOutput, "two separate outputs")
        XCTAssertTrue(engine.fileDecoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(engine.localPlayer(for: .a).decoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(engine.localPlayer(for: .b).decoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(engine.recordingWriter is AVAudioFileRecordingWriter)
        XCTAssertTrue(engine.tapSource is ProcessTapPair)
        XCTAssertFalse(engine.isTapActive(for: .a))
        XCTAssertTrue(engine.tappedPIDs(for: .b).isEmpty)
        XCTAssertTrue(engine.tappedObjectIDs(for: .a).isEmpty)
        XCTAssertNil(engine.takeRecordingFailure())

        XCTAssertTrue(LocalDeckPlayer().decoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(WaveformAnalyzer().decoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(MixRecorder().fileWriter is AVAudioFileRecordingWriter)
    }

    @MainActor
    func testTheMacAnalysisServiceInitializersUseTheAVFoundationDecoder() throws {
        let dir = try makeTempDirectory()
        let store = CueStore(storageURL: dir.appendingPathComponent("cues.json"))
        XCTAssertTrue(AnalysisService(cueStore: store, engine: DualDeckAudioEngine()).decoder is AVFoundationAudioFileDecoder)
        XCTAssertTrue(AnalysisService(cueStore: store, liveEstimate: { _ in nil }, liveFrame: { _ in 0 }).decoder
                      is AVFoundationAudioFileDecoder)
    }

    // MARK: - The AVAudioFile recording writer

    /// Recorded through `MixRecorder` into a temporary folder (the engine's own recorder writes to ~/Music, which a
    /// test must not touch); the frames are the engine's settings: 48 kHz stereo 32-bit float, interleaved, WAV.
    func testARecordingIsAReadableFloatWAVWithTheExpectedSettings() throws {
        let dir = try makeTempDirectory()
        let recorder = MixRecorder(sampleRate: 48_000, recordingsDirectory: dir, fileWriter: AVAudioFileRecordingWriter())
        let url = try recorder.startRecording()
        XCTAssertEqual(url.pathExtension, "wav")
        let frames = 6_000
        let left = Self.sine(440, frames: frames, rate: 48_000), right = Self.sine(660, frames: frames, rate: 48_000, amplitude: 0.25)
        enqueue(recorder, left: Array(left[0..<2_500]), right: Array(right[0..<2_500]))
        enqueue(recorder, left: Array(left[2_500...]), right: Array(right[2_500...]))
        XCTAssertEqual(recorder.stopRecording(), url)
        XCTAssertNil(recorder.takeFailure())
        XCTAssertEqual(recorder.recordedDuration * 48_000, Double(frames), accuracy: 0.5)

        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: bytes[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: bytes[8..<12], as: UTF8.self), "WAVE")

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, AVAudioFramePosition(frames))
        XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatFloat32)
        XCTAssertTrue(file.fileFormat.isInterleaved)
        let settings = file.fileFormat.settings
        XCTAssertEqual(settings[AVFormatIDKey] as? UInt32, kAudioFormatLinearPCM)
        XCTAssertEqual(settings[AVLinearPCMBitDepthKey] as? Int, 32)
        XCTAssertEqual(settings[AVLinearPCMIsFloatKey] as? Bool, true)
        XCTAssertEqual(settings[AVLinearPCMIsBigEndianKey] as? Bool, false)

        let stream = try AVFoundationAudioFileDecoder().openStream(url: url, chunkFrames: 1_000)
        let read = try readAll(stream, chunk: 1_000)
        XCTAssertEqual(read.left, left, "samples come back exactly")
        XCTAssertEqual(read.right, right)
    }

    func testAWriteFailureClosesTheAVAudioFileWithEveryFrameWrittenBeforeIt() throws {
        let dir = try makeTempDirectory()
        let writer = FailingAVWriter(failingWrite: 3)
        let recorder = MixRecorder(sampleRate: 48_000, recordingsDirectory: dir, fileWriter: writer)
        let url = try recorder.startRecording()
        // 5 x 4096 frames needs at least 5 drain chunks (4096 max each), so the 3rd write throws.
        for _ in 0..<5 { enqueue(recorder, left: [Float](repeating: 0.25, count: 4096), right: [Float](repeating: -0.25, count: 4096)) }

        let failure = try XCTUnwrap(waitForFailure(recorder))
        XCTAssertFalse(recorder.isRecording)
        XCTAssertTrue(failure.message.contains("The disk is full."), failure.message)
        XCTAssertEqual(failure.fileURL, url)
        let written = Int((recorder.recordedDuration * recorder.sampleRate).rounded())
        XCTAssertGreaterThan(written, 0)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Int(file.length), written, "the AVAudioFile was finished with exactly the frames written")
        XCTAssertEqual(file.fileFormat.channelCount, 2)
    }

    func testAWriterThatThrowsMakesTheRecorderStopAndCountNothing() throws {
        // The Mac file refuses a write once it is closed (as it refuses one it cannot allocate a buffer for).
        let dir = try makeTempDirectory()
        let direct = try AVAudioFileRecordingWriter().createFile(at: dir.appendingPathComponent("direct.wav"), sampleRate: 48_000)
        direct.close()
        let one: [Float] = [0.1, 0.2]
        XCTAssertThrowsError(try one.withUnsafeBufferPointer { try direct.write(interleaved: $0.baseAddress!, frameCount: 1) })

        let recorder = MixRecorder(sampleRate: 48_000, recordingsDirectory: dir, fileWriter: FailingAVWriter(closeFirst: true))
        _ = try recorder.startRecording()
        enqueue(recorder, left: [Float](repeating: 0.5, count: 1_000), right: [Float](repeating: 0.5, count: 1_000))
        let failure = try XCTUnwrap(waitForFailure(recorder))
        XCTAssertTrue(failure.message.contains("Recording stopped"), failure.message)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(recorder.recordedDuration, 0, "frames that were not written are not counted")
    }

    // MARK: - The AVFoundation decoder

    func testTheStreamReadsMonoAndStereo44100Files() throws {
        let dir = try makeTempDirectory()
        let frames = 44_100 + 777
        let left = Self.sine(441, frames: frames, rate: 44_100), right = Self.sine(1_000, frames: frames, rate: 44_100, amplitude: 0.3)

        let stereoURL = dir.appendingPathComponent("stereo.wav")
        try writeAVAudioFile([left, right], rate: 44_100, to: stereoURL)
        let stereo = try AVFoundationAudioFileDecoder().openStream(url: stereoURL, chunkFrames: 4_096)
        XCTAssertEqual(stereo.sampleRate, 44_100)
        XCTAssertEqual(stereo.channelCount, 2)
        XCTAssertEqual(stereo.lengthFrames, Int64(frames))
        let s = try readAll(stereo, chunk: 4_096)
        XCTAssertTrue(s.reads.allSatisfy { $0 <= 4_096 }, "a read never exceeds the chunk size")
        XCTAssertEqual(s.reads.reduce(0, +), frames)
        XCTAssertEqual(stereo.framePosition, stereo.lengthFrames)
        XCTAssertEqual(s.left, left)
        XCTAssertEqual(s.right, right)

        let monoURL = dir.appendingPathComponent("mono.wav")
        try writeAVAudioFile([left], rate: 44_100, to: monoURL, float: false)
        let mono = try AVFoundationAudioFileDecoder().openStream(url: monoURL, chunkFrames: 1_000)
        XCTAssertEqual(mono.channelCount, 1)
        XCTAssertEqual(mono.lengthFrames, Int64(frames))
        let m = try readAll(mono, chunk: 1_000)
        XCTAssertEqual(m.left.count, frames)
        XCTAssertEqual(m.left, m.right, "a mono file reads into both channels")
        for i in Swift.stride(from: 0, to: frames, by: 97) {
            XCTAssertEqual(m.left[i], left[i], accuracy: 1.0 / 32_768 + 1e-7, "16-bit sample \(i)")
        }
    }

    func testAGarbageFileIsUnreadableEverywhere() async throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("garbage.wav")
        try Data((0..<4_000).map { UInt8(truncatingIfNeeded: $0 &* 37) }).write(to: url)
        let decoder = AVFoundationAudioFileDecoder()
        XCTAssertThrowsError(try decoder.openStream(url: url, chunkFrames: 1_024))
        XCTAssertThrowsError(try decoder.decodeInterleavedStereo(url: url, sampleRate: 48_000, maxDuration: 60))
        XCTAssertNil(AnalysisService.decodeAndAnalyze(url: url, decoder: decoder))
        do {
            _ = try await WaveformAnalyzer().analyze(fileURL: url, progress: { _ in })
            XCTFail("expected unreadable")
        } catch {
            XCTAssertEqual(error as? WaveformAnalysisError, .unreadable)
        }
        let tags = await decoder.readTrackTags(url: url)
        XCTAssertNil(tags.durationSeconds)
        XCTAssertNil(tags.title)
    }

    func testTooLongIsThrownFromTheHeaderBeforeDecoding() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("two-seconds.wav")
        try writeAVAudioFile([Self.sine(220, frames: 88_200, rate: 44_100)], rate: 44_100, to: url)
        XCTAssertThrowsError(try AVFoundationAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48_000, maxDuration: 1.5)) { error in
            guard case LocalDeckPlayer.LoadError.tooLong(let name, let seconds, let limit)? = error as? LocalDeckPlayer.LoadError else {
                return XCTFail("expected tooLong, got \(error)")
            }
            XCTAssertEqual(name, "two-seconds.wav")
            // The header's length exactly; the check inside the decode loop would report the frames decoded so far.
            XCTAssertEqual(seconds, 2.0, accuracy: 1e-12)
            XCTAssertEqual(limit, 1.5)
        }
    }

    // MARK: - Tags

    /// A one-second AAC file with title, artist and genre: encoded with `AVAudioFile`, tagged by a passthrough
    /// `AVAssetExportSession`.
    private static func writeTaggedFile(in dir: URL) async throws -> URL {
        let plain = dir.appendingPathComponent("plain.m4a")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0,
                                           AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            let file = try AVAudioFile(forWriting: plain, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = 44_100
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let tone = Self.sine(440, frames: frames, rate: 44_100)
            for c in 0..<2 { for i in 0..<frames { buffer.floatChannelData![c][i] = tone[i] } }
            try file.write(from: buffer)
        }
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
        let tagged = dir.appendingPathComponent("Tagged Song.m4a")
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        session.metadata = [item(.commonIdentifierTitle, "Tagged Title"), item(.commonIdentifierArtist, "Tagged Artist"),
                            item(.iTunesMetadataUserGenre, "Ethiopian Jazz")]
        try await session.export(to: tagged, as: .m4a)
        return tagged
    }

    func testTagsAreReadFromATaggedFile() async throws {
        let dir = try makeTempDirectory()
        let url = try await Self.writeTaggedFile(in: dir)
        let decoder = AVFoundationAudioFileDecoder()

        let common = await decoder.readTitleAndArtist(url: url)
        XCTAssertEqual(common, LocalDeckPlayer.MetadataTags(title: "Tagged Title", artist: "Tagged Artist"))
        let bounded = await LocalDeckPlayer.readMetadata(url: url, decoder: decoder)
        XCTAssertEqual(bounded, common)
        XCTAssertEqual(decoder.readTitleAndArtistSync(url: url), common, "AudioToolbox's info dictionary")

        let tags = await decoder.readTrackTags(url: url)
        XCTAssertEqual(tags.title, "Tagged Title")
        XCTAssertEqual(tags.artist, "Tagged Artist")
        XCTAssertEqual(tags.genre, "Ethiopian Jazz")
        XCTAssertEqual(tags.durationSeconds ?? 0, 1, accuracy: 0.1)

        // An untagged file: no title or artist, a length.
        let plain = dir.appendingPathComponent("untagged.wav")
        try writeAVAudioFile([Self.sine(220, frames: 22_050, rate: 44_100)], rate: 44_100, to: plain)
        let none = await decoder.readTrackTags(url: plain)
        XCTAssertNil(none.title)
        XCTAssertNil(none.artist)
        XCTAssertEqual(none.durationSeconds ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(decoder.readTitleAndArtistSync(url: plain).title.flatMap { $0.isEmpty ? nil : $0 }, nil)
    }

    private final class NullWaveformCache: WaveformCaching, @unchecked Sendable {
        static var maximumBytes: Int64 { 1_000_000 }
        func waveform(for key: WaveformCacheKey) -> WaveformData? { nil }
        func store(_ waveform: WaveformData, for key: WaveformCacheKey) {}
        func trim(toBytes bytes: Int64) {}
    }

    private struct EmptyWaveformAnalyzer: WaveformAnalyzing {
        func analyze(fileURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> WaveformData { .empty }
    }

    @MainActor
    func testLibraryImportReadsTagsWithLocalTrackTagReaderByDefault() async throws {
        let dir = try makeTempDirectory()
        let url = try await Self.writeTaggedFile(in: dir)
        let store = CueStore(storageURL: dir.appendingPathComponent("cues.json"))
        let service = AnalysisService(cueStore: store, liveEstimate: { _ in nil }, liveFrame: { _ in 0 })
        let analyzer = LibraryImportAnalyzer(analysis: service, waveforms: EmptyWaveformAnalyzer(), cache: NullWaveformCache(),
                                             breather: .zero)   // no tagReader: the default
        var reported: [(url: URL, tags: LocalTrackTags)] = []
        analyzer.onTagsRead = { reported += $0 }
        analyzer.enqueue([url])
        let deadline = Date().addingTimeInterval(30)
        while analyzer.isBusy, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(analyzer.isBusy)

        let expected = await LocalTrackTagReader.read(url)
        XCTAssertEqual(expected.genre, "Ethiopian Jazz")
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first?.url, url)
        XCTAssertEqual(reported.first?.tags, expected, "the import read what LocalTrackTagReader reads")
    }

    // MARK: - AnalysisService through the AVFoundation stream

    func testAFileOverTwentyFiveMinutesGetsADurationOnlyAnalysisWithoutBeingDecoded() throws {
        // 26 minutes of silence at 2 kHz mono 16-bit: 6 MB written in one go, read by AVAudioFile.
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("long.wav")
        let rate = 2_000, frames = 26 * 60 * rate
        var header = Data("RIFF".utf8)
        func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        le32(UInt32(36 + frames * 2)); header += Data("WAVEfmt ".utf8); le32(16)
        le16(1); le16(1); le32(UInt32(rate)); le32(UInt32(rate * 2)); le16(2); le16(16)
        header += Data("data".utf8); le32(UInt32(frames * 2))
        try (header + Data(count: frames * 2)).write(to: url)

        let decoder = AVFoundationAudioFileDecoder()
        let stream = try decoder.openStream(url: url, chunkFrames: 16_384)
        XCTAssertEqual(stream.lengthFrames, Int64(frames))

        let started = Date()
        let analysis = try XCTUnwrap(AnalysisService.decodeAndAnalyze(url: url, decoder: decoder))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "only the header is read")
        XCTAssertEqual(analysis.source, .offline)
        XCTAssertEqual(analysis.durationSeconds, 26 * 60, accuracy: 1e-9)
        XCTAssertGreaterThan(analysis.durationSeconds, AnalysisService.maxAnalyzableSeconds)
        XCTAssertNil(analysis.grid)
        XCTAssertNil(analysis.key)
        XCTAssertNil(analysis.energy)
    }
}
