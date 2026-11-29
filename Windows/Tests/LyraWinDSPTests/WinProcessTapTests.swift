#if os(Windows)
import XCTest
import Foundation
import CLyraWinAudio
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio

// ProcessTapCapture on Windows (WASAPI process loopback): a LyraWinToneHelper child plays a quiet sine and the
// deck's tap ring / DualDeckAudioEngine must receive it. Plays audio (level 0.05) through the default endpoint
// for a few seconds per test; skipped without a render endpoint.

private func requireEndpoint() throws {
    guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
}

private func helperURL() throws -> URL {
    var candidates: [URL] = []
    candidates.append(URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("LyraWinToneHelper.exe"))
    candidates.append(Bundle(for: ProcessTapTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("LyraWinToneHelper.exe"))
    for url in candidates where FileManager.default.fileExists(atPath: url.path) { return url }
    throw XCTSkip("LyraWinToneHelper.exe not found next to the test runner")
}

private func spawn(_ arguments: [String]) throws -> Process {
    let process = Process()
    process.executableURL = try helperURL()
    process.arguments = arguments
    try process.run()
    return process
}

private func rms(_ x: ArraySlice<Float>) -> Double {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
}

private func zeroCrossingHz(_ x: ArraySlice<Float>) -> Double {
    var crossings = 0
    var previous = x.first ?? 0
    for sample in x.dropFirst() {
        if previous <= 0 && sample > 0 { crossings += 1 }
        previous = sample
    }
    return Double(crossings) * 48_000 / Double(x.count)
}

final class ProcessTapTests: XCTestCase {

    /// Drains `ring` for `seconds` of wall time, returning the left channel.
    private func drain(_ ring: SPSCRingBuffer, seconds: Double) -> [Float] {
        var left: [Float] = []
        var buffer = [Float](repeating: 0, count: 4096 * 2)
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let n = ring.readInterleaved(into: &buffer, frameCount: 4096)
            for i in 0..<n { left.append(buffer[i * 2]) }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return left
    }

    func testTheRingReceivesTheChildsToneAndStopClearsIt() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "8", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)

        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        XCTAssertFalse(tap.isRunning)
        XCTAssertEqual(tap.tappedPIDs, [])

        let pid = child.processIdentifier
        try tap.startTapping(processObjectIDs: AudioDeviceManager.processObjectIDs(forPIDs: [pid]), pids: [pid])
        XCTAssertTrue(tap.isRunning)
        XCTAssertEqual(tap.tappedPIDs, [pid])
        XCTAssertEqual(tap.capturedRootPID, pid)

        let left = drain(ring, seconds: 2.0)
        let stats = tap.stats
        print("tap tone: frames=\(left.count) stats(frames=\(stats.frames) packets=\(stats.packets) maxPacket=\(stats.maxPacketFrames) discontinuities=\(stats.discontinuities))")
        XCTAssertGreaterThan(left.count, 80_000)
        let body = left[24_000..<min(left.count, 90_000)]
        let level = rms(body)
        let hz = zeroCrossingHz(body)
        print("tap tone: rms=\(level) zeroCrossingHz=\(hz)")
        XCTAssertEqual(level, 0.05 / 2.0.squareRoot(), accuracy: 0.01)
        XCTAssertEqual(hz, 1000, accuracy: 20)

        // Restarting on the same set replaces the capture; stop() clears the ring and the state.
        Thread.sleep(forTimeInterval: 0.3)
        tap.stop()
        XCTAssertFalse(tap.isRunning)
        XCTAssertEqual(tap.tappedPIDs, [])
        XCTAssertEqual(tap.capturedRootPID, 0)
        var scratch = [Float](repeating: 0, count: 8)
        XCTAssertEqual(ring.readInterleaved(into: &scratch, frameCount: 4), 0, "stop() clears the ring")
        XCTAssertGreaterThan(tap.stats.frames, 80_000, "stats survive stop()")
        tap.stop() // idempotent
    }

    func testTappingTheParentAndItsChildInOneSetCapturesTheTreeOnce() throws {
        try requireEndpoint()
        let parent = try spawn(["--child", "660", "8", "0.05"])
        defer { parent.terminate(); parent.waitUntilExit() }
        // Wait for the grandchild to appear.
        var tree: [Int32] = []
        for _ in 0..<40 {
            tree = ProcessTree.descendantPIDs(of: parent.processIdentifier)
            if tree.count >= 2 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertGreaterThanOrEqual(tree.count, 2, "the helper spawned its tone-playing child")
        XCTAssertEqual(tree.first, parent.processIdentifier)
        Thread.sleep(forTimeInterval: 1.0)

        // The root rule: parent + child + a duplicate + a dead PID reduce to the parent alone.
        let withNoise = tree + [tree[0], 0x7FFF_FFF0]
        XCTAssertEqual(ProcessTapCapture.roots(of: withNoise), [parent.processIdentifier])
        XCTAssertEqual(ProcessTapCapture.roots(of: tree.reversed()), [parent.processIdentifier], "order does not matter for a tree")

        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .b, ringBuffer: ring)
        try tap.startTapping(processObjectIDs: AudioDeviceManager.processObjectIDs(forPIDs: tree), pids: tree)
        XCTAssertEqual(tap.capturedRootPID, parent.processIdentifier)
        XCTAssertEqual(tap.tappedPIDs, tree)
        let left = drain(ring, seconds: 2.0)
        tap.stop()
        let body = left[24_000..<min(left.count, 90_000)]
        XCTAssertEqual(zeroCrossingHz(body), 660, accuracy: 15)
        XCTAssertEqual(rms(body), 0.05 / 2.0.squareRoot(), accuracy: 0.01, "one copy, not the descendants added twice")
    }

    func testRootsKeepsUnrelatedProcessesAsSeparateRoots() throws {
        let a = try spawn(["1000", "3", "0.05"])
        let b = try spawn(["1000", "3", "0.05"])
        defer { a.terminate(); b.terminate(); a.waitUntilExit(); b.waitUntilExit() }
        let pids = [a.processIdentifier, b.processIdentifier]
        XCTAssertEqual(ProcessTapCapture.roots(of: pids), pids)
        XCTAssertEqual(ProcessTapCapture.roots(of: []), [])
    }

    func testAProcessThatPlaysNothingFillsTheRingWithSilence() throws {
        try requireEndpoint()
        let child = try spawn(["--silent", "1000", "6"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        let pid = child.processIdentifier
        try tap.startTapping(processObjectIDs: [AudioObjectID(pid)], pids: [pid])
        let left = drain(ring, seconds: 1.5)
        tap.stop()
        print("tap silence: frames=\(left.count) rms=\(rms(left[...]))")
        XCTAssertLessThan(rms(left[...]), 1e-4)
    }

    func testStartingWithNothingOrADeadProcessThrowsAndLeavesTheTapStopped() throws {
        let ring = SPSCRingBuffer(capacityFrames: 4096)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        XCTAssertThrowsError(try tap.startTapping(processObjectIDs: [], pids: []))
        XCTAssertFalse(tap.isRunning)

        XCTAssertThrowsError(try tap.startTapping(processObjectIDs: [0x7FFF_FFF0], pids: [0x7FFF_FFF0]))
        XCTAssertFalse(tap.isRunning)
        XCTAssertEqual(tap.tappedPIDs, [])

        let child = try spawn(["1000", "0.1"])
        child.waitUntilExit()
        let pid = child.processIdentifier
        XCTAssertThrowsError(try tap.startTapping(processObjectIDs: [AudioObjectID(pid)], pids: [pid]))
        XCTAssertFalse(tap.isRunning)
        XCTAssertFalse(AudioDeviceManager.isProcessObjectAlive(AudioObjectID(pid)))
        XCTAssertFalse(AudioDeviceManager.isProcessObjectAlive(kAudioObjectUnknown))
        XCTAssertTrue(AudioDeviceManager.isProcessObjectAlive(AudioObjectID(ProcessInfo.processInfo.processIdentifier)))
    }

    func testFailedRestartStopsThePreviousCapture() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "6", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 0.8)
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        let pid = child.processIdentifier
        try tap.startTapping(processObjectIDs: [AudioObjectID(pid)], pids: [pid])
        XCTAssertTrue(tap.isRunning)
        XCTAssertThrowsError(try tap.startTapping(processObjectIDs: [0x7FFF_FFF0], pids: [0x7FFF_FFF0]))
        XCTAssertFalse(tap.isRunning, "like the Mac: startTapping stops the old tap first")
        XCTAssertEqual(tap.tappedPIDs, [])
    }

    // MARK: - Through the engine

    func testEngineAttachProcessTapDeliversTheChildsAudioToDeckA() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "9", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)

        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        XCTAssertFalse(engine.isTapActive(for: .a))
        XCTAssertTrue(engine.attachProcessTap(deck: .a, rootPID: child.processIdentifier))
        XCTAssertTrue(engine.isTapActive(for: .a))
        // The root first, then whatever it spawned (a console host may sit under the child).
        XCTAssertEqual(engine.tappedPIDs(for: .a).first, child.processIdentifier)
        XCTAssertTrue(engine.tappedObjectIDs(for: .a).contains(AudioObjectID(child.processIdentifier)))
        XCTAssertTrue(engine.attachProcessTap(deck: .a, rootPID: child.processIdentifier), "same set: no-op")
        XCTAssertFalse(engine.isTapActive(for: .b))

        // Pull the master in real time (10 ms callbacks) for 2.5 s, as the output stream would.
        var left: [Float] = []
        var right: [Float] = []
        let end = Date().addingTimeInterval(2.5)
        while Date() < end {
            let block = engine.renderOfflineForTesting(frames: 480, callbackFrames: 480)
            left += block.left
            right += block.right
            Thread.sleep(forTimeInterval: 0.01)
        }
        let body = left[48_000..<left.count]
        let level = rms(body)
        let hz = zeroCrossingHz(body)
        print("engine deck A tap: master rms=\(level) zeroCrossingHz=\(hz) frames=\(left.count)")
        XCTAssertGreaterThan(level, 0.005, "the child's tone reaches the master through deck A")
        XCTAssertEqual(hz, 1000, accuracy: 25, "drift-compensated reader resamples by less than 0.5 %")
        XCTAssertGreaterThan(rms(right[48_000..<right.count]), 0.005)

        engine.detachProcessTap(deck: .a)
        XCTAssertFalse(engine.isTapActive(for: .a))
        XCTAssertEqual(engine.tappedPIDs(for: .a), [])
    }

    func testEngineAttachToADeadRootReturnsFalse() throws {
        let child = try spawn(["1000", "0.1"])
        child.waitUntilExit()
        let engine = DualDeckAudioEngine()
        XCTAssertFalse(engine.attachProcessTap(deck: .b, rootPID: child.processIdentifier))
        XCTAssertFalse(engine.isTapActive(for: .b))
    }
}
#endif
