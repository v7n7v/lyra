import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// Autopilot between two local decks through the view model (its `AutopilotDeckHost`), with the real engine
/// rendered offline by a background pump at 4x real time (no audio device).
final class AutopilotTests: XCTestCase {

    func testAutopilotRunsATransitionBetweenTwoLocalDecksAndSwapsThem() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let a = try TestAudio.writeClickTrack(named: "first - song", bpm: 120, seconds: 40, in: box.directory)
        let b = try TestAudio.writeClickTrack(named: "second - song", bpm: 124, seconds: 40, in: box.directory)
        try await Self.transitionScenario(box, a, b)
    }

    @MainActor
    private static func transitionScenario(_ box: Sandbox, _ a: URL, _ b: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()   // configures the autopilot; the isolated environment starts no audio output and no helpers
        let pump = OfflinePump(engine: model.engine, speed: 4)
        defer { pump.stop(); model.shutdown() }

        model.updateAutopilotSettings { settings in
            settings.style = .crossfade
            settings.preferredLengthBeats = 8
        }
        var phases: [AutopilotPhase] = []
        let token = model.autopilot.$phase.sink { phases.append($0) }
        defer { token.cancel() }
        // The faders follow the transition (overhaul): a picture of it published while it runs, then let go.
        var visuals: [TransitionVisualState] = []
        let visualToken = model.transitionVisual.$state.sink { if let state = $0 { visuals.append(state) } }
        defer { visualToken.cancel() }

        model.queue.append([
            QueueItem(source: .local(path: a.path), title: "song one", artist: "first"),
            QueueItem(source: .local(path: b.path), title: "song two", artist: "second")
        ])
        model.toggleAutopilot()
        XCTAssertTrue(model.autopilotIsEnabled)

        // The first queued track loads on a deck and plays.
        await waitUntil(60, "first track playing") {
            (model.deckA.isPlaying && model.deckA.track?.id == a.path) || (model.deckB.isPlaying && model.deckB.track?.id == a.path)
        }
        let first: DeckID = model.deckA.track?.id == a.path ? .a : .b
        let second: DeckID = first == .a ? .b : .a

        // The next track is pre-loaded on the idle deck; then the mix is asked for (skip = do it now).
        await waitUntil(90, "next track loaded on the idle deck") {
            model.deckState(second).track?.id == b.path && model.deckState(second).localOverview != nil
        }
        var skipped = 0
        await waitUntil(60, "transition started") {
            if !phases.contains(where: { if case .transitioning = $0 { return true } else { return false } }) {
                if skipped < 40 { model.skipAutopilot(); skipped += 1 }
                return false
            }
            return true
        }

        // It completes: the decks swap (the incoming deck plays, the outgoing one stops) and autopilot carries on.
        await waitUntil(90, "transition finished and decks swapped") {
            model.deckState(second).isPlaying && !model.deckState(first).isPlaying
        }
        XCTAssertEqual(model.deckState(second).track?.id, b.path)
        XCTAssertTrue(model.engine.localPlayer(for: second).isPlaying)
        XCTAssertFalse(model.engine.localPlayer(for: first).isPlaying)
        XCTAssertTrue(model.autopilotIsEnabled, "autopilot keeps running after the transition")
        XCTAssertGreaterThan(pump.takePeak(), 0.05, "the master carried audio through the mix")
        await waitUntil(30, "autopilot settles on the new deck") {
            if case .playing = model.autopilot.phase { return true }
            if case .preparing = model.autopilot.phase { return true }
            return false
        }
        XCTAssertGreaterThan(visuals.count, 2, "the transition visual published while the mix ran")
        XCTAssertTrue(visuals.allSatisfy { (0...1).contains($0.progress) })
        await waitUntil(10, "the transition visual is let go") { model.transitionVisual.state == nil }
        // The user's crossfader curve is handed back after the transition (the host restores it).
        XCTAssertNotEqual(model.liveMasterMixerParams().crossfaderCurve, .sharpCut)
        model.toggleAutopilot()
        XCTAssertFalse(model.autopilotIsEnabled)
    }

    func testMixNowTransitionsOnceWithAutopilotOff() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let a = try TestAudio.writeClickTrack(named: "mixnow-a", bpm: 120, seconds: 40, in: box.directory)
        let b = try TestAudio.writeClickTrack(named: "mixnow-b", bpm: 120, seconds: 40, in: box.directory)
        try await Self.mixNowScenario(box, a, b)
    }

    @MainActor
    private static func mixNowScenario(_ box: Sandbox, _ a: URL, _ b: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        let pump = OfflinePump(engine: model.engine, speed: 4)
        defer { pump.stop(); model.shutdown() }
        model.updateAutopilotSettings { $0.style = .crossfade; $0.preferredLengthBeats = 8 }

        model.loadLocalFile(deck: .a, url: a, autoPlay: true, startAt: 0)
        model.loadLocalFile(deck: .b, url: b, autoPlay: false, startAt: 0)
        await waitUntil(20, "both loaded") { model.deckA.localOverview != nil && model.deckB.localOverview != nil }
        await waitUntil(20, "mix now available") { model.mixNowAvailable }

        model.mixNow()
        XCTAssertTrue(model.isAutoTransitioning)
        await waitUntil(90, "one-shot mix finished") { !model.isAutoTransitioning }
        XCTAssertTrue(model.deckB.isPlaying)
        XCTAssertFalse(model.deckA.isPlaying)
        XCTAssertFalse(model.autopilotIsEnabled, "Mix now never turns autopilot on")
    }
}
