import XCTest
import LyraCore
@testable import LyraDSPCore

// Sound pads (feature/sound-engine): the sampler rendered offline, and its place in the engine's master bus.

private let rate = 48000.0

/// Renders `frames` through the player in callbacks of `chunk` frames.
private struct Rendered {
    var left: [Float] = []
    var right: [Float] = []
    var cueLeft: [Float] = []
    var cueRight: [Float] = []
}

private func render(_ player: SoundPadPlayer, frames: Int, chunk: Int = 512) -> Rendered {
    var out = Rendered()
    var l = [Float](repeating: 0, count: chunk)
    var r = l, cl = l, cr = l
    var done = 0
    while done < frames {
        let n = min(chunk, frames - done)
        // Poison the buffers: a silent chunk must report false and a sounding one must overwrite everything.
        for i in 0..<chunk { l[i] = 9; r[i] = 9; cl[i] = 9; cr[i] = 9 }
        let active = player.render(frameCount: n, masterLeft: &l, masterRight: &r, cueLeft: &cl, cueRight: &cr)
        for i in 0..<n {
            out.left.append(active ? l[i] : 0)
            out.right.append(active ? r[i] : 0)
            out.cueLeft.append(active ? cl[i] : 0)
            out.cueRight.append(active ? cr[i] : 0)
        }
        done += n
    }
    return out
}

private func dc(_ value: Float, frames: Int) -> ([Float], [Float]) {
    ([Float](repeating: value, count: frames), [Float](repeating: value, count: frames))
}

private func makePlayer(volume: Float = 1) -> SoundPadPlayer { SoundPadPlayer(sampleRate: rate, volume: volume) }

final class SoundPadPlayerTests: XCTestCase {

    func testATriggerProducesAudioAndEndsWithTheSound() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 4800)   // 100 ms
        p.install(id: "s", left: l, right: r)
        XCTAssertTrue(p.trigger(id: "s", slot: 0, loopWhileHeld: false))
        let out = render(p, frames: 9600)
        XCTAssertEqual(out.left[2400], 0.5, accuracy: 1e-5)
        XCTAssertEqual(out.right[2400], 0.5, accuracy: 1e-5)
        XCTAssertEqual(out.left[8000], 0, "nothing after the sound ends")
        XCTAssertFalse(p.isSlotPlaying(0))
    }

    func testAnUnloadedSoundDoesNotTrigger() {
        let p = makePlayer()
        XCTAssertFalse(p.trigger(id: "missing", slot: 0, loopWhileHeld: false))
        XCTAssertFalse(p.trigger(id: "missing", slot: 99, loopWhileHeld: false))
        XCTAssertEqual(render(p, frames: 1024).left.max(), 0)
    }

    func testThreeMillisecondFadeInAndNoClickAtTheEnd() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 4800)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 1, loopWhileHeld: false)
        let out = render(p, frames: 6000)
        XCTAssertEqual(out.left[0], 0, "starts from silence")
        XCTAssertLessThan(out.left[72], 0.3, "still ramping half way through 3 ms")
        XCTAssertEqual(out.left[200], 0.5, accuracy: 1e-5)
        // The last ~3 ms ramps down to silence instead of cutting off.
        XCTAssertLessThan(out.left[4799], 0.01)
        let biggestStep = zip(out.left, out.left.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(biggestStep, 0.01, "no sample-to-sample jump anywhere")
    }

    func testAHoldableSoundLoopsWhileHeld() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 4800)
        p.install(id: "siren", left: l, right: r)
        p.trigger(id: "siren", slot: 2, loopWhileHeld: true)
        let out = render(p, frames: 48000)   // ten loops of the file
        XCTAssertTrue(out.left[300...].allSatisfy { abs($0 - 0.5) < 1e-5 }, "still sounding long after the file's length")
        XCTAssertTrue(p.isSlotPlaying(2))
    }

    func testANonHoldableSoundPlaysToItsEndEvenWhenReleased() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 9600)
        p.install(id: "boom", left: l, right: r)
        p.trigger(id: "boom", slot: 3, loopWhileHeld: false)
        _ = render(p, frames: 1000)
        p.release(slot: 3)
        let out = render(p, frames: 10000)
        XCTAssertEqual(out.left[3000], 0.5, accuracy: 1e-5, "the release changes nothing")
        XCTAssertEqual(out.left[9000], 0, accuracy: 1e-6)
    }

    func testReleasingALoopedSoundPlaysOnToTheEndOfTheFileWithoutAFade() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 24000)   // 0.5 s: the tail is under 1.5 s
        p.install(id: "horn", left: l, right: r)
        p.trigger(id: "horn", slot: 0, loopWhileHeld: true)
        _ = render(p, frames: 60000)         // looped past the end twice
        p.release(slot: 0)
        let out = render(p, frames: 30000)
        XCTAssertEqual(out.left[0], 0.5, accuracy: 1e-5, "no fade at the moment of release")
        XCTAssertEqual(out.left[1000], 0.5, accuracy: 1e-5)
        // It stops by itself at the end of the file: at most one file length later, and not before some of it played.
        let lastLoud = out.left.lastIndex { $0 > 0.01 } ?? 0
        XCTAssertLessThanOrEqual(lastLoud, 24000)
        XCTAssertGreaterThan(lastLoud, 0)
        XCTAssertFalse(p.isSlotPlaying(0))
    }

    func testALongTailAfterReleaseFadesOverSixtyMilliseconds() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 48000 * 4)   // 4 s with the whole file as the loop
        p.install(id: "pad", left: l, right: r)
        p.trigger(id: "pad", slot: 0, loopWhileHeld: true)
        _ = render(p, frames: 2000)
        p.release(slot: 0)
        let out = render(p, frames: 6000)
        XCTAssertEqual(out.left[0], 0.5, accuracy: 0.01, "starts from full level")
        XCTAssertLessThan(out.left[1440], 0.3, "half way down after 30 ms")
        XCTAssertTrue(out.left[3360...].allSatisfy { $0 == 0 }, "silent within 70 ms")
        XCTAssertFalse(p.isSlotPlaying(0))
        for pair in zip(out.left[..<2880], out.left[1..<2880]) { XCTAssertGreaterThanOrEqual(pair.0 + 1e-6, pair.1) }
    }

    /// intro 0.1 | loop 0.5 | tail 0.9, each 0.1 s.
    private func installSectioned(_ p: SoundPadPlayer) {
        var s = [Float](repeating: 0.1, count: 4800)
        s += [Float](repeating: 0.5, count: 4800)
        s += [Float](repeating: 0.9, count: 4800)
        p.install(id: "sec", left: s, right: s)
    }

    func testLoopPointsLoopTheMarkedSectionWhileHeldThenPlayTheTail() {
        let p = makePlayer()
        installSectioned(p)
        p.trigger(id: "sec", slot: 4, loopWhileHeld: true, loopStart: 0.1, loopEnd: 0.2)
        let held = render(p, frames: 24000)
        XCTAssertEqual(held.left[2000], 0.1, accuracy: 1e-5, "the intro plays once")
        XCTAssertTrue(held.left[5000...].allSatisfy { abs($0 - 0.5) < 1e-5 }, "then only the loop section, never the tail")
        p.release(slot: 4)
        let after = render(p, frames: 14000)
        XCTAssertEqual(after.left[0], 0.5, accuracy: 1e-5, "released: no fade")
        XCTAssertGreaterThan(after.left.filter { abs($0 - 0.9) < 1e-5 }.count, 4000, "the tail past the loop plays")
        XCTAssertEqual(after.left[13000], 0, accuracy: 1e-6, "and the sound ends")
    }

    /// intro 0.1 s | loop 1.0 s | tail 0.9 s (siren-dub's shape): the tail is under 1.5 s, but loop + tail is not.
    private func installSiren(_ p: SoundPadPlayer) {
        var s = [Float](repeating: 0.1, count: 4800)
        s += [Float](repeating: 0.5, count: 48000)
        s += [Float](repeating: 0.9, count: 43200)
        p.install(id: "siren", left: s, right: s)
    }

    func testReleasingInsideAnExplicitLoopPlaysTheFullDesignedTail() {
        // Released at several points of the loop: the tail after the loop is under 1.5 s, so it is never faded away.
        for heldFrames in [6000, 20000, 33333, 52000, 60000, 100000] {
            let p = makePlayer()
            installSiren(p)
            p.trigger(id: "siren", slot: 0, loopWhileHeld: true, loopStart: 0.1, loopEnd: 1.1)
            _ = render(p, frames: heldFrames)
            p.release(slot: 0)
            let out = render(p, frames: 120000)
            XCTAssertEqual(out.left[0], 0.5, accuracy: 1e-5, "released at \(heldFrames): no fade at the release")
            let tail = out.left.filter { abs($0 - 0.9) < 1e-5 }.count
            XCTAssertGreaterThan(tail, 43200 - 200, "released at \(heldFrames): the whole 0.9 s tail plays")
            XCTAssertFalse(p.isSlotPlaying(0))
        }
    }

    func testTheTailRuleMeasuresTheTailAfterTheLoopOrWhatIsLeftOfAWholeFileLoop() {
        XCTAssertEqual(SoundPadPlayer.tailFrames(frames: 144000, pos: 5000, loopEnd: 100800), 43200, "explicit loop: frames - loopEnd")
        XCTAssertEqual(SoundPadPlayer.tailFrames(frames: 144000, pos: 5000, loopEnd: 144000), 139000, "whole file: frames - pos")
        XCTAssertEqual(SoundPadPlayer.tailFrames(frames: 144000, pos: 143990, loopEnd: 144000), 10)
    }

    func testAQuickTapBeforeAQuantizedStartFollowsTheSameReleaseRule() {
        // A sound with an explicit loop and a short tail, tapped and released while waiting for the beat, plays on
        // through to the end with no fade, exactly as it would unquantized.
        let p = makePlayer()
        installSiren(p)
        p.trigger(id: "siren", slot: 0, loopWhileHeld: true, startDelayFrames: 4800, loopStart: 0.1, loopEnd: 1.1)
        _ = render(p, frames: 1000)
        p.release(slot: 0)
        let out = render(p, frames: 160000)
        let tail = out.left.filter { abs($0 - 0.9) < 1e-5 }.count
        XCTAssertGreaterThan(tail, 43200 - 200, "the full tail plays")
        XCTAssertEqual(out.left[3800 + 20000], 0.5, accuracy: 1e-5, "no 60 ms fade")
        XCTAssertFalse(p.isSlotPlaying(0))
    }

    func testAQuickTapOfAWholeFileLoopBeforeAQuantizedStartFadesALongTail() {
        // Whole-file loop, 4 s: unquantized, the 4 s tail is faded over 60 ms; quantized, the early release does too.
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 48000 * 4)
        p.install(id: "pad", left: l, right: r)
        p.trigger(id: "pad", slot: 0, loopWhileHeld: true, startDelayFrames: 4800)
        _ = render(p, frames: 1000)
        p.release(slot: 0)
        let out = render(p, frames: 12000)
        XCTAssertTrue(out.left[..<3800].allSatisfy { $0 == 0 }, "silent until the beat")
        XCTAssertGreaterThan(out.left[3800 + 100], 0.25, "it starts on the beat")
        XCTAssertLessThan(out.left[3800 + 1500], 0.35, "fading: a long tail is cut short")
        XCTAssertTrue(out.left[(3800 + 3200)...].allSatisfy { $0 == 0 }, "gone within ~70 ms of starting")
        XCTAssertFalse(p.isSlotPlaying(0))
    }

    func testBadLoopPointsFallBackToTheWholeFile() {
        let whole = SoundPadPlayer.loopRange(frames: 48000, sampleRate: rate, start: nil, end: nil)
        XCTAssertEqual(whole.start, 0); XCTAssertEqual(whole.end, 48000)
        let inverted = SoundPadPlayer.loopRange(frames: 48000, sampleRate: rate, start: 0.8, end: 0.2)
        XCTAssertEqual(inverted.start, 0); XCTAssertEqual(inverted.end, 48000)
        let beyond = SoundPadPlayer.loopRange(frames: 48000, sampleRate: rate, start: 0.5, end: 9)
        XCTAssertEqual(beyond.start, 24000); XCTAssertEqual(beyond.end, 48000)
        let nan = SoundPadPlayer.loopRange(frames: 48000, sampleRate: rate, start: .nan, end: .infinity)
        XCTAssertEqual(nan.start, 0); XCTAssertEqual(nan.end, 48000)
    }

    func testSoundsVolumeScalesTheOutput() {
        let p = makePlayer(volume: 0.4)
        let (l, r) = dc(0.5, frames: 24000)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false)
        XCTAssertEqual(render(p, frames: 2000).left[1500], 0.2, accuracy: 1e-5)
        p.setVolume(0.8)
        _ = render(p, frames: 1024)   // the change ramps across one callback
        XCTAssertEqual(render(p, frames: 1000).left[500], 0.4, accuracy: 1e-5)
        p.setVolume(0)
        _ = render(p, frames: 1024)
        XCTAssertEqual(render(p, frames: 1000).left[500], 0, accuracy: 1e-6)
    }

    func testVolumeChangesRampWithoutAStep() {
        let p = makePlayer(volume: 1)
        let (l, r) = dc(0.5, frames: 48000)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false)
        _ = render(p, frames: 2048)
        p.setVolume(0)
        let out = render(p, frames: 2048, chunk: 1024)
        let biggestStep = zip(out.left, out.left.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(biggestStep, 0.001)
    }

    func testEightVoicesAreMixed() {
        let p = makePlayer()
        for slot in 0..<8 {
            let (l, r) = dc(0.05, frames: 48000)
            p.install(id: "s\(slot)", left: l, right: r)
            p.trigger(id: "s\(slot)", slot: slot, loopWhileHeld: false)
        }
        let out = render(p, frames: 4000)
        XCTAssertEqual(out.left[3000], 0.4, accuracy: 1e-4)
        XCTAssertEqual(out.right[3000], 0.4, accuracy: 1e-4)
        for slot in 0..<8 { XCTAssertTrue(p.isSlotPlaying(slot), "slot \(slot)") }
    }

    func testRetriggeringASlotRestartsItWithoutAClick() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 4800)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false)
        _ = render(p, frames: 3840)          // 80 ms in
        p.trigger(id: "s", slot: 0, loopWhileHeld: false)
        let out = render(p, frames: 6000)
        XCTAssertGreaterThan(out.left[3000], 0.4, "restarted: still sounding 62 ms later, past the original end")
        XCTAssertLessThan(out.left.max() ?? 0, 1.0)
        let biggestStep = zip(out.left, out.left.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(biggestStep, 0.01)
    }

    func testRetriggeringDuringAQuantizeWaitLeavesASingleHit() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 24000)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false, startDelayFrames: 4800)   // starts at frame 4800
        _ = render(p, frames: 1000)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false, startDelayFrames: 3800)   // the same beat again
        let out = render(p, frames: 8000)
        XCTAssertTrue(out.left[..<3800].allSatisfy { $0 == 0 }, "silent until the beat")
        XCTAssertEqual(out.left[3800 + 300], 0.5, accuracy: 1e-5, "one voice, not the old one fading under the new one")
        XCTAssertEqual(out.left[3800 + 3000], 0.5, accuracy: 1e-5)
    }

    func testStopAllSilencesWithinTenMilliseconds() {
        let p = makePlayer()
        for slot in 0..<4 {
            let (l, r) = dc(0.3, frames: 48000 * 2)
            p.install(id: "s\(slot)", left: l, right: r)
            p.trigger(id: "s\(slot)", slot: slot, loopWhileHeld: slot.isMultiple(of: 2))
        }
        _ = render(p, frames: 2000)
        p.stopAll()
        XCTAssertFalse(p.isSlotPlaying(0))
        let out = render(p, frames: 4000)
        XCTAssertTrue(out.left[480...].allSatisfy { $0 == 0 }, "nothing after 10 ms")
        XCTAssertTrue(out.right[480...].allSatisfy { $0 == 0 })
        XCTAssertEqual(render(p, frames: 2000).left.max(), 0)
    }

    func testStopAllAlsoCancelsAStartThatIsStillWaiting() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 4800)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false, startDelayFrames: 9600)
        _ = render(p, frames: 1000)
        p.stopAll()
        XCTAssertEqual(render(p, frames: 24000).left.max(), 0)
    }

    func testAQuantizedStartWaitsExactlyThatManyFrames() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 24000)
        p.install(id: "s", left: l, right: r)
        _ = render(p, frames: 1000)          // the player's clock has moved on
        p.trigger(id: "s", slot: 0, loopWhileHeld: false, startDelayFrames: 4800)
        let out = render(p, frames: 8000)    // 512-frame callbacks: 4800 is not a multiple
        XCTAssertTrue(out.left[..<4800].allSatisfy { $0 == 0 }, "silent until the beat")
        XCTAssertEqual(out.left[4800], 0, "the fade-in starts at the beat")
        XCTAssertGreaterThan(out.left[4800 + 100], 0.2)
        XCTAssertEqual(out.left[4800 + 300], 0.5, accuracy: 1e-5)
        XCTAssertTrue(p.isSlotPlaying(0))
    }

    func testReleasingBeforeAQuantizedStartStillPlaysTheTapOnce() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 3000)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: true, startDelayFrames: 4800)
        _ = render(p, frames: 1000)
        p.release(slot: 0)
        let out = render(p, frames: 12000)
        XCTAssertEqual(out.left[3800 + 500], 0.5, accuracy: 1e-5, "it starts on the beat")
        XCTAssertEqual(out.left[11000], 0, accuracy: 1e-6, "played once, not looped")
    }

    func testThePlayingMaskFollowsEachSlot() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 2400)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 5, loopWhileHeld: false)
        _ = render(p, frames: 512)
        XCTAssertTrue(p.isSlotPlaying(5))
        XCTAssertFalse(p.isSlotPlaying(4))
        XCTAssertFalse(p.isSlotPlaying(-1))
        XCTAssertFalse(p.isSlotPlaying(42))
        _ = render(p, frames: 4096)
        XCTAssertFalse(p.isSlotPlaying(5), "off when the sound ends")
    }

    func testMoreTriggersThanVoicesNeverCrash() {
        let p = makePlayer()
        let (l, r) = dc(0.01, frames: 48000)
        p.install(id: "s", left: l, right: r)
        for i in 0..<200 { p.trigger(id: "s", slot: i % 9, loopWhileHeld: i.isMultiple(of: 2)) }
        let out = render(p, frames: 8192)
        XCTAssertTrue(out.left.allSatisfy { $0.isFinite })
    }

    func testALoadedSoundCanBeReplacedWhileAVoiceStillPlaysIt() {
        let p = makePlayer()
        let (l, r) = dc(0.5, frames: 48000)
        p.install(id: "s", left: l, right: r)
        p.trigger(id: "s", slot: 0, loopWhileHeld: false)
        _ = render(p, frames: 512)
        let (l2, r2) = dc(0.25, frames: 100)
        p.install(id: "s", left: l2, right: r2)
        XCTAssertEqual(render(p, frames: 1024).left[512], 0.5, accuracy: 1e-5, "the playing voice keeps its audio")
        p.trigger(id: "s", slot: 1, loopWhileHeld: false)
        XCTAssertTrue(p.isLoaded(id: "s"))
    }
}

// MARK: - Inside the engine

final class SoundPadEngineTests: XCTestCase {
    private func engineWithSound(frames: Int = 48000, value: Float = 0.4) -> DualDeckAudioEngine {
        let engine = DualDeckAudioEngine()
        let (l, r) = dc(value, frames: frames)
        engine.installSoundForTesting(id: "s", left: l, right: r)
        engine.setSoundsVolume(1)
        return engine
    }

    func testASoundReachesTheMasterOutput() {
        let engine = engineWithSound()
        XCTAssertEqual(engine.renderOfflineForTesting(frames: 1024).left.max(), 0, "silent before the trigger")
        XCTAssertTrue(engine.triggerSound(id: "s", slot: 0, loopWhileHeld: false))
        let out = engine.renderOfflineForTesting(frames: 4096)
        let master = MasterMixerParams().masterVolume
        XCTAssertEqual(out.left[3000], 0.4 * master, accuracy: 1e-4)
        XCTAssertEqual(out.right[3000], 0.4 * master, accuracy: 1e-4)
        XCTAssertTrue(engine.isSoundSlotPlaying(0))
    }

    func testTheMasterVolumeAppliesToSounds() {
        let engine = engineWithSound(value: 0.4)
        var params = MasterMixerParams()
        params.masterVolume = 0.5
        engine.updateMasterParams(params)
        engine.triggerSound(id: "s", slot: 0, loopWhileHeld: false)
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertEqual(out.left[3000], 0.2, accuracy: 1e-4)
        params.masterVolume = 0
        engine.updateMasterParams(params)
        XCTAssertEqual(engine.renderOfflineForTesting(frames: 2048).left[1500], 0, accuracy: 1e-6)
    }

    func testTheSoundsVolumeAppliesInTheEngine() {
        let engine = engineWithSound(value: 0.4)
        engine.setSoundsVolume(0.5)
        var params = MasterMixerParams()
        params.masterVolume = 1
        engine.updateMasterParams(params)
        engine.triggerSound(id: "s", slot: 0, loopWhileHeld: false)
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertEqual(out.left[3000], 0.2, accuracy: 1e-4)
    }

    func testSoundsPassThroughTheMasterLimiter() {
        let engine = engineWithSound(value: 3)
        var params = MasterMixerParams()
        params.masterVolume = 1
        engine.updateMasterParams(params)
        engine.triggerSound(id: "s", slot: 0, loopWhileHeld: false)
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertLessThanOrEqual(out.left.max() ?? 0, 1.0)
        XCTAssertGreaterThan(out.left[3000], 0.9)
    }

    func testStopAllSoundsSilencesTheEngine() {
        let engine = engineWithSound()
        engine.triggerSound(id: "s", slot: 0, loopWhileHeld: true)
        _ = engine.renderOfflineForTesting(frames: 2048)
        engine.stopAllSounds()
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertTrue(out.left[600...].allSatisfy { $0 == 0 })
        XCTAssertFalse(engine.isSoundSlotPlaying(0))
    }

    func testATriggerForAnUnknownSoundOrSlotIsRefused() {
        let engine = engineWithSound()
        XCTAssertFalse(engine.triggerSound(id: "nope", slot: 0, loopWhileHeld: false))
        XCTAssertFalse(engine.triggerSound(id: "s", slot: 8, loopWhileHeld: false), "slot 8 is the preview's, not a pad's")
        XCTAssertFalse(engine.triggerSound(id: "s", slot: -1, loopWhileHeld: false))
    }

    func testAPreviewGoesToTheHeadphonesWhenACueOutputIsActive() {
        let engine = engineWithSound(value: 0.4)
        engine.setCueOutputActiveForTesting(true)
        XCTAssertTrue(engine.previewSound(id: "s"))
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertEqual(out.left.max(), 0, "silent on the master")
        let cue = engine.lastCueChunkForTesting(frames: 4096)
        XCTAssertGreaterThan(cue.left[300], 0.1, "audible on the cue bus")
    }

    func testAPreviewWithoutACueOutputPlaysQuietlyOnTheMaster() {
        let engine = engineWithSound(value: 0.4)
        var params = MasterMixerParams()
        params.masterVolume = 1
        engine.updateMasterParams(params)
        XCTAssertTrue(engine.previewSound(id: "s"))
        let out = engine.renderOfflineForTesting(frames: 4096)
        XCTAssertEqual(out.left[3000], 0.4 * DualDeckAudioEngine.previewMasterLevel, accuracy: 1e-4)
    }

    func testAMasterSoundAlsoReachesTheHeadphoneMasterMix() {
        let engine = engineWithSound(value: 0.4)
        engine.setCueOutputActiveForTesting(true)
        engine.triggerSound(id: "s", slot: 0, loopWhileHeld: false)
        _ = engine.renderOfflineForTesting(frames: 4096)
        let cue = engine.lastCueChunkForTesting(frames: 4096)
        let p = MasterMixerParams()
        XCTAssertEqual(cue.left[300], 0.4 * p.masterVolume * p.cueMasterMix * p.cueVolume, accuracy: 1e-4)
    }
}
