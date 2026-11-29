import AVFoundation
import XCTest
import LyraCore
@testable import LyraDSP
@testable import LyraDSPCore

// Audit #4 for the Mac's decoder (AVFoundationAudioFileDecoder): the direct decode matches the pre-audit
// AVAudioConverter decode sample for sample, and allocates one buffer sized to the track. The engine-side audit tests
// are in Core's LyraDSPCoreTests.
final class LocalLoadingAuditTests: XCTestCase {

    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        tempFiles = []
        LocalDeckPlayer.bufferDeinitObserver.withLock { $0 = nil }
        super.tearDown()
    }

    // MARK: Helpers

    /// Writes a stereo Float32 WAV; `sample(channel, frame)` gives the value.
    private func writeWAV(sampleRate: Double, seconds: Double,
                          _ sample: (Int, Int) -> Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-audit-\(UUID().uuidString).wav")
        tempFiles.append(url)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        do {   // the file is finalised when it goes out of scope
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = Int(seconds * sampleRate)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            for channel in 0..<2 {
                for frame in 0..<frames { buffer.floatChannelData![channel][frame] = sample(channel, frame) }
            }
            try file.write(from: buffer)
        }
        return url
    }

    private func musicLikeWAV(sampleRate: Double, seconds: Double) throws -> URL {
        var seed: UInt32 = 12345
        return try writeWAV(sampleRate: sampleRate, seconds: seconds) { channel, frame in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(Int32(bitPattern: seed)) / Float(Int32.max) * 0.05
            let t = Double(frame) / sampleRate
            let tone = channel == 0 ? sin(2 * .pi * 440 * t) : sin(2 * .pi * 660 * t + 0.3)
            let kick = frame % Int(sampleRate / 2) < 600 ? 0.6 : 0.0
            return Float(0.3 * tone + kick) + noise
        }
    }

    /// The decode exactly as it was before audit #4 (array append, then a copy), as the reference.
    private func referenceDecode(url: URL, targetSampleRate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetSampleRate,
                                         channels: 2, interleaved: true)!
        let converter = AVAudioConverter(from: sourceFormat, to: targetFormat)!
        let sourceChunkFrames: AVAudioFrameCount = 8192
        let ratio = targetSampleRate / sourceFormat.sampleRate
        var interleaved: [Float] = []
        let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceChunkFrames)!
        let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: AVAudioFrameCount((Double(sourceChunkFrames) * ratio).rounded(.up)) + 2048
        )!
        func appendOutput() {
            if let channel = outputBuffer.floatChannelData?[0], outputBuffer.frameLength > 0 {
                interleaved.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength) * 2))
            }
        }
        let totalFrames = file.length
        while file.framePosition < totalFrames {
            let remaining = totalFrames - file.framePosition
            try file.read(into: sourceBuffer, frameCount: AVAudioFrameCount(min(Int64(sourceChunkFrames), remaining)))
            if sourceBuffer.frameLength == 0 { break }
            var handedOver = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if handedOver { outStatus.pointee = .noDataNow; return nil }
                handedOver = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }
            if status == .error, let conversionError { throw conversionError }
            appendOutput()
        }
        while true {
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error, let conversionError { throw conversionError }
            appendOutput()
            if status == .endOfStream || outputBuffer.frameLength == 0 { break }
        }
        return interleaved
    }

    func testDirectDecodeMatchesThePreviousDecodeSampleForSample() throws {
        for sourceRate in [44100.0, 48000.0] {   // resampled and pass-through
            let url = try musicLikeWAV(sampleRate: sourceRate, seconds: 1.7)
            let reference = try referenceDecode(url: url, targetSampleRate: 48000)

            let player = LocalDeckPlayer(targetSampleRate: 48000)
            let overview = try player.load(url: url)
            let decoded = player.debugDecodedSamples()
            XCTAssertEqual(decoded.count, reference.count, "frame count at \(sourceRate) Hz")
            XCTAssertTrue(decoded == reference, "samples differ from the previous decode at \(sourceRate) Hz")
            XCTAssertEqual(overview.duration, Double(reference.count / 2) / 48000, accuracy: 1e-12)
            XCTAssertEqual(player.duration, overview.duration)
            XCTAssertEqual(overview.estimatedBPM,
                           LocalDeckPlayer.estimateTempo(interleaved: reference, frameCount: reference.count / 2,
                                                         sampleRate: 48000))
            XCTAssertEqual(overview.title, url.deletingPathExtension().lastPathComponent)
        }
    }

    func testDecodeAllocatesOneBufferSizedToTheTrack() throws {
        let url = try musicLikeWAV(sampleRate: 44100, seconds: 2.3)
        let pcm = try LocalDeckPlayer.decodePCM(url: url, targetSampleRate: 48000,
                                                maxDuration: LocalDeckPlayer.maximumTrackDuration,
                                                decoder: AVFoundationAudioFileDecoder())
        let expectedFrames = Int((2.3 * 44100).rounded(.down)) * 48000 / 44100
        XCTAssertEqual(Double(pcm.frameCount), Double(expectedFrames), accuracy: 64)
        // Pre-sized from the file length: only the resampler-tail margin on top, never a second copy.
        XCTAssertGreaterThanOrEqual(pcm.capacityFrames, pcm.frameCount)
        XCTAssertLessThanOrEqual(pcm.capacityFrames - pcm.frameCount, 16384)
    }
}
