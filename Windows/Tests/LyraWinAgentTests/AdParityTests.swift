import Foundation
import LyraCore
import XCTest

/// YouTube ad handling in the helper (parity with the Mac helper's ad fix), against a fake `#movie_player` page
/// served at `https://lyra-test.test/` (see `AgentTestPage`): one media element that swaps between a "song" and a
/// shorter "ad" source while `#movie_player` carries `ad-showing`, and which resets its own rate on every source
/// change like YouTube does. The page publishes what its element really has (rate, preservesPitch, ad class) in
/// `document.title`, which the YouTube poll reports as the title. Touches no account; needs the WebView2 runtime.
final class AdParityTests: XCTestCase {
    private struct Sample {
        let time: Double, duration: Double, rate: Double
        let page: [String: String]
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AgentEvent] = []
        func add(_ event: AgentEvent) { lock.lock(); items.append(event); lock.unlock() }
        func clear() { lock.lock(); items = []; lock.unlock() }
        var ready: Bool { lock.lock(); defer { lock.unlock() }; return items.contains { if case .ready = $0 { return true } else { return false } } }
        fileprivate var samples: [Sample] {
            lock.lock(); defer { lock.unlock() }
            return items.compactMap {
                guard case .playbackState(_, _, let time, let duration, let rate, let title, _, _, _, _) = $0 else { return nil }
                var page: [String: String] = [:]
                for part in title.split(separator: ";") {
                    let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                    if pair.count == 2 { page[pair[0]] = pair[1] }
                }
                return page.isEmpty ? nil : Sample(time: time, duration: duration, rate: rate, page: page)
            }
        }
    }

    private var server: DeckIPCServer?
    private let events = Events()
    private var child: Process?
    private var scratch: URL!
    private var pageDir: URL!

    override func setUpWithError() throws {
        events.clear()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-agent-test-ad-\(UUID().uuidString)")
        pageDir = scratch.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: pageDir, withIntermediateDirectories: true)
        try Self.adHTML.write(to: pageDir.appendingPathComponent("ad.html"), atomically: true, encoding: .utf8)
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

    private func launchHelper(query: String) throws {
        let process = Process()
        process.executableURL = try agentURL()
        process.arguments = ["--deck", "A", "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
        var environment = ProcessInfo.processInfo.environment
        environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.appendingPathComponent("profile").path
        environment["LYRA_AGENT_TEST_PAGE_DIR"] = pageDir.path
        environment["LYRA_AGENT_TEST_PAGE"] = "ad.html?" + query
        environment["LYRA_AGENT_NO_TAP"] = "1"
        process.environment = environment
        try process.run()
        child = process
        server?.expectPeer(pid: process.processIdentifier)
        XCTAssertTrue(wait(timeout: 40) { events.ready }, "helper never sent ready")
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    private func adSamples() -> [Sample] { events.samples.filter { $0.page["ad"] == "1" } }

    // MARK: Mid-song ad

    func testAdFreezesSongTimeAndDurationAndLeavesTheRateAlone() throws {
        try launchHelper(query: "mode=mid")
        // The app wants 1.25x without key lock; the page starts its ad 2.5 s after the helper has hooked the element.
        XCTAssertTrue(wait(timeout: 40) { events.samples.contains { $0.page["src"] == "song" } })
        server?.send(.setKeyLock(false))
        server?.send(.setPlaybackRate(1.25))
        XCTAssertTrue(wait(timeout: 30) { adSamples().count >= 5 }, "the page's ad never showed (\(events.samples.count) samples)")
        XCTAssertTrue(wait(timeout: 30) { events.samples.last?.page["ad"] == "0" && events.samples.last?.page["src"] == "song" },
                      "the ad never ended")

        let ad = adSamples()
        let songTime = try XCTUnwrap(Double(try XCTUnwrap(ad.first?.page["st"])))
        print("ad: \(ad.count) samples, song time at ad start \(songTime), reported times \(Set(ad.map { $0.time })), durations \(Set(ad.map { $0.duration })), reported rates \(Set(ad.map { $0.rate })), element rates \(Set(ad.compactMap { $0.page["r"] }))")
        XCTAssertGreaterThan(songTime, 1.0, "the song had played before the ad")
        for sample in ad {
            XCTAssertEqual(sample.time, songTime, accuracy: 0.6, "the song's last time is reported during the ad, not the ad's")
            XCTAssertEqual(sample.duration, 40, accuracy: 0.01, "the song's duration, never the ad's (6 s)")
            XCTAssertEqual(sample.rate, 1.25, accuracy: 1e-6, "the wanted rate is reported during the ad")
            XCTAssertEqual(Double(sample.page["r"] ?? "") ?? 0, 1.0, accuracy: 1e-6, "Lyra's rate is not forced on the ad element")
        }
        XCTAssertEqual(Set(ad.map { $0.time }).count, 1, "frozen: one reported time for the whole ad")

        // The song is back: the wanted rate and key lock are on the element again.
        XCTAssertTrue(wait(timeout: 10) {
            guard let last = events.samples.last else { return false }
            return last.page["ad"] == "0" && last.page["src"] == "song"
                && Double(last.page["r"] ?? "") == 1.25 && last.page["p"] == "false"
        }, "rate / key lock not restored after the ad (last \(String(describing: events.samples.last?.page)))")
        let after = try XCTUnwrap(events.samples.last)
        XCTAssertEqual(after.duration, 40, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(after.time, songTime - 0.5, "the song resumed where it stopped")
    }

    // MARK: Pre-roll: no song known yet

    func testPrerollReportsZeroTimeAndDurationNeverTheAds() throws {
        try launchHelper(query: "mode=preroll")
        XCTAssertTrue(wait(timeout: 30) { adSamples().count >= 5 }, "pre-roll never showed")
        XCTAssertTrue(wait(timeout: 30) { events.samples.last?.page["src"] == "song" }, "the song never started")
        for sample in adSamples() {
            XCTAssertEqual(sample.time, 0, "no song time is known yet")
            XCTAssertEqual(sample.duration, 0, "no song duration is known yet: 0, never the ad's 6 s")
        }
        XCTAssertTrue(wait(timeout: 10) { (events.samples.last?.duration ?? 0) == 40 }, "the song's duration is reported once it plays")
    }

    // MARK: Test page

    static let adHTML = """
    <!doctype html><meta charset="utf-8"><title>ad</title>
    <div id="movie_player"><video id="el" muted></video></div>
    <script>
    const q = new URLSearchParams(location.search);
    function wav(seconds, freq) {
      const rate = 8000, n = rate * seconds, b = new ArrayBuffer(44 + n * 2), v = new DataView(b);
      const s = (o, t) => { for (let i = 0; i < t.length; i++) v.setUint8(o + i, t.charCodeAt(i)); };
      s(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); s(8, 'WAVEfmt '); v.setUint32(16, 16, true);
      v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true);
      v.setUint16(32, 2, true); v.setUint16(34, 16, true); s(36, 'data'); v.setUint32(40, n * 2, true);
      for (let i = 0; i < n; i++) v.setInt16(44 + i * 2, Math.round(Math.sin(2 * Math.PI * freq * i / rate) * 0.1 * 32767), true);
      return URL.createObjectURL(new Blob([b], { type: 'audio/wav' }));
    }
    const song = wav(40, 440), ad = wav(6, 880);
    const mp = document.getElementById('movie_player'), el = document.getElementById('el');
    let phase = 'song', st = 0, tick = 0;
    // `n` changes on every publish so that the helper reports every poll (it de-duplicates identical states).
    function pub() {
      document.title = 'r=' + el.playbackRate + ';p=' + el.preservesPitch + ';ad=' + (mp.classList.contains('ad-showing') ? 1 : 0)
        + ';st=' + st.toFixed(2) + ';src=' + phase + ';n=' + (tick++);
    }
    ['ratechange', 'playing', 'loadedmetadata'].forEach(n => el.addEventListener(n, pub));
    setInterval(pub, 40);
    // What YouTube does: the ad is the same element with another source (the load resets the rate), the player
    // carries ad-showing, and the song is loaded again at its old time afterwards.
    function startAd() {
      st = el.currentTime || 0;
      phase = 'ad'; mp.classList.add('ad-showing');
      el.src = ad; el.preservesPitch = true; el.play(); pub();
      setTimeout(endAd, 3000);
    }
    function endAd() {
      mp.classList.remove('ad-showing'); phase = 'song';
      el.src = song; el.preservesPitch = true;
      el.addEventListener('loadedmetadata', () => { el.currentTime = st; el.play(); pub(); }, { once: true });
      pub();
    }
    if (q.get('mode') === 'preroll') {
      phase = 'ad'; mp.classList.add('ad-showing'); el.src = ad; el.play(); pub();
      setTimeout(endAd, 3000);
    } else {
      el.src = song; el.play(); pub();
      // The helper's setPlaybackRate hooks the element and sets window.__lyraRate: the ad starts 2.5 s later.
      const wait = setInterval(() => { if (window.__lyraRate) { clearInterval(wait); setTimeout(startAd, 2500); } }, 50);
    }
    </script>
    """
}
