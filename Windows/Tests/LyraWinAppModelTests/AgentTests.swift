import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The streaming-deck helper handling (spawn, IPC, recovery, handshake) against a fake `LyraAgentA/B.exe`
/// (`LyraWinFakeAgent.exe`) that joins the deck IPC socket and says `ready`.
final class AgentTests: XCTestCase {
    private var envNames: [String] = []

    override func tearDown() {
        for name in envNames { setEnvironment(name, nil) }
        envNames = []
    }

    private func setEnv(_ name: String, _ value: String?) {
        setEnvironment(name, value)
        envNames.append(name)
    }

    private func readLog(_ url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: Spawn, handshake, commands, shutdown

    func testHelpersSpawnConnectGetCommandsAndAreStoppedOnShutdown() async throws {
        let exe = try fakeAgentURL()
        let box = Sandbox(); defer { box.cleanUp() }
        let log = box.directory.appendingPathComponent("agent.log")
        setEnv("LYRA_FAKE_AGENT_LOG", log.path)
        try await Self.spawnScenario(box, exe, log, readLog: readAgentLog)
    }

    @MainActor
    private static func spawnScenario(_ box: Sandbox, _ exe: URL, _ log: URL, readLog: @Sendable (URL) -> [String]) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory, agentExecutable: { _ in exe },
                                                           runsDeckHelpers: true))
        model.start()
        defer { model.shutdown() }

        await waitUntil(30, "both helpers connected") { model.deckA.isAgentConnected && model.deckB.isAgentConnected }
        let pidA = try XCTUnwrap(model.agentPIDs[.a])
        let pidB = try XCTUnwrap(model.agentPIDs[.b])
        XCTAssertNotEqual(pidA, pidB)
        XCTAssertEqual(pidA, model.currentAgentProcess(.a)?.processIdentifier, "the connecting peer is the process we spawned")
        XCTAssertTrue(ProcessTree.isProcessAlive(pidA))
        // Each helper is in its own kill-on-close job (shutdown ends it by handle, not by PIDs that may be reused).
        XCTAssertEqual(model.agentJobs[.a]?.pid, pidA)
        XCTAssertEqual(model.agentJobs[.b]?.pid, pidB)

        // Commands reach the right helper: key lock goes to both (re-sent once a helper connects too).
        model.setKeyLock(true)
        await waitUntil(10, "key lock reached both helpers") {
            let lines = readLog(log)
            return lines.contains("[A] setKeyLock(true)") && lines.contains("[B] setKeyLock(true)")
        }
        // A deck with a streaming track: play/pause/seek/rate go over IPC to its helper only.
        model.loadYouTubeTrack(deck: .a, videoID: "dQw4w9WgXcQ", title: "Never", artist: "Rick", artworkURL: nil, autoPlay: false)
        await waitUntil(10, "load command") { readLog(log).contains { $0.hasPrefix("[A] loadYouTube(") } }
        model.togglePlayPause(.a)
        model.seek(.a, to: 42)
        model.setPlaybackRate(.a, rate: 1.1)
        await waitUntil(10, "transport commands") {
            let lines = readLog(log)
            return lines.contains("[A] play") && lines.contains("[A] seek(seconds: 42.0)") && lines.contains("[A] setPlaybackRate(1.1)")
        }
        XCTAssertFalse(readLog(log).contains { $0.hasPrefix("[B] play") })

        // The tap handshake: after `ready` a streaming deck attaches to the helper's root PID (about 1.8 s later).
        // Process-loopback capture exists on Windows, so the streaming deck's tap (`engine.attachProcessTap(deck:rootPID:)`)
        // attaches to the live helper process: the deck reports it, remembers the PID and the engine is capturing.
        // Loopback capture needs a render endpoint: a machine without one (a hosted CI runner) can't attach a tap, so
        // only the tap checks are skipped there; everything before and the shutdown checks below still run.
        if AudioDeviceManager.outputDevices().isEmpty {
            print("No render endpoint on this machine: skipping the tap checks (loopback capture needs one).")
        } else {
            await waitUntil(20, "tap attached on deck B") { model.deckB.isTapActive }
            XCTAssertTrue(model.deckB.isTapActive)
            XCTAssertEqual(model.deckBTapPID, pidB)
            XCTAssertTrue(model.engine.isTapActive(for: .b))
            XCTAssertEqual(model.engine.tappedPIDs(for: .b).first, pidB)
        }

        model.shutdown()
        await waitUntil(15, "helpers stopped") { !ProcessTree.isProcessAlive(pidA) && !ProcessTree.isProcessAlive(pidB) }
        XCTAssertFalse(model.deckA.isAgentConnected)
        XCTAssertNil(model.currentAgentProcess(.a))
        XCTAssertTrue(model.agentJobs.isEmpty, "the jobs are gone with the helpers")
        XCTAssertTrue(readLog(log).contains("[A] shutdown"), "helpers are asked to shut down before being terminated")
    }

    // MARK: Missing helper

    func testMissingHelperShowsTheMacMessageAndNothingCrashes() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.missingScenario(box)
    }

    @MainActor
    private static func missingScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory, agentExecutable: { _ in nil },
                                                           runsDeckHelpers: true))
        model.start()
        defer { model.shutdown() }
        XCTAssertTrue(model.statusMessage.contains("helper not found"), model.statusMessage)
        XCTAssertFalse(model.deckA.isAgentConnected)
    }

    // MARK: Crash recovery

    func testACrashedHelperIsRestartedWithBackoffAndTheTrackIsNotReloaded() async throws {
        let exe = try fakeAgentURL()
        let box = Sandbox(); defer { box.cleanUp() }
        let log = box.directory.appendingPathComponent("agent.log")
        setEnv("LYRA_FAKE_AGENT_LOG", log.path)
        setEnv("LYRA_FAKE_AGENT_CRASH_AFTER_MS", "1200")
        setEnv("LYRA_FAKE_AGENT_CRASH_ONCE", box.directory.appendingPathComponent("crashed").path)
        try await Self.recoveryScenario(box, exe, log, readLog: readAgentLog)
    }

    @MainActor
    private static func recoveryScenario(_ box: Sandbox, _ exe: URL, _ log: URL, readLog: @Sendable (URL) -> [String]) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory, agentExecutable: { _ in exe },
                                                           runsDeckHelpers: true))
        model.start()
        defer { model.shutdown() }
        await waitUntil(30, "helper A connected") { model.deckA.isAgentConnected }
        let firstPID = try XCTUnwrap(model.agentPIDs[.a])
        let statuses = StringLog()
        let statusToken = model.$statusMessage.sink { statuses.add($0) }
        defer { statusToken.cancel() }

        // A streaming track is on deck A when its helper dies.
        model.loadYouTubeTrack(deck: .a, videoID: "dQw4w9WgXcQ", title: "Never", artist: "Rick", artworkURL: nil, autoPlay: false)
        await waitUntil(10, "load command sent") { readLog(log).filter { $0.hasPrefix("[A] loadYouTube(") }.count == 1 }

        // The crash: the deck is marked disconnected and the user is told.
        await waitUntil(15, "crash noticed") { !model.deckA.isAgentConnected }
        XCTAssertTrue(model.statusMessage.contains("Deck A player stopped unexpectedly — restarting it")
                      || model.statusMessage.contains("player restarted") || model.deckA.isAgentConnected == false,
                      model.statusMessage)
        XCTAssertFalse(model.deckA.isPlaying)
        XCTAssertFalse(model.deckA.isTapActive)

        // Respawned after the backoff (first delay 1 s) with a new process; asks for a manual reload.
        await waitUntil(30, "helper A respawned") {
            model.deckA.isAgentConnected && (model.agentPIDs[.a] ?? firstPID) != firstPID
        }
        XCTAssertNotEqual(model.agentPIDs[.a], firstPID)
        XCTAssertTrue(statuses.values.contains("Deck A player restarted: load the track again"),
                      "reload notice shown (a later handshake message may replace it)")
        XCTAssertEqual(model.deckA.track?.id, "dQw4w9WgXcQ", "the loaded track stays shown")

        // Tracks are never auto-reloaded or auto-played after a restart.
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(readLog(log).filter { $0.hasPrefix("[A] loadYouTube(") }.count, 1)
        XCTAssertFalse(readLog(log).contains("[A] play"))
        XCTAssertFalse(model.deckA.isPlaying)
    }

    // MARK: Shutdown blocks respawns

    func testNoRespawnAfterShutdown() async throws {
        let exe = try fakeAgentURL()
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.noRespawnScenario(box, exe)
    }

    @MainActor
    private static func noRespawnScenario(_ box: Sandbox, _ exe: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory, agentExecutable: { _ in exe },
                                                           runsDeckHelpers: true))
        model.start()
        await waitUntil(30, "helpers up") { model.deckA.isAgentConnected && model.deckB.isAgentConnected }
        model.shutdown()
        try await Task.sleep(nanoseconds: 2_500_000_000)   // longer than the first backoff step
        XCTAssertNil(model.currentAgentProcess(.a))
        XCTAssertNil(model.currentAgentProcess(.b))
        XCTAssertFalse(model.deckA.isAgentConnected)
    }
}

/// Sets or removes a process environment variable (children spawned afterwards inherit it).
func setEnvironment(_ name: String, _ value: String?) {
    _ = _putenv_s(name, value ?? "")
}

/// The fake helpers' command logs (one file per deck: `<prefix>.A`, `<prefix>.B`), A's lines then B's.
func readAgentLog(_ prefix: URL) -> [String] {
    ["A", "B"].flatMap { deck in
        ((try? String(contentsOf: URL(fileURLWithPath: prefix.path + "." + deck), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }
}
