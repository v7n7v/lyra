import AVFoundation
import XCTest
@testable import LyraCore
@testable import LyraDSP

// Split out of AutopilotControllerTests.swift: the controller driving the real engine. The small fakes it needs
// (FakeAnalysis, FakeQueue, makeAnalysis) are copied in AutopilotFixtures.swift, because the controller's own tests
// live in LyraCoreTests and test targets cannot share sources.

// MARK: - Engine-backed end to end (stretch goal)

/// The real `DualDeckAudioEngine` behind the host protocol, rendered offline in 100 ms steps between
/// controller ticks. Mixer normalisation (decisions 2 and 5) is implemented here the way the app's
/// StudioViewModel conformance will.
@MainActor
final class EngineHost: AutopilotDeckHost {
    let engine = DualDeckAudioEngine()
    var items: [DeckID: QueueItem] = [:]
    var params: [DeckID: DeckChannelParams] = [.a: DeckChannelParams(channelFader: 1), .b: DeckChannelParams(channelFader: 0)]
    var master = MasterMixerParams(crossfader: -1, crossfaderCurve: .constantPower, masterVolume: 1)
    var userCurve: CrossfaderCurve = .constantPower
    var lastOutgoing: DeckID = .a
    var armed: [(startFrame: UInt64, framesPerBeat: Double, recipe: TransitionRecipe, outgoing: DeckID,
                 position: Double, frame: UInt64, rate: Double)] = []
    var left: [Float] = []
    var right: [Float] = []
    var events: [String] = []

    private func note(_ text: String) { events.append("\(left.count): \(text)") }

    init() { push() }

    private func push() {
        engine.updateDeckParams(.a, params[.a]!)
        engine.updateDeckParams(.b, params[.b]!)
        engine.updateMasterParams(master)
    }

    func render(seconds: Double) {
        let out = engine.renderOfflineForTesting(frames: max(1, Int((seconds * 48000 / 512).rounded())) * 512)   // whole callbacks, like a device
        left += out.left
        right += out.right
    }

    private func player(_ d: DeckID) -> LocalDeckPlayer { engine.localPlayer(for: d) }

    func isLoaded(_ deck: DeckID) -> Bool { player(deck).isLoaded }
    func isPlaying(_ deck: DeckID) -> Bool { player(deck).isPlaying }
    func isLocal(_ deck: DeckID) -> Bool { true }
    func loadedItem(_ deck: DeckID) -> QueueItem? { items[deck] }
    func position(_ deck: DeckID) -> (current: Double, duration: Double) { (player(deck).currentTime, player(deck).duration) }
    func playbackRate(_ deck: DeckID) -> Double { player(deck).playbackRate }

    func load(_ item: QueueItem, on deck: DeckID, startAt seconds: Double, autoPlay: Bool) async -> Bool {
        guard case .local(let path) = item.source, (try? engine.loadLocalTrack(deck: deck, url: URL(fileURLWithPath: path))) != nil else { return false }
        player(deck).playbackRate = 1
        player(deck).seek(to: seconds)
        player(deck).isPlaying = autoPlay
        items[deck] = item
        return true
    }
    func setPlaying(_ deck: DeckID, _ playing: Bool) { note("setPlaying \(deck.rawValue) \(playing)"); player(deck).isPlaying = playing }
    func seek(_ deck: DeckID, to seconds: Double) { player(deck).seek(to: seconds) }
    func setRate(_ deck: DeckID, _ rate: Double) { note("setRate \(deck.rawValue) \(rate)"); player(deck).playbackRate = rate }
    func setTrim(_ deck: DeckID, dB: Float) { params[deck]?.trimDB = dB; push() }

    func prepareForTransition(outgoing: DeckID) {
        note("prepare \(outgoing.rawValue)")
        let incoming: DeckID = outgoing == .a ? .b : .a
        for (deck, fader) in [(outgoing, Float(1)), (incoming, Float(0))] {
            var p = params[deck]!
            p.channelFader = fader
            p.eqLow = 1; p.eqMid = 1; p.eqHigh = 1
            p.killLow = false; p.killMid = false; p.killHigh = false
            p.filter = 0; p.fxWet = 0; p.fxEnabled = false
            params[deck] = p
        }
        master.crossfader = outgoing == .a ? -1 : 1
        master.crossfaderCurve = .sharpCut
        push()
    }
    func restoreAfterTransition() { note("restore"); master.crossfaderCurve = userCurve; push() }

    var engineFrame: UInt64 { engine.engineFrame }
    var sampleRate: Double { 48000 }

    func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64, framesPerBeat: Double) -> Bool {
        lastOutgoing = outgoing
        armed.append((startFrame, framesPerBeat, recipe, outgoing, player(outgoing).currentTime, engine.engineFrame,
                      player(outgoing).playbackRate))
        return engine.startTransition(recipe, outgoing: outgoing, startFrame: startFrame, framesPerBeat: framesPerBeat)
    }
    func cancelTransition() { engine.cancelTransition() }
    func transitionSnapshot() -> AutopilotTransitionSnapshot {
        let s = engine.transitionStatus()
        return AutopilotTransitionSnapshot(isActive: s.isActive, beat: s.beat, finished: s.finished,
                                           requestedOutgoingRate: s.requestedRates.outgoing,
                                           requestedIncomingRate: s.requestedRates.incoming)
    }
    func adoptTransitionFinalState() {
        guard let f = engine.transitionStatus().finalParams else { return }
        note("adopt \(f)")
        let incoming: DeckID = lastOutgoing == .a ? .b : .a
        params[lastOutgoing] = f.outgoing
        params[incoming] = f.incoming
        master.crossfader = f.crossfader
        push()
    }
    func liveBeat(_ deck: DeckID) -> AutopilotLiveBeat? { nil }
}

@MainActor
final class AutopilotEngineEndToEndTests: XCTestCase {
    private let sr = 48000.0
    private let accent: (phrase: Float, bar: Float, beat: Float) = (0.8, 0.5, 0.3)

    /// A track of tone bursts, one per beat (louder on bar and phrase downbeats), over a quiet bass tone.
    /// Each track has its own marker frequency so decks can be told apart in the mixed output.
    private func writeTrack(bpm: Double, firstBeat: Double, seconds: Double, markerHz: Double, bassHz: Double) throws -> URL {
        let frames = Int(seconds * sr)
        var l = [Float](repeating: 0, count: frames)
        for i in 0..<frames { l[i] = 0.12 * Float(sin(2 * Double.pi * bassHz * Double(i) / sr)) }
        let spb = 60 / bpm
        var n = 0
        while true {
            let start = Int(((firstBeat + Double(n) * spb) * sr).rounded())
            if start + 800 >= frames { break }
            let level = n % 32 == 0 ? accent.phrase : (n % 4 == 0 ? accent.bar : accent.beat)
            for k in 0..<720 {                            // 15 ms
                let t = Double(k) / sr
                let attack = min(1, t / 0.0005)
                let decay = t < 0.012 ? 1 : max(0, 1 - (t - 0.012) / 0.003)
                l[start + k] += level * Float(attack * decay * sin(2 * Double.pi * markerHz * t))
            }
            n += 1
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 2, interleaved: false)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b3-\(UUID().uuidString).wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<2 { for i in 0..<frames { buffer.floatChannelData![ch][i] = l[i] } }
        try file.write(from: buffer)
        return url
    }

    /// Amplitude of `hz` in a 5 ms window starting at each sample (demodulation + boxcar).
    private func amplitude(_ x: [Float], hz: Double) -> [Float] {
        let n = x.count
        var pi = [Double](repeating: 0, count: n + 1), pq = pi
        for i in 0..<n {
            let ph = 2 * Double.pi * hz * Double(i) / sr
            pi[i + 1] = pi[i] + Double(x[i]) * cos(ph)
            pq[i + 1] = pq[i] + Double(x[i]) * sin(ph)
        }
        let w = 240
        var out = [Float](repeating: 0, count: n)
        if n > w { for i in 0..<(n - w) { out[i] = Float(2 / Double(w) * hypot(pi[i + w] - pi[i], pq[i + w] - pq[i])) } }
        return out
    }

    /// Peak amplitude and onset frame (first crossing of half the peak, +bias of the 5 ms window) of the burst
    /// nearest `center` within +-`radius` frames.
    private func burst(_ amp: [Float], near center: Int, radius: Int) -> (peak: Float, onset: Int)? {
        let lo = max(0, center - radius), hi = min(amp.count - 1, center + radius)
        guard lo < hi else { return nil }
        var peak: Float = 0
        for i in lo...hi { peak = max(peak, amp[i]) }
        guard peak > 0.02 else { return nil }
        for i in lo...hi where amp[i] >= peak * 0.5 { return (peak, i) }
        return nil
    }

    func testThreeTrackLocalSetOnTheRealEngineMeetsR1R3R8() async throws {
        let sec = 70.0
        let markers = [1000.0, 2500.0, 4500.0]
        let specs: [(bpm: Double, first: Double, key: String)] = [(128, 0.20, "8A"), (126, 0.31, "9A"), (127, 0.12, "9A")]
        let host = EngineHost()
        let provider = FakeAnalysis()
        let fakeQueue = FakeQueue()
        var settings = AutopilotSettings()
        settings.style = .classic
        settings.prerollSeconds = 10
        let controller = AutopilotController(queue: QueueModel(), settings: settings, queueAccess: fakeQueue)
        controller.host = host
        controller.analysis = provider
        for (i, spec) in specs.enumerated() {
            let url = try writeTrack(bpm: spec.bpm, firstBeat: spec.first, seconds: sec, markerHz: markers[i], bassHz: 50 + 6 * Double(i))
            let item = QueueItem(source: .local(path: url.path), title: "T\(i)", artist: "A\(i)", durationSeconds: sec)
            fakeQueue.items.append(item)
            provider.cache[item.trackID] = makeAnalysis(bpm: spec.bpm, key: spec.key, duration: sec, firstBeat: spec.first)
        }

        func step() async {
            host.render(seconds: 0.1)
            controller.tick()
            for _ in 0..<6 { await Task.yield() }
        }
        controller.start()
        for _ in 0..<6 { await Task.yield() }
        await step()
        XCTAssertTrue(host.isPlaying(.a))

        // Transition 1 (A -> B): jump near the mix point so the test only renders what it measures.
        host.engine.localPlayer(for: .a).seek(to: 38)
        var guardSteps = 0
        while host.armed.count < 1 && guardSteps < 600 { await step(); guardSteps += 1 }
        XCTAssertEqual(host.armed.count, 1, "armed (phase \(controller.phase))")
        guardSteps = 0
        while !(host.isPlaying(.b) && !host.isPlaying(.a) && !host.engine.transitionStatus().isActive) && guardSteps < 600 {
            await step(); guardSteps += 1
        }
        XCTAssertTrue(host.isPlaying(.b) && !host.isPlaying(.a), "B took over; phase \(controller.phase)")
        await step()

        // Transition 2 (B -> C).
        host.engine.localPlayer(for: .b).seek(to: 41)
        guardSteps = 0
        while host.armed.count < 2 && guardSteps < 600 { await step(); guardSteps += 1 }
        XCTAssertEqual(host.armed.count, 2)
        guardSteps = 0
        while !(host.isPlaying(.a) && !host.isPlaying(.b) && !host.engine.transitionStatus().isActive) && guardSteps < 600 {
            await step(); guardSteps += 1
        }
        XCTAssertTrue(host.isPlaying(.a) && !host.isPlaying(.b))
        for _ in 0..<15 { await step() }
        XCTAssertEqual(fakeQueue.played.count, 3, "all three tracks played")

        // ---- Measurements on the rendered master output ----
        let out = host.left
        let amps = markers.map { amplitude(out, hz: $0) }
        var worstAlignmentMs = 0.0
        var worstPhraseMs = 0.0
        var report: [String] = []
        for (t, arm) in host.armed.enumerated() {
            let outTrack = t, inTrack = t + 1
            XCTAssertEqual(arm.recipe.kind, .eqBlend)
            XCTAssertEqual(arm.recipe.lengthBeats, 16)
            let spbOut = 60 / specs[outTrack].bpm
            let idx0 = (arm.position + Double(Int64(arm.startFrame) - Int64(arm.frame)) / sr * arm.rate - specs[outTrack].first) / spbOut
            // R1: the outgoing downbeat at the start frame is a phrase boundary (multiple of 32 beats).
            XCTAssertEqual(idx0, idx0.rounded(), accuracy: 2e-4, "transition \(t) starts on a beat")
            XCTAssertEqual(Int(idx0.rounded()) % 32, 0, "R1: transition \(t) starts on a phrase boundary (beat \(idx0))")
            let fpb = arm.framesPerBeat
            let start = Int(arm.startFrame)
            // The phrase accent of the outgoing deck is where the transition starts (not a neighbouring beat).
            let a0 = try XCTUnwrap(burst(amps[outTrack], near: start, radius: Int(fpb / 2)), "outgoing burst at beat 0")
            let aPrev = try XCTUnwrap(burst(amps[outTrack], near: start - Int(fpb), radius: Int(fpb / 2)))
            XCTAssertGreaterThan(a0.peak, aPrev.peak * 1.4, "the burst at beat 0 is the phrase accent")
            worstPhraseMs = max(worstPhraseMs, abs(Double(a0.onset - start)) / sr * 1000)

            // R3: the two decks' beats coincide while both are at full level (beats 4...7 of a 16-beat blend).
            for k in 4..<8 {
                let expected = start + Int((Double(k) * fpb).rounded())
                let a = try XCTUnwrap(burst(amps[outTrack], near: expected, radius: Int(fpb / 2)), "A beat \(k)")
                let b = try XCTUnwrap(burst(amps[inTrack], near: expected, radius: Int(fpb / 2)), "B beat \(k)")
                let ms = abs(Double(b.onset - a.onset)) / sr * 1000
                worstAlignmentMs = max(worstAlignmentMs, ms)
                report.append(String(format: "t%d k%d dA=%.2fms dB=%.2fms", t, k, Double(a.onset - expected) / sr * 1000, Double(b.onset - expected) / sr * 1000))
                // R2: downbeat on downbeat: beat 4 carries the bar accent on both decks, beat 5 does not.
                if k == 4 {
                    let a5 = try XCTUnwrap(burst(amps[outTrack], near: expected + Int(fpb), radius: Int(fpb / 2)))
                    let b5 = try XCTUnwrap(burst(amps[inTrack], near: expected + Int(fpb), radius: Int(fpb / 2)))
                    XCTAssertGreaterThan(a.peak, a5.peak * 1.3, "A downbeat")
                    XCTAssertGreaterThan(b.peak, b5.peak * 1.3, "B downbeat lands on A's downbeat (R2)")
                }
            }
        }
        print("B3 e2e: worst beat misalignment \(worstAlignmentMs) ms, worst phrase-start offset \(worstPhraseMs) ms\n" + report.joined(separator: "\n"))
        XCTAssertLessThanOrEqual(worstAlignmentMs, 10, "R3: local<->local beat alignment <= 10 ms")

        // R8: no clicks. Outside the burst windows the output is just bass tones: max sample step stays tiny.
        var masked = [Bool](repeating: false, count: out.count)
        for a in amps {
            for i in 0..<out.count where a[i] > 0.015 {
                for j in max(0, i - 96)...min(out.count - 1, i + 1200) { masked[j] = true }
            }
        }
        var maxStep: Float = 0
        var maxAt = 0
        var unmasked = 0
        for i in 1..<out.count where !masked[i] && !masked[i - 1] {
            unmasked += 1
            let d = abs(out[i] - out[i - 1])
            if d > maxStep { maxStep = d; maxAt = i }
        }
        print("B3 e2e: max unmasked sample step \(maxStep) at \(Double(maxAt) / sr) s over \(unmasked) samples")
        XCTAssertGreaterThan(unmasked, out.count / 3, "the click check must cover most of the render")
        XCTAssertLessThan(maxStep, 0.01, "R8: no steps in the sustained content (bass tones step <= 0.003)")
        controller.stop()
    }
}
