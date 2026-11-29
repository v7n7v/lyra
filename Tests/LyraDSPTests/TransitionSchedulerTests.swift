#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
import XCTest
import LyraCore
@testable import LyraDSP

/// Offline-render tests for the audio-clock transition scheduler. Both decks are local,
/// loaded from in-memory-generated sine/DC tracks (written to temp WAV files first).
final class TransitionSchedulerTests: XCTestCase {

    // MARK: - Fixtures

    private enum Track {
        case sine(freq: Double, amp: Float)
        case dc(Float)
    }

    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        tempFiles = []
        super.tearDown()
    }

    private func writeTrack(_ track: Track, seconds: Double) throws -> URL {
        let frames = Int(seconds * 48000)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wp3-\(UUID().uuidString).wav")
        tempFiles.append(url)
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<2 {
            let p = buffer.floatChannelData![ch]
            for i in 0..<frames {
                switch track {
                case .sine(let freq, let amp): p[i] = amp * Float(sin(2 * Double.pi * freq * Double(i) / 48000))
                case .dc(let level): p[i] = level
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// Engine with deck A (and optionally B) loaded; deck A is playing, deck B waits for the
    /// scheduler to start it.
    private func makeEngine(a: Track?, b: Track?, seconds: Double = 8,
                            paramsA: DeckChannelParams = DeckChannelParams(channelFader: 1),
                            paramsB: DeckChannelParams = DeckChannelParams(channelFader: 0),
                            master: MasterMixerParams = MasterMixerParams()) throws -> DualDeckAudioEngine {
        let engine = DualDeckAudioEngine()
        if let a {
            _ = try engine.loadLocalTrack(deck: .a, url: try writeTrack(a, seconds: seconds))
            engine.localPlayer(for: .a).isPlaying = true
        }
        if let b {
            _ = try engine.loadLocalTrack(deck: .b, url: try writeTrack(b, seconds: seconds))
        }
        engine.updateDeckParams(.a, paramsA)
        engine.updateDeckParams(.b, paramsB)
        engine.updateMasterParams(master)
        return engine
    }

    private func lane(_ target: AutomationTarget, _ pts: [(Double, Float, AutomationCurve)]) -> AutomationLane {
        AutomationLane(target: target, points: pts.map { AutomationPoint(beat: $0.0, value: $0.1, curve: $0.2) })
    }

    private func recipe(length: Double = 32, incomingStart: Double = -8, lanes: [AutomationLane] = [],
                        fx: [FXEvent] = [], tempo: TempoPlan = TempoPlan(incomingRate: 1)) -> TransitionRecipe {
        TransitionRecipe(kind: .eqBlend, lengthBeats: length, incomingEntryBeat: 0, incomingStartBeat: incomingStart,
                         requiresBeatMatch: true, tempo: tempo, lanes: lanes, fxEvents: fx, summary: "test")
    }

    /// The plan's reference 32-beat EQ blend (bass swap on beat 16).
    private func referenceEQBlend() -> TransitionRecipe {
        recipe(length: 32, incomingStart: -8, lanes: [
            lane(.channelFader(.incoming), [(-8, 0, .step), (0, 0, .linear), (8, 1, .easeInOut)]),
            lane(.eqLow(.incoming), [(-8, 0, .step), (16, 1, .step)]),
            lane(.eqHigh(.incoming), [(-8, 0.6, .step), (8, 0.6, .linear), (12, 1, .easeInOut)]),
            lane(.eqMid(.outgoing), [(12, 1, .step), (14, 0.6, .easeInOut), (16, 1, .easeInOut)]),
            lane(.eqLow(.outgoing), [(16, 0, .step)]),
            lane(.channelFader(.outgoing), [(16, 1, .step), (28, 0, .equalPower)]),
            lane(.eqHigh(.outgoing), [(16, 1, .step), (28, 0.5, .easeInOut)])
        ])
    }

    private let fpb: Double = 3000          // frames per beat (fast beats keep debug-build tests quick)

    // MARK: - Compile / curve unit tests

    func testRejectsUnusableRecipes() throws {
        let engine = DualDeckAudioEngine()
        XCTAssertFalse(engine.startTransition(recipe(length: 0), outgoing: .a, startFrame: 0, framesPerBeat: 3000))
        XCTAssertFalse(engine.startTransition(recipe(), outgoing: .a, startFrame: 0, framesPerBeat: 0))
        XCTAssertFalse(engine.startTransition(recipe(), outgoing: .a, startFrame: 0, framesPerBeat: .nan))
        XCTAssertFalse(engine.transitionStatus().isActive)
    }

    func testCurveShapes() {
        XCTAssertEqual(TransitionMath.shape(.linear, 0.3, rising: true), 0.3, accuracy: 1e-6)
        XCTAssertEqual(TransitionMath.shape(.easeInOut, 0.5, rising: true), 0.5, accuracy: 1e-6)
        XCTAssertEqual(TransitionMath.shape(.easeInOut, 0.1, rising: true), 0.028, accuracy: 1e-6)
        XCTAssertEqual(TransitionMath.shape(.exponential, 1, rising: true), 1, accuracy: 1e-5)
        XCTAssertEqual(TransitionMath.shape(.exponential, 0, rising: true), 0, accuracy: 1e-6)
        // Equal power: an incoming (sin) and outgoing (cos) gain pair keeps constant power.
        for u in stride(from: Float(0), through: 1, by: 0.05) {
            let incoming = 0 + (1 - 0) * TransitionMath.shape(.equalPower, u, rising: true)
            let outgoing = 1 + (0 - 1) * TransitionMath.shape(.equalPower, u, rising: false)
            XCTAssertEqual(incoming * incoming + outgoing * outgoing, 1, accuracy: 1e-5)
        }
    }

    func testCompileTurnsGainStepsIntoShortRampsEndingOnTheBeat() throws {
        let r = recipe(length: 8, incomingStart: 0, lanes: [
            lane(.channelFader(.outgoing), [(4, 0, .step)]),          // gain-like: 5 ms ramp
            lane(.eqLow(.outgoing), [(4, 0, .step)])                  // EQ: true step (EQ smooths itself)
        ])
        let compiled = try XCTUnwrap(CompiledTransition.compile(r, outgoing: .a, startFrame: 1000, framesPerBeat: 3000, sampleRate: 48000))
        let v = compiled.view
        let faderLane = v.lanes[Int(v.slotLane[TransitionSlot.slot(kind: TransitionSlot.kFader, role: 0)])]
        let fader = v.ramps[faderLane.first]
        XCTAssertEqual(fader.f1, 12000)
        XCTAssertEqual(fader.f1 - fader.f0, CompiledTransition.stepRampFrames)
        let eqLane = v.lanes[Int(v.slotLane[TransitionSlot.slot(kind: TransitionSlot.kLow, role: 0)])]
        let eq = v.ramps[eqLane.first]
        XCTAssertEqual(eq.f0, eq.f1)
        XCTAssertEqual(v.endRel, 24000)
        XCTAssertEqual(v.activationRel, 0, "nothing acts before beat 0, so the timeline starts there")
    }

    // MARK: - Reference EQ blend

    /// Crossfader reaches the midpoint within +-1 frame of the expected frame. Deck B plays DC
    /// through the linear (`smoothBlend`) crossfader so the output IS the crossfader position.
    func testCrossfaderMidpointWithinOneFrame() throws {
        let master = MasterMixerParams(crossfader: -1, crossfaderCurve: .smoothBlend, masterVolume: 1)
        let engine = try makeEngine(a: nil, b: .dc(0.5), paramsA: DeckChannelParams(channelFader: 1),
                                    paramsB: DeckChannelParams(channelFader: 1), master: master)
        let start: UInt64 = 30000
        let r = recipe(length: 32, incomingStart: -2, lanes: [
            lane(.crossfaderToIncoming, [(8, 0, .step), (24, 1, .linear)])
        ])
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: start, framesPerBeat: fpb))
        let total = Int(start) + Int(34 * fpb)
        let out = engine.renderOfflineForTesting(frames: total, callbackFrames: 477).left

        let ramp0 = Int(start) + Int(8 * fpb)
        let ramp1 = Int(start) + Int(24 * fpb)
        let midFrame = Double(start) + 16 * fpb
        let level: Float = 0.25          // 0.5 (DC) * 0.5 (share at the midpoint) * 1 (fader) * 1 (master)
        var crossing: Double?
        for i in (ramp0 + 100)..<(ramp1 - 100) where out[i] < level && out[i + 1] >= level {
            crossing = Double(i) + Double((level - out[i]) / (out[i + 1] - out[i]))
            break
        }
        let c = try XCTUnwrap(crossing, "crossfader never crossed the midpoint")
        XCTAssertEqual(c, midFrame, accuracy: 1.0, "midpoint at \(c), expected \(midFrame)")
        // Linearity of the per-sample interpolation: sample 1/4 and 3/4 of the way.
        let q1 = ramp0 + (ramp1 - ramp0) / 4, q3 = ramp0 + 3 * (ramp1 - ramp0) / 4
        XCTAssertEqual(out[q1], 0.5 * 0.25, accuracy: 2e-4)
        XCTAssertEqual(out[q3], 0.5 * 0.75, accuracy: 2e-4)
        XCTAssertEqual(out[ramp1 + 500], 0.5, accuracy: 2e-4)     // fully incoming afterwards
    }

    /// Low-EQ bass swap lands within one sub-chunk (128 frames) of its beat, every piece during
    /// the transition is <= 128 frames, and the outgoing/incoming swap happens on the same piece.
    func testBassSwapTimingAndSubChunkBound() throws {
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: .sine(freq: 110, amp: 0.5))
        engine.transitions.enableProbe(capacity: 20000)
        let start: UInt64 = 40000
        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: start, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: Int(start) + Int(34 * fpb), callbackFrames: 1000)

        let entries = engine.transitions.probeEntries()
        let swapFrame = start + UInt64(16 * fpb)
        let swapOut = try XCTUnwrap(entries.first { $0.a.eqLow < 0.5 })
        let activationFrame = start - UInt64(8 * fpb)
        let swapIn = try XCTUnwrap(entries.first { $0.frame >= activationFrame && $0.b.eqLow > 0.5 })
        XCTAssertGreaterThanOrEqual(swapOut.frame, swapFrame)
        XCTAssertLessThanOrEqual(swapOut.frame - swapFrame, 128, "bass swap late by \(swapOut.frame - swapFrame) frames")
        XCTAssertEqual(swapOut.frame, swapIn.frame, "both low EQs must swap on the same piece")

        let activation = start - UInt64(8 * fpb)
        let end = start + UInt64(32 * fpb)
        let during = entries.filter { $0.frame >= activation && $0.frame < end }
        XCTAssertFalse(during.isEmpty)
        XCTAssertLessThanOrEqual(during.map(\.frames).max() ?? 0, 128)
        // Pieces tile the timeline without gaps or overlaps.
        for (prev, next) in zip(during, during.dropFirst()) {
            XCTAssertEqual(prev.frame + UInt64(prev.frames), next.frame)
        }
        // Incoming deck started at its pre-roll beat.
        XCTAssertTrue(engine.localPlayer(for: .b).isPlaying)
    }

    /// No clicks: max |delta sample| over the whole blend stays below a threshold derived from the
    /// input sines (their own maximum slope, with 50% margin), and the signal is actually there.
    func testNoClicksDuringEQBlend() throws {
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: .sine(freq: 110, amp: 0.5))
        let start: UInt64 = 40000
        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: start, framesPerBeat: fpb))
        let total = Int(start) + Int(34 * fpb)
        let out = engine.renderOfflineForTesting(frames: total, callbackFrames: 512).left

        // Max slope of a*sin(2 pi f t): a*2 pi f / fs. Output <= master * (slopeA + slopeB).
        let master: Float = 0.9
        let slopeA = 0.5 * 2 * Float.pi * 80 / 48000
        let slopeB = 0.5 * 2 * Float.pi * 110 / 48000
        let threshold = 1.5 * master * (slopeA + slopeB)
        var maxDelta: Float = 0
        var peak: Float = 0
        for i in 20000..<total { maxDelta = max(maxDelta, abs(out[i] - out[i - 1])); peak = max(peak, abs(out[i])) }
        XCTAssertGreaterThan(peak, 0.2, "signal missing; the click check would be vacuous")
        XCTAssertLessThan(maxDelta, threshold, "max |delta| \(maxDelta) >= click threshold \(threshold)")
    }

    /// A `.step` on a fader is a ramp of >= 5 ms ending on the beat, not a sample-accurate jump.
    func testFaderStepIsRampedNotJumped() throws {
        let engine = try makeEngine(a: .sine(freq: 440, amp: 0.5), b: nil)
        let start: UInt64 = 20000
        let r = recipe(length: 8, incomingStart: 0, lanes: [lane(.channelFader(.outgoing), [(4, 0, .step)])])
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: start, framesPerBeat: fpb))
        let out = engine.renderOfflineForTesting(frames: Int(start) + Int(9 * fpb)).left
        let stepFrame = Int(start) + Int(4 * fpb)
        XCTAssertEqual(abs(out[stepFrame + 50]), 0, accuracy: 1e-5)          // silent on/after the beat
        XCTAssertGreaterThan(abs(out[stepFrame - 2000 - 5]) + abs(out[stepFrame - 2000 - 4]) + abs(out[stepFrame - 2000 - 3]), 0)
        var maxDelta: Float = 0
        for i in (stepFrame - 600)..<(stepFrame + 600) { maxDelta = max(maxDelta, abs(out[i] - out[i - 1])) }
        let sineSlope = 0.9 * 0.5 * 2 * Float.pi * 440 / 48000        // 0.0259
        let rampSlope = 0.9 * 0.5 / Float(CompiledTransition.stepRampFrames)   // 0.0019
        XCTAssertLessThan(maxDelta, sineSlope + 2 * rampSlope)
        // The gain really did fall over the ramp: it was audible just before the ramp.
        var peakBefore: Float = 0
        for i in (stepFrame - 800)..<(stepFrame - 300) { peakBefore = max(peakBefore, abs(out[i])) }
        XCTAssertGreaterThan(peakBefore, 0.3)   // 0.5 amp * 0.9 master * 0.707 centre crossfade
    }

    // MARK: - FX events

    func testFXEventLandsWithin128FramesOfItsFrame() throws {
        let engine = try makeEngine(a: .sine(freq: 440, amp: 0.5), b: nil)
        engine.transitions.enableProbe(capacity: 20000)
        let start: UInt64 = 20000
        let r = recipe(length: 16, incomingStart: 0, fx: [
            FXEvent(beat: 4.37, role: .outgoing, mode: .tapeDelay, enabled: true, beatFraction: 0.5),
            FXEvent(beat: 12, role: .outgoing, mode: nil, enabled: false, beatFraction: nil)
        ])
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: start, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: Int(start) + Int(17 * fpb), callbackFrames: 700)
        let entries = engine.transitions.probeEntries()

        let onFrame = Int64(start) + Int64((4.37 * fpb).rounded())
        let on = try XCTUnwrap(entries.first { $0.a.fxEnabled })
        XCTAssertGreaterThanOrEqual(Int64(on.frame) - onFrame, 0)
        XCTAssertLessThan(Int64(on.frame) - onFrame, 128)
        XCTAssertEqual(on.a.fxMode, .tapeDelay)
        XCTAssertEqual(on.a.fxBeatFraction, 0.5)
        XCTAssertFalse(on.b.fxEnabled, "incoming deck FX must be untouched")

        let offFrame = Int64(start) + Int64(12 * fpb)
        let off = try XCTUnwrap(entries.first { $0.frame >= UInt64(onFrame) + 128 && !$0.a.fxEnabled })
        XCTAssertGreaterThanOrEqual(Int64(off.frame) - offFrame, 0)
        XCTAssertLessThan(Int64(off.frame) - offFrame, 128)
        XCTAssertEqual(off.a.fxMode, .tapeDelay, "nil mode keeps the mode set by the earlier event")
    }

    // MARK: - Cancel / hold

    func testCancelHoldsValuesWithoutJump() throws {
        let master = MasterMixerParams(crossfader: -1, crossfaderCurve: .constantPower, masterVolume: 0.9)
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: .sine(freq: 110, amp: 0.5),
                                    paramsB: DeckChannelParams(channelFader: 1), master: master)
        engine.transitions.enableProbe(capacity: 20000)
        let start: UInt64 = 20000
        let r = recipe(length: 16, incomingStart: 0, lanes: [
            lane(.crossfaderToIncoming, [(0, 0, .linear), (16, 1, .linear)]),
            lane(.eqLow(.outgoing), [(0, 1, .linear), (16, 0, .linear)])
        ])
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: start, framesPerBeat: fpb))

        let before = Int(start) + Int(6.3 * fpb)
        var out = engine.renderOfflineForTesting(frames: before, callbackFrames: 512).left
        XCTAssertTrue(engine.transitionStatus().isActive)
        engine.cancelTransition()
        out += engine.renderOfflineForTesting(frames: 24000, callbackFrames: 512).left

        let status = engine.transitionStatus()
        XCTAssertFalse(status.isActive)
        XCTAssertFalse(status.finished, "a cancelled transition did not finish")
        let finals = try XCTUnwrap(status.finalParams)
        XCTAssertEqual(status.beat, 6.3, accuracy: 0.3)

        // Cancel takes effect on the next callback; the held value equals the lane value there.
        let entries = engine.transitions.probeEntries()
        let cancelEntry = try XCTUnwrap(entries.first { $0.frame >= UInt64(before) })
        let expectedShare = Float(Double(cancelEntry.frame - start) / (16 * fpb))
        XCTAssertEqual(finals.crossfader, -1 + 2 * expectedShare, accuracy: 1e-3)
        XCTAssertEqual(finals.outgoing.eqLow, 1 - expectedShare, accuracy: 1e-3)

        // Every piece after the cancel holds exactly that value; the one before it ends there.
        let after = entries.filter { $0.frame >= UInt64(before) }
        for e in after {
            XCTAssertEqual(e.crossStart, finals.crossfader, accuracy: 1e-6)
            XCTAssertEqual(e.crossEnd, finals.crossfader, accuracy: 1e-6)
            XCTAssertEqual(e.a.eqLow, finals.outgoing.eqLow, accuracy: 1e-6)
        }
        let lastRunning = try XCTUnwrap(entries.last { $0.frame < UInt64(before) })
        XCTAssertEqual(lastRunning.crossEnd, finals.crossfader, accuracy: 1e-3)

        // No audible step across the cancel point.
        var maxDelta: Float = 0
        for i in (before - 2000)..<(before + 2000) { maxDelta = max(maxDelta, abs(out[i] - out[i - 1])) }
        let threshold = 1.5 * 0.9 * (0.5 * 2 * Float.pi * 80 / 48000 + 0.5 * 2 * Float.pi * 110 / 48000)
        XCTAssertLessThan(maxDelta, threshold)

        // A new transition can be started after a cancel.
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: engine.engineFrame + 1000, framesPerBeat: fpb))
    }

    func testCancelWhileStillWaitingLeavesNothingBehind() throws {
        let engine = try makeEngine(a: .sine(freq: 440, amp: 0.5), b: nil)
        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: 500_000, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: 4800)
        let waiting = engine.transitionStatus()
        XCTAssertTrue(waiting.isActive)
        XCTAssertLessThan(waiting.beat, 0)
        engine.cancelTransition()
        _ = engine.renderOfflineForTesting(frames: 512)
        let status = engine.transitionStatus()
        XCTAssertFalse(status.isActive)
        XCTAssertFalse(status.finished)
        XCTAssertNil(status.finalParams, "nothing was captured, so there is nothing to freeze")
    }

    // MARK: - Completion, finalParams, status

    func testFinalParamsMatchLastLaneValuesAndStatusLifecycle() throws {
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: .sine(freq: 110, amp: 0.5))
        engine.transitions.enableProbe(capacity: 20000)
        XCTAssertEqual(engine.engineFrame, 0)
        let start: UInt64 = 40000
        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: start, framesPerBeat: fpb))
        XCTAssertFalse(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: start, framesPerBeat: fpb),
                       "a second transition must be refused while one is armed")

        _ = engine.renderOfflineForTesting(frames: Int(start) + Int(16.5 * fpb))
        let mid = engine.transitionStatus()
        XCTAssertTrue(mid.isActive)
        XCTAssertFalse(mid.finished)
        XCTAssertNil(mid.finalParams)
        XCTAssertEqual(mid.beat, 16.5, accuracy: 0.01)
        XCTAssertFalse(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: 0, framesPerBeat: fpb))

        _ = engine.renderOfflineForTesting(frames: Int(18 * fpb))
        XCTAssertEqual(engine.engineFrame, UInt64(Int(start) + Int(16.5 * fpb) + Int(18 * fpb)))
        let status = engine.transitionStatus()
        XCTAssertFalse(status.isActive)
        XCTAssertTrue(status.finished)
        XCTAssertEqual(status.beat, 32, accuracy: 1e-9)
        let f = try XCTUnwrap(status.finalParams)
        XCTAssertEqual(f.outgoing.channelFader, 0, accuracy: 1e-6)
        XCTAssertEqual(f.outgoing.eqLow, 0, accuracy: 1e-6)
        XCTAssertEqual(f.outgoing.eqMid, 1, accuracy: 1e-6)
        XCTAssertEqual(f.outgoing.eqHigh, 0.5, accuracy: 1e-6)
        XCTAssertEqual(f.incoming.channelFader, 1, accuracy: 1e-6)
        XCTAssertEqual(f.incoming.eqLow, 1, accuracy: 1e-6)
        XCTAssertEqual(f.incoming.eqHigh, 1, accuracy: 1e-6)
        XCTAssertEqual(f.crossfader, 0, accuracy: 1e-6, "no crossfader lane: baseline position is kept")
        // Finished is sticky until the next start, and finals stay available.
        XCTAssertEqual(engine.transitionStatus(), status)

        // The final state keeps being applied (no snap back to the pre-transition params).
        let tailEntries = engine.transitions.probeEntries().filter { $0.frame >= start + UInt64(33 * fpb) }
        XCTAssertFalse(tailEntries.isEmpty)
        for e in tailEntries {
            XCTAssertEqual(e.a.channelFader, 0, accuracy: 1e-6)
            XCTAssertEqual(e.b.channelFader, 1, accuracy: 1e-6)
            XCTAssertEqual(e.a.eqLow, 0, accuracy: 1e-6)
        }

        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .b, startFrame: engine.engineFrame, framesPerBeat: fpb),
                      "a new transition may start after completion")
        XCTAssertFalse(engine.transitionStatus().finished)
    }

    func testOutgoingDeckBMapsCrossfaderTowardDeckA() throws {
        let engine = try makeEngine(a: .dc(0.5), b: nil, paramsA: DeckChannelParams(channelFader: 1),
                                    paramsB: DeckChannelParams(channelFader: 1),
                                    master: MasterMixerParams(crossfader: 1, crossfaderCurve: .smoothBlend, masterVolume: 1))
        engine.localPlayer(for: .a).isPlaying = false     // A is the INCOMING deck here
        let r = recipe(length: 8, incomingStart: 0, lanes: [lane(.crossfaderToIncoming, [(0, 0, .step), (8, 1, .linear)])])
        XCTAssertTrue(engine.startTransition(r, outgoing: .b, startFrame: 20000, framesPerBeat: fpb))
        let out = engine.renderOfflineForTesting(frames: 20000 + Int(9 * fpb)).left
        XCTAssertTrue(engine.localPlayer(for: .a).isPlaying, "incoming deck A starts at incomingStartBeat")
        XCTAssertEqual(out[20000 + Int(4 * fpb)], 0.25, accuracy: 3e-4)   // half-way: A share 0.5 of DC 0.5
        XCTAssertEqual(out[20000 + Int(8 * fpb) + 600], 0.5, accuracy: 3e-4)
        let f = try XCTUnwrap(engine.transitionStatus().finalParams)
        XCTAssertEqual(f.crossfader, -1, accuracy: 1e-6)
    }

    // MARK: - Tempo / rates

    func testRateLanesLocalAndTapDecksAndReturnToNative() throws {
        let engine = try makeEngine(a: nil, b: .sine(freq: 110, amp: 0.5), seconds: 10)
        engine.setDeckMode(.a, isLocal: false)               // deck A is a (silent) tap deck
        let r = recipe(length: 16, incomingStart: 0,
                       lanes: [lane(.playbackRate(.outgoing), [(0, 1, .step), (16, 1.06, .linear)])],
                       tempo: TempoPlan(incomingRate: 1.03, returnToNativeBeats: 4))
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: 10000, framesPerBeat: fpb))

        _ = engine.renderOfflineForTesting(frames: 10000 + Int(8 * fpb))
        let mid = engine.transitionStatus()
        XCTAssertEqual(try XCTUnwrap(mid.requestedRates.outgoing), 1.03, accuracy: 0.002)
        XCTAssertNil(mid.requestedRates.incoming, "incoming is a local deck: the engine applies its rate itself")
        XCTAssertEqual(engine.localPlayer(for: .b).playbackRate, 1.03, accuracy: 1e-6)

        _ = engine.renderOfflineForTesting(frames: Int(8.5 * fpb))
        let end = engine.transitionStatus()
        XCTAssertTrue(end.finished)
        XCTAssertEqual(try XCTUnwrap(end.requestedRates.outgoing), 1.06, accuracy: 1e-5)
        // Return-to-native glide: half-way through 4 beats the rate is between 1.03 and 1.0.
        _ = engine.renderOfflineForTesting(frames: Int(1.5 * fpb))
        let glide = engine.localPlayer(for: .b).playbackRate
        XCTAssertLessThan(glide, 1.03)
        XCTAssertGreaterThan(glide, 1.0)
        _ = engine.renderOfflineForTesting(frames: Int(4 * fpb))
        XCTAssertEqual(engine.localPlayer(for: .b).playbackRate, 1.0, accuracy: 1e-9)
    }

    func testTempoRampBlendRampsOutgoingRate() throws {
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: nil, seconds: 10)
        let r = recipe(length: 16, incomingStart: 0, tempo: TempoPlan(incomingRate: 1, rampOutgoingToRate: 1.05))
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: 5000, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: 5000 + Int(8 * fpb))
        XCTAssertEqual(engine.localPlayer(for: .a).playbackRate, 1.025, accuracy: 0.002)
        _ = engine.renderOfflineForTesting(frames: Int(9 * fpb))
        XCTAssertEqual(engine.localPlayer(for: .a).playbackRate, 1.05, accuracy: 1e-6)
    }

    // MARK: - Late start and real-time safety

    func testStartFrameInThePastStartsImmediately() throws {
        let engine = try makeEngine(a: .sine(freq: 440, amp: 0.5), b: nil)
        _ = engine.renderOfflineForTesting(frames: 20000)
        let r = recipe(length: 4, incomingStart: 0, lanes: [lane(.channelFader(.outgoing), [(0, 1, .linear), (4, 0, .linear)])])
        XCTAssertTrue(engine.startTransition(r, outgoing: .a, startFrame: 100, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: 1024)
        let status = engine.transitionStatus()
        XCTAssertTrue(status.finished, "a start frame far in the past completes immediately")
        XCTAssertEqual(try XCTUnwrap(status.finalParams).outgoing.channelFader, 0, accuracy: 1e-6)
    }

    /// Rendering during a transition performs no heap allocation: the malloc block count change
    /// does not grow with the number of rendered frames/pieces (the hook's own fixed allocations
    /// cancel out between the two runs).
    func testRenderDuringTransitionDoesNotAllocate() throws {
        func blocksInUse() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.blocks_in_use)
        }
        let engine = try makeEngine(a: .sine(freq: 80, amp: 0.5), b: .sine(freq: 110, amp: 0.5))
        let start: UInt64 = 10000
        XCTAssertTrue(engine.startTransition(referenceEQBlend(), outgoing: .a, startFrame: start, framesPerBeat: fpb))
        _ = engine.renderOfflineForTesting(frames: Int(start) - Int(7.5 * fpb))   // activate, warm up
        _ = engine.renderOfflineForTesting(frames: 4096)

        let b0 = blocksInUse()
        _ = engine.renderOfflineForTesting(frames: 4096)
        let small = blocksInUse() - b0
        let b1 = blocksInUse()
        _ = engine.renderOfflineForTesting(frames: 4096 * 12)
        let large = blocksInUse() - b1
        XCTAssertLessThanOrEqual(large - small, 6, "block count grew with render length: small=\(small) large=\(large)")
    }
}
