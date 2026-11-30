#if os(Windows)
import XCTest
import Foundation
import CLyraWinAudio

// Per-process loopback capture (lyra_loopback_*): a LyraWinToneHelper child plays a quiet sine through
// WASAPI and the capture of its process (tree) must contain it. These play audio through the default
// endpoint for a few seconds (level 0.05) and skip when there is no render endpoint.

private func requireEndpoint() throws {
    guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
}

private func helperURL() throws -> URL {
    var candidates: [URL] = []
    let runner = URL(fileURLWithPath: CommandLine.arguments[0])
    candidates.append(runner.deletingLastPathComponent().appendingPathComponent("LyraWinToneHelper.exe"))
    candidates.append(Bundle(for: LoopbackTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("LyraWinToneHelper.exe"))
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

/// Collects up to `capacity` frames of interleaved stereo from the capture thread (single writer).
private final class Recorder: @unchecked Sendable {
    let capacity: Int
    let samples: UnsafeMutablePointer<Float>
    var frames = 0
    var onFirstCall: (() -> Void)?
    init(seconds: Double) {
        capacity = Int(seconds * 48_000)
        samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        samples.initialize(repeating: 0, count: capacity * 2)
    }
    deinit { samples.deallocate() }
    func left() -> [Float] { (0..<frames).map { samples[$0 * 2] } }
    func right() -> [Float] { (0..<frames).map { samples[$0 * 2 + 1] } }
}

private let captureCallback: lyra_capture_fn = { context, data, frames in
    let rec = Unmanaged<Recorder>.fromOpaque(context!).takeUnretainedValue()
    if let first = rec.onFirstCall { rec.onFirstCall = nil; first() }
    let n = min(Int(frames), rec.capacity - rec.frames)
    if n > 0 { (rec.samples + rec.frames * 2).update(from: data!, count: n * 2) }
    rec.frames += n
}

private func rms(_ x: ArraySlice<Float>) -> Double {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
}

/// Frequency estimated from positive-going zero crossings.
private func zeroCrossingHz(_ x: ArraySlice<Float>) -> Double {
    var crossings = 0
    var previous = x.first ?? 0
    for sample in x.dropFirst() {
        if previous <= 0 && sample > 0 { crossings += 1 }
        previous = sample
    }
    return Double(crossings) * 48_000 / Double(x.count)
}

private struct Stats { var frames: UInt64; var discontinuities: UInt64; var packets: UInt64; var maxPacket: UInt32; var silent: UInt64 }

private func capture(pid: UInt32, seconds: Double, settle: Double = 0) throws -> (Recorder, Stats) {
    let recorder = Recorder(seconds: seconds + 1)
    var hr: Int32 = 0
    guard let loopback = lyra_loopback_start(pid, 1, captureCallback, nil, Unmanaged.passUnretained(recorder).toOpaque(), &hr) else {
        throw NSError(domain: "loopback", code: Int(hr), userInfo: [NSLocalizedDescriptionKey: String(format: "start failed 0x%08X", UInt32(bitPattern: hr))])
    }
    Thread.sleep(forTimeInterval: seconds)
    let stats = Stats(frames: lyra_loopback_frames(loopback), discontinuities: lyra_loopback_discontinuities(loopback),
                      packets: lyra_loopback_packets(loopback), maxPacket: lyra_loopback_max_packet_frames(loopback),
                      silent: lyra_loopback_silent_packets(loopback))
    lyra_loopback_stop(loopback)
    return (recorder, stats)
}

final class LoopbackTests: XCTestCase {

    func testCapturesTheToneAChildProcessPlays() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "7", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.5)
        let (rec, stats) = try capture(pid: UInt32(child.processIdentifier), seconds: 2)
        print("loopback tone: frames=\(stats.frames) packets=\(stats.packets) maxPacket=\(stats.maxPacket) discontinuities=\(stats.discontinuities) silentPackets=\(stats.silent)")
        XCTAssertGreaterThan(stats.frames, 80_000, "about 2 s of 48 kHz audio")
        XCTAssertLessThan(stats.frames, 110_000)
        let left = rec.left()
        let body = left[24_000..<(min(left.count, 90_000))]   // skip the first half second
        let level = rms(body)
        let hz = zeroCrossingHz(body)
        print("loopback tone: rms=\(level) (expected 0.0354) zeroCrossingHz=\(hz) (expected 1000)")
        XCTAssertEqual(level, 0.05 / 2.0.squareRoot(), accuracy: 0.01, "a 0.05 sine has RMS 0.035")
        XCTAssertEqual(hz, 1000, accuracy: 20)
        // The two channels carry the same mono tone.
        let right = rec.right()
        XCTAssertEqual(rms(right[24_000..<90_000]), level, accuracy: 0.005)
    }

    func testCapturingAParentIncludesItsChildrenButNotUnrelatedAudio() throws {
        try requireEndpoint()
        let parent = try spawn(["--child", "660", "7", "0.05"])
        defer { parent.terminate(); parent.waitUntilExit() }
        Thread.sleep(forTimeInterval: 2.0)
        let (rec, stats) = try capture(pid: UInt32(parent.processIdentifier), seconds: 2)
        print("loopback tree: frames=\(stats.frames) discontinuities=\(stats.discontinuities)")
        let left = rec.left()
        XCTAssertGreaterThan(left.count, 80_000)
        let body = left[24_000..<min(left.count, 90_000)]
        XCTAssertEqual(rms(body), 0.05 / 2.0.squareRoot(), accuracy: 0.01)
        XCTAssertEqual(zeroCrossingHz(body), 660, accuracy: 15)
    }

    func testAProcessThatPlaysNothingCapturesSilence() throws {
        try requireEndpoint()
        let child = try spawn(["--silent", "1000", "5"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)
        let (rec, stats) = try capture(pid: UInt32(child.processIdentifier), seconds: 1.5)
        print("loopback silence: frames=\(stats.frames) packets=\(stats.packets) silentPackets=\(stats.silent)")
        XCTAssertLessThan(rms(rec.left()[...]), 1e-4)
        XCTAssertLessThan(rms(rec.right()[...]), 1e-4)
    }

    func testTheCapturesOfTwoDifferentProcessesDoNotMix() throws {
        try requireEndpoint()
        let a = try spawn(["500", "7", "0.05"])
        let b = try spawn(["1500", "7", "0.05"])
        defer { a.terminate(); b.terminate(); a.waitUntilExit(); b.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.5)
        let (rec, _) = try capture(pid: UInt32(b.processIdentifier), seconds: 1.5)
        let body = rec.left()[24_000..<min(rec.frames, 66_000)]
        XCTAssertEqual(zeroCrossingHz(body), 1500, accuracy: 30, "only process b's tone is captured")
        XCTAssertEqual(rms(body), 0.05 / 2.0.squareRoot(), accuracy: 0.01)
    }

    func testAnInvalidOrExitedPIDFailsCleanly() throws {
        try requireEndpoint()
        var hr: Int32 = 0
        XCTAssertNil(lyra_loopback_start(0, 1, captureCallback, nil, nil, &hr))
        XCTAssertNotEqual(hr, 0)

        let recorder = Recorder(seconds: 1)
        hr = 0
        XCTAssertNil(lyra_loopback_start(0x7FFF_FFF0, 1, captureCallback, nil, Unmanaged.passUnretained(recorder).toOpaque(), &hr))
        XCTAssertLessThan(hr, 0, "bogus PID: a failing HRESULT")
        print("loopback invalid pid hr=0x\(String(UInt32(bitPattern: hr), radix: 16))")

        let child = try spawn(["1000", "0.1"])
        child.waitUntilExit()
        hr = 0
        let pid = UInt32(child.processIdentifier)
        let dead = lyra_loopback_start(pid, 1, captureCallback, nil, Unmanaged.passUnretained(recorder).toOpaque(), &hr)
        if let dead { lyra_loopback_stop(dead) }
        XCTAssertNil(dead, "an exited process cannot be captured")
        XCTAssertLessThan(hr, 0)
        XCTAssertNil(lyra_loopback_start(pid, 1, nil, nil, nil, &hr))
    }

    func testStopFromInsideTheCaptureCallbackIsSafe() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "5", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)
        let recorder = Recorder(seconds: 2)
        let holder = LoopbackHolder()
        recorder.onFirstCall = { lyra_loopback_stop(holder.loopback) }   // frees the object on the capture thread
        var hr: Int32 = 0
        let loopback = lyra_loopback_start(UInt32(child.processIdentifier), 1, captureCallback, nil, Unmanaged.passUnretained(recorder).toOpaque(), &hr)
        XCTAssertNotNil(loopback)
        holder.loopback = loopback
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertLessThan(recorder.frames, 48_000, "no more packets after the callback asked to stop")
        // (The object frees itself on the capture thread; nothing more to do, and no use after free.)
    }

    /// Amplitude of the `hz` component (Goertzel), robust against other audio playing on the machine.
    private func amplitude(_ x: ArraySlice<Float>, hz: Double) -> Double {
        let w = 2 * Double.pi * hz / 48_000
        var s1 = 0.0, s2 = 0.0
        let coeff = 2 * cos(w)
        for v in x { let s = Double(v) + coeff * s1 - s2; s2 = s1; s1 = s }
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return 2 * power.squareRoot() / Double(x.count)
    }

    /// Where the helper's audio can be silenced, measured: the endpoint loopback is what the speakers play, the
    /// process capture is what Lyra's tap receives. Session mute silences both (the tap sits AFTER the session
    /// volume), endpoint mute leaves the tap untouched (it sits ahead of the endpoint volume), so
    /// neither can play the part of the Mac tap's `mutedWhenTapped` on its own. These assertions pin that down.
    func testWhereTheTargetCanBeSilencedRelativeToTheCapture() throws {
        try requireEndpoint()
        let child = try spawn(["--child", "1000", "16", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.5)

        let endpoint = Recorder(seconds: 16)
        var hr: Int32 = 0
        guard let e = lyra_endpoint_loopback_start(captureCallback, Unmanaged.passUnretained(endpoint).toOpaque(), &hr) else {
            throw XCTSkip(String(format: "endpoint loopback unavailable 0x%08X", UInt32(bitPattern: hr)))
        }
        defer { lyra_loopback_stop(e) }
        let process = Recorder(seconds: 16)
        guard let p = lyra_loopback_start(UInt32(child.processIdentifier), 1, captureCallback, nil, Unmanaged.passUnretained(process).toOpaque(), &hr) else {
            return XCTFail("process loopback failed 0x\(String(UInt32(bitPattern: hr), radix: 16))")
        }
        defer { lyra_loopback_stop(p) }
        XCTAssertEqual(lyra_loopback_muted_sessions(p), 0, "nothing is muted unless asked for")

        /// (speakers, tap) amplitude of the 1 kHz tone over the last ~1 s after a 0.5 s settle.
        func phase(_ seconds: Double) -> (Double, Double) {
            Thread.sleep(forTimeInterval: 0.5)
            let e0 = endpoint.frames, p0 = process.frames
            Thread.sleep(forTimeInterval: seconds)
            let n = (Int(seconds * 48_000) / 48) * 48
            let speakers = endpoint.frames >= e0 + n ? amplitude(endpoint.left()[e0..<(e0 + n)], hz: 1000) : 0 // a silent endpoint may deliver no packets
            let tap = process.frames >= p0 + n ? amplitude(process.left()[p0..<(p0 + n)], hz: 1000) : 0
            return (speakers, tap)
        }

        let baseline = phase(1.0)
        print("muting baseline:        speakers=\(baseline.0) tap=\(baseline.1)")
        XCTAssertGreaterThan(baseline.0, 0.005)
        XCTAssertEqual(baseline.1, 0.05, accuracy: 0.002)

        // 1. Session mute (what a per-process "mute target" would do): silences the speakers AND the tap.
        defer { lyra_loopback_set_mute_target(p, 0) }   // sessions are un-muted whatever happens below
        lyra_loopback_set_mute_target(p, 1)
        let sessionMuted = phase(1.0)
        let muted = lyra_loopback_muted_sessions(p)
        print("session muted:          speakers=\(sessionMuted.0) tap=\(sessionMuted.1) sessions=\(muted)")
        XCTAssertGreaterThan(muted, 0)
        XCTAssertLessThan(sessionMuted.0, 0.0005)
        XCTAssertLessThan(sessionMuted.1, 0.0005, "the loopback taps after the session volume")
        lyra_loopback_set_mute_target(p, 0)
        let restored = phase(1.0)
        print("session mute off:       speakers=\(restored.0) tap=\(restored.1)")
        XCTAssertEqual(restored.0, baseline.0, accuracy: 0.002)
        XCTAssertEqual(restored.1, 0.05, accuracy: 0.002)

        // 2. Endpoint mute: the speakers go silent (the capture side of WASAPI cannot show that), the tap keeps full level.
        // The restore is registered BEFORE the endpoint is muted (read the state first, with -1), so no failure or early
        // exit below can leave the user's default endpoint muted.
        let previous = lyra_endpoint_set_mute(-1)
        defer { _ = lyra_endpoint_set_mute(previous) }
        _ = lyra_endpoint_set_mute(1)
        let endpointMuted = phase(1.0)
        print("endpoint muted:         (loopback ahead of the mute) speakers=\(endpointMuted.0) tap=\(endpointMuted.1)")
        XCTAssertEqual(endpointMuted.0, baseline.0, accuracy: 0.002, "a device loopback sits ahead of the endpoint mute too, so it cannot show it")
        XCTAssertEqual(endpointMuted.1, 0.05, accuracy: 0.002, "the loopback taps ahead of the endpoint volume")
        _ = lyra_endpoint_set_mute(previous)
        // The endpoint's un-mute reaches the device loopback a little later on a loaded machine: measure again until it does.
        var back = phase(1.0)
        for _ in 0..<4 where abs(back.0 - baseline.0) > 0.002 { back = phase(1.0) }
        XCTAssertEqual(back.0, baseline.0, accuracy: 0.002)
    }

    func testStartStopCyclesDoNotLeakOrHang() throws {
        try requireEndpoint()
        let child = try spawn(["1000", "8", "0.05"])
        defer { child.terminate(); child.waitUntilExit() }
        Thread.sleep(forTimeInterval: 1.0)
        for _ in 0..<5 {
            let (rec, stats) = try capture(pid: UInt32(child.processIdentifier), seconds: 0.4)
            XCTAssertGreaterThan(stats.frames, 5_000)
            _ = rec
        }
    }
}

private final class LoopbackHolder: @unchecked Sendable {
    var loopback: OpaquePointer?
}
#endif
