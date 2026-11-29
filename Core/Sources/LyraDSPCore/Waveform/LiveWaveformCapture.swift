#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import Synchronization
import LyraCore

// Overhaul ownership: E3 (wave 1). The tap path's half of stream learning (waveform plan §3 "Streams"): the render
// thread only mixes the deck's tap audio to mono and copies it into a lock-free ring; a background queue runs the
// filters and measures the columns; the main actor drains them and feeds `WaveformStreamLearner`.

/// A lock-free single-producer single-consumer ring of mono samples (render thread writes, one worker reads).
final class MonoSampleRing: @unchecked Sendable {
    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    init(minimumCapacity: Int) {
        var cap = 1024
        while cap < minimumCapacity { cap <<= 1 }
        capacity = cap
        mask = cap - 1
        storage = .allocate(capacity: cap)
        storage.initialize(repeating: 0, count: cap)
    }

    deinit { storage.deallocate() }

    /// Producer: copies as many of `count` samples as fit and returns how many it took. Never blocks.
    @inline(__always)
    func write(_ source: UnsafePointer<Float>, count: Int) -> Int {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = capacity - min(capacity, max(0, w &- r))
        let n = min(count, free)
        guard n > 0 else { return 0 }
        let start = w & mask
        let first = min(n, capacity - start)
        (storage + start).update(from: source, count: first)
        if n > first { storage.update(from: source + first, count: n - first) }
        writeIndex.store(w &+ n, ordering: .releasing)
        return n
    }

    /// Consumer: moves up to `maximum` samples into `destination`.
    func read(into destination: UnsafeMutablePointer<Float>, maximum: Int) -> Int {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let n = min(maximum, min(capacity, max(0, w &- r)))
        guard n > 0 else { return 0 }
        let start = r & mask
        let first = min(n, capacity - start)
        destination.update(from: storage + start, count: first)
        if n > first { (destination + first).update(from: storage, count: n - first) }
        readIndex.store(r &+ n, ordering: .releasing)
        return n
    }

    /// Consumer: throws away everything written so far.
    func discardAll() {
        readIndex.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
    }
}

/// Measures a stream deck's tap audio at 150 columns per second (the same engine and crossovers as the file
/// analysis) and queues the finished columns for the main thread.
///
/// Threads: `process` is called by the render thread only and does almost nothing: it mixes the callback to mono
/// and copies it into a lock-free ring (no locks, no allocation, no Objective-C, never blocks). A utility queue
/// pulls the audio from the ring every 30 ms, runs the filters and keeps the finished columns; `drain` hands them to
/// the main actor. The queue's timer runs only while there is audio to measure and stops itself when idle.
public final class LiveWaveformCapture: @unchecked Sendable {
    /// Frames the render side mixes per pass (a callback larger than this is copied in pieces).
    static let chunkFrames = WaveformColumnEngine.scratchFrames
    /// Seconds between the worker's passes, and how long it keeps ticking without audio before it stops.
    static let pumpInterval = 0.03
    static let idleTicksBeforeStopping = 100
    /// Columns kept for the main thread by default (the oldest go first when it does not drain): 14 s.
    static let defaultPendingColumnLimit = 2100

    private let ring: MonoSampleRing
    private let mono: UnsafeMutablePointer<Float>              // render thread's mixing scratch
    private let droppedFramesCount = Atomic<Int>(0)

    // Worker side (touched only on `queue`, or under `flushLock` by `flush`).
    private let engine: WaveformColumnEngine
    private let workScratch: UnsafeMutablePointer<Float>
    private let produced: UnsafeMutablePointer<UInt8>
    private let producedCapacity: Int
    private let queue = DispatchQueue(label: "app.lyra.waveform.live", qos: .utility)
    private let autoStart: Bool

    // Hand-off to the main thread.
    private let columnsLock = NSLock()
    private var pending: [WaveformColumn] = []
    private var droppedColumnsCount = 0
    private let pendingColumnLimit: Int

    // Timer bookkeeping.
    private let timerLock = NSLock()
    private var timer: DispatchSourceTimer?
    private var idleTicks = 0

    // Reset handshake: `reset()` bumps `requestedGen`; the worker discards the ring and everything measured, restarts
    // the filters and then sets `handledGen`. `drain` returns nothing while they differ.
    private let requestedGen = Atomic<UInt64>(0)
    private let handledGen = Atomic<UInt64>(0)
    /// Pre-scan time scale (song seconds per tap second, as Double bits), applied by the worker with the next reset.
    private let requestedTimeScale = Atomic<UInt64>(Double(1).bitPattern)

    /// Columns per second of the output (150).
    public static var columnsPerSecond: Double { WaveformData.columnsPerSecond }

    /// `ringSeconds` is how much audio the render side can hand over before the worker must have run (2.7 s by
    /// default; the worker runs every 30 ms). `autoStart: false` leaves the worker to explicit `flush()` calls (tests).
    public convenience init(sampleRate: Double = 48_000, ringSeconds: Double = 2.5) {
        self.init(sampleRate: sampleRate, ringSeconds: ringSeconds, autoStart: true)
    }

    init(sampleRate: Double, ringSeconds: Double, autoStart: Bool,
         pendingColumnLimit: Int = LiveWaveformCapture.defaultPendingColumnLimit) {
        self.autoStart = autoStart
        self.pendingColumnLimit = max(1, pendingColumnLimit)
        engine = WaveformColumnEngine(sampleRate: sampleRate)
        ring = MonoSampleRing(minimumCapacity: Int(max(0.5, ringSeconds) * engine.sampleRate))
        mono = .allocate(capacity: Self.chunkFrames)
        mono.initialize(repeating: 0, count: Self.chunkFrames)
        workScratch = .allocate(capacity: Self.chunkFrames)
        workScratch.initialize(repeating: 0, count: Self.chunkFrames)
        // Room for the most columns one chunk can finish at the largest pre-scan time scale.
        producedCapacity = engine.maximumColumns(forFrames: Self.chunkFrames) * Int(WaveformColumnEngine.maximumTimeScale.rounded(.up))
        produced = .allocate(capacity: producedCapacity * WaveformData.bytesPerColumn)
        produced.initialize(repeating: 0, count: producedCapacity * WaveformData.bytesPerColumn)
    }

    deinit {
        timerLock.lock()
        timer?.cancel()
        timer = nil
        timerLock.unlock()
        mono.deallocate()
        workScratch.deallocate()
        produced.deallocate()
    }

    // MARK: Render thread

    /// Hands one callback's stereo audio (mixed to mono as (L + R) / 2) to the worker. Safe on the render thread.
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        var done = 0
        while done < frameCount {
            let n = min(frameCount - done, Self.chunkFrames)
            let length = vDSP_Length(n)
            vDSP_vadd(left + done, 1, right + done, 1, mono, 1, length)
            var half: Float = 0.5
            vDSP_vsmul(mono, 1, &half, mono, 1, length)
            let taken = ring.write(mono, count: n)
            if taken < n { _ = droppedFramesCount.wrappingAdd(n - taken, ordering: .relaxed) }
            done += n
        }
    }

    // MARK: Worker

    /// Handles a pending reset, then measures everything the render side has handed over. Returns the number of
    /// frames measured. Worker queue only.
    @discardableResult
    private func pump() -> Int {
        let requested = requestedGen.load(ordering: .acquiring)
        if requested != handledGen.load(ordering: .relaxed) {
            ring.discardAll()
            engine.setTimeScale(Double(bitPattern: requestedTimeScale.load(ordering: .acquiring)))
            columnsLock.lock()
            pending.removeAll(keepingCapacity: true)
            columnsLock.unlock()
            handledGen.store(requested, ordering: .releasing)
        }
        var total = 0
        while true {
            let n = ring.read(into: workScratch, maximum: Self.chunkFrames)
            if n == 0 { break }
            total += n
            let count = engine.process(workScratch, count: n, out: produced, capacity: producedCapacity)
            if count > 0 { append(count) }
        }
        return total
    }

    private func append(_ count: Int) {
        var batch: [WaveformColumn] = []
        batch.reserveCapacity(count)
        for i in 0..<count {
            let o = i * WaveformData.bytesPerColumn
            batch.append(WaveformColumn(lowPeak: produced[o], lowRMS: produced[o + 1], midPeak: produced[o + 2], midRMS: produced[o + 3],
                                        highPeak: produced[o + 4], highRMS: produced[o + 5], peak: produced[o + 6], rms: produced[o + 7]))
        }
        columnsLock.lock()
        pending.append(contentsOf: batch)
        if pending.count > pendingColumnLimit {
            let extra = pending.count - pendingColumnLimit
            pending.removeFirst(extra)
            droppedColumnsCount += extra
        }
        columnsLock.unlock()
    }

    private func tick() {
        let frames = pump()
        timerLock.lock()
        defer { timerLock.unlock() }
        if frames > 0 {
            idleTicks = 0
        } else {
            idleTicks += 1
            if idleTicks >= Self.idleTicksBeforeStopping {
                timer?.cancel()
                timer = nil
            }
        }
    }

    /// Starts the worker's timer if it is not running (idempotent, any non-render thread).
    private func wake() {
        guard autoStart else { return }
        timerLock.lock()
        defer { timerLock.unlock() }
        idleTicks = 0
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + Self.pumpInterval, repeating: Self.pumpInterval, leeway: .milliseconds(10))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    // MARK: Control thread

    /// Runs the worker now and waits for it (tests, and anyone who needs the columns of audio just rendered).
    public func flush() {
        queue.sync { _ = pump() }
    }

    /// Forgets everything measured so far and starts a new song from silence. Safe from any non-render thread;
    /// takes effect when the worker next runs (columns drained before then are ignored).
    public func reset() {
        _ = requestedGen.wrappingAdd(1, ordering: .acquiringAndReleasing)
        wake()
    }

    /// Pre-scan (feature/prescan): the audio that follows plays `scale` song seconds per second (2 while a scan plays
    /// the song at 2x). Columns are then cut every 1/150 s of SONG, i.e. 150 x `scale` per second of tap audio, so a
    /// drained column always covers one song column. Restarts the measurement like `reset()`.
    public func setTimeScale(_ scale: Double) {
        let clamped = scale.isFinite ? min(WaveformColumnEngine.maximumTimeScale, max(0.25, scale)) : 1
        requestedTimeScale.store(clamped.bitPattern, ordering: .releasing)
        reset()
    }

    /// Takes the columns finished since the last call (oldest first). Empty while a reset is pending.
    public func drain(limit: Int = Int.max) -> [WaveformColumn] {
        wake()
        guard handledGen.load(ordering: .acquiring) == requestedGen.load(ordering: .relaxed) else { return [] }
        columnsLock.lock()
        defer { columnsLock.unlock() }
        let take = min(pending.count, max(0, limit))
        guard take > 0 else { return [] }
        let out = Array(pending.prefix(take))
        pending.removeFirst(take)
        return out
    }

    /// Columns thrown away because the main thread was not draining.
    public var droppedColumns: Int {
        columnsLock.lock()
        defer { columnsLock.unlock() }
        return droppedColumnsCount
    }

    /// Frames of audio the ring had no room for (the worker was stalled for more than the ring's length).
    public var droppedFrames: Int { droppedFramesCount.load(ordering: .relaxed) }
}
