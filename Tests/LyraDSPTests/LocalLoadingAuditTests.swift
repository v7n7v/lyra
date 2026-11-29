#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
import Synchronization
import XCTest
import LyraCore
@testable import LyraDSP

// Audit #2/#4/#5: LocalDeckPlayer decodes into one pre-sized buffer (no 2x peak), refuses over-long files,
// reads tags without blocking on a task, and never frees a decoded buffer on the render thread.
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

    private static func machThreadID() -> UInt32 { pthread_mach_thread_np(pthread_self()) }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    // MARK: #4: one buffer, same samples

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
                                                maxDuration: LocalDeckPlayer.maximumTrackDuration)
        let expectedFrames = Int((2.3 * 44100).rounded(.down)) * 48000 / 44100
        XCTAssertEqual(Double(pcm.frameCount), Double(expectedFrames), accuracy: 64)
        // Pre-sized from the file length: only the resampler-tail margin on top, never a second copy.
        XCTAssertGreaterThanOrEqual(pcm.capacityFrames, pcm.frameCount)
        XCTAssertLessThanOrEqual(pcm.capacityFrames - pcm.frameCount, 16384)
    }

    func testAsyncDecodeThenInstallMatchesSynchronousLoad() async throws {
        let url = try musicLikeWAV(sampleRate: 44100, seconds: 1.2)
        let syncPlayer = LocalDeckPlayer(targetSampleRate: 48000)
        let syncOverview = try syncPlayer.load(url: url)

        let prepared = try await LocalDeckPlayer.decode(url: url, targetSampleRate: 48000)
        let player = LocalDeckPlayer(targetSampleRate: 48000)
        XCTAssertFalse(player.isLoaded, "decoding must not touch a player")
        player.install(prepared)
        XCTAssertTrue(player.isLoaded)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0)
        XCTAssertEqual(player.duration, syncOverview.duration)
        XCTAssertEqual(prepared.overview.title, syncOverview.title)
        XCTAssertEqual(prepared.overview.estimatedBPM, syncOverview.estimatedBPM)
        XCTAssertEqual(prepared.overview.slices.count, syncOverview.slices.count)
        XCTAssertTrue(player.debugDecodedSamples() == syncPlayer.debugDecodedSamples())
    }

    func testEngineDecodeAndInstallSwitchesTheDeckToTheTrack() async throws {
        let url = try musicLikeWAV(sampleRate: 48000, seconds: 0.8)
        let engine = DualDeckAudioEngine()
        let prepared = try await engine.decodeLocalTrack(url: url)
        XCTAssertFalse(engine.localPlayer(for: .b).isLoaded)
        let overview = engine.installLocalTrack(prepared, deck: .b)
        XCTAssertTrue(engine.localPlayer(for: .b).isLoaded)
        XCTAssertEqual(engine.localPlayer(for: .b).duration, overview.duration)
        XCTAssertFalse(engine.localPlayer(for: .a).isLoaded)
    }

    // MARK: #4: duration cap

    func testFilesOverTheDurationCapAreRefusedWithAClearError() async throws {
        let url = try musicLikeWAV(sampleRate: 48000, seconds: 2)
        let player = LocalDeckPlayer(targetSampleRate: 48000)
        let keep = try musicLikeWAV(sampleRate: 48000, seconds: 0.5)
        _ = try player.load(url: keep)

        XCTAssertThrowsError(try player.load(url: url, maxDuration: 1.5)) { error in
            guard case LocalDeckPlayer.LoadError.tooLong(let name, let seconds, let limit)? = error as? LocalDeckPlayer.LoadError else {
                return XCTFail("expected tooLong, got \(error)")
            }
            XCTAssertEqual(name, url.lastPathComponent)
            XCTAssertEqual(seconds, 2, accuracy: 0.01)
            XCTAssertEqual(limit, 1.5)
            let message = error.localizedDescription
            XCTAssertTrue(message.contains(url.lastPathComponent), message)
            XCTAssertTrue(message.contains("at most"), message)
        }
        // A refused file leaves the deck as it was.
        XCTAssertTrue(player.isLoaded)
        XCTAssertEqual(player.duration, 0.5, accuracy: 0.01)

        do {
            _ = try await LocalDeckPlayer.decode(url: url, targetSampleRate: 48000, maxDuration: 1.5)
            XCTFail("expected tooLong")
        } catch let error as LocalDeckPlayer.LoadError {
            guard case .tooLong = error else { return XCTFail("\(error)") }
        }

        XCTAssertEqual(LocalDeckPlayer.maximumTrackDuration, 2 * 3600)
        XCTAssertEqual(LocalDeckPlayer.LoadError.tooLong(fileName: "mix.wav", seconds: 4 * 3600, limitSeconds: 3 * 3600)
                        .localizedDescription,
                       "mix.wav is 4 hours long; local tracks can be at most 3 hours.")
        XCTAssertEqual(LocalDeckPlayer.LoadError.format(3 * 3600 + 754), "3:12:34")
    }

    // MARK: #2: tags without blocking

    func testTagsAreReadAsynchronouslyAndFallBackToTheFileName() async throws {
        let url = try musicLikeWAV(sampleRate: 48000, seconds: 0.3)
        let tags = await LocalDeckPlayer.readMetadata(url: url)
        XCTAssertNil(tags.title.flatMap { $0.isEmpty ? nil : $0 })
        let prepared = try await LocalDeckPlayer.decode(url: url, targetSampleRate: 48000)
        XCTAssertEqual(prepared.overview.title, url.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(prepared.overview.artist, "")

        // A zero timeout returns at once instead of waiting; cancellation returns too.
        let started = Date()
        _ = await LocalDeckPlayer.readMetadata(url: url, timeout: .zero)
        let task = Task { await LocalDeckPlayer.readMetadata(url: url, timeout: .seconds(30)) }
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    // MARK: #5: retired buffers

    func testABufferPinnedByARenderIsNotReleasedUntilTheRenderIsDone() throws {
        let player = LocalDeckPlayer(targetSampleRate: 48000)
        _ = try player.load(url: try musicLikeWAV(sampleRate: 48000, seconds: 0.3))
        player.debugWhileRenderPinned {
            player.unload()                       // retires the buffer the "render" is reading
            player.reclaimRetired()
            XCTAssertEqual(player.retiredBufferCount, 1, "a pinned buffer must stay alive")
            XCTAssertEqual(player.releasedBufferCount, 0)
        }
        player.reclaimRetired()
        XCTAssertEqual(player.retiredBufferCount, 0)
        XCTAssertEqual(player.releasedBufferCount, 1)
    }

    func testRapidLoadUnloadWhileRenderingStaysCorrectAndNeverFreesOnTheRenderThread() throws {
        final class Shared: @unchecked Sendable {
            let stop = Atomic<Bool>(false)
            let stopped = Atomic<Bool>(false)
            let renderThread = Atomic<UInt32>(0)
            let blocks = Atomic<Int>(0)
            let badSamples = Atomic<Int>(0)
            let deinitThreads = Mutex<[UInt32]>([])
        }
        let shared = Shared()
        LocalDeckPlayer.bufferDeinitObserver.withLock {
            $0 = { shared.deinitThreads.withLock { $0.append(LocalLoadingAuditTests.machThreadID()) } }
        }

        // Constant-level files at the player's rate: every rendered sample is exactly one of these (or silence).
        let levels: [Float] = [0.25, -0.5, 0.75]
        let urls = try levels.map { level in try writeWAV(sampleRate: 48000, seconds: 0.25) { _, _ in level } }

        let player = LocalDeckPlayer(targetSampleRate: 48000)
        let renderer = Thread {
            shared.renderThread.store(LocalLoadingAuditTests.machThreadID(), ordering: .relaxed)
            let block = 256
            let left = UnsafeMutablePointer<Float>.allocate(capacity: block)
            let right = UnsafeMutablePointer<Float>.allocate(capacity: block)
            defer { left.deallocate(); right.deallocate() }
            while !shared.stop.load(ordering: .relaxed) {
                player.render(left: left, right: right, frameCount: block)
                for index in 0..<block {
                    let l = left[index], r = right[index]
                    if l != r || !(l == 0 || l == 0.25 || l == -0.5 || l == 0.75) {
                        shared.badSamples.add(1, ordering: .relaxed)
                    }
                }
                shared.blocks.add(1, ordering: .relaxed)
            }
            shared.stopped.store(true, ordering: .releasing)
        }
        renderer.start()
        waitUntil { shared.blocks.load(ordering: .relaxed) > 0 }

        var installs = 0
        for iteration in 0..<120 {
            // A fresh decode every time, so every swap retires a buffer that has to be freed.
            let prepared = try {
                let pcm = try LocalDeckPlayer.decodePCM(url: urls[iteration % urls.count], targetSampleRate: 48000,
                                                        maxDuration: 60)
                return PreparedLocalTrack(
                    overview: LocalTrackOverview(path: "", title: "", artist: "", duration: Double(pcm.frameCount) / 48000,
                                                 slices: [], estimatedBPM: 0),
                    sampleRate: 48000, buffer: pcm)
            }()
            player.install(prepared)
            installs += 1
            player.isPlaying = true
            if iteration % 3 == 2 {
                usleep(300)
                player.unload()
            } else if iteration % 5 == 0 {
                player.seek(to: 0.1)
            }
            usleep(200)
        }
        player.unload()
        let blocksBeforeStop = shared.blocks.load(ordering: .relaxed)
        shared.stop.store(true, ordering: .relaxed)
        waitUntil { shared.stopped.load(ordering: .acquiring) }
        XCTAssertTrue(shared.stopped.load(ordering: .acquiring))

        // Sweep (no render is running now); the reclaim queue may be releasing a snapshot at the same time.
        player.reclaimRetired()
        waitUntil(timeout: 5) { player.releasedBufferCount >= installs }

        XCTAssertGreaterThan(blocksBeforeStop, 10, "the render thread kept rendering throughout")
        XCTAssertEqual(shared.badSamples.load(ordering: .relaxed), 0, "rendered samples from a freed or mixed buffer")
        XCTAssertEqual(player.retiredBufferCount, 0)
        XCTAssertEqual(player.releasedBufferCount, installs, "every installed buffer is released exactly once")
        let renderThread = shared.renderThread.load(ordering: .relaxed)
        let deinitThreads = shared.deinitThreads.withLock { $0 }
        XCTAssertGreaterThanOrEqual(deinitThreads.count, installs)
        XCTAssertFalse(deinitThreads.contains(renderThread), "a decoded buffer was freed on the render thread")
    }
}
