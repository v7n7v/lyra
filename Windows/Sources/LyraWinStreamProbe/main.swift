import Foundation
import LyraCore
import LyraWinAudio

// Live check of the Windows streaming helper (LyraAgentA.exe, WebView2): hosts deck A's IPC server like the
// app does, spawns the helper, loads a public YouTube Music track and prints what the helper reports.
//
//   LyraWinStreamProbe [videoID] [--seconds N] [--hidden-seconds N] [--tap]
//
// `--tap` also attaches a DualDeckAudioEngine deck A to the helper (the app's path: in-page capture through the
// shared-memory ring, process loopback as the fallback), starts the engine's real output, and prints once a
// second: which source feeds the tap, the tap's level, deck A's live loudness, and what an independent WASAPI
// loopback of the default endpoint hears (the audible result: the stream should be heard once, via the engine).
//
// It never signs in and enters no credentials. The helper runs with a scratch WebView2 profile.

let defaultVideoID = "dQw4w9WgXcQ"   // a long-lived, public music video

nonisolated(unsafe) var arguments = Array(CommandLine.arguments.dropFirst())
func takeOption(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}
let playSeconds = Double(takeOption("--seconds") ?? "") ?? 15
let tapMode = arguments.contains("--tap")
arguments.removeAll { $0 == "--tap" }
let showWindow = arguments.contains("--show")   // debugging: bring the helper's window up (also proves show/hide)
arguments.removeAll { $0 == "--show" }
let startTimeout = Double(takeOption("--start-timeout") ?? "") ?? 45
let videoID = arguments.first ?? defaultVideoID

// MARK: Event log

struct PlaybackSnapshot {
    var isPlaying = false
    var currentTime = 0.0
    var duration = 0.0
    var rate = 1.0
    var title = ""
    var artist = ""
    var videoID: String?
    var at = Date.distantPast
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private let start = Date()
    private var snapshot = PlaybackSnapshot()
    private(set) var readyPID: Int32?
    private(set) var pids: [Int32] = []
    private(set) var errors: [String] = []
    private var stateCount = 0
    private var lastPrinted = PlaybackSnapshot()
    private var lastPrintedAt = Date.distantPast
    private(set) var disconnected = false

    func stamp() -> String { String(format: "%6.2f", Date().timeIntervalSince(start)) }

    func current() -> PlaybackSnapshot { lock.lock(); defer { lock.unlock() }; return snapshot }
    var ready: Bool { lock.lock(); defer { lock.unlock() }; return readyPID != nil }

    func handle(_ event: AgentEvent) {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .ready(let deck, let pid):
            readyPID = pid
            print("[\(stamp())] ready deck=\(deck.rawValue) pid=\(pid)")
        case .audioProcessesChanged(_, let list):
            pids = list
            print("[\(stamp())] audioProcessesChanged pids=\(list)")
        case .error(_, let message):
            errors.append(message)
            print("[\(stamp())] ERROR \(message)")
        case .playbackState(_, let isPlaying, let time, let duration, let rate, let title, let artist, _, let videoID, let service):
            stateCount += 1
            snapshot = PlaybackSnapshot(isPlaying: isPlaying, currentTime: time, duration: duration, rate: rate,
                                        title: title, artist: artist, videoID: videoID, at: Date())
            // The helper reports every 120 ms while playing; print on a change of state or every 2 s.
            let changed = isPlaying != lastPrinted.isPlaying || title != lastPrinted.title || rate != lastPrinted.rate
                || videoID != lastPrinted.videoID || abs(duration - lastPrinted.duration) > 0.5
            if changed || Date().timeIntervalSince(lastPrintedAt) >= 2 {
                lastPrinted = snapshot
                lastPrintedAt = Date()
                print("[\(stamp())] state playing=\(isPlaying) t=\(String(format: "%.2f", time))/\(String(format: "%.1f", duration)) "
                    + "rate=\(rate) title=\"\(title)\" artist=\"\(artist)\" id=\(videoID ?? "-") service=\(service?.rawValue ?? "-") (#\(stateCount))")
            }
        }
    }

    func noteDisconnect() { lock.lock(); disconnected = true; lock.unlock() }
}

let log = EventLog()

// MARK: Server and helper

let server = DeckIPCServer(socketPath: DeckID.a.socketPath, onEvent: { log.handle($0) }, onDisconnect: { pid in
    print("[\(log.stamp())] link closed (pid \(pid))")
    log.noteDisconnect()
})
do {
    try server.start()
} catch {
    print("cannot start the deck IPC server: \(error)")
    exit(1)
}

let binaryDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let agentURL = binaryDirectory.appendingPathComponent("LyraAgentA.exe")
guard FileManager.default.fileExists(atPath: agentURL.path) else {
    print("LyraAgentA.exe not found next to the probe (\(agentURL.path)); build the Windows package first")
    exit(1)
}

let profileOverride = takeOption("--profile")
let scratch = profileOverride.map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent("lyra-probe-\(ProcessInfo.processInfo.processIdentifier)")
var environment = ProcessInfo.processInfo.environment
environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.path
environment["LYRA_AGENT_TRACE"] = "1"

let agent = Process()
agent.executableURL = agentURL
agent.arguments = ["--deck", "A", "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
agent.environment = environment
do {
    try agent.run()
} catch {
    print("cannot start the helper: \(error)")
    exit(1)
}
server.expectPeer(pid: agent.processIdentifier)
print("[\(log.stamp())] spawned \(agentURL.lastPathComponent) pid=\(agent.processIdentifier); video \(videoID)")

func waitFor(_ what: String, timeout: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    print("[\(log.stamp())] TIMEOUT waiting for \(what)")
    return false
}

func send(_ command: AgentCommand, _ note: String) {
    print("[\(log.stamp())] -> \(note)")
    server.send(command)
}

func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

nonisolated(unsafe) var results: [String] = []
func record(_ ok: Bool, _ text: String) {
    results.append("\(ok ? "PASS" : "FAIL")  \(text)")
}


// MARK: --tap

final class RingMeter: @unchecked Sendable {
    let ring = SPSCRingBuffer(capacityFrames: 96_000)
    private var buffer = [Float](repeating: 0, count: 4096 * 2)
    /// Drains the ring; returns the RMS (both channels) of what was in it.
    func drainRMS() -> Double {
        var sum = 0.0, count = 0
        while true {
            let n = ring.readInterleaved(into: &buffer, frameCount: 4096)
            if n == 0 { break }
            for i in 0..<n * 2 { sum += Double(buffer[i]) * Double(buffer[i]) }
            count += n * 2
        }
        return count > 0 ? (sum / Double(count)).squareRoot() : 0
    }
}

func runTapCheck(helperPID: Int32) async {
    print("[\(log.stamp())] --tap: attaching DualDeckAudioEngine deck A to helper pid \(helperPID)")
    let engine = DualDeckAudioEngine.windows()
    engine.setDeckMode(.a, isLocal: false)
    let attached = engine.attachProcessTap(deck: .a, rootPID: helperPID)
    record(attached, "engine.attachProcessTap(deck: .a, rootPID: helper) accepted")
    guard attached else { return }
    do { try engine.start() } catch { record(false, "engine output started: \(error)"); return }
    // Diagnostics tap on the same helper (its own ring): the active source and the tap's level.
    let meter = RingMeter()
    let diagnostic = ProcessTapCapture(deck: .a, ringBuffer: meter.ring)
    let tree = ProcessTree.descendantPIDs(of: helperPID)
    do { try diagnostic.startTapping(processObjectIDs: tree.map { AudioObjectID($0) }, pids: tree) } catch {
        print("[\(log.stamp())] diagnostic tap failed: \(error)")
    }
    let speakers = EndpointLoopbackProbe()
    var sources: [String: Int] = [:]
    var tapRMS: [Double] = []
    var deckPeaks: [Double] = []
    var speakerRMS: [Double] = []
    speakers?.reset()
    for second in 1...10 {
        await sleep(1)
        let source = diagnostic.activeSource
        sources[source.rawValue, default: 0] += 1
        let rms = meter.drainRMS()
        tapRMS.append(rms)
        let loudness = engine.liveLoudness(for: .a)
        let peak = loudness?.peakDBFS ?? -200
        deckPeaks.append(peak)
        let heard = speakers?.level
        speakerRMS.append(heard?.rms ?? 0)
        speakers?.reset()
        let status = diagnostic.deckAudioStatus
        print("[\(log.stamp())] tap #\(second): source=\(source.rawValue) tapRMS=\(String(format: "%.4f", rms)) deckA peak=\(String(format: "%.1f", peak)) dBFS "
            + "speakers rms=\(String(format: "%.4f", heard?.rms ?? 0)) in-page(mode=\(status?.mode ?? 99) sources=\(status?.tapSources ?? 0) rate=\(status?.sourceRate ?? 0) overruns=\(status?.overruns ?? 0)) switches=\(diagnostic.sourceSwitches)")
    }
    let stats = engine.tapStreamStats(for: .a)
    print("[\(log.stamp())] deck A tap stream: \(stats)")
    diagnostic.stop()
    speakers?.stop()
    engine.stop()
    engine.detachProcessTap(deck: .a)
    let activeSource = sources.max { $0.value < $1.value }?.key ?? "none"
    record(activeSource == "inPage", "active source over 10 s: \(sources) (expected in-page capture)")
    record(tapRMS.contains { $0 > 0.001 }, "audio reached the tap (max RMS \(String(format: "%.4f", tapRMS.max() ?? 0)); an ad's audio counts)")
    record(deckPeaks.contains { $0 > -60 }, "deck A level through the engine (max peak \(String(format: "%.1f", deckPeaks.max() ?? -200)) dBFS)")
}

// MARK: Scenario

let gotReady = await waitFor("ready", timeout: 40) { log.ready }
record(gotReady, "helper connected and sent ready")
if gotReady {
    send(.loadYouTube(videoID: videoID, url: "https://music.youtube.com/watch?v=\(videoID)", autoPlay: true, startSeconds: 0),
         "loadYouTube(autoPlay: true)")
    if showWindow {
        await sleep(3)
        send(.showWindow(true), "showWindow(true)")
    }
    let started = await waitFor("playback",timeout: startTimeout) { let s = log.current(); return s.currentTime > 0.5 }
    // A pre-roll ad (no account is signed in) is a media element too: it advances but the player API does not
    // report "playing" for it, so the position is the evidence here.
    let adNote = log.current().artist.contains("after ad") ? " [pre-roll ad on screen: the player API reports not-playing for ads]" : ""
    record(started, "playback started: media position advancing, isPlaying=\(log.current().isPlaying)\(adNote)")

    if started {
        // First, while the pre-roll ad / the track is certainly playing (the ad is short).
        if tapMode {
            await runTapCheck(helperPID: agent.processIdentifier)
        }
        let first = log.current()
        await sleep(playSeconds)
        let later = log.current()
        let advanced = later.currentTime - first.currentTime
        print("[\(log.stamp())] after \(Int(playSeconds)) s: time \(String(format: "%.2f", first.currentTime)) -> \(String(format: "%.2f", later.currentTime)) (advanced \(String(format: "%.2f", advanced)) s) title=\"\(later.title)\" artist=\"\(later.artist)\"")
        record(advanced > playSeconds * 0.8 && advanced < playSeconds * 1.25, "time advanced about in real time while the window was hidden (\(String(format: "%.1f", advanced)) s in \(Int(playSeconds)) s)")
        record(!later.title.isEmpty, "title reported: \"\(later.title)\"")
        record(later.duration > 0, "duration reported: \(String(format: "%.1f", later.duration)) s")

        send(.pause, "pause")
        await sleep(1)
        let pausedAt = log.current().currentTime
        await sleep(2)
        record(abs(log.current().currentTime - pausedAt) < 0.5 && !log.current().isPlaying, "pause stops playback (time frozen at \(String(format: "%.2f", pausedAt)))")

        let target = min(60.0, max(10.0, later.duration / 2))
        send(.seek(seconds: target), "seek(\(Int(target)))")
        let seeked = await waitFor("seek", timeout: 8) { abs(log.current().currentTime - target) < 3 }
        record(seeked, "seek moved the position to about \(Int(target)) s (now \(String(format: "%.1f", log.current().currentTime)))")

        send(.play, "play")
        let resumeFrom = log.current().currentTime
        let resumed = await waitFor("resume", timeout: 8) { log.current().isPlaying || log.current().currentTime > resumeFrom + 0.5 }
        record(resumed, "play resumes")
        await sleep(3)
        let beforeRate = log.current()

        send(.setPlaybackRate(1.05), "setPlaybackRate(1.05)")
        let rateApplied = await waitFor("rate", timeout: 6) { abs(log.current().rate - 1.05) < 0.001 }
        record(rateApplied, "playbackRate reported as 1.05 (now \(log.current().rate))")
        let rateStart = log.current()
        await sleep(6)
        let rateEnd = log.current()
        let wall = rateEnd.at.timeIntervalSince(rateStart.at)
        let media = rateEnd.currentTime - rateStart.currentTime
        let ratio = wall > 0 ? media / wall : 0
        print("[\(log.stamp())] media advanced \(String(format: "%.2f", media)) s in \(String(format: "%.2f", wall)) s wall -> speed \(String(format: "%.3f", ratio))x (before: rate \(beforeRate.rate))")
        record(abs(ratio - 1.05) < 0.06, "media advances at 1.05x (measured \(String(format: "%.3f", ratio))x)")

        send(.setKeyLock(true), "setKeyLock(true)")
        await sleep(1.5)
        send(.setKeyLock(false), "setKeyLock(false)")
        await sleep(1.5)
        send(.setKeyLock(true), "setKeyLock(true)")
        await sleep(1.5)

        send(.requestState, "requestState")
        await sleep(1)
        send(.pause, "pause (before shutdown)")
        await sleep(1)
    }
}

send(.shutdown, "shutdown")
let exited = await waitFor("helper exit", timeout: 10) { !agent.isRunning }
record(exited, "helper exited after shutdown (exit code \(exited ? String(agent.terminationStatus) : "-"))")
if !exited { agent.terminate() }
server.stop()
if profileOverride == nil { try? FileManager.default.removeItem(at: scratch) }

print("")
print("--- results ---")
for line in results { print(line) }
if !log.errors.isEmpty { print("helper errors: \(log.errors)") }
exit(results.contains { $0.hasPrefix("FAIL") } ? 1 : 0)
