import Foundation
import AVFoundation
import Synchronization

/// Records the Master Bus to a timestamped `.wav` in
/// `~/Music/GlassDeck Recordings/`.
///
/// Real-time contract: `enqueueMasterFrames` (called from the master render
/// callback) only interleaves into a pre-allocated scratch buffer and writes
/// to a lock-free `SPSCRingBuffer` — it never touches disk, allocates, or
/// locks. A background `DispatchQueue` drains the ring into an `AVAudioFile`.
/// If the writer falls behind, the ring overwrites/drops rather than ever
/// stalling the audio thread.
public final class MixRecorder: @unchecked Sendable {

    public let sampleRate: Double

    private let ringBuffer: SPSCRingBuffer
    private let writerQueue = DispatchQueue(label: "com.glassdeck.mixrecorder.writer", qos: .utility)

    /// Scratch for interleaving in `enqueueMasterFrames`. Only ever touched
    /// by the single master render thread, so no synchronization is needed.
    private let scratchFrameCapacity = 16_384
    private let scratch: UnsafeMutableBufferPointer<Float>

    private let recordingFlag = Atomic<Bool>(false)
    private let framesWritten = Atomic<Int64>(0)

    private let stateLock = NSLock()
    private var fileURL: URL?

    // Writer-queue-confined state.
    private var audioFile: AVAudioFile?
    private var drainTimer: DispatchSourceTimer?
    private var drainScratch: UnsafeMutableBufferPointer<Float>?
    private let drainChunkFrames = 4096

    public init(sampleRate: Double = 48000) {
        self.sampleRate = sampleRate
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

    // MARK: - Lifecycle

    /// Creates the recordings directory/file and starts the writer drain.
    ///
    /// - Returns: the URL of the new timestamped `.wav` file.
    /// - Throws: directory/file creation errors from `AVAudioFile`.
    @discardableResult
    public func startRecording() throws -> URL {
        if isRecording, let existing = currentFileURL { return existing }

        let musicDirectory = try FileManager.default.url(
            for: .musicDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = musicDirectory.appendingPathComponent("GlassDeck Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let url = directory.appendingPathComponent("GlassDeck_\(formatter.string(from: Date())).wav")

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

        ringBuffer.clear()
        framesWritten.store(0, ordering: .relaxed)
        stateLock.lock()
        fileURL = url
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
        guard isRecording else { return nil }
        recordingFlag.store(false, ordering: .relaxed)

        // Closing happens on the writer queue after a final drain, so the
        // returned file is complete by the time this call returns.
        writerQueue.sync {
            drainTimer?.cancel()
            drainTimer = nil
            drainAvailableFrames()
            audioFile = nil // releasing the AVAudioFile closes/flushes it
        }

        stateLock.lock()
        let url = fileURL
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
                try audioFile.write(from: buffer)
            } catch {
                // Disk error on the writer queue: stop draining rather than
                // spin. The recording flag/file state is left for the UI to
                // observe via recordedDuration stalling; the real-time
                // thread is never involved.
                return
            }
            framesWritten.add(Int64(read), ordering: .relaxed)
        }
    }
}
