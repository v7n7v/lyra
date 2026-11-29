#if os(Windows)
import XCTest
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio

/// `MFAudioFileDecoder` and `WAVRecordingFileWriter`: the Windows halves of Core's `AudioFileDecoding` and `RecordingFileWriter`.
final class WinAudioFileTests: XCTestCase {

    func testFloat32RecordingRoundTripThroughBothDecoders() throws {
        let url = tempURL("f32.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = 4800
        let source = sineStereo(hz: 440, seconds: 0.1)
        XCTAssertEqual(source.count, frames * 2)
        let file = try WAVRecordingFileWriter().createFile(at: url, sampleRate: 48000)
        try source.withUnsafeBufferPointer { try file.write(interleaved: $0.baseAddress!, frameCount: frames) }
        file.close()

        let info = try readWAVFile(url)
        XCTAssertEqual(info.magic, "RIFF")
        XCTAssertEqual(info.formatTag, 3)
        XCTAssertEqual(info.frames, Int64(frames))
        XCTAssertEqual(info.samples, source)

        // Media Foundation: the whole file at the engine rate.
        let decoded = try MFAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48000, maxDuration: 3600)
        defer { decoded.samples.deallocate() }
        XCTAssertEqual(decoded.frameCount, frames)
        for i in stride(from: 0, to: frames * 2, by: 97) {
            XCTAssertEqual(decoded.samples[i], source[i], accuracy: 1e-6)
        }
        // Core's pure-Swift WAV decoder reads what the writer wrote too.
        let core = try WAVAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48000, maxDuration: 3600)
        defer { core.samples.deallocate() }
        XCTAssertEqual(core.frameCount, frames)
        XCTAssertEqual(core.samples[2 * 1000], source[2 * 1000])
    }

    func testWritingAfterCloseThrowsSoTheRecorderStops() throws {
        let url = tempURL("closed.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try WAVRecordingFileWriter().createFile(at: url, sampleRate: 48000)
        file.close()
        let samples = [Float](repeating: 0, count: 8)
        XCTAssertThrowsError(try samples.withUnsafeBufferPointer { try file.write(interleaved: $0.baseAddress!, frameCount: 4) })
    }

    func testTheWriterRecordsAStereoFloatWAVOfTheWrittenLength() throws {
        let url = tempURL("recorded.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try WAVRecordingFileWriter().createFile(at: url, sampleRate: 44100)
        let block = rampSamples(1000, channels: 2)
        for _ in 0..<7 { try block.withUnsafeBufferPointer { try file.write(interleaved: $0.baseAddress!, frameCount: 1000) } }
        file.close()
        let info = try readWAVFile(url)
        XCTAssertEqual(info.sampleRate, 44100)
        XCTAssertEqual(info.channels, 2)
        XCTAssertEqual(info.bits, 32)
        XCTAssertEqual(info.frames, 7000)
    }

    func testMixRecorderWritesThroughTheWAVWriter() throws {
        let directory = tempURL("recordings")
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = MixRecorder(sampleRate: 48000, recordingsDirectory: directory, fileWriter: WAVRecordingFileWriter())
        let url = try recorder.startRecording()
        let left = [Float](repeating: 0.25, count: 4800), right = [Float](repeating: -0.25, count: 4800)
        for _ in 0..<10 { recorder.enqueueMasterFrames(left: left, right: right, frameCount: 4800) }
        XCTAssertEqual(recorder.stopRecording(), url)
        let info = try readWAVFile(url)
        XCTAssertEqual(info.frames, 48000, "everything enqueued reached the file")
        XCTAssertEqual(info.samples[0], 0.25)
        XCTAssertEqual(info.samples[1], -0.25)
    }

    func testInt16FileKeepsItsRateAndLengthAndResamplesToTheEngineRate() throws {
        let url = tempURL("i16.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = 4410
        let source = Array(sineStereo(hz: 300, seconds: 0.2).prefix(frames * 2))
        try writeWAV(source, channels: 2, rate: 44100, bits: 16, isFloat: false, to: url)

        let stream = try MFAudioFileDecoder().openStream(url: url, chunkFrames: 2000)
        XCTAssertEqual(stream.sampleRate, 44100)
        XCTAssertEqual(stream.channelCount, 2)
        XCTAssertEqual(stream.lengthFrames, Int64(frames))
        var left = [Float](repeating: 0, count: 2000)
        var right = [Float](repeating: 0, count: 2000)
        let n = try stream.read(frameCount: 2000, left: &left, right: &right)
        XCTAssertGreaterThan(n, 0)
        for i in 0..<n { XCTAssertEqual(left[i], source[i * 2], accuracy: 1.0 / 32768) }

        let decoded = try MFAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48000, maxDuration: 3600)
        defer { decoded.samples.deallocate() }
        XCTAssertEqual(Double(decoded.frameCount), Double(frames) * 48000 / 44100, accuracy: 64)
    }

    func testAFileLongerThanTheLimitIsRefusedBeforeDecoding() throws {
        let url = tempURL("long.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeWAV(sineStereo(hz: 200, seconds: 3), to: url)
        XCTAssertThrowsError(try MFAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48000, maxDuration: 2)) { error in
            guard case LocalDeckPlayer.LoadError.tooLong(_, let seconds, let limit) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(seconds, 3, accuracy: 0.1)
            XCTAssertEqual(limit, 2)
        }
    }

    func testOpeningMissingOrGarbageFileThrows() throws {
        let decoder = MFAudioFileDecoder()
        XCTAssertThrowsError(try decoder.decodeInterleavedStereo(url: tempURL("missing.wav"), sampleRate: 48000, maxDuration: 60))
        XCTAssertThrowsError(try decoder.openStream(url: tempURL("missing.wav"), chunkFrames: 1024))
        let garbage = tempURL("garbage.wav")
        defer { try? FileManager.default.removeItem(at: garbage) }
        try Data("this is not audio at all".utf8).write(to: garbage)
        XCTAssertThrowsError(try decoder.decodeInterleavedStereo(url: garbage, sampleRate: 48000, maxDuration: 60))
        XCTAssertThrowsError(try decoder.openStream(url: garbage, chunkFrames: 1024))
    }

    func testTagsAndDurationNeverThrow() async throws {
        let url = tempURL("tags.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeWAV(sineStereo(hz: 220, seconds: 1.5), to: url)
        let duration = try XCTUnwrap(MFAudioFileDecoder.durationSeconds(of: url))
        XCTAssertEqual(duration, 1.5, accuracy: 0.01)
        let tags = await MFAudioFileDecoder().readTrackTags(url: url)
        XCTAssertEqual(try XCTUnwrap(tags.durationSeconds), 1.5, accuracy: 0.01)
        XCTAssertNil(tags.title)
        XCTAssertNil(MFAudioFileDecoder.durationSeconds(of: tempURL("missing.wav")))
        let missing = await MFAudioFileDecoder().readTrackTags(url: tempURL("missing.wav"))
        XCTAssertNil(missing.title)
        XCTAssertNil(missing.durationSeconds)
        XCTAssertNil(MFAudioFileDecoder().readTitleAndArtistSync(url: tempURL("missing.wav")).title)
    }

    func testTheSoundCatalogReadsLengthsThroughMediaFoundation() throws {
        let url = tempURL("sound.wav")
        let folder = tempURL("sounds")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: folder)
        }
        try writeWAV(sineStereo(hz: 500, seconds: 1), to: url)
        let catalog = SoundCatalog.windows(resourcesDirectory: nil, importDirectory: folder)
        let item = try catalog.import(url: url)
        XCTAssertEqual(item.durationSeconds, 1, accuracy: 0.05)
    }
}

final class WinEngineTests: XCTestCase {

    func testEngineConstructsAndReportsTelemetryWithoutOutput() {
        let engine = DualDeckAudioEngine.windows()
        let snapshot = engine.telemetrySnapshot()
        XCTAssertFalse(snapshot.isRecording)
        XCTAssertEqual(engine.outputStats.underruns, 0)
        XCTAssertNotNil(engine.tapSource as? WindowsDeckTapSource)
        XCTAssertTrue(engine.fileDecoder is MFAudioFileDecoder)
        XCTAssertTrue(engine.recordingWriter is WAVRecordingFileWriter)
    }

    /// Energy of `hz` in `samples` (Goertzel, normalised).
    private func energy(_ samples: ArraySlice<Float>, hz: Double) -> Double {
        let w = 2 * Double.pi * hz / 48000
        let coefficient = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for x in samples {
            let s = Double(x) + coefficient * s1 - s2
            s2 = s1
            s1 = s
        }
        let power = s1 * s1 + s2 * s2 - coefficient * s1 * s2
        return power / Double(samples.count * samples.count)
    }

    func testCrossfaderMovesEnergyFromDeckAToDeckB() throws {
        let urlA = tempURL("a.wav")
        let urlB = tempURL("b.wav")
        defer {
            try? FileManager.default.removeItem(at: urlA)
            try? FileManager.default.removeItem(at: urlB)
        }
        try writeWAV(sineStereo(hz: 440, seconds: 4), to: urlA)
        try writeWAV(sineStereo(hz: 1000, seconds: 4), to: urlB)

        let engine = DualDeckAudioEngine.windows()
        _ = try engine.loadLocalTrack(deck: .a, url: urlA)
        _ = try engine.loadLocalTrack(deck: .b, url: urlB)
        engine.localPlayer(for: .a).isPlaying = true
        engine.localPlayer(for: .b).isPlaying = true
        engine.updateDeckParams(.a, DeckChannelParams(channelFader: 1))
        engine.updateDeckParams(.b, DeckChannelParams(channelFader: 1))

        engine.updateMasterParams(MasterMixerParams(crossfader: -1))
        let first = engine.renderOfflineForTesting(frames: 24000)
        engine.updateMasterParams(MasterMixerParams(crossfader: 1))
        let second = engine.renderOfflineForTesting(frames: 24000)

        // Skip the first 4800 frames of each half (ramps and filter settling).
        let a1 = energy(first.left[4800...], hz: 440), b1 = energy(first.left[4800...], hz: 1000)
        let a2 = energy(second.left[4800...], hz: 440), b2 = energy(second.left[4800...], hz: 1000)
        XCTAssertGreaterThan(a1, b1 * 20, "crossfader left: deck A dominates")
        XCTAssertGreaterThan(b2, a2 * 20, "crossfader right: deck B dominates")
        XCTAssertGreaterThan(a1, 1e-4)
        XCTAssertGreaterThan(b2, 1e-4)
    }
}
#endif
