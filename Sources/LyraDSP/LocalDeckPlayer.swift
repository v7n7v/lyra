import Foundation
import AVFoundation
import Synchronization
import LyraCore

/// Real-time safe player for local audio files.
///
/// The whole file (MP3, WAV, FLAC, M4A, AIFF — anything `AVAudioFile` can
/// read) is decoded and resampled to stereo Float32 PCM at the target sample
/// rate in memory, so `render` is a lock-free linear-interpolation read with
/// varispeed (`playbackRate` 0.5...1.5), ideal for scrubbing, hot cues and
/// looping with zero disk or decode latency on the audio thread.
public final class LocalDeckPlayer: @unchecked Sendable {

    /// Immutable decoded audio. The render callback retains the box for the
    /// duration of a render, so `load`/`unload` can swap boxes freely; the
    /// old buffer is freed only when the last in-flight render releases it.
    private final class DecodedBuffer: @unchecked Sendable {
        let samples: UnsafeMutableBufferPointer<Float> // interleaved stereo
        let frameCount: Int

        init(frameCount: Int) {
            self.frameCount = frameCount
            self.samples = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(1, frameCount * 2))
            samples.initialize(repeating: 0)
        }

        deinit { samples.deallocate() }
    }

    public let targetSampleRate: Double

    private let boxLock = NSLock()
    private var decoded: DecodedBuffer?
    private let durationValue = Atomic<Double>(0)
    private let loadedFlag = Atomic<Bool>(false)
    private let playingFlag = Atomic<Bool>(false)
    private let playheadFrames = Atomic<Double>(0) // in target-rate frames
    private let rateValue = Atomic<Double>(1)
    /// Key lock (B6): when set, tempo changes keep the pitch (time-stretch) instead of varispeed.
    private let keyLockFlag = Atomic<Bool>(false)
    /// Bumped by every discontinuity the control side causes (seek, load, unload), so the render thread
    /// re-primes the time-stretcher instead of blending across the jump.
    private let discontinuityEpoch = Atomic<UInt64>(0)
    /// Render thread only. Preallocated in init.
    private let stretcher = TimeStretcher()

    /// Key lock handover (render thread only). A key-locked deck renders either with the stretcher or with
    /// varispeed; every change between them is cross-faded over `fadeFrames` so there is never a step in the
    /// waveform. Preallocated in init.
    private static let fadeFrames = 256
    private let fadeL = UnsafeMutablePointer<Float>.allocate(capacity: LocalDeckPlayer.fadeFrames)
    private let fadeR = UnsafeMutablePointer<Float>.allocate(capacity: LocalDeckPlayer.fadeFrames)
    private var modeEpoch: UInt64 = 0
    private var modeValid = false
    private var activeStretch = false
    private var fadeRemaining = 0
    private var fadeFromStretch = false
    private var rateValid = false
    private var lastRate = 1.0
    /// Latched when the rate dives (spinback, brake): varispeed so the pitch follows the dive, like a brake does.
    private var varispeedLatch = false
    private var steadySeconds = 0.0

    /// Rate falling faster than this (per second) is a brake, not a tempo ramp (blends move ~0.01/s, a spinback ~1/s).
    private static let diveSlope = 0.2
    /// Rate change below this (per second) counts as steady.
    private static let steadySlope = 0.05

    public init(targetSampleRate: Double = 48000) {
        self.targetSampleRate = targetSampleRate
        fadeL.initialize(repeating: 0, count: LocalDeckPlayer.fadeFrames)
        fadeR.initialize(repeating: 0, count: LocalDeckPlayer.fadeFrames)
    }

    deinit {
        fadeL.deallocate()
        fadeR.deallocate()
    }

    // MARK: - Loading

    /// Decodes, resamples and scans `url`, returning its waveform overview.
    ///
    /// - Throws: whatever `AVAudioFile` / `AVAudioConverter` throw for an
    ///   unreadable or undecodable file, or an `NSOSStatusErrorDomain` error
    ///   for an empty file.
    public func load(url: URL) throws -> LocalTrackOverview {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: true
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot create 48kHz stereo converter"
            ])
        }

        // Decode + resample the whole file in chunks.
        let sourceChunkFrames: AVAudioFrameCount = 8192
        let ratio = targetSampleRate / sourceFormat.sampleRate
        var interleaved: [Float] = []
        interleaved.reserveCapacity(Int(Double(file.length) * ratio) * 2 + 8192)

        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceChunkFrames),
              let outputBuffer = AVAudioPCMBuffer(
                  pcmFormat: targetFormat,
                  frameCapacity: AVAudioFrameCount((Double(sourceChunkFrames) * ratio).rounded(.up)) + 2048
              ) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot allocate decode buffers"
            ])
        }

        func appendOutput() {
            if let channel = outputBuffer.floatChannelData?[0], outputBuffer.frameLength > 0 {
                interleaved.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength) * 2))
            }
        }

        // Feed the converter one chunk per call. Between chunks the input block
        // reports `.noDataNow` (NOT `.endOfStream`, which would latch the
        // converter's end state and silently drop every later chunk when
        // resampling, e.g. 44.1 kHz MP3s). Reads are bounded by the file length
        // because `AVAudioFile.read` throws when asked to read at EOF.
        let totalFrames = file.length
        while file.framePosition < totalFrames {
            let remaining = totalFrames - file.framePosition
            try file.read(into: sourceBuffer, frameCount: AVAudioFrameCount(min(Int64(sourceChunkFrames), remaining)))
            if sourceBuffer.frameLength == 0 { break }

            var handedOver = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if handedOver {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                handedOver = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }
            if status == .error, let conversionError { throw conversionError }
            appendOutput()
        }

        // Drain the resampler tail.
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

        let frameCount = interleaved.count / 2
        guard frameCount > 0 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFileStreamError_UnsupportedFileType), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: decoded zero frames from \(url.lastPathComponent)"
            ])
        }
        let durationSeconds = Double(frameCount) / targetSampleRate

        // Overview: ~600 three-band columns + rough BPM, from the mono mix.
        let overview = Self.analyze(
            interleaved: interleaved,
            frameCount: frameCount,
            sampleRate: targetSampleRate,
            columnCount: 600
        )

        let metadata = Self.readMetadata(url: url)
        let box = DecodedBuffer(frameCount: frameCount)
        interleaved.withUnsafeBufferPointer { source in
            if let sourceBase = source.baseAddress, let destBase = box.samples.baseAddress {
                destBase.update(from: sourceBase, count: frameCount * 2)
            }
        }

        playingFlag.store(false, ordering: .relaxed)
        boxLock.lock()
        decoded = box
        boxLock.unlock()
        durationValue.store(durationSeconds, ordering: .relaxed)
        playheadFrames.store(0, ordering: .relaxed)
        markDiscontinuity()
        loadedFlag.store(true, ordering: .relaxed)

        return LocalTrackOverview(
            path: url.path,
            title: metadata.title,
            artist: metadata.artist,
            duration: durationSeconds,
            slices: overview.slices,
            estimatedBPM: overview.bpm
        )
    }

    public func unload() {
        playingFlag.store(false, ordering: .relaxed)
        boxLock.lock()
        decoded = nil
        boxLock.unlock()
        durationValue.store(0, ordering: .relaxed)
        playheadFrames.store(0, ordering: .relaxed)
        markDiscontinuity()
        loadedFlag.store(false, ordering: .relaxed)
    }

    // MARK: - Transport state

    public var isLoaded: Bool { loadedFlag.load(ordering: .relaxed) }

    public var isPlaying: Bool {
        get { playingFlag.load(ordering: .relaxed) }
        set { playingFlag.store(newValue && isLoaded, ordering: .relaxed) }
    }

    public var currentTime: Double {
        playheadFrames.load(ordering: .relaxed) / targetSampleRate
    }

    public var duration: Double { durationValue.load(ordering: .relaxed) }

    /// Varispeed playback rate, clamped to 0.1...1.5 (the low end exists so the
    /// transition scheduler can automate spinbacks and brakes).
    public var playbackRate: Double {
        get { rateValue.load(ordering: .relaxed) }
        set { rateValue.store(min(1.5, max(0.1, newValue)), ordering: .relaxed) }
    }

    /// Key lock: keep the pitch when `playbackRate` is not 1 (time-stretch, `TimeStretcher`) instead of varispeed.
    /// Off by default, so a deck sounds exactly as it always did until it is turned on. Applies to rates from
    /// `TimeStretcher.minimumRate` up; below that, or while the rate is diving (spinbacks, brakes), the deck
    /// stays varispeed on purpose so the pitch follows the dive. Every switch between the two is cross-faded.
    /// Safe from any thread; takes effect on the next render block and is seamless (the stretcher is primed on
    /// the playhead).
    public var keyLockEnabled: Bool {
        get { keyLockFlag.load(ordering: .relaxed) }
        set { keyLockFlag.store(newValue, ordering: .relaxed) }
    }

    public func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), duration)
        playheadFrames.store(clamped * targetSampleRate, ordering: .relaxed)
        markDiscontinuity()
    }

    private func markDiscontinuity() {
        _ = discontinuityEpoch.add(1, ordering: .relaxed)
    }

    // MARK: - Rendering (real-time safe)

    /// Renders `frameCount` stereo frames into `left`/`right`.
    ///
    /// Lock-free apart from briefly retaining the current decoded buffer;
    /// output is silence when unloaded, paused, or past the end (which also
    /// clears `isPlaying`). Position advances by `playbackRate` per frame
    /// with linear interpolation between source samples.
    public func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        boxLock.lock()
        let box = decoded
        boxLock.unlock()

        guard let box, box.frameCount > 0, playingFlag.load(ordering: .relaxed) else {
            modeValid = false
            rateValid = false
            fadeRemaining = 0
            fillZero(left, frameCount: frameCount)
            fillZero(right, frameCount: frameCount)
            return
        }

        guard let samples = box.samples.baseAddress else {
            fillZero(left, frameCount: frameCount)
            fillZero(right, frameCount: frameCount)
            return
        }

        let totalFrames = box.frameCount
        let rate = rateValue.load(ordering: .relaxed)
        let startPosition = playheadFrames.load(ordering: .relaxed)
        var position = startPosition
        let keyLock = keyLockFlag.load(ordering: .relaxed)
        let epoch = discontinuityEpoch.load(ordering: .relaxed)

        // A seek, load or unload is a real discontinuity: forget rate history and any pending fade.
        if modeEpoch != epoch {
            modeEpoch = epoch
            modeValid = false
            rateValid = false
            varispeedLatch = false
            steadySeconds = 0
            fadeRemaining = 0
        }

        // Dive detection: a key-locked deck whose rate falls like a brake hands over to varispeed at the start of
        // the dive, so the pitch glides down from where it was instead of jumping an octave at the stretcher floor.
        if !keyLock {
            varispeedLatch = false
            steadySeconds = 0
        } else if rateValid {
            let blockSeconds = Double(frameCount) / targetSampleRate
            let change = rate - lastRate
            if -change / blockSeconds > Self.diveSlope || rate < TimeStretcher.minimumRate {
                varispeedLatch = true
                steadySeconds = 0
            } else if abs(change) / blockSeconds < Self.steadySlope {
                steadySeconds += blockSeconds
            } else {
                steadySeconds = 0
            }
            if varispeedLatch && rate >= TimeStretcher.minimumRate
                && (steadySeconds >= 0.25 || (rate >= 0.9 && steadySeconds >= 0.05)) {
                varispeedLatch = false
            }
        }
        lastRate = rate
        rateValid = true

        let wantStretch = keyLock && !varispeedLatch && rate >= TimeStretcher.minimumRate
        if !modeValid {
            activeStretch = wantStretch
            modeValid = true
        } else if fadeRemaining == 0 && wantStretch != activeStretch {
            fadeFromStretch = activeStretch
            fadeRemaining = Self.fadeFrames
            activeStretch = wantStretch
        }

        // Main path (the mode we are switching to, or staying in).
        let produced: Int
        if activeStretch {
            if !stretcher.isPrimed || stretcher.seenEpoch != epoch {
                stretcher.reset()
                stretcher.seenEpoch = epoch
            }
            produced = stretcher.render(source: samples, sourceFrames: totalFrames, position: &position,
                                        rate: rate, left: left, right: right, frameCount: frameCount)
        } else {
            produced = renderVarispeed(samples: samples, totalFrames: totalFrames, position: &position,
                                       rate: rate, left: left, right: right, frameCount: frameCount)
        }
        if produced < frameCount {
            if position >= Double(totalFrames) {
                playingFlag.store(false, ordering: .relaxed)
                position = Double(totalFrames)
            }
            fillZero(left + produced, frameCount: frameCount - produced)
            fillZero(right + produced, frameCount: frameCount - produced)
        }

        // Handover: render the path we are leaving from the same playhead and cross-fade into the new one.
        if fadeRemaining > 0 {
            let count = min(fadeRemaining, frameCount)
            var fadePosition = startPosition
            let fadeProduced: Int
            if fadeFromStretch {
                fadeProduced = stretcher.render(source: samples, sourceFrames: totalFrames, position: &fadePosition,
                                                rate: rate, left: fadeL, right: fadeR, frameCount: count)
            } else {
                fadeProduced = renderVarispeed(samples: samples, totalFrames: totalFrames, position: &fadePosition,
                                               rate: rate, left: fadeL, right: fadeR, frameCount: count)
            }
            if fadeProduced < count {
                fillZero(fadeL + fadeProduced, frameCount: count - fadeProduced)
                fillZero(fadeR + fadeProduced, frameCount: count - fadeProduced)
            }
            let done = Self.fadeFrames - fadeRemaining
            let step = 1 / Float(Self.fadeFrames)
            var weight = Float(done + 1) * step
            for index in 0..<count {
                left[index] = left[index] * weight + fadeL[index] * (1 - weight)
                right[index] = right[index] * weight + fadeR[index] * (1 - weight)
                weight += step
            }
            fadeRemaining -= count
        }
        // Varispeed with no fade pending: drop the stretcher so key lock re-primes on the playhead next time.
        if !activeStretch && fadeRemaining == 0 && stretcher.isPrimed { stretcher.reset() }

        playheadFrames.store(position, ordering: .relaxed)
    }

    /// Linear-interpolation varispeed read. Returns frames produced; fewer than `frameCount` only at the end.
    private func renderVarispeed(
        samples: UnsafeMutablePointer<Float>,
        totalFrames: Int,
        position: inout Double,
        rate: Double,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Int {
        var frame = 0
        while frame < frameCount {
            if position >= Double(totalFrames) { break }
            let index = Int(position)
            let fraction = Float(position - Double(index))
            let next = min(index + 1, totalFrames - 1)
            let inverse = 1 - fraction
            left[frame] = samples[index * 2] * inverse + samples[next * 2] * fraction
            right[frame] = samples[index * 2 + 1] * inverse + samples[next * 2 + 1] * fraction
            position += rate
            frame += 1
        }
        return frame
    }

    private func fillZero(_ pointer: UnsafeMutablePointer<Float>, frameCount: Int) {
        for index in 0..<frameCount { pointer[index] = 0 }
    }

    // MARK: - Overview analysis

    /// Three-band overview columns plus a rough autocorrelation BPM estimate.
    ///
    /// Band split is deliberately approximate: a one-pole low-pass at
    /// ~200 Hz gives `low`, a second at ~4 kHz separates `mid` from `high`.
    private static func analyze(
        interleaved: [Float],
        frameCount: Int,
        sampleRate: Double,
        columnCount: Int
    ) -> (slices: [WaveformSlice], bpm: Double) {
        let columns = max(1, min(columnCount, frameCount))
        let framesPerColumn = Double(frameCount) / Double(columns)

        var slices: [WaveformSlice] = []
        slices.reserveCapacity(columns)
        var envelope: [Float] = []
        envelope.reserveCapacity(columns)

        let lowAlpha = Float(1 - exp(-2 * Double.pi * 200 / sampleRate))
        let highAlpha = Float(1 - exp(-2 * Double.pi * 4000 / sampleRate))
        var lowState: Float = 0
        var midState: Float = 0
        var maxRMS: Float = 0.0001

        var raw: [(low: Float, mid: Float, high: Float, peak: Float, rms: Float)] = []
        raw.reserveCapacity(columns)

        for column in 0..<columns {
            let start = Int(Double(column) * framesPerColumn)
            let end = min(frameCount, max(start + 1, Int(Double(column + 1) * framesPerColumn)))
            var lowSquares: Float = 0
            var midSquares: Float = 0
            var highSquares: Float = 0
            var totalSquares: Float = 0
            var peak: Float = 0
            for index in start..<end {
                let mono = (interleaved[index * 2] + interleaved[index * 2 + 1]) * 0.5
                lowState += lowAlpha * (mono - lowState)
                midState += highAlpha * (mono - midState)
                let low = lowState
                let mid = midState - lowState
                let high = mono - midState
                lowSquares += low * low
                midSquares += mid * mid
                highSquares += high * high
                totalSquares += mono * mono
                peak = max(peak, abs(mono))
            }
            let count = Float(max(1, end - start))
            let rms = sqrtf(totalSquares / count)
            maxRMS = max(maxRMS, rms)
            raw.append((
                low: sqrtf(lowSquares / count),
                mid: sqrtf(midSquares / count),
                high: sqrtf(highSquares / count),
                peak: peak,
                rms: rms
            ))
        }

        for entry in raw {
            slices.append(WaveformSlice(
                low: min(1, entry.low / maxRMS),
                mid: min(1, entry.mid / maxRMS),
                high: min(1, entry.high / maxRMS),
                peak: min(1, entry.peak)
            ))
            envelope.append(entry.rms)
        }

        return (slices, estimateTempo(interleaved: interleaved, frameCount: frameCount, sampleRate: sampleRate))
    }

    /// Tempo estimate from a ~94 Hz onset envelope (kick-weighted log-energy
    /// flux), autocorrelated over 60–200 BPM with sub-hop peak interpolation,
    /// then folded into the usual DJ range (85–175 BPM). Returns 0 when the
    /// track is too short or has no periodic onsets.
    static func estimateTempo(interleaved: [Float], frameCount: Int, sampleRate: Double) -> Double {
        let hop = 512
        let hops = frameCount / hop
        guard hops > 256, sampleRate > 0 else { return 0 }

        let lowAlpha = Float(1 - exp(-2 * Double.pi * 150 / sampleRate))
        var lowState: Float = 0
        var lowLog = [Float](repeating: 0, count: hops)
        var fullLog = [Float](repeating: 0, count: hops)
        for h in 0..<hops {
            var lowEnergy: Float = 0
            var fullEnergy: Float = 0
            for frame in (h * hop)..<((h + 1) * hop) {
                let mono = (interleaved[frame * 2] + interleaved[frame * 2 + 1]) * 0.5
                lowState += lowAlpha * (mono - lowState)
                lowEnergy += lowState * lowState
                fullEnergy += mono * mono
            }
            lowLog[h] = logf(1 + 1000 * lowEnergy / Float(hop))
            fullLog[h] = logf(1 + 1000 * fullEnergy / Float(hop))
        }

        var onset = [Float](repeating: 0, count: hops)
        for h in 1..<hops {
            onset[h] = max(0, lowLog[h] - lowLog[h - 1]) + 0.5 * max(0, fullLog[h] - fullLog[h - 1])
        }
        let mean = onset.reduce(0, +) / Float(hops)
        for h in 0..<hops { onset[h] -= mean }

        let hopSeconds = Double(hop) / sampleRate
        let minLag = max(2, Int((60.0 / 200.0) / hopSeconds))
        let maxLag = min(hops / 2, Int((60.0 / 60.0) / hopSeconds) + 1)
        guard maxLag > minLag + 2 else { return 0 }

        var scores = [Float](repeating: 0, count: maxLag + 2)
        onset.withUnsafeBufferPointer { o in
            for lag in (minLag - 1)...(maxLag + 1) {
                var sum: Float = 0
                for i in 0..<(hops - lag) { sum += o[i] * o[i + lag] }
                scores[lag] = sum / Float(hops - lag)
            }
        }
        var bestLag = minLag
        for lag in minLag...maxLag where scores[lag] > scores[bestLag] { bestLag = lag }
        guard scores[bestLag] > 0 else { return 0 }

        // Parabolic interpolation around the peak for sub-hop precision.
        let left = scores[bestLag - 1], centre = scores[bestLag], right = scores[bestLag + 1]
        let denominator = left - 2 * centre + right
        let offset = denominator != 0 ? Double(0.5 * (left - right) / denominator) : 0
        var bpm = 60.0 / ((Double(bestLag) + max(-0.5, min(0.5, offset))) * hopSeconds)
        while bpm < 85 { bpm *= 2 }
        while bpm >= 175 { bpm /= 2 }
        return (bpm * 10).rounded() / 10
    }

    // MARK: - Metadata

    /// Title/artist from AVAsset common metadata (ID3 etc.), bounded by a
    /// 5 s wait; falls back to the file name when tags are absent.
    private static func readMetadata(url: URL) -> (title: String, artist: String) {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        // Written inside the task, read after the semaphore; the semaphore
        // provides the happens-before edge.
        final class Box: @unchecked Sendable { var title: String?; var artist: String? }
        let box = Box()
        Task {
            if let items = try? await asset.load(.commonMetadata) {
                for item in items {
                    guard let key = item.commonKey else { continue }
                    if key == .commonKeyTitle {
                        box.title = try? await item.load(.stringValue)
                    } else if key == .commonKeyArtist {
                        box.artist = try? await item.load(.stringValue)
                    }
                }
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        return (
            title: box.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle,
            artist: box.artist ?? ""
        )
    }
}
