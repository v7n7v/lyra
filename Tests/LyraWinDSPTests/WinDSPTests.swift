#if os(Windows)
import XCTest
import LyraCore
@testable import LyraDSP

final class WinAudioCompatTests: XCTestCase {

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wintest-\(UUID().uuidString)-\(name)")
    }

    private func makeBuffer(format: AVAudioFormat, frames: Int, channels: Int) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = buffer.floatChannelData!
        for channel in 0..<channels {
            for frame in 0..<frames {
                let value = Float(0.5 * sin(2 * Double.pi * Double(220 * (channel + 1)) * Double(frame) / 48000))
                if format.isInterleaved { data[0][frame * channels + channel] = value } else { data[channel][frame] = value }
            }
        }
        return buffer
    }

    func testFloat32WavRoundTrip() throws {
        let url = tempURL("f32.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        let frames = 4800
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: makeBuffer(format: format, frames: frames, channels: 2))
            XCTAssertEqual(file.length, Int64(frames))
        }
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, Int64(frames))
        XCTAssertEqual(file.processingFormat.sampleRate, 48000)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatFloat32)
        let into = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)!
        try file.read(into: into, frameCount: 8192)
        XCTAssertEqual(Int(into.frameLength), frames)
        let reference = makeBuffer(format: format, frames: frames, channels: 2)
        for channel in 0..<2 {
            for frame in stride(from: 0, to: frames, by: 97) {
                XCTAssertEqual(into.floatChannelData![channel][frame], reference.floatChannelData![channel][frame])
            }
        }
        // At the end of the file a read throws, like AVAudioFile's.
        XCTAssertEqual(file.framePosition, Int64(frames))
        XCTAssertThrowsError(try file.read(into: into, frameCount: 16))
    }

    func testInt16WavRoundTripInterleaved() throws {
        let url = tempURL("i16.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let processing = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: true)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let frames = 1000
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
            try file.write(from: makeBuffer(format: processing, frames: frames, channels: 2))
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        XCTAssertEqual(file.length, Int64(frames))
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatInt16)
        XCTAssertEqual(file.fileFormat.sampleRate, 44100)
        let into = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2000)!
        try file.read(into: into)
        XCTAssertEqual(Int(into.frameLength), frames)
        let reference = makeBuffer(format: processing, frames: frames, channels: 2)
        for i in 0..<(frames * 2) {
            XCTAssertEqual(into.floatChannelData![0][i], reference.floatChannelData![0][i], accuracy: 1.0 / 32768)
        }
    }

    func testOpeningMissingOrGarbageFileThrows() throws {
        XCTAssertThrowsError(try AVAudioFile(forReading: tempURL("missing.wav")))
        let garbage = tempURL("garbage.wav")
        defer { try? FileManager.default.removeItem(at: garbage) }
        try Data("this is not audio at all".utf8).write(to: garbage)
        XCTAssertThrowsError(try AVAudioFile(forReading: garbage))
    }

    func testAudioBufferListLayout() {
        XCTAssertEqual(MemoryLayout<AudioBuffer>.size, 16)
        XCTAssertEqual(MemoryLayout<AudioBufferList>.size, 24)
        XCTAssertEqual(MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers), 8)

        let list = AudioBufferList.allocate(maximumBuffers: 3)
        defer { free(list.unsafeMutablePointer) }
        XCTAssertEqual(list.count, 3)
        var storage: [Float] = [1, 2, 3]
        storage.withUnsafeMutableBytes { raw in
            for i in 0..<3 {
                list[i] = AudioBuffer(mNumberChannels: UInt32(i + 1), mDataByteSize: UInt32(4 * (i + 1)), mData: raw.baseAddress)
            }
        }
        // The buffers sit back to back after the 8-byte header, like CoreAudio's.
        let raw = UnsafeRawPointer(list.unsafeMutablePointer)
        XCTAssertEqual(raw.load(fromByteOffset: 8, as: UInt32.self), 1)
        XCTAssertEqual(raw.load(fromByteOffset: 24, as: UInt32.self), 2)
        XCTAssertEqual(raw.load(fromByteOffset: 40, as: UInt32.self), 3)
        XCTAssertEqual(list.map { $0.mDataByteSize }, [4, 8, 12])
    }
}

final class WinEngineTests: XCTestCase {

    func testEngineConstructsAndReportsTelemetryWithoutOutput() {
        let engine = DualDeckAudioEngine()
        let snapshot = engine.telemetrySnapshot()
        XCTAssertFalse(snapshot.isRecording)
        XCTAssertEqual(engine.outputStats.underruns, 0)
    }

    private func writeSine(_ hz: Double, seconds: Double, to url: URL) throws {
        let frames = Int(seconds * 48000)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<2 {
            for frame in 0..<frames {
                buffer.floatChannelData![channel][frame] = Float(0.5 * sin(2 * Double.pi * hz * Double(frame) / 48000))
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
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
        let urlA = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wintest-\(UUID().uuidString)-a.wav")
        let urlB = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wintest-\(UUID().uuidString)-b.wav")
        defer {
            try? FileManager.default.removeItem(at: urlA)
            try? FileManager.default.removeItem(at: urlB)
        }
        try writeSine(440, seconds: 4, to: urlA)
        try writeSine(1000, seconds: 4, to: urlB)

        let engine = DualDeckAudioEngine()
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
