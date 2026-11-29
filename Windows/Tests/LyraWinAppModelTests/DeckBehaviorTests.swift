import XCTest
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// Local-file decks driven through the view model, with the real engine (no audio device: tests render offline).
final class DeckBehaviorTests: XCTestCase {

    // MARK: Load -> overview / BPM / history

    func testLocalLoadPublishesOverviewBPMAndHistory() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeClickTrack(named: "click120", bpm: 120, seconds: 24, in: box.directory)
        try await Self.loadOverview(box, url)
    }

    @MainActor
    private static func loadOverview(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)

        // Shown at once as a pending load: title from the file name, stopped, no duration yet.
        XCTAssertEqual(model.deckA.track?.title, "click120")
        XCTAssertEqual(model.deckA.duration, 0)
        XCTAssertFalse(model.deckA.isPlaying)

        await waitUntil(15, "local overview") { model.deckA.localOverview != nil }
        XCTAssertEqual(model.deckA.duration, 24, accuracy: 0.1)
        XCTAssertEqual(model.deckA.currentTime, 0, accuracy: 0.01)
        XCTAssertEqual(model.deckA.track?.source, .localFile(path: url.path))
        XCTAssertFalse(model.deckA.isPlaying, "autoPlay false cues the deck")
        XCTAssertTrue(model.deckA.isLocalMode)
        XCTAssertFalse(model.deckA.localOverview?.slices.isEmpty ?? true, "the waveform overview is there")
        XCTAssertTrue(model.statusMessage.hasPrefix("Cued Deck A at 00:00: "), model.statusMessage)

        // BPM from the file analysis (the overview estimate or the background analysis).
        await waitUntil(20, "detected BPM") { model.deckA.displayBPM > 0 }
        let bpm = model.deckA.displayBPM
        XCTAssertTrue([60.0, 120.0, 240.0].contains { abs(bpm - $0) < 2.0 }, "tempo \(bpm) should be 120 (or a half/double)")
        let item = QueueItem(source: .local(path: url.path), title: "click120", artist: "")
        let analysis = await model.analysisService.analyze(item)
        let grid = try XCTUnwrap(analysis?.grid)
        XCTAssertEqual(grid.bpm, 120, accuracy: 1.5)

        // History records the load.
        XCTAssertEqual(model.history.first?.track.id, url.path)
        XCTAssertEqual(model.engine.localPlayer(for: .a).isLoaded, true)
    }

    func testFailedLoadLeavesAnEmptyDeckWithAMessage() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let bad = box.directory.appendingPathComponent("not-audio.wav")
        try Data("this is not audio".utf8).write(to: bad)
        try await Self.failedLoad(box, bad)
    }

    @MainActor
    private static func failedLoad(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(10, "failure message") { model.statusMessage.hasPrefix("Failed to load not-audio.wav") }
        XCTAssertNil(model.deckA.track)
        XCTAssertNil(model.deckA.localOverview)
    }

    // MARK: Transport

    func testPlayPauseSeekRateAndKeyLockReachTheLocalPlayer() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeClickTrack(named: "click", bpm: 120, seconds: 24, in: box.directory)
        try await Self.transport(box, url)
    }

    @MainActor
    private static func transport(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "load") { model.deckA.localOverview != nil }
        let player = model.engine.localPlayer(for: .a)

        model.togglePlayPause(.a)
        XCTAssertTrue(model.deckA.isPlaying)
        XCTAssertTrue(player.isPlaying)
        model.togglePlayPause(.a)
        XCTAssertFalse(model.deckA.isPlaying)
        XCTAssertFalse(player.isPlaying)

        model.seek(.a, to: 10)
        XCTAssertEqual(model.deckA.currentTime, 10, accuracy: 0.001)
        XCTAssertEqual(player.currentTime, 10, accuracy: 0.25)
        model.seek(.a, to: -5)
        XCTAssertEqual(model.deckA.currentTime, 0, "seeks clamp at the start")

        model.setPlaybackRate(.a, rate: 1.2)
        XCTAssertEqual(player.playbackRate, 1.2, accuracy: 0.0001)
        XCTAssertEqual(model.deckA.playbackRate, 1.2, accuracy: 0.0001)
        model.setPlaybackRate(.a, rate: 5)
        XCTAssertEqual(player.playbackRate, 1.5, accuracy: 0.0001, "rate clamps to 0.5...1.5")
        model.setPlaybackRate(.a, rate: 0.1)
        XCTAssertEqual(player.playbackRate, 0.5, accuracy: 0.0001)

        XCTAssertFalse(model.keyLockEnabled)
        model.setKeyLock(true)
        XCTAssertTrue(model.keyLockEnabled)
        XCTAssertTrue(model.engine.localPlayer(for: .a).keyLockEnabled)
        XCTAssertTrue(model.engine.localPlayer(for: .b).keyLockEnabled)
        model.setKeyLock(false)
        XCTAssertFalse(model.engine.localPlayer(for: .a).keyLockEnabled)
    }

    // MARK: Mixer -> engine

    func testMixerParametersReachTheEngineAndChangeTheMaster() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeTone(named: "tone", seconds: 20, amplitude: 0.5, in: box.directory)
        try await Self.mixer(box, url)
    }

    @MainActor
    private static func mixer(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "load") { model.deckA.localOverview != nil }
        model.engine.setDeckMode(.a, isLocal: true)
        model.togglePlayPause(.a)

        func peak(frames: Int = 24_000) -> Float {
            let out = model.engine.renderOfflineForTesting(frames: frames)
            return max(out.left.map(abs).max() ?? 0, out.right.map(abs).max() ?? 0)
        }
        _ = peak()   // let the player's first buffers fill
        let open = peak()
        XCTAssertGreaterThan(open, 0.05, "deck A audible at unity")

        model.updateDeckParams(.a) { $0.channelFader = 0 }
        XCTAssertEqual(model.liveDeckChannelParams(.a).channelFader, 0)
        XCTAssertEqual(model.deckA.params.channelFader, 0)
        XCTAssertLessThan(peak(), 0.001, "channel fader down silences the deck")

        model.updateDeckParams(.a) { $0.channelFader = 1 }
        XCTAssertGreaterThan(peak(), 0.05)

        model.updateMasterParams { $0.crossfader = 1 }   // fully to deck B (nothing playing there)
        XCTAssertEqual(model.liveMasterMixerParams().crossfader, 1)
        XCTAssertEqual(model.masterParams.crossfader, 1)
        XCTAssertLessThan(peak(), 0.001, "crossfader on the other side silences deck A")

        model.updateMasterParams { $0.crossfader = -1; $0.masterVolume = 0 }
        XCTAssertLessThan(peak(), 0.001, "master volume 0 silences the master")
        model.updateMasterParams { $0.masterVolume = 1 }
        XCTAssertGreaterThan(peak(), 0.05)

        // Live (drag) updates reach the engine at once but publish to the UI only when final or discrete.
        model.updateDeckParamsLive(.a, isFinal: false) { $0.eqLow = -12 }
        XCTAssertEqual(model.liveDeckChannelParams(.a).eqLow, -12)
        XCTAssertNotEqual(model.deckA.params.eqLow, -12, "not published while dragging")
        model.updateDeckParamsLive(.a, isFinal: true) { $0.eqLow = -12 }
        XCTAssertEqual(model.deckA.params.eqLow, -12)
    }

    // MARK: Cues, recording, devices

    func testHotCuesAreSetTriggeredClearedAndRemembered() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeClickTrack(named: "cues", bpm: 120, seconds: 24, in: box.directory)
        try await Self.cueScenario(box, url)
    }

    @MainActor
    private static func cueScenario(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "load") { model.deckA.localOverview != nil }
        model.seek(.a, to: 8)
        model.triggerHotCue(.a, slot: 2)                       // empty slot: sets the cue at the playhead
        XCTAssertEqual(model.deckA.hotCues[2]?.positionSeconds ?? -1, 8, accuracy: 0.3)
        model.seek(.a, to: 1)
        model.triggerHotCue(.a, slot: 2)                       // set slot: jumps there and plays
        XCTAssertEqual(model.deckA.currentTime, model.deckA.hotCues[2]?.positionSeconds ?? -1, accuracy: 0.001)
        XCTAssertTrue(model.engine.localPlayer(for: .a).isPlaying)

        let again = StudioViewModel(environment: .isolated(directory: box.directory))
        again.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "reload") { again.deckA.localOverview != nil }
        XCTAssertNotNil(again.deckA.hotCues[2], "cues are remembered per track")
        again.clearHotCue(.a, slot: 2)
        XCTAssertNil(again.deckA.hotCues[2])
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testRecordingTheMasterWritesAWavAndPublishesState() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeTone(named: "rec", seconds: 10, in: box.directory)
        try await Self.recordingScenario(box, url)
    }

    @MainActor
    private static func recordingScenario(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        let pump = OfflinePump(engine: model.engine, speed: 2)
        defer { pump.stop(); model.shutdown() }
        model.loadLocalFile(deck: .a, url: url, autoPlay: true, startAt: 0)
        await waitUntil(15, "load") { model.deckA.localOverview != nil }

        model.toggleRecording()
        XCTAssertTrue(model.isRecording)
        try await Task.sleep(nanoseconds: 600_000_000)
        model.toggleRecording()
        XCTAssertFalse(model.isRecording)
        let saved = try XCTUnwrap(model.lastRecordingURL)
        defer { try? FileManager.default.removeItem(at: saved) }   // the engine's recorder writes into the user's recordings folder
        XCTAssertEqual(saved.pathExtension, "wav")
        let size = (try? FileManager.default.attributesOfItem(atPath: saved.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 44 + 48_000, "audio was written")
        XCTAssertEqual(model.statusMessage, "Recording saved: \(saved.lastPathComponent)")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testOutputDevicesAreListedFromWASAPIWithADefault() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.deviceScenario(box)
    }

    @MainActor
    private static func deviceScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.refreshAudioDevices()
        guard !model.outputDevices.isEmpty else { throw XCTSkip("no render endpoint on this machine") }
        let selected = try XCTUnwrap(model.selectedMasterDeviceID)
        XCTAssertTrue(model.outputDevices.contains { $0.id == selected })
        XCTAssertNil(model.selectedCueDeviceID)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Start / shutdown

    func testStartAndShutdownAreCleanAndIdempotent() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.startStop(box)
    }

    @MainActor
    private static func startStop(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let lifecycle = StudioAppLifecycle(viewModel: model)
        let notified = Counter()
        let observer = NotificationCenter.default.addObserver(forName: .lyraWillTerminate, object: nil, queue: nil) { _ in notified.value += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        lifecycle.applicationDidFinishLaunching()
        XCTAssertNotNil(model.autopilot)
        model.start()   // a second start is ignored
        lifecycle.applicationWillTerminate()
        lifecycle.applicationWillTerminate()
        XCTAssertEqual(notified.value, 1)
        XCTAssertFalse(model.deckA.isAgentConnected)
        XCTAssertTrue(model.queue.items.isEmpty, "quitting clears the queue")
    }

    // MARK: Settings persistence

    func testSettingsPersistAcrossViewModels() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.settingsRoundTrip(box)
    }

    @MainActor
    private static func settingsRoundTrip(_ box: Sandbox) async throws {
        let first = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(first.statusMessage, "Ready — Load a YT Music or local track")
        first.updateSettings { $0.autoPlayOnLoad = true; $0.defaultStartOffsetSeconds = 12 }
        first.setInterfaceMode(.lite)
        first.setTutorialVoice(.male)

        let second = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertTrue(second.settings.autoPlayOnLoad)
        XCTAssertEqual(second.settings.defaultStartOffsetSeconds, 12)
        XCTAssertEqual(second.settings.interfaceMode, .lite)
        XCTAssertEqual(second.settings.tutorialVoice, .male)
        XCTAssertEqual(second.lastTutorialVoice, .male, "the preference lives in UserDefaults (the isolated suite)")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
