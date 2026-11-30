import Foundation
import LyraCore
import LyraWinAudio
import LyraWinAppModel

// Live end-to-end check of the phase-P2 done criterion, in the real app stack:
//
//   a YouTube Music track plays on a streaming deck and transitions via Autopilot
//
// It builds a `StudioViewModel` (real engine with real audio output, real LyraAgentA/B.exe helpers next to this
// executable, the in-page audio tap -> shared memory -> deck tap ring), loads a public YouTube Music video on
// deck A the way the app does (`loadYouTubeTrack`), loads a generated 124 BPM WAV on deck B, then runs Autopilot's
// one planned transition (`mixNow()`, the call behind the UI's "Mix now") A -> B and, back on the stream, B -> A.
// It logs the crossfader and channel faders over time and prints a PASS/FAIL summary.
//
//   LyraWinStreamMixCheck [--videos ID[,ID...]] [--volume 0.5] [--ad-wait SECONDS] [--no-return]
//
// It plays through the default output device; keep the master volume moderate (`--volume`, default 0.45). It
// never signs in and enters no credentials. Settings, queue and cues live in a throwaway folder; the helpers use
// their normal web profile (so a signed-in profile of the app, if any, is used as is: nothing is entered here).

setvbuf(stdout, nil, _IONBF, 0)

// MARK: Arguments

nonisolated(unsafe) var rest = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = rest.firstIndex(of: name), i + 1 < rest.count else { return nil }
    let value = rest[i + 1]
    rest.removeSubrange(i...(i + 1))
    return value
}
func flag(_ name: String) -> Bool {
    guard let i = rest.firstIndex(of: name) else { return false }
    rest.remove(at: i)
    return true
}
let videoIDs = (option("--videos") ?? "dQw4w9WgXcQ,kJQP7kiw5Fk,9bZkp7q19f0").split(separator: ",").map(String.init)
let masterVolume = Float(option("--volume") ?? "") ?? 0.45
let adWaitSeconds = Double(option("--ad-wait") ?? "") ?? 75
let skipReturn = flag("--no-return")

// MARK: Output helpers

let startedAt = Date()
func stamp() -> String { String(format: "%7.2f", Date().timeIntervalSince(startedAt)) }
func say(_ text: String) { print("[\(stamp())] \(text)") }

nonisolated(unsafe) var summary: [(ok: Bool, text: String)] = []
func record(_ ok: Bool, _ text: String) {
    summary.append((ok, text))
    say("\(ok ? "PASS" : "FAIL")  \(text)")
}

// MARK: Generated local track

/// A stereo 16-bit WAV with a kick on every beat and an off-beat hat, so tempo analysis finds `bpm`.
func writeClickTrack(bpm: Double, seconds: Double, to url: URL) throws {
    let rate = 48_000
    let frames = Int(seconds * Double(rate))
    let samplesPerBeat = Double(rate) * 60.0 / bpm
    var pcm = [Int16](repeating: 0, count: frames * 2)
    var noise: UInt32 = 12345
    for frame in 0..<frames {
        let beat = Double(frame) / samplesPerBeat
        let within = (beat - beat.rounded(.down)) * samplesPerBeat / Double(rate)
        let kickPhase = 2 * Double.pi * (50 * within + (80 / 30) * (1 - exp(-30 * within)))
        var value = 0.6 * sin(kickPhase) * exp(-9 * within)
        let offBeat = ((beat + 0.5) - (beat + 0.5).rounded(.down)) * samplesPerBeat / Double(rate)
        noise = noise &* 1_664_525 &+ 1_013_904_223
        let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
        value += 0.12 * white * exp(-60 * offBeat)
        let s = Int16(max(-1, min(1, value)) * 32000)
        pcm[frame * 2] = s
        pcm[frame * 2 + 1] = s
    }
    var data = Data()
    func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    let byteCount = UInt32(pcm.count * 2)
    data.append(contentsOf: Array("RIFF".utf8)); put32(36 + byteCount)
    data.append(contentsOf: Array("WAVE".utf8)); data.append(contentsOf: Array("fmt ".utf8))
    put32(16); put16(1); put16(2); put32(UInt32(rate)); put32(UInt32(rate * 4)); put16(4); put16(16)
    data.append(contentsOf: Array("data".utf8)); put32(byteCount)
    pcm.withUnsafeBytes { data.append(contentsOf: $0) }
    try data.write(to: url)
}

// MARK: The check

/// Waits `ns` nanoseconds (the host loop at the bottom runs `RunLoop.main` meanwhile).
@MainActor
func idle(nanoseconds ns: UInt64) async {
    try? await Task.sleep(nanoseconds: ns)
}

struct Sample {
    var t: Double
    var crossfader: Float
    var faderA: Float
    var faderB: Float
    var progress: Double?
    var rmsA: Float
    var rmsB: Float
    var masterPeak: Float
    var playingA: Bool
    var playingB: Bool
}

struct MixResult {
    var label: String
    var started = false
    var completed = false
    var seconds = 0.0
    var outcome = ""
    var samples: [Sample] = []
    var finalOnAir: String = "?"
    var finalCrossfader: Float = 0
}

@MainActor
func run() async -> Bool {
    let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("lyra-streammix-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    let wav = scratch.appendingPathComponent("local-124bpm.wav")
    do { try writeClickTrack(bpm: 124, seconds: 150, to: wav) } catch {
        record(false, "could not write the generated local track: \(error)")
        return false
    }
    say("generated 124 BPM local track: \(wav.path)")

    let engine = DualDeckAudioEngine.windows()
    let environment = StudioEnvironment.isolated(
        directory: scratch, engine: engine,
        agentExecutable: StudioEnvironment.defaultAgentExecutable,
        startsAudioOutput: true, runsDeckHelpers: true)
    guard environment.agentExecutable(.a) != nil, environment.agentExecutable(.b) != nil else {
        record(false, "LyraAgentA.exe / LyraAgentB.exe not found next to this executable (build the Windows package)")
        return false
    }
    let model = StudioViewModel(environment: environment)
    model.updateSettings { $0.autoPlayOnLoad = true; $0.defaultStartOffsetSeconds = 0 }
    model.start()
    model.updateMasterParams { $0.masterVolume = masterVolume; $0.crossfader = -1 }
    defer { model.shutdown() }
    say("StudioViewModel started (audio output on, master volume \(masterVolume)); status: \(model.statusMessage)")

    func deckRMS(_ deck: DeckID) -> Float {
        let m = deck == .a ? model.telemetry.meterA : model.telemetry.meterB
        return max(m.rmsLeft, m.rmsRight)
    }

    func waitFor(_ what: String, _ timeout: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await idle(nanoseconds: 50_000_000)
        }
        if condition() { return true }
        say("TIMEOUT waiting for \(what)")
        return false
    }

    // 1. Both helpers ready.
    let ready = await waitFor("both agents ready", 90) { model.deckA.isAgentConnected && model.deckB.isAgentConnected }
    record(ready, "both deck helpers sent ready (A=\(model.deckA.isAgentConnected) B=\(model.deckB.isAgentConnected)) at \(stamp()) s")
    guard ready else { return false }

    // Diagnostic: a second reader on the helper's tap to learn which source feeds it (in-page vs loopback).
    final class SourceWatch: @unchecked Sendable {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        var capture: ProcessTapCapture?
        var counts: [String: Int] = [:]
        func start(deck: DeckID, engine: DualDeckAudioEngine) {
            let pids = engine.tappedPIDs(for: deck)
            let objects = engine.tappedObjectIDs(for: deck)
            guard !pids.isEmpty, !objects.isEmpty else { return }
            capture?.stop()
            let c = ProcessTapCapture(deck: deck, ringBuffer: ring)
            try? c.startTapping(processObjectIDs: objects, pids: pids)
            capture = c
        }
        func poll() { if let c = capture { counts[c.activeSource.rawValue, default: 0] += 1 } }
        func stop() { capture?.stop(); capture = nil }
    }
    let watchA = SourceWatch()

    // 2. A YouTube Music track on deck A, the way the app does it.
    var playingVideo: String?
    var adSeen = false
    var streamRMS: [Float] = []
    var tapActiveSeen = false
    var liveBeatSeen: Double?
    var loadedAt = Date()

    for videoID in videoIDs {
        say("loading YouTube Music video \(videoID) on deck A (autoPlay)")
        model.loadYouTubeTrack(deck: .a, videoID: videoID, title: "", artist: "", artworkURL: nil, autoPlay: true, startAt: 0)
        loadedAt = Date()
        var lastLine = ""
        var songStarted = false
        let deadline = Date().addingTimeInterval(adWaitSeconds)
        while Date() < deadline {
            let a = model.deckState(.a)
            let title = a.track?.title ?? ""
            let artist = a.track?.artist ?? ""
            // A pre-roll ad: a short media element that advances while the player API says "not playing".
            let adNow = artist.lowercased().contains("after ad") || title.lowercased() == "advertisement"
                || (!a.isPlaying && a.currentTime > 0.5 && a.duration > 0 && a.duration < 40)
            if adNow { adSeen = true }
            if model.telemetry.meterA.isTapActive || engine.isTapActive(for: .a) { tapActiveSeen = true }
            if watchA.capture == nil, engine.isTapActive(for: .a) { watchA.start(deck: .a, engine: engine) }
            watchA.poll()
            let line = String(format: "A: playing=%@ t=%.1f/%.1f rate=%.2f tap=%@ rms=%.4f \"%@\" / \"%@\" ad=%@",
                              a.isPlaying ? "Y" : "n", a.currentTime, a.duration, a.playbackRate,
                              engine.isTapActive(for: .a) ? "Y" : "n", deckRMS(.a),
                              String(title.prefix(30)), String(artist.prefix(30)), adNow ? "Y" : "n")
            if line != lastLine, Int(Date().timeIntervalSince(loadedAt) * 2) % 2 == 0 { say(line); lastLine = line }
            if a.isPlaying, !adNow, a.currentTime > 3, a.duration > 30 { songStarted = true; break }
            await idle(nanoseconds: 250_000_000)
        }
        if songStarted { playingVideo = videoID; break }
        say("video \(videoID): the song did not start within \(Int(adWaitSeconds)) s (ad / not playable); state: \(model.deckState(.a).isPlaying ? "playing" : "not playing") t=\(String(format: "%.1f", model.deckState(.a).currentTime)) title=\"\(model.deckState(.a).track?.title ?? "")\"")
    }
    if playingVideo == nil {
        // The song never started (ads). Prove the mechanics on whatever the stream deck plays.
        say("NO SONG REACHED: continuing with whatever deck A plays (an ad's audio counts as stream audio)")
    }
    record(playingVideo != nil, "YouTube Music song playing on deck A: \(playingVideo.map { "video \($0) title=\"\(model.deckState(.a).track?.title ?? "")\"" } ?? "NOT REACHED (ads); adSeen=\(adSeen)")")

    // 3. The stream deck's tap, level and beat estimate.
    for _ in 0..<12 {
        let a = model.deckState(.a)
        streamRMS.append(deckRMS(.a))
        watchA.poll()
        if let beat = model.liveBeat(.a) { liveBeatSeen = beat.bpm }
        await idle(nanoseconds: 500_000_000)
    }
    let sourceA = watchA.counts.max { $0.value < $1.value }?.key ?? "none"
    let streamStats = engine.tapStreamStats(for: .a)
    say("deck A tap: active=\(engine.isTapActive(for: .a)) sources seen=\(watchA.counts) level rms max=\(String(format: "%.4f", streamRMS.max() ?? 0)) liveBPM=\(liveBeatSeen.map { String(format: "%.1f", $0) } ?? "-") stream=\(streamStats)")
    watchA.stop()
    record(engine.isTapActive(for: .a) || tapActiveSeen, "deck A tap active (engine.isTapActive=\(engine.isTapActive(for: .a)))")
    record(sourceA == "inPage", "deck A tap source: \(sourceA) (expected inPage)")
    record((streamRMS.max() ?? 0) > 0.002, "deck A live level non-zero (max RMS \(String(format: "%.4f", streamRMS.max() ?? 0)))")
    record(liveBeatSeen != nil, "deck A live beat estimate: \(liveBeatSeen.map { String(format: "%.1f BPM", $0) } ?? "none yet")")

    // 4. Local 124 BPM track on deck B (cued, not playing).
    model.loadLocalFile(deck: .b, url: wav, autoPlay: false)
    let bLoaded = await waitFor("deck B local load", 40) { model.isLoaded(.b) && model.deckState(.b).duration > 10 }
    record(bLoaded, "local 124 BPM WAV loaded on deck B (duration \(String(format: "%.1f", model.deckState(.b).duration)) s)")
    guard bLoaded else { return false }
    // Let the offline analysis give deck B its grid (the planner beat-matches with it).
    _ = await waitFor("deck B analysis", 15) { model.deckState(.b).displayBPM > 0 }
    say("deck B BPM: \(String(format: "%.2f", model.deckState(.b).displayBPM))")

    let underrunsBefore = engine.outputStats.underruns
    let renderedBefore = engine.outputStats.renderedFrames

    // MARK: Transition runner

    @MainActor func runMix(_ label: String, outgoing: DeckID, timeout: Double) async -> MixResult {
        var result = MixResult(label: label)
        model.updateMasterParams { $0.crossfader = outgoing == .a ? -1 : 1 }
        await idle(nanoseconds: 300_000_000)
        say("\(label): mixNow() (autopilot=\(model.autopilotIsEnabled) canMix=\(model.mixNowAvailable) A playing=\(model.deckState(.a).isPlaying) B playing=\(model.deckState(.b).isPlaying))")
        let t0 = Date()
        model.mixNow()
        result.started = model.isAutoTransitioning
        if !result.started { say("\(label): did not start: \(model.statusMessage)"); result.outcome = model.statusMessage; return result }
        var transitionStart: Date?
        var transitionEnd: Date?
        var nextPrint = 0.0
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let t = Date().timeIntervalSince(t0)
            let vis = model.transitionVisual.state
            if vis != nil, transitionStart == nil { transitionStart = Date() }
            if vis == nil, transitionStart != nil, transitionEnd == nil { transitionEnd = Date() }
            let a = model.deckState(.a), b = model.deckState(.b)
            let sample = Sample(
                t: t, crossfader: vis?.crossfader ?? model.masterParams.crossfader,
                faderA: vis?.faderA ?? a.params.channelFader, faderB: vis?.faderB ?? b.params.channelFader,
                progress: vis?.progress, rmsA: deckRMS(.a),
                rmsB: deckRMS(.b),
                masterPeak: max(model.telemetry.masterPeakLeft, model.telemetry.masterPeakRight),
                playingA: a.isPlaying, playingB: b.isPlaying)
            result.samples.append(sample)
            if t >= nextPrint {
                nextPrint = t + 1.0
                let phase = model.autopilot.mixNowPhase.map { "\($0)" } ?? "-"
                say(String(format: "%@ t=%5.1f xf=%+.2f faderA=%.2f faderB=%.2f prog=%@ rmsA=%.3f rmsB=%.3f master=%.3f play A=%@ B=%@ phase=%@",
                           label, t, sample.crossfader, sample.faderA, sample.faderB,
                           sample.progress.map { String(format: "%.2f", $0) } ?? "-", sample.rmsA, sample.rmsB, sample.masterPeak,
                           sample.playingA ? "Y" : "n", sample.playingB ? "Y" : "n", phase))
            }
            if !model.isAutoTransitioning { break }
            await idle(nanoseconds: 100_000_000)
        }
        result.completed = !model.isAutoTransitioning && model.statusMessage == "Mix now complete"
        result.outcome = model.statusMessage
        if !model.isAutoTransitioning {
            if let s = transitionStart { result.seconds = (transitionEnd ?? Date()).timeIntervalSince(s) }
        } else {
            model.autopilot.cancelMixNow()
        }
        await idle(nanoseconds: 600_000_000)
        let a = model.deckState(.a), b = model.deckState(.b)
        result.finalCrossfader = model.masterParams.crossfader
        let incoming: DeckID = outgoing == .a ? .b : .a
        let onAirDeck: DeckID? = model.deckState(incoming).isPlaying && !model.deckState(outgoing).isPlaying ? incoming
            : (model.deckState(outgoing).isPlaying && !model.deckState(incoming).isPlaying ? outgoing : nil)
        result.finalOnAir = onAirDeck.map { String($0.rawValue) } ?? "both/none"
        say("\(label): ended outcome=\"\(result.outcome)\" transition \(String(format: "%.1f", result.seconds)) s; A playing=\(a.isPlaying) B playing=\(b.isPlaying) crossfader=\(String(format: "%+.2f", result.finalCrossfader)) faders A=\(String(format: "%.2f", a.params.channelFader)) B=\(String(format: "%.2f", b.params.channelFader))")
        return result
    }

    func evaluate(_ r: MixResult, incoming: DeckID, outgoing: DeckID) {
        let inRMS: (Sample) -> Float = { incoming == .a ? $0.rmsA : $0.rmsB }
        let outRMS: (Sample) -> Float = { outgoing == .a ? $0.rmsA : $0.rmsB }
        let incomingHeard = r.samples.map(inRMS).max() ?? 0
        let outgoingHeard = r.samples.map(outRMS).max() ?? 0
        let master = r.samples.map(\.masterPeak).max() ?? 0
        let xfMin = r.samples.map(\.crossfader).min() ?? 0, xfMax = r.samples.map(\.crossfader).max() ?? 0
        let fadersMoved = (r.samples.map { incoming == .a ? $0.faderA : $0.faderB }.max() ?? 0) > 0.5
        record(r.started, "\(r.label): Autopilot transition started")
        record(r.completed, "\(r.label): transition completed (\"\(r.outcome)\"), \(String(format: "%.1f", r.seconds)) s")
        record(r.finalOnAir == String(incoming.rawValue) && (incoming == .b ? r.finalCrossfader > 0.5 : r.finalCrossfader < -0.5)
               || r.finalOnAir == String(incoming.rawValue),
               "\(r.label): deck \(incoming.rawValue) is on air (playing, crossfader \(String(format: "%+.2f", r.finalCrossfader)), on-air=\(r.finalOnAir))")
        record(xfMax - xfMin > 0.5 || fadersMoved, "\(r.label): crossfader/faders moved (crossfader \(String(format: "%+.2f", xfMin))...\(String(format: "%+.2f", xfMax)))")
        record(outgoingHeard > 0.002 && incomingHeard > 0.002,
               "\(r.label): both decks audible during the mix (peak RMS out=\(String(format: "%.3f", outgoingHeard)) in=\(String(format: "%.3f", incomingHeard)), master peak \(String(format: "%.3f", master)))")
    }

    // 5. A -> B: stream out, local in.
    let first = await runMix("A->B", outgoing: .a, timeout: 150)
    evaluate(first, incoming: .b, outgoing: .a)

    // 6. B -> A: local out, stream in (the stream deck is cued paused, then Autopilot starts it).
    var second: MixResult?
    if !skipReturn, first.completed {
        let id = playingVideo ?? videoIDs[0]
        model.updateMasterParams { $0.crossfader = 1 }
        say("loading \(id) back on deck A (cued, not playing) for the return mix")
        model.loadYouTubeTrack(deck: .a, videoID: id, title: "", artist: "", artworkURL: nil, autoPlay: false, startAt: 0)
        let cued = await waitFor("deck A cued", 40) { model.deckState(.a).duration > 30 && !model.deckState(.a).isPlaying }
        say("deck A cued: \(cued) duration=\(String(format: "%.1f", model.deckState(.a).duration)) tap=\(engine.isTapActive(for: .a))")
        if cued {
            let r = await runMix("B->A", outgoing: .b, timeout: 150)
            evaluate(r, incoming: .a, outgoing: .b)
            second = r
        } else {
            record(false, "B->A: deck A did not cue for the return mix")
        }
    }

    // 7. Output health.
    let stats = engine.outputStats
    let underruns = stats.underruns &- underrunsBefore
    let renderedSeconds = Double(stats.renderedFrames &- renderedBefore) / 48_000
    say("engine.outputStats: underruns=\(stats.underruns) (during the mixes: \(underruns) over \(String(format: "%.0f", renderedSeconds)) s rendered) period=\(stats.periodFrames) buffer=\(stats.bufferFrames)")
    record(underruns <= 2, "output underruns during the mixes: \(underruns)")
    _ = second
    return true
}

// The host loop. Like the app's Win32 loop (Application.run), the main thread stays a plain thread that drains the main
// dispatch queue (where `@MainActor` tasks run) and Foundation's main run loop (Autopilot's timer) in turn; a
// top-level `await` would park the main thread in Swift's own executor, where `RunLoop.main` timers never fire.
nonisolated(unsafe) var finished = false
nonisolated(unsafe) var allOK = false
Task { @MainActor in
    allOK = await run()
    finished = true
}
while !finished {
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
}
let failed = summary.filter { !$0.ok }
print("")
print("==== LyraWinStreamMixCheck summary ====")
for item in summary { print("\(item.ok ? "PASS" : "FAIL")  \(item.text)") }
print(allOK && failed.isEmpty ? "RESULT: PASS (\(summary.count) checks)" : "RESULT: FAIL (\(failed.count) of \(summary.count) checks failed)")
exit(allOK && failed.isEmpty ? 0 : 1)
