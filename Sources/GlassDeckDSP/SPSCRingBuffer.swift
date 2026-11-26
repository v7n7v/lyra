import Foundation
import Synchronization

/// Lock-free single-producer single-consumer interleaved stereo Float ring buffer.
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
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        return w &- r
    }

    @discardableResult
    public func writeInterleaved(_ ptr: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = capacityFrames - (w &- r)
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
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let avail = w &- r
        let toRead = Swift.min(frameCount, Swift.max(0, avail))
        for i in 0..<toRead {
            let idx = (r &+ i) & mask
            ptr[i * 2] = storage[idx * 2]
            ptr[i * 2 + 1] = storage[idx * 2 + 1]
        }
        if toRead < frameCount {
            for i in toRead..<frameCount {
                ptr[i * 2] = 0
                ptr[i * 2 + 1] = 0
            }
        }
        if toRead > 0 { readIndex.store(r &+ toRead, ordering: .releasing) }
        return toRead
    }

    @discardableResult
    public func discard(frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let avail = Swift.max(0, w &- r)
        let toDiscard = Swift.min(frames, avail)
        if toDiscard > 0 {
            readIndex.store(r &+ toDiscard, ordering: .releasing)
        }
        return toDiscard
    }

    public func clear() {
        readIndex.store(0, ordering: .releasing)
        writeIndex.store(0, ordering: .releasing)
        // Storage contents are ignored once indices reset; no need to scrub on RT path.
    }
}
