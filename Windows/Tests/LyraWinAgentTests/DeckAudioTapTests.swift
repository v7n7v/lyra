import Foundation
import LyraCore
import LyraWinAudio
import XCTest

/// In-page capture end to end: a real `LyraAgentA.exe` (WebView2) opens a local page (served at
/// `https://lyra-test.test/` through a virtual host mapping, see `AgentTestPage`) with an `<audio>` element
/// playing a generated 1 kHz WAV tone, and the app-side reader / `ProcessTapCapture` / `DualDeckAudioEngine`
/// receive it. Uses deck A's socket and the default render endpoint (the tone must NOT reach it); needs the
/// WebView2 runtime and a quiet default endpoint. Touches no account.
final class DeckAudioTapTests: XCTestCase {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AgentEvent] = []
        func add(_ event: AgentEvent) { lock.lock(); items.append(event); lock.unlock() }
        func clear() { lock.lock(); items = []; lock.unlock() }
        var all: [AgentEvent] { lock.lock(); defer { lock.unlock() }; return items }
        var ready: Bool { all.contains { if case .ready = $0 { return true } else { return false } } }
        var errors: [String] { all.compactMap { if case .error(_, let m) = $0 { return m } else { return nil } } }
        var playing: Bool {
            for case .playbackState(_, let isPlaying, _, _, _, _, _, _, _, _) in all.reversed() { return isPlaying }
            return false
        }
        var lastRate: Double? {
            for case .playbackState(_, _, _, _, let rate, _, _, _, _, _) in all.reversed() { return rate }
            return nil
        }
    }

    private var server: DeckIPCServer?
    private let events = Events()
    private var child: Process?
    private var scratch: URL!
    private var pageDir: URL!

    override func setUpWithError() throws {
        events.clear()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-tap-test-\(UUID().uuidString)")
        pageDir = scratch.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: pageDir, withIntermediateDirectories: true)
        try Self.toneHTML.write(to: pageDir.appendingPathComponent("tone.html"), atomically: true, encoding: .utf8)
        let events = self.events
        let server = DeckIPCServer(socketPath: DeckID.a.socketPath, onEvent: { events.add($0) }, onDisconnect: { _ in })
        try server.start()
        self.server = server
    }

    override func tearDown() {
        server?.send(.shutdown)
        if let child, child.isRunning {
            Thread.sleep(forTimeInterval: 1)
            if child.isRunning { child.terminate() }
        }
        server?.stop()
        child = nil
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Helpers

    private func agentURL() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["LYRA_AGENT_EXE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { directory.deleteLastPathComponent() }
        let build = directory.appendingPathComponent(".build")
        for triple in (try? FileManager.default.contentsOfDirectory(atPath: build.path)) ?? [] {
            for configuration in ["debug", "release"] {
                let candidate = build.appendingPathComponent(triple).appendingPathComponent(configuration).appendingPathComponent("LyraAgentA.exe")
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        throw XCTSkip("LyraAgentA.exe not found; build the Windows package first or set LYRA_AGENT_EXE")
    }

    /// Launches the helper on the tone page; this test process is the "app" (its PID names the ring).
    @discardableResult
    private func launchHelper(query: String = "", environment extra: [String: String] = [:]) throws -> Process {
        let process = Process()
        process.executableURL = try agentURL()
        process.arguments = ["--deck", "A", "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
        var environment = ProcessInfo.processInfo.environment
        environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.appendingPathComponent("profile").path
        environment["LYRA_AGENT_TEST_PAGE_DIR"] = pageDir.path
        environment["LYRA_AGENT_TEST_PAGE"] = "tone.html" + (query.isEmpty ? "" : "?" + query)
        for (key, value) in extra { environment[key] = value }
        process.environment = environment
        try process.run()
        child = process
        server?.expectPeer(pid: process.processIdentifier)
        XCTAssertTrue(wait(timeout: 40) { events.ready }, "helper never sent ready")
        return process
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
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

    /// Reads the ring for `seconds` of wall time, returning the left channel.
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

    /// Opens the stream reader, waits until the page's tap is live, and measures `seconds` of tone.
    private func measureTone(query: String, seconds: Double = 3) throws -> (rms: Double, hz: Double, status: DeckAudioStreamStatus?) {
        try launchHelper(query: query)
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = try XCTUnwrap(DeckAudioStreamReader(deck: .a, ring: ring))
        defer { reader.stop() }
        XCTAssertTrue(wait(timeout: 40) { reader.status?.mode == 1 && (reader.status?.millisecondsSinceAdvance ?? .max) < 250 },
                      "the in-page stream never went live (status \(String(describing: reader.status)), errors \(events.errors))")
        reader.setEnabled(true)
        _ = drain(ring, seconds: 1.0)   // settle
        let left = drain(ring, seconds: seconds)
        let body = left[min(left.count, 4_800)...]
        return (rms(body), zeroCrossingHz(body), reader.status)
    }

    // MARK: (a) the tone arrives in the ring and is absent from the speakers

    func testToneArrivesThroughTheSharedRingAndNotAtTheSpeakers() throws {
        guard let probe = EndpointLoopbackProbe() else { throw XCTSkip("no render endpoint") }
        defer { probe.stop() }
        try launchHelper()
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = try XCTUnwrap(DeckAudioStreamReader(deck: .a, ring: ring))
        defer { reader.stop() }
        XCTAssertTrue(wait(timeout: 40) { reader.status?.mode == 1 && (reader.status?.millisecondsSinceAdvance ?? .max) < 250 },
                      "the in-page stream never went live (status \(String(describing: reader.status)), errors \(events.errors))")
        reader.setEnabled(true)
        _ = drain(ring, seconds: 1.0)
        probe.reset()
        let left = drain(ring, seconds: 4.0)
        let speakers = probe.level
        let body = left[min(left.count, 4_800)...]
        let level = rms(body), hz = zeroCrossingHz(body)
        let status = try XCTUnwrap(reader.status)
        print("in-page tone: frames=\(left.count) rms=\(level) (expect 0.354) hz=\(hz) speakers(peak=\(speakers.peak) rms=\(speakers.rms)) status(mode=\(status.mode) sources=\(status.tapSources) sourceRate=\(status.sourceRate) overruns=\(status.overruns))")
        XCTAssertGreaterThan(left.count, 150_000, "about 4 s of audio")
        XCTAssertEqual(level, 0.5 / 2.0.squareRoot(), accuracy: 0.03, "full level")
        XCTAssertEqual(hz, 1000, accuracy: 10)
        XCTAssertLessThan(speakers.peak, 0.002, "the tone must not reach the default endpoint")
        XCTAssertEqual(status.overruns, 0)
        XCTAssertTrue(status.helperReportsPlaying)
    }

    func testWithoutTheTapTheSameTonePlaysAtTheSpeakers() throws {
        // The control for the test above: the probe does hear a directly playing element.
        guard let probe = EndpointLoopbackProbe() else { throw XCTSkip("no render endpoint") }
        defer { probe.stop() }
        try launchHelper(environment: ["LYRA_AGENT_NO_TAP": "1"])
        XCTAssertTrue(wait(timeout: 30) { events.playing })
        probe.reset()
        Thread.sleep(forTimeInterval: 1.2)
        let speakers = probe.level
        print("control (no tap): speakers peak=\(speakers.peak) rms=\(speakers.rms)")
        XCTAssertGreaterThan(speakers.peak, 0.1)
    }

    func testLoopbackCapturesAnUntappedHelper() throws {
        // The fallback path's premise: process loopback of the helper tree hears a directly playing element.
        try launchHelper(query: "amp=0.2", environment: ["LYRA_AGENT_NO_TAP": "1"])
        let pid = try XCTUnwrap(child?.processIdentifier)
        XCTAssertTrue(wait(timeout: 30) { events.playing })
        Thread.sleep(forTimeInterval: 1.0)
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        let tree = ProcessTree.descendantPIDs(of: pid)
        try tap.startTapping(processObjectIDs: tree.map { AudioObjectID($0) }, pids: tree)
        defer { tap.stop() }
        // The capture may first sit on the helper's own root (silent) and moves to the audio-owning descendant.
        _ = drain(ring, seconds: 3.5)
        let left = drain(ring, seconds: 1.5)
        print("untapped helper loopback: source=\(tap.activeSource) rms=\(rms(left[...])) hz=\(zeroCrossingHz(left[...])) stats=\(tap.stats)")
        XCTAssertEqual(rms(left[...]), 0.2 / 2.0.squareRoot(), accuracy: 0.02)
    }

    // MARK: (b) element volume, playbackRate, preservesPitch apply upstream of the tap

    func testElementVolumeHalvesTheCapturedLevel() throws {
        let full = try measureTone(query: "vol=1")
        server?.send(.shutdown); _ = wait(timeout: 10) { !(self.child?.isRunning ?? false) }
        events.clear()
        let half = try measureTone(query: "vol=0.5")
        print("volume: full rms=\(full.rms) half rms=\(half.rms) ratio=\(half.rms / full.rms)")
        XCTAssertEqual(half.rms / full.rms, 0.5, accuracy: 0.05)
    }

    func testPlaybackRateShiftsFrequencyOnlyWithoutPitchPreservation() throws {
        let shifted = try measureTone(query: "rate=1.05&pitch=0")
        server?.send(.shutdown); _ = wait(timeout: 10) { !(self.child?.isRunning ?? false) }
        events.clear()
        let kept = try measureTone(query: "rate=1.05&pitch=1")
        print("rate 1.05: preservesPitch=false -> \(shifted.hz) Hz, true -> \(kept.hz) Hz")
        XCTAssertEqual(shifted.hz, 1050, accuracy: 20, "5 % up with preservesPitch off")
        XCTAssertEqual(kept.hz, 1000, accuracy: 20, "pitch kept with preservesPitch on")
    }

    // MARK: (c) stale stream falls back to loopback and back again

    func testStaleStreamFallsBackToLoopbackAndComesBack() throws {
        try launchHelper(query: "freezeAt=9000&freezeMs=3000")
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        let pid = try XCTUnwrap(child?.processIdentifier)
        // Start tapping once the stream is live: the helper's tree goes in, the in-page stream wins.
        let probeReader = try XCTUnwrap(DeckAudioStreamReader(deck: .a, ring: SPSCRingBuffer(capacityFrames: 4096)))
        XCTAssertTrue(wait(timeout: 40) { probeReader.status?.mode == 1 })
        probeReader.stop()
        let tree = ProcessTree.descendantPIDs(of: pid)
        try tap.startTapping(processObjectIDs: tree.map { AudioObjectID($0) }, pids: tree)
        defer { tap.stop() }

        var timeline: [(Double, ProcessTapCapture.Source)] = []
        let start = Date()
        var last: ProcessTapCapture.Source?
        var phase = 0   // 0: wait for in-page, 1: wait for the fallback, 2: wait for the return
        var tFirstInPage = 0.0, tFallback = 0.0, tBack = 0.0
        while Date().timeIntervalSince(start) < 30 && phase < 3 {
            let source = tap.activeSource
            let t = Date().timeIntervalSince(start)
            if source != last { timeline.append((t, source)); last = source }
            if phase == 0, source == .inPage { phase = 1; tFirstInPage = t }
            else if phase == 1, source == .loopback { phase = 2; tFallback = t }
            else if phase == 2, source == .inPage { phase = 3; tBack = t }
            Thread.sleep(forTimeInterval: 0.01)
        }
        print("source timeline: \(timeline.map { String(format: "%.2fs %@", $0.0, $0.1.rawValue) })  switches=\(tap.sourceSwitches) first in-page at \(tFirstInPage) s, fallback at \(tFallback) s, back at \(tBack) s")
        XCTAssertGreaterThanOrEqual(phase, 1, "the in-page stream is adopted")
        XCTAssertGreaterThanOrEqual(phase, 2, "frozen page: fell back to loopback")
        XCTAssertEqual(phase, 3, "the stream resumed: back to in-page")
    }

    // MARK: (d) through the engine

    func testEngineAttachProcessTapDeliversTheTonePlayedInThePageToDeckA() throws {
        // The whole chain: page tone -> in-page capture -> shared ring -> ProcessTapCapture -> DualDeckAudioEngine
        // deck A -> master -> the default endpoint, where an independent WASAPI loopback listens. The page itself
        // is silent, so the tone reaches the speakers only through the engine. Quiet (amp 0.15).
        guard let probe = EndpointLoopbackProbe() else { throw XCTSkip("no render endpoint") }
        defer { probe.stop() }
        try launchHelper(query: "amp=0.15")
        let pid = try XCTUnwrap(child?.processIdentifier)
        XCTAssertTrue(wait(timeout: 40) { events.playing })
        Thread.sleep(forTimeInterval: 1.5)
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        XCTAssertTrue(engine.attachProcessTap(deck: .a, rootPID: pid))
        XCTAssertTrue(engine.isTapActive(for: .a))
        probe.reset()
        let before = probe.level
        XCTAssertLessThan(before.peak, 0.001)
        try engine.start()
        defer { engine.stop(); engine.detachProcessTap(deck: .a) }
        Thread.sleep(forTimeInterval: 1.5)
        // On a loaded machine the page-to-deck path can take a few seconds to settle: measure 3 s windows until the tone is heard.
        var heard = (peak: Float(0), rms: 0.0, hz: 0.0)
        for _ in 0..<4 {
            probe.reset()
            Thread.sleep(forTimeInterval: 3.0)
            let level = probe.level
            heard = (level.peak, level.rms, level.hz)
            if heard.rms > 0.02 && abs(heard.hz - 1000) <= 25 { break }
        }
        print("engine deck A (helper \(pid)): endpoint peak=\(heard.peak) rms=\(heard.rms) hz=\(heard.hz) frames(deck A)=\(engine.liveFrameCounter(for: .a)) tap stats=\(engine.tapStreamStats(for: .a))")
        XCTAssertGreaterThan(heard.rms, 0.02, "the page's tone reaches the master through deck A")
        XCTAssertEqual(heard.hz, 1000, accuracy: 25)
        XCTAssertGreaterThan(engine.liveFrameCounter(for: .a), 0)
    }

    // MARK: DRM: the element is left alone and nothing is captured (it plays outside the mixer)

    func testProtectedMediaIsNotTappedAndIsNotCapturedByLoopback() throws {
        let probe = EndpointLoopbackProbe()
        defer { probe?.stop() }
        try launchHelper(query: "drm=1")
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = try XCTUnwrap(DeckAudioStreamReader(deck: .a, ring: SPSCRingBuffer(capacityFrames: 4096)))
        defer { reader.stop() }
        XCTAssertTrue(wait(timeout: 40) { reader.status?.mode == 2 },
                      "the page should report DRM (status \(String(describing: reader.status)), errors \(events.errors))")
        let pid = try XCTUnwrap(child?.processIdentifier)
        let tap = ProcessTapCapture(deck: .a, ringBuffer: ring)
        let tree = ProcessTree.descendantPIDs(of: pid)
        try tap.startTapping(processObjectIDs: tree.map { AudioObjectID($0) }, pids: tree)
        defer { tap.stop() }
        // The tap's supervisor notices the page's DRM mode on its own schedule; under a loaded test run that can
        // take longer than a second, so wait for the state instead of sleeping a fixed time.
        XCTAssertTrue(wait(timeout: 15) { DirectAudioDecks.isDirect(.a) && tap.isRunning },
                      "the supervisor should mark the deck direct (source \(tap.activeSource), running \(tap.isRunning))")
        _ = drain(ring, seconds: 0.5)
        probe?.reset()
        let left = drain(ring, seconds: 2.5)
        print("drm: source=\(tap.activeSource) ring rms=\(rms(left[...])) stats=\(tap.stats) direct=\(DirectAudioDecks.isDirect(.a)) playing=\(events.playing) errors=\(events.errors)")
        // The player plays directly; a loopback copy through the mixer would make it audible twice.
        XCTAssertEqual(tap.activeSource, .none, "no loopback capture of a protected player")
        XCTAssertEqual(tap.stats.frames, 0)
        XCTAssertEqual(rms(left[...]), 0, accuracy: 1e-6, "nothing reaches the deck's ring")
        XCTAssertTrue(DirectAudioDecks.isDirect(.a), "the deck is reported as playing outside the mixer")
        XCTAssertTrue(tap.isRunning, "not a failure: the tap is up, it just has nothing to carry")
        XCTAssertFalse(events.errors.contains(where: { $0.hasPrefix("stream:direct-audio") }), "no second-endpoint route is attempted")
    }

    // MARK: Test page

    static let toneHTML = """
    <!doctype html><meta charset="utf-8"><title>tone</title>
    <audio id="el" loop></audio>
    <script>
    const q = new URLSearchParams(location.search);
    function wav() {
      const rate = 48000, n = rate * 2, b = new ArrayBuffer(44 + n * 2), v = new DataView(b);
      const s = (o, t) => { for (let i = 0; i < t.length; i++) v.setUint8(o + i, t.charCodeAt(i)); };
      s(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); s(8, 'WAVEfmt '); v.setUint32(16, 16, true);
      v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true);
      v.setUint16(32, 2, true); v.setUint16(34, 16, true); s(36, 'data'); v.setUint32(40, n * 2, true);
      const freq = +(q.get('freq') || 1000), amp = +(q.get('amp') || 0.5);
      for (let i = 0; i < n; i++) v.setInt16(44 + i * 2, Math.round(Math.sin(2 * Math.PI * freq * i / rate) * amp * 32767), true);
      return b;
    }
    (async () => {
      const el = document.getElementById('el');
      el.src = URL.createObjectURL(new Blob([wav()], { type: 'audio/wav' }));
      el.volume = +(q.get('vol') || 1);
      el.preservesPitch = q.get('pitch') !== '0';
      el.playbackRate = +(q.get('rate') || 1);
      if (q.get('drm')) {
        const access = await navigator.requestMediaKeySystemAccess('org.w3.clearkey',
          [{ initDataTypes: ['keyids', 'webm'], audioCapabilities: [{ contentType: 'audio/webm; codecs="opus"' }] }]);
        await el.setMediaKeys(await access.createMediaKeys());
      }
      el.play();
      if (q.get('freezeAt')) setTimeout(() => { const t = performance.now(); while (performance.now() - t < +q.get('freezeMs')); }, +q.get('freezeAt'));
    })();
    </script>
    """
}
