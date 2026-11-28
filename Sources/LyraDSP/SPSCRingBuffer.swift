import Foundation
import Synchronization

/// Lock-free single-producer single-consumer interleaved stereo Float ring buffer.
///
/// Index ownership: `writeIndex` is written only by the producer
/// (`writeInterleaved`). `readIndex` only ever moves forward and is advanced
/// with compare-and-exchange by the consumer (`readInterleaved`, `discard`)
/// and by `clear()`. Because `clear()` never touches `writeIndex` and
/// `readIndex` is monotonic, it is safe to call `clear()` from any thread
/// while the producer is mid-write: the producer can only ever see *more*
/// free space than it computed, never less, and a consumer read that races a
/// clear detects the moved `readIndex` and drops its (possibly overwritten)
/// copy instead of returning stale frames.
public final class SPSCRingBuffer: @unchecked Sendable {
    public let capacityFrames: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    public init(capacityFrames: Int = 16384) {
        var cap = 1
        let target = Swift.max(2, capacityFrames)
        while cap < target { cap <<= 1 }
        self.capacityFrames = cap
        self.mask = cap - 1
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: cap * 2)
        self.storage.initialize(repeating: 0, count: cap * 2)
    }

    deinit { storage.deallocate() }

    public var availableToReadFrames: Int {
        // Load the read side first: readIndex never passes writeIndex and
        // writeIndex only grows, so this order can never yield a negative.
        let r = readIndex.load(ordering: .acquiring)
        let w = writeIndex.load(ordering: .acquiring)
        return Swift.min(capacityFrames, Swift.max(0, w &- r))
    }

    @discardableResult
    public func writeInterleaved(_ ptr: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = capacityFrames - Swift.min(capacityFrames, Swift.max(0, w &- r))
        let toWrite = Swift.min(frameCount, free)
        guard toWrite > 0 else { return 0 }
        for i in 0..<toWrite {
            let idx = (w &+ i) & mask
            storage[idx * 2] = ptr[i * 2]
            storage[idx * 2 + 1] = ptr[i * 2 + 1]
        }
        writeIndex.store(w &+ toWrite, ordering: .releasing)
        return toWrite
    }

    @discardableResult
    public func readInterleaved(into ptr: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let r = readIndex.load(ordering: .acquiring)
        let w = writeIndex.load(ordering: .acquiring)
        let avail = Swift.min(capacityFrames, Swift.max(0, w &- r))
        var toRead = Swift.min(frameCount, avail)
        for i in 0..<toRead {
            let idx = (r &+ i) & mask
            ptr[i * 2] = storage[idx * 2]
            ptr[i * 2 + 1] = storage[idx * 2 + 1]
        }
        if toRead > 0 {
            let advanced = readIndex.compareExchange(
                expected: r, desired: r &+ toRead,
                successOrdering: .acquiringAndReleasing, failureOrdering: .acquiring
            ).exchanged
            // A concurrent clear() moved readIndex while we copied: the
            // producer may have reused those slots, so drop the copy.
            if !advanced { toRead = 0 }
        }
        if toRead < frameCount {
            for i in toRead..<frameCount {
                ptr[i * 2] = 0
                ptr[i * 2 + 1] = 0
            }
        }
        return toRead
    }

    @discardableResult
    public func discard(frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        while true {
            let r = readIndex.load(ordering: .acquiring)
            let w = writeIndex.load(ordering: .acquiring)
            let avail = Swift.min(capacityFrames, Swift.max(0, w &- r))
            let toDiscard = Swift.min(frames, avail)
            guard toDiscard > 0 else { return 0 }
            if readIndex.compareExchange(
                expected: r, desired: r &+ toDiscard,
                successOrdering: .acquiringAndReleasing, failureOrdering: .acquiring
            ).exchanged {
                return toDiscard
            }
            // Lost a race with clear(); readIndex moved forward, retry once
            // more against the new position (bounded: clear only advances).
        }
    }

    /// Drops every frame published so far by moving `readIndex` up to the
    /// current `writeIndex`. Never writes `writeIndex`, so it is safe while
    /// the producer is running (frames it publishes after this call are
    /// kept). Lock-free; callable from the consumer or a control thread.
    public func clear() {
        var r = readIndex.load(ordering: .acquiring)
        while true {
            let w = writeIndex.load(ordering: .acquiring)
            // readIndex only ever moves forward; never step it backwards.
            guard w &- r > 0 else { return }
            let result = readIndex.compareExchange(
                expected: r, desired: w,
                successOrdering: .acquiringAndReleasing, failureOrdering: .acquiring
            )
            if result.exchanged { return }
            r = result.original
        }
        // Storage contents are ignored once the read side catches up; no scrub.
    }
}
