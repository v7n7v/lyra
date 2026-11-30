import Foundation
import LyraCore
import LyraWinAudio
import WinSDK

// Measures the latency of Lyra's in-page capture path on Windows (the one deck audio takes from a YouTube Music
// page into the app): <audio> element -> createMediaElementSource -> AudioWorklet (512-frame blocks) -> page main
// thread -> WebView2 shared buffer -> helper drain (5 ms timer) -> Local\Lyra-DeckAudio-A-<pid> -> app reader
// (4 ms poll) -> tap ring -> DriftCompensatedReader (about 20 ms backlog) -> the render callback.
//
//   LyraWinLatencyProbe [--rates 1,2] [--trials 1] [--clicks 34] [--json out.json]
//
// It plays a generated click track (clicks at known SONG times, 0.9137 s apart) in a local helper test page
// (LYRA_AGENT_TEST_PAGE_DIR, no account, no network) and timestamps, on one clock (the system clock, which the page
// reads through performance.timeOrigin + performance.now()), when each click
//   Tc  the element's currentTime reaches the click's song time (page stamps (wall, currentTime) pairs, fitted),
//   W   reaches the page main thread inside the tap's worklet message (the page wraps AudioWorkletNode to see it),
//   S   is visible in the shared-memory ring (a spinning observer on the mapping the helper writes),
//   A   is visible in the app's tap ring (a spinning consumer of the ring the app reader writes),
//   O   leaves a DriftCompensatedReader read in a simulated 10 ms render callback (what the analysers are fed).
// and from the helper's IPC reports, how late the reported clock reaches the app (D).
// Method and results: Windows/docs/prescan-windows.md ("Measured capture latency").

// MARK: Clock

let timerAllAccess = DWORD(0x1F0003)   // TIMER_ALL_ACCESS

func shutDown(_ agent: Process) {
    let deadline = Date().addingTimeInterval(4)
    while agent.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    if agent.isRunning { agent.terminate() }
}

func nowMs() -> Double {
    var ft = FILETIME()
    GetSystemTimePreciseAsFileTime(&ft)
    let ticks = (UInt64(ft.dwHighDateTime) << 32) | UInt64(ft.dwLowDateTime)
    return Double(ticks) / 10_000.0 - 11_644_473_600_000.0
}

// MARK: Options

nonisolated(unsafe) var arguments = Array(CommandLine.arguments.dropFirst())
func takeOption(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}
let rates = (takeOption("--rates") ?? "1,2").split(separator: ",").compactMap { Double($0) }
let trials = Int(takeOption("--trials") ?? "") ?? 1
let clickCount = Int(takeOption("--clicks") ?? "") ?? 34
let jsonPath = takeOption("--json")

let clickSpacing = 0.9137      // song seconds between clicks (not a multiple of any block / tick length)
let firstClick = 2.0

// MARK: Shared collectors

final class Onsets: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(t: Double, index: Int)] = []
    func add(_ t: Double, _ index: Int) { lock.lock(); items.append((t, index)); lock.unlock() }
    var all: [(t: Double, index: Int)] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Click onset: the first frame above the threshold, then deaf until the signal has been below it for 50 ms.
struct OnsetDetector {
    static let threshold: Float = 0.15
    static let hold = 2400
    var remaining = 0
    mutating func feed(_ sample: Float) -> Bool {
        let loud = abs(sample) > Self.threshold
        if remaining > 0 {
            remaining -= 1
            if loud { remaining = Self.hold }
            return false
        }
        if loud { remaining = Self.hold; return true }
        return false
    }
}

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var ready = false
    private(set) var ended = false
    private(set) var errors: [String] = []
    private(set) var stamps: [(w: Double, c: Double)] = []
    private(set) var pageOnsets: [(w: Double, j: Int)] = []
    private(set) var reports: [(recv: Double, c: Double, w: Double)] = []
    private(set) var dateNowSkewMs: [Double] = []
    private var seenStamp = Set<Int64>()
    private var seenOnset = Set<Int64>()

    func handle(_ event: AgentEvent) {
        let recv = nowMs()
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .ready: ready = true
        case .error(_, let message): errors.append(message)
        case .playbackState(_, _, let time, _, _, let title, _, _, _, _):
            var fields: [String: String] = [:]
            for part in title.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            guard let w = Double(fields["w"] ?? ""), let c = Double(fields["c"] ?? "") else { return }
            if fields["d"] == "1" { ended = true }
            if seenStamp.insert(Int64(w * 1000)).inserted, fields["d"] != "1" { stamps.append((w, c)) }
            if let dn = Double(fields["dn"] ?? "") { dateNowSkewMs.append(dn - w) }
            reports.append((recv, time, w))
            for entry in (fields["o"] ?? "").split(separator: "|") {
                let pair = entry.split(separator: ":")
                if pair.count == 2, let ow = Double(pair[0]), let j = Int(pair[1]), seenOnset.insert(Int64(ow * 1000)).inserted {
                    pageOnsets.append((ow, j))
                }
            }
        default: break
        }
    }
}

// MARK: Test page

/// The click page. The helper's own capture script runs first (document-start), the page only adds observers:
/// an AudioWorkletNode wrapper that times the tap's worklet messages, and the (wall, currentTime) stamps.
let clickPage = #"""
<!doctype html><meta charset="utf-8"><title>click</title>
<audio id="el"></audio>
<script>
'use strict';
const q = new URLSearchParams(location.search);
const FS = 48000, N = +(q.get('n') || 34), T0 = +(q.get('t0') || 2), DT = +(q.get('dt') || 0.9137);
const RATE = +(q.get('rate') || 1);
const THR = 0.15, HOLD = 2400;
const wallNow = () => performance.timeOrigin + performance.now();

function clickWav() {
  const n = Math.ceil((T0 + N * DT + 3) * FS), b = new ArrayBuffer(44 + n * 2), v = new DataView(b);
  const s = (o, t) => { for (let i = 0; i < t.length; i++) v.setUint8(o + i, t.charCodeAt(i)); };
  s(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); s(8, 'WAVEfmt '); v.setUint32(16, 16, true);
  v.setUint16(20, 1, true); v.setUint16(22, 1, true); v.setUint32(24, FS, true); v.setUint32(28, FS * 2, true);
  v.setUint16(32, 2, true); v.setUint16(34, 16, true); s(36, 'data'); v.setUint32(40, n * 2, true);
  // A click: 2 ms of 3 kHz that starts at full level (a step, not a ramp) and decays; the onset is its first sample.
  for (let k = 0; k < N; k++) {
    const start = Math.round((T0 + k * DT) * FS);
    for (let i = 0; i < 96; i++) {
      v.setInt16(44 + (start + i) * 2, Math.round(0.7 * Math.cos(2 * Math.PI * 3000 * i / FS) * Math.exp(-i / 30) * 32767), true);
    }
  }
  return URL.createObjectURL(new Blob([b], { type: 'audio/wav' }));
}

// What the tap's worklet delivers, timed on arrival at the main thread (the production handler runs right after).
const onsets = [];
let hold = 0;
function inspect(ev, w) {
  const d = new Float32Array(ev.data.d);
  for (let i = 0; i < 512; i++) {
    const a = Math.abs(d[i * 2]);
    if (hold > 0) { hold--; if (a > THR) hold = HOLD; continue; }
    if (a > THR) { hold = HOLD; onsets.push([w, i]); }
  }
}
const AWN = window.AudioWorkletNode;
const portDescriptor = Object.getOwnPropertyDescriptor(MessagePort.prototype, 'onmessage');
window.AudioWorkletNode = class extends AWN {
  constructor(ctx, name, options) {
    super(ctx, name, options);
    if (name !== 'lyra-tap') return;
    const port = this.port;
    let user = null;
    Object.defineProperty(port, 'onmessage', {
      configurable: true,
      get() { return user; },
      set(fn) {
        user = fn;
        portDescriptor.set.call(port, fn ? (ev) => { const w = wallNow(); try { inspect(ev, w); } catch (e) {} fn.call(port, ev); } : null);
      }
    });
  }
};

const el = document.getElementById('el');
el.src = clickWav();
el.preservesPitch = q.get('pitch') !== '0';
el.playbackRate = RATE;
function pub() {
  const w = wallNow(), c = el.currentTime;
  document.title = 'w=' + w.toFixed(3) + ';c=' + c.toFixed(6) + ';dn=' + Date.now() + ';d=' + (el.ended ? 1 : 0)
    + ';o=' + onsets.slice(-12).map(o => o[0].toFixed(3) + ':' + o[1]).join('|');
}
setInterval(pub, 4);
el.play();
</script>
"""#

// MARK: Statistics

struct Stat {
    var n = 0, mean = 0.0, sd = 0.0, min = 0.0, max = 0.0, p05 = 0.0, p50 = 0.0, p95 = 0.0
    init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        n = values.count
        mean = values.reduce(0, +) / Double(n)
        sd = n > 1 ? (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n - 1)).squareRoot() : 0
        min = sorted.first!
        max = sorted.last!
        p05 = sorted[Int(Double(n - 1) * 0.05)]
        p50 = sorted[(n - 1) / 2]
        p95 = sorted[Int(Double(n - 1) * 0.95)]
    }
    var text: String { String(format: "mean %6.2f ms  sd %5.2f  median %6.2f  min %6.2f  max %6.2f  (p5 %6.2f p95 %6.2f, n=%d)", mean, sd, p50, min, max, p05, p95, n) }
    var json: [String: Any] { ["n": n, "mean_ms": mean, "sd_ms": sd, "median_ms": p50, "min_ms": min, "max_ms": max, "p05_ms": p05, "p95_ms": p95] }
}

/// Least-squares line c = a + b * (w - w0) through the page's stamps.
func fitClock(_ stamps: [(w: Double, c: Double)]) -> (w0: Double, a: Double, b: Double, residualSD: Double)? {
    let usable = stamps.filter { $0.c > 0.5 }
    guard usable.count > 10 else { return nil }
    let w0 = usable.first!.w
    let n = Double(usable.count)
    let mx = usable.reduce(0) { $0 + ($1.w - w0) } / n, my = usable.reduce(0) { $0 + $1.c } / n
    var sxx = 0.0, sxy = 0.0
    for s in usable {
        let dx = (s.w - w0) - mx
        sxx += dx * dx
        sxy += dx * (s.c - my)
    }
    let b = sxy / sxx, a = my - b * mx
    let sse = usable.reduce(0) { $0 + pow($1.c - (a + b * ($1.w - w0)), 2) }
    return (w0, a, b, (sse / n).squareRoot() * 1000)
}

// MARK: One run

struct RunResult {
    var rate: Double
    var json: [String: Any]
}

func runOnce(rate: Double, trial: Int) async -> RunResult? {
    let tag = "rate \(rate) trial \(trial + 1)"
    let collector = Collector()
    let server = DeckIPCServer(socketPath: DeckID.a.socketPath, onEvent: { collector.handle($0) }, onDisconnect: { _ in })
    do { try server.start() } catch { print("[\(tag)] cannot start the deck IPC server: \(error)"); return nil }
    defer { server.stop() }

    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-agent-test-latency-\(UUID().uuidString)")
    let pageDir = scratch.appendingPathComponent("page")
    try? FileManager.default.createDirectory(at: pageDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    do { try clickPage.write(to: pageDir.appendingPathComponent("click.html"), atomically: true, encoding: .utf8) } catch {
        print("[\(tag)] cannot write the page: \(error)"); return nil
    }

    let binaryDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let agentURL = binaryDirectory.appendingPathComponent("LyraAgentA.exe")
    guard FileManager.default.fileExists(atPath: agentURL.path) else {
        print("LyraAgentA.exe not found next to the probe (\(agentURL.path)); build the Windows package first"); return nil
    }
    var environment = ProcessInfo.processInfo.environment
    environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.appendingPathComponent("profile").path
    environment["LYRA_AGENT_TEST_PAGE_DIR"] = pageDir.path
    environment["LYRA_AGENT_TEST_PAGE"] = "click.html?rate=\(rate)&n=\(clickCount)&dt=\(clickSpacing)&t0=\(firstClick)"
    let agent = Process()
    agent.executableURL = agentURL
    agent.arguments = ["--deck", "A", "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
    agent.environment = environment
    do { try agent.run() } catch { print("[\(tag)] cannot start the helper: \(error)"); return nil }
    server.expectPeer(pid: agent.processIdentifier)
    defer {
        server.send(.shutdown)
        shutDown(agent)
    }

    func waitFor(_ what: String, timeout: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        print("[\(tag)] TIMEOUT waiting for \(what)")
        return false
    }
    guard await waitFor("helper ready", timeout: 45, { collector.ready }) else { return nil }

    // The app side: the app reader into a tap ring, exactly as ProcessTapCapture does for the in-page source.
    let ring = SPSCRingBuffer(capacityFrames: 96_000)
    guard let streamReader = DeckAudioStreamReader(deck: .a, ring: ring) else { print("[\(tag)] cannot open the stream reader"); return nil }
    defer { streamReader.stop() }
    guard await waitFor("the in-page stream", timeout: 45, { streamReader.status?.mode == 1 && (streamReader.status?.millisecondsSinceAdvance ?? .max) < 250 }) else { return nil }

    let ringOnsets = Onsets(), shmOnsets = Onsets(), outOnsets = Onsets()
    let simRing = SPSCRingBuffer(capacityFrames: 96_000)
    let running = Atomic1()
    let fillSamples = Onsets()

    // Observer 1: spins on the tap ring (what the app reader delivered), timestamps arrivals, forwards to the simulated render ring.
    Thread.detachNewThread {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)
        var detector = OnsetDetector()
        var buffer = [Float](repeating: 0, count: 4096 * 2)
        var frame = 0
        while running.value {
            let n = ring.readInterleaved(into: &buffer, frameCount: 4096)
            if n == 0 { SwitchToThread(); continue }
            let t = nowMs()
            for i in 0..<n where detector.feed(buffer[i * 2]) { ringOnsets.add(t, frame + i) }
            frame += n
            buffer.withUnsafeBufferPointer { _ = simRing.writeInterleaved($0.baseAddress!, frameCount: n) }
        }
    }
    // Observer 2: spins on the helper's shared-memory ring (write index at byte 32, data at byte 128).
    Thread.detachNewThread {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)
        let pid = ProcessInfo.processInfo.processIdentifier
        let name = Array("Local\\Lyra-DeckAudio-A-\(pid)".utf16) + [0]
        var mapping: HANDLE?
        while running.value && mapping == nil { mapping = OpenFileMappingW(DWORD(FILE_MAP_READ), false, name); if mapping == nil { Sleep(10) } }
        guard let mapping, let view = MapViewOfFile(mapping, DWORD(FILE_MAP_READ), 0, 0, 0) else { return }
        defer { UnmapViewOfFile(view); CloseHandle(mapping) }
        let capacity = Int(view.load(fromByteOffset: 12, as: UInt32.self))
        guard capacity >= 256, capacity & (capacity - 1) == 0 else { return }
        var detector = OnsetDetector()
        var last = view.load(fromByteOffset: 32, as: UInt32.self)
        var frame = 0
        while running.value {
            let write = view.load(fromByteOffset: 32, as: UInt32.self)
            if write == last { SwitchToThread(); continue }
            let t = nowMs()
            let count = Int(write &- last)
            if count > capacity { last = write; continue }   // lapped: resync
            for i in 0..<count {
                let index = Int((last &+ UInt32(i))) & (capacity - 1)
                let sample = view.load(fromByteOffset: 128 + index * 8, as: Float.self)
                if detector.feed(sample) { shmOnsets.add(t, frame + i) }
            }
            frame += count
            last = write
        }
    }
    // Simulated render callback: 480 frames every 10 ms (the WASAPI period the engine asks for) through the
    // engine's DriftCompensatedReader, which the analysers are fed from.
    Thread.detachNewThread {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL)
        let timer = CreateWaitableTimerExW(nil, nil, 0x2, timerAllAccess) ?? CreateWaitableTimerExW(nil, nil, 0, timerAllAccess)
        guard let timer else { return }
        // Absolute one-shot due times, 10 ms apart: a periodic Windows timer drifts to the system tick and would
        // not look like a 48 kHz device clock.
        var ft = FILETIME()
        GetSystemTimePreciseAsFileTime(&ft)
        var next = Int64((UInt64(ft.dwHighDateTime) << 32) | UInt64(ft.dwLowDateTime)) + 200_000   // 100 ns units since 1601
        let reader = DriftCompensatedReader()
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 480), right = UnsafeMutablePointer<Float>.allocate(capacity: 480)
        defer { left.deallocate(); right.deallocate(); CloseHandle(timer) }
        var detector = OnsetDetector()
        var frame = 0, callbacks = 0
        while running.value {
            next += 100_000
            var due = LARGE_INTEGER()
            due.QuadPart = next
            SetWaitableTimer(timer, &due, 0, nil, nil, false)
            WaitForSingleObject(timer, 100)
            let t = nowMs()
            reader.read(ring: simRing, left: left, right: right, frameCount: 480)
            for i in 0..<480 where detector.feed(left[i]) { outOnsets.add(t, frame + i) }
            frame += 480
            callbacks += 1
            if callbacks % 20 == 0 { fillSamples.add(t, reader.stats.fillFrames) }
        }
    }
    streamReader.setEnabled(true)

    // Run until the page's song has ended (or twice its length has passed).
    let songSeconds = (firstClick + Double(clickCount) * clickSpacing + 3) / rate
    print("[\(tag)] capturing \(Int(songSeconds)) s ...")
    _ = await waitFor("the click track to end", timeout: songSeconds + 25, { collector.ended })
    try? await Task.sleep(nanoseconds: 800_000_000)
    running.value = false
    try? await Task.sleep(nanoseconds: 100_000_000)
    let status = streamReader.status
    if !collector.errors.isEmpty { print("[\(tag)] helper errors: \(collector.errors)") }

    // MARK: Analysis

    guard let clock = fitClock(collector.stamps) else { print("[\(tag)] no usable page clock stamps"); return nil }
    let wall: (Double) -> Double = { clock.w0 + ($0 - clock.a) / clock.b }   // wall ms at which the element reads song time $0
    let clickTimes = (0..<clickCount).map { firstClick + Double($0) * clickSpacing }
    let tc = clickTimes.map(wall)

    /// Matches onsets (ms) to clicks: the nearest click's Tc after the guessed latency; first per click.
    func assign(_ list: [(t: Double, index: Int)], guess: Double) -> [Int: (t: Double, index: Int)] {
        var out: [Int: (t: Double, index: Int)] = [:]
        for onset in list.sorted(by: { $0.t < $1.t }) {
            var best = 0, bestDistance = Double.infinity
            for k in 0..<tc.count where abs(onset.t - guess - tc[k]) < bestDistance { best = k; bestDistance = abs(onset.t - guess - tc[k]) }
            if bestDistance < 0.45 * clickSpacing * 1000 / rate, out[best] == nil { out[best] = onset }
        }
        return out
    }
    let pageList = collector.pageOnsets.map { (t: $0.w, index: $0.j) }
    let page = assign(pageList, guess: 40), shm = assign(shmOnsets.all, guess: 50), tap = assign(ringOnsets.all, guess: 55), out = assign(outOnsets.all, guess: 85)

    var e4Delivered = [Double](), e1 = [Double](), e1Aggregation = [Double](), e1Rest = [Double](), e2 = [Double](), e3 = [Double](), e4 = [Double](), toRing = [Double](), toShm = [Double](), toAnalyser = [Double](), toPage = [Double]()
    for k in 0..<clickCount {
        if let p = page[k] {
            let aggregation = Double(512 - p.index) / 48.0
            toPage.append(p.t - tc[k]); e1.append(p.t - tc[k]); e1Aggregation.append(aggregation); e1Rest.append(p.t - tc[k] - aggregation)
        }
        if let p = page[k], let s = shm[k] { e2.append(s.t - p.t) }
        if let s = shm[k], let a = tap[k] { e3.append(a.t - s.t) }
        // The reader's output block is rendered at the callback: frame j of it sits j / 48 ms into the block.
        if let a = tap[k], let o = out[k] { e4.append(o.t + Double(o.index % 480) / 48.0 - a.t); e4Delivered.append(o.t - a.t) }
        if let s = shm[k] { toShm.append(s.t - tc[k]) }
        if let a = tap[k] { toRing.append(a.t - tc[k]) }
        if let o = out[k] { toAnalyser.append(o.t + Double(o.index % 480) / 48.0 - tc[k]) }
    }
    // The reported clock: how late a poll's currentTime reaches the app, against the page's own clock.
    // (Reports from the first seconds and from a stalled page are far out; only 0..200 ms are kept.)
    let reportDelay = collector.reports.compactMap { r -> Double? in
        guard r.c > 0.5 else { return nil }
        let d = r.recv - wall(r.c)
        return d > -20 && d < 200 ? d : nil
    }
    let skewNow = collector.dateNowSkewMs
    let fillFrames = fillSamples.all.map { Double($0.index) }
    if ProcessInfo.processInfo.environment["LYRA_PROBE_FILL"] != nil {
        let t0 = fillSamples.all.first?.t ?? 0
        print("  fill series (s: frames): " + fillSamples.all.enumerated().filter { $0.offset % 5 == 0 }.map { String(format: "%.1f:%d", ($0.element.t - t0) / 1000, $0.element.index) }.joined(separator: " "))
    }

    func show(_ title: String, _ values: [Double]) {
        print("  \(title.padding(toLength: 44, withPad: " ", startingAt: 0)) \(Stat(values)?.text ?? "no data")")
    }
    print("[\(tag)] clock fit: slope \(String(format: "%.4f", clock.b * 1000)) song s / wall s, residual sd \(String(format: "%.2f", clock.residualSD)) ms over \(collector.stamps.count) stamps; "
        + "clicks seen: page \(page.count), shm \(shm.count), app ring \(tap.count), analyser \(out.count) of \(clickCount); overruns \(status?.overruns ?? 0)")
    show("element time -> page main thread (E1)", e1)
    show("  of which block aggregation (512-frame)", e1Aggregation)
    show("  of which worklet hop + pipeline offset", e1Rest)
    show("page -> shm ring: helper drain (E2)", e2)
    show("shm ring -> app tap ring: app reader (E3)", e3)
    show("app tap ring -> reader output: DCR (E4)", e4)
    show("TOTAL element time -> app tap ring (L)", toRing)
    show("TOTAL element time -> reader output", toAnalyser)
    show("  (E4 by block delivery time, not frame)", e4Delivered)
    show("reported clock lag at the app (D)", reportDelay)
    print("  DriftCompensatedReader fill: \(Stat(fillFrames).map { String(format: "mean %.0f frames (%.1f ms)", $0.mean, $0.mean / 48) } ?? "no data"); Date.now() - perf clock: \(Stat(skewNow).map { String(format: "mean %.2f ms, sd %.2f", $0.mean, $0.sd) } ?? "n/a")")

    var json: [String: Any] = [
        "rate": rate, "trial": trial + 1, "clockSlope": clock.b * 1000, "clockResidualSD_ms": clock.residualSD,
        "clicksSeen": ["page": page.count, "shm": shm.count, "appRing": tap.count, "analyser": out.count, "expected": clickCount]
    ]
    for (name, values) in [("elementToPage", e1), ("blockAggregation", e1Aggregation), ("workletHopAndPipeline", e1Rest), ("helperDrain", e2),
                           ("appReader", e3), ("tapRingAndDCR", e4), ("tapRingAndDCRBlockDelivery", e4Delivered), ("totalToAppRing", toRing), ("totalToShm", toShm),
                           ("totalToAnalyser", toAnalyser), ("reportDelay", reportDelay)] {
        if let stat = Stat(values) { json[name] = stat.json }
    }
    return RunResult(rate: rate, json: json)
}

final class Atomic1: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = true
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

// MARK: Main

var results: [[String: Any]] = []
for rate in rates {
    for trial in 0..<trials {
        if let result = await runOnce(rate: rate, trial: trial) { results.append(result.json) }
    }
}
if let jsonPath, let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
    try? data.write(to: URL(fileURLWithPath: jsonPath))
}
exit(results.isEmpty ? 1 : 0)
