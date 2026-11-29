import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
import Synchronization

/// Records the Master Bus to a timestamped `.wav` in
/// `~/Music/Lyra Recordings/`.
///
/// Real-time contract: `enqueueMasterFrames` (called from the master render
/// callback) only interleaves into a pre-allocated scratch buffer and writes
/// to a lock-free `SPSCRingBuffer` — it never touches disk, allocates, or
/// locks. A background `DispatchQueue` drains the ring into an `AVAudioFile`.
/// If the writer falls behind, the ring overwrites/drops rather than ever
/// stalling the audio thread.
public final class MixRecorder: @unchecked Sendable {

    /// Why a recording stopped on its own (e.g. the disk filled up). The file
    /// at `fileURL` is closed and holds every frame written before the error.
    public struct Failure: Sendable, Equatable {
        public let message: String
        public let fileURL: URL?
    }

    /// Test seam for the per-chunk disk write; production is `AVAudioFile.write(from:)`.
    typealias ChunkWriter = (AVAudioFile, AVAudioPCMBuffer) throws -> Void

    public let sampleRate: Double

    private let ringBuffer: SPSCRingBuffer
    private let writerQueue = DispatchQueue(label: "app.lyra.mixrecorder.writer", qos: .utility)

    /// Scratch for interleaving in `enqueueMasterFrames`. Only ever touched
    /// by the single master render thread, so no synchronization is needed.
    private let scratchFrameCapacity = 16_384
    private let scratch: UnsafeMutableBufferPointer<Float>

    private let recordingFlag = Atomic<Bool>(false)
    private let framesWritten = Atomic<Int64>(0)

    private let failurePending = Atomic<Bool>(false)

    private let stateLock = NSLock()
    private var fileURL: URL?
    private var failure: Failure?
    private let recordingsDirectoryOverride: URL?
    private let chunkWriter: ChunkWriter

    // Writer-queue-confined state.
    private var audioFile: AVAudioFile?
    private var drainTimer: DispatchSourceTimer?
    private var drainScratch: UnsafeMutableBufferPointer<Float>?
    private let drainChunkFrames = 4096

    public convenience init(sampleRate: Double = 48000) {
        self.init(sampleRate: sampleRate, recordingsDirectory: nil, chunkWriter: nil)
    }

    /// - Parameters:
    ///   - recordingsDirectory: overrides `~/Music/Lyra Recordings/` (tests).
    ///   - chunkWriter: overrides the per-chunk disk write (tests inject failures).
    init(sampleRate: Double, recordingsDirectory: URL?, chunkWriter: ChunkWriter?) {
        self.sampleRate = sampleRate
        self.recordingsDirectoryOverride = recordingsDirectory
        self.chunkWriter = chunkWriter ?? { file, buffer in try file.write(from: buffer) }
        // ~8 s of stereo headroom between the render thread and the writer.
        self.ringBuffer = SPSCRingBuffer(capacityFrames: Int(sampleRate * 8))
        self.scratch = UnsafeMutableBufferPointer<Float>.allocate(capacity: scratchFrameCapacity * 2)
        scratch.initialize(repeating: 0)
    }

    deinit {
        _ = stopRecording()
        scratch.deallocate()
    }

    // MARK: - State

    public var isRecording: Bool { recordingFlag.load(ordering: .relaxed) }

    public var currentFileURL: URL? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return fileURL
    }

    public var recordedDuration: Double {
        Double(framesWritten.load(ordering: .relaxed)) / sampleRate
    }

    /// Returns and clears the failure that stopped the last recording on its
    /// own, if any. Cheap to poll every telemetry tick (one atomic load when
    /// nothing failed). Never called from the real-time thread.
    public func takeFailure() -> Failure? {
        guard failurePending.load(ordering: .acquiring) else { return nil }
        stateLock.lock()
        defer { stateLock.unlock() }
        let taken = failure
        failure = nil
        failurePending.store(false, ordering: .releasing)
        return taken
    }

    // MARK: - Lifecycle

    /// Creates the recordings directory/file and starts the writer drain.
    ///
    /// - Returns: the URL of the new timestamped `.wav` file.
    /// - Throws: directory/file creation errors from `AVAudioFile`.
    @discardableResult
    public func startRecording() throws -> URL {
        if isRecording, let existing = currentFileURL { return existing }

        let directory: URL
        if let recordingsDirectoryOverride {
            directory = recordingsDirectoryOverride
        } else {
            let musicDirectory = try FileManager.default.url(
                for: .musicDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            directory = musicDirectory.appendingPathComponent("Lyra Recordings", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let url = directory.appendingPathComponent("Lyra_\(formatter.string(from: Date())).wav")

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: true
        ) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "MixRecorder: cannot create stereo Float32 format"
            ])
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true
        )
        _ = format // format is embodied by `file.processingFormat` on the writer queue

        // The writer drain is stopped here, so this caller is the ring's only
        // consumer; clear() never touches the producer's write index.
        ringBuffer.clear()
        framesWritten.store(0, ordering: .relaxed)
        stateLock.lock()
        fileURL = url
        failure = nil
        failurePending.store(false, ordering: .releasing)
        stateLock.unlock()

        writerQueue.sync {
            audioFile = file
            if drainScratch == nil {
                drainScratch = UnsafeMutableBufferPointer<Float>.allocate(
                    capacity: drainChunkFrames * 2
                )
                drainScratch?.initialize(repeating: 0)
            }
            let timer = DispatchSource.makeTimerSource(queue: writerQueue)
            timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.drainAvailableFrames() }
            drainTimer = timer
            timer.resume()
        }
        recordingFlag.store(true, ordering: .relaxed)
        return url
    }

    /// Stops the writer, flushes every remaining ring frame to disk, closes
    /// the file, and returns its URL (`nil` when not recording).
    @discardableResult
    public func stopRecording() -> URL? {
        guard recordingFlag.exchange(false, ordering: .acquiringAndReleasing) else { return nil }
        stateLock.lock()
        let url = fileURL
        stateLock.unlock()

        // Closing happens on the writer queue after a final drain, so the
        // returned file is complete by the time this call returns.
        writerQueue.sync {
            drainTimer?.cancel()
            drainTimer = nil
            drainAvailableFrames()
            audioFile = nil // releasing the AVAudioFile closes/flushes it
        }

        stateLock.lock()
        fileURL = nil
        stateLock.unlock()
        return url
    }

    // MARK: - Real-time input

    /// Enqueues one Master Bus block. Real-time safe: no allocation, no
    /// locking, no I/O. Frames are dropped silently if the ring is full.
    public func enqueueMasterFrames(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0, recordingFlag.load(ordering: .relaxed),
              let scratchBase = scratch.baseAddress else { return }

        var offset = 0
        while offset < frameCount {
            let chunk = min(scratchFrameCapacity, frameCount - offset)
            for frame in 0..<chunk {
                scratchBase[frame * 2] = left[offset + frame]
                scratchBase[frame * 2 + 1] = right[offset + frame]
            }
            _ = ringBuffer.writeInterleaved(scratchBase, frameCount: chunk)
            offset += chunk
        }
    }

    // MARK: - Writer queue

    /// Drains the ring into the open `AVAudioFile`. Writer-queue only.
    private func drainAvailableFrames() {
        guard let audioFile, let drainScratch, let scratchBase = drainScratch.baseAddress else { return }
        let format = audioFile.processingFormat
        let writeChunk = chunkWriter

        while ringBuffer.availableToReadFrames > 0 {
            let chunk = min(drainChunkFrames, ringBuffer.availableToReadFrames)
            let read = ringBuffer.readInterleaved(into: scratchBase, frameCount: chunk)
            guard read > 0,
                  let buffer = AVAudioPCMBuffer(
                      pcmFormat: format, frameCapacity: AVAudioFrameCount(read)
                  ),
                  let destination = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(read)
            destination.update(from: scratchBase, count: read * 2)
            do {
                try writeChunk(audioFile, buffer)
            } catch {
                failRecording(error)
                return
            }
            framesWritten.add(Int64(read), ordering: .relaxed)
        }
    }

    /// Disk error (e.g. disk full) on the writer queue: stop recording
    /// cleanly instead of silently discarding audio while the UI shows REC.
    /// Closes the file so everything written so far stays a valid WAV, and
    /// publishes a `Failure` for `takeFailure()`. Writer-queue only.
    private func failRecording(_ error: Error) {
        // Stop the render thread feeding the ring (it only checks this flag).
        recordingFlag.store(false, ordering: .releasing)
        drainTimer?.cancel()
        drainTimer = nil
        audioFile = nil // releasing the AVAudioFile closes it and finalizes the header
        // Drop whatever is still queued; the next start clears again anyway.
        ringBuffer.clear()

        stateLock.lock()
        let url = fileURL
        fileURL = nil
        failure = Failure(
            message: "Recording stopped: couldn't write to disk (\(error.localizedDescription))",
            fileURL: url
        )
        failurePending.store(true, ordering: .releasing)
        stateLock.unlock()
    }
}
