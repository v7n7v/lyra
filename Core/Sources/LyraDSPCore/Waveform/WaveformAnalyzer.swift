#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import Synchronization
import LyraCore

// Overhaul ownership: E3 (wave 1). Full-resolution analysis (waveform plan §3 Analysis): the isolator's LR4
// crossovers at 250 Hz / 2.5 kHz, peak + RMS per band at 150 columns per second, measured in chunks on all cores
// with the vDSP biquad, mip levels from `WaveformData`. FROZEN: `WaveformAnalyzer()`, the `WaveformAnalyzing`
// conformance, `WaveformAnalysisError`, `WaveformAnalyzer.cacheKey(for:)`.

public enum WaveformAnalysisError: Error, Equatable, Sendable {
    case unreadable
    case cancelled
    /// Kept for source compatibility with the scaffold; the analyzer no longer throws it.
    case notImplemented
}

public struct WaveformAnalyzer: WaveformAnalyzing {
    /// Frames decoded per read and the audio measured per parallel pass.
    static let readFrames = 1 << 16
    static let blockSeconds = 24.0
    /// A segment is at least this many columns (one second): shorter ones cost more in pre-roll than they save.
    static let minimumSegmentColumns = 150

    /// Cores used by one analysis.
    public let parallelism: Int
    /// Reads the files (the app's platform decoder). The Mac package adds `WaveformAnalyzer(parallelism:)`, which
    /// passes its AVFoundation decoder.
    public let decoder: any AudioFileDecoding

    public init(parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount)),
                decoder: any AudioFileDecoding) {
        self.parallelism = max(1, min(16, parallelism))
        self.decoder = decoder
    }

    // MARK: WaveformAnalyzing

    /// Decodes `fileURL` in chunks (at the file's own sample rate, no resampling) and measures it. Runs off the
    /// calling task's executor; cancelling the task stops it at the next chunk and throws `.cancelled`.
    /// Progress is 0…1 and never goes backwards.
    public func analyze(fileURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> WaveformData {
        let token = CancellationToken()
        let cores = parallelism
        let decoder = decoder
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        let result = try Self.analyzeFile(fileURL, decoder: decoder, parallelism: cores, token: token,
                                                          progress: progress)
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            token.cancel()
        }
    }

    /// Like `analyze(fileURL:progress:)`, but reads `cache` first and stores the result there. `force` skips the
    /// cached copy ("analyse again") and replaces it.
    public func analyze(fileURL: URL, cache: any WaveformCaching, force: Bool = false,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> WaveformData {
        let key = Self.cacheKey(for: fileURL)
        if !force, let key, let cached = cache.waveform(for: key) {
            progress(1)
            return cached
        }
        let result = try await analyze(fileURL: fileURL, progress: progress)
        // The file may have been replaced while it was analysed: store under the key it has now only when
        // it is still the file we read.
        if let key, Self.cacheKey(for: fileURL) == key { cache.store(result, for: key) }
        return result
    }

    /// The cache key of a file: content fingerprint (head, middle and tail of the file) + size + modification
    /// time + format version. Nil when the file is unreadable.
    public static func cacheKey(for fileURL: URL) -> WaveformCacheKey? {
        WaveformContentHash.cacheKey(for: fileURL)
    }

    // MARK: In-memory analysis (the synthetic-buffer path used by tests and the benchmark)

    /// Measures a mono signal in one go, split across `parallelism` cores (each segment warms its filters on the
    /// 0.3 s before it, so the result matches a single pass to within the 8-bit quantisation).
    public static func analyze(mono: UnsafeBufferPointer<Float>, sampleRate: Double,
                               parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))) -> WaveformData {
        guard let base = mono.baseAddress, mono.count > 0, sampleRate.isFinite, sampleRate > 0 else { return .empty }
        let probe = WaveformColumnEngine(sampleRate: sampleRate)
        let total = totalColumns(frames: mono.count, engine: probe)
        var bytes = [UInt8](repeating: 0, count: total * WaveformData.bytesPerColumn)
        bytes.withUnsafeMutableBufferPointer { out in
            measure(base, windowBase: 0, windowFrames: mono.count, sampleRate: sampleRate,
                    firstColumn: 0, columnCount: total, out: out.baseAddress!, parallelism: parallelism)
        }
        return WaveformData(duration: Double(mono.count) / sampleRate, bytes: bytes)
    }

    /// Measures an interleaved stereo buffer, mixed to mono as (L + R) / 2.
    public static func analyze(interleavedStereo samples: UnsafeBufferPointer<Float>, sampleRate: Double,
                               parallelism: Int = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))) -> WaveformData {
        let frames = samples.count / 2
        guard frames > 0, let base = samples.baseAddress else { return .empty }
        var mono = [Float](repeating: 0, count: frames)
        mono.withUnsafeMutableBufferPointer { m in
            // Even samples are left, odd samples right: sum the two strided views, then halve.
            vDSP_vadd(base, 2, base + 1, 2, m.baseAddress!, 1, vDSP_Length(frames))
            var half: Float = 0.5
            vDSP_vsmul(m.baseAddress!, 1, &half, m.baseAddress!, 1, vDSP_Length(frames))
        }
        return mono.withUnsafeBufferPointer { analyze(mono: $0, sampleRate: sampleRate, parallelism: parallelism) }
    }

    // MARK: Internals

    /// Columns needed for `frames` frames: every complete column plus a trailing partial one when it holds at
    /// least a quarter of a column.
    static func totalColumns(frames: Int, engine: WaveformColumnEngine) -> Int {
        guard frames > 0 else { return 0 }
        var n = Int(Double(frames) / engine.framesPerColumn)
        while engine.boundary(n + 1) <= frames { n += 1 }
        while n > 0, engine.boundary(n) > frames { n -= 1 }
        let tail = frames - engine.boundary(n)
        if Double(tail) >= engine.framesPerColumn / 4 { n += 1 }
        return n
    }

    /// Measures columns `firstColumn ..< firstColumn + columnCount` out of a window of audio whose first frame is
    /// global frame `windowBase`, in parallel segments. Frames before the window are treated as silence, so the
    /// caller keeps `warmUpSeconds` of earlier audio in the window unless the song starts there.
    static func measure(_ window: UnsafePointer<Float>, windowBase: Int, windowFrames: Int, sampleRate: Double,
                        firstColumn: Int, columnCount: Int, out: UnsafeMutablePointer<UInt8>, parallelism: Int) {
        guard columnCount > 0 else { return }
        let segments = max(1, min(parallelism, columnCount / minimumSegmentColumns))
        let per = (columnCount + segments - 1) / segments
        let windowEnd = windowBase + windowFrames
        // Segments read the shared window and write disjoint slices of `out`.
        let shared = SharedBuffers(window: window, out: out)
        DispatchQueue.concurrentPerform(iterations: segments) { index in
            let window = shared.window, out = shared.out
            let c0 = firstColumn + index * per
            let c1 = min(firstColumn + columnCount, c0 + per)
            guard c0 < c1 else { return }
            let engine = WaveformColumnEngine(sampleRate: sampleRate, startColumn: c0)
            let start = engine.boundary(c0)
            let warmFrames = Int(WaveformColumnEngine.warmUpSeconds * sampleRate)
            let warmStart = max(windowBase, start - warmFrames)
            if start > warmStart {
                engine.prime(window + (warmStart - windowBase), count: start - warmStart)
            }
            // The last segment of the song also takes the trailing partial column.
            let end = min(windowEnd, engine.boundary(c1))
            let count = max(0, end - start)
            let slot = out + (c0 - firstColumn) * WaveformData.bytesPerColumn
            let written = engine.process(window + (start - windowBase), count: count, out: slot, capacity: c1 - c0)
            if written < c1 - c0 {
                _ = engine.flush(out: slot + written * WaveformData.bytesPerColumn)
            }
        }
    }

    /// Decodes and measures a file block by block.
    static func analyzeFile(_ url: URL, decoder: any AudioFileDecoding, parallelism: Int, token: CancellationToken,
                            progress: @Sendable (Double) -> Void) throws -> WaveformData {
        let file: any AudioFileStream
        do { file = try decoder.openStream(url: url, chunkFrames: readFrames) } catch { throw WaveformAnalysisError.unreadable }
        let sampleRate = file.sampleRate
        let channels = file.channelCount
        guard sampleRate.isFinite, sampleRate >= IsolatorCrossover.minimumSampleRate, channels >= 1,
              file.lengthFrames > 0 else {
            throw WaveformAnalysisError.unreadable
        }
        // The two planar channels of one read (the mono channel twice for a mono file).
        var readLeft = [Float](repeating: 0, count: readFrames)
        var readRight = [Float](repeating: 0, count: readFrames)

        let engine = WaveformColumnEngine(sampleRate: sampleRate)
        let maximumFrames = Int(Double(WaveformData.maximumColumns) * engine.framesPerColumn) - 1
        let totalHint = max(1, Int(file.lengthFrames))
        let blockFrames = max(readFrames, Int(blockSeconds * sampleRate))
        let warmFrames = Int(WaveformColumnEngine.warmUpSeconds * sampleRate)

        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(Double(file.lengthFrames) / engine.framesPerColumn) * WaveformData.bytesPerColumn + 4096)
        var window: [Float] = []
        window.reserveCapacity(blockFrames + readFrames + warmFrames)
        var windowBase = 0          // global frame of window[0]
        var framesRead = 0
        var nextColumn = 0
        var lastProgress = 0.0

        func processReady(final: Bool) {
            let windowEnd = windowBase + window.count
            var columns = nextColumn
            if final {
                columns = totalColumns(frames: windowEnd, engine: engine)
            } else {
                while engine.boundary(columns + 1) <= windowEnd { columns += 1 }
            }
            let count = columns - nextColumn
            guard count > 0 else { return }
            let old = bytes.count
            bytes.append(contentsOf: repeatElement(0, count: count * WaveformData.bytesPerColumn))
            window.withUnsafeBufferPointer { w in
                bytes.withUnsafeMutableBufferPointer { out in
                    measure(w.baseAddress!, windowBase: windowBase, windowFrames: w.count, sampleRate: sampleRate,
                            firstColumn: nextColumn, columnCount: count,
                            out: out.baseAddress! + old, parallelism: parallelism)
                }
            }
            nextColumn = columns
            // Keep only the pre-roll for the next block.
            let keepFrom = max(windowBase, engine.boundary(nextColumn) - warmFrames)
            if keepFrom > windowBase {
                window.removeFirst(keepFrom - windowBase)
                windowBase = keepFrom
            }
        }

        while file.framePosition < file.lengthFrames, framesRead < maximumFrames {
            if token.isCancelled { throw WaveformAnalysisError.cancelled }
            let remaining = file.lengthFrames - file.framePosition
            let want = Int(min(Int64(readFrames), remaining, Int64(maximumFrames - framesRead)))
            guard want > 0 else { break }
            let n: Int
            do {
                n = try readLeft.withUnsafeMutableBufferPointer { l in
                    try readRight.withUnsafeMutableBufferPointer { r in
                        try file.read(frameCount: want, left: l.baseAddress!, right: r.baseAddress!)
                    }
                }
            } catch { throw WaveformAnalysisError.unreadable }
            if n == 0 { break }
            let old = window.count
            window.append(contentsOf: repeatElement(0, count: n))
            readLeft.withUnsafeBufferPointer { left in
                readRight.withUnsafeBufferPointer { right in
                    window.withUnsafeMutableBufferPointer { w in
                        let dst = w.baseAddress! + old
                        if channels == 1 {
                            dst.update(from: left.baseAddress!, count: n)
                        } else {
                            vDSP_vadd(left.baseAddress!, 1, right.baseAddress!, 1, dst, 1, vDSP_Length(n))
                            var half: Float = 0.5
                            vDSP_vsmul(dst, 1, &half, dst, 1, vDSP_Length(n))
                        }
                    }
                }
            }
            framesRead += n
            if window.count >= blockFrames + warmFrames { processReady(final: false) }
            let p = min(0.99, Double(framesRead) / Double(totalHint))
            if p > lastProgress { lastProgress = p; progress(p) }
        }
        if token.isCancelled { throw WaveformAnalysisError.cancelled }
        guard framesRead > 0 else { throw WaveformAnalysisError.unreadable }
        processReady(final: true)
        progress(1)
        return WaveformData(duration: Double(framesRead) / sampleRate, bytes: bytes)
    }
}

/// The pointers parallel segments share: read-only audio in, disjoint output slices out.
private struct SharedBuffers: @unchecked Sendable {
    let window: UnsafePointer<Float>
    let out: UnsafeMutablePointer<UInt8>
}

/// A cancellation flag a background queue can poll.
final class CancellationToken: Sendable {
    private let flag = Atomic<Bool>(false)
    func cancel() { flag.store(true, ordering: .relaxed) }
    var isCancelled: Bool { flag.load(ordering: .relaxed) }
}
