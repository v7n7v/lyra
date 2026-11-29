import Foundation
import LyraCore
import XCTest

/// Runs the real `LyraAgentA.exe` (WebView2 and all) as a child process against a real `DeckIPCServer` and
/// checks the IPC contract and the lifetime rules. Needs the WebView2 runtime; touches no account and uses a
/// scratch browser profile. Uses deck A's socket, so it cannot run next to the Lyra app.
final class AgentProcessTests: XCTestCase {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AgentEvent] = []
        private(set) var disconnects = 0

        func add(_ event: AgentEvent) { lock.lock(); items.append(event); lock.unlock() }
        func noteDisconnect() { lock.lock(); disconnects += 1; lock.unlock() }
        var all: [AgentEvent] { lock.lock(); defer { lock.unlock() }; return items }
        var ready: Int32? {
            for case .ready(_, let pid) in all { return pid }
            return nil
        }
        var processLists: [[Int32]] {
            all.compactMap { if case .audioProcessesChanged(_, let pids) = $0 { return pids } else { return nil } }
        }
        var playbackStates: [AgentEvent] {
            all.filter { if case .playbackState = $0 { return true } else { return false } }
        }
    }

    private var server: DeckIPCServer?
    private var events = Events()
    private var children: [Process] = []
    private var scratch: URL!

    override func setUpWithError() throws {
        events = Events()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-agent-test-\(UUID().uuidString)")
        let events = self.events
        let server = DeckIPCServer(socketPath: DeckID.a.socketPath, onEvent: { events.add($0) }, onDisconnect: { _ in events.noteDisconnect() })
        try server.start()
        self.server = server
    }

    override func tearDown() {
        server?.stop()
        for child in children where child.isRunning { child.terminate() }
        children = []
        try? FileManager.default.removeItem(at: scratch)
    }

    private func agentURL() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["LYRA_AGENT_EXE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        // .../Windows/Tests/LyraWinAgentTests/<file> -> .../Windows/.build/<triple>/debug/LyraAgentA.exe
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { directory.deleteLastPathComponent() }
        let build = directory.appendingPathComponent(".build")
        let triples = (try? FileManager.default.contentsOfDirectory(atPath: build.path)) ?? []
        for triple in triples {
            for configuration in ["debug", "release"] {
                let candidate = build.appendingPathComponent(triple).appendingPathComponent(configuration).appendingPathComponent("LyraAgentA.exe")
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        throw XCTSkip("LyraAgentA.exe not found; build the Windows package first or set LYRA_AGENT_EXE")
    }

    private func launchAgent(parentPID: Int32) throws -> Process {
        let process = Process()
        process.executableURL = try agentURL()
        process.arguments = ["--deck", "A", "--parent-pid", String(parentPID)]
        var environment = ProcessInfo.processInfo.environment
        environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.path
        process.environment = environment
        try process.run()
        children.append(process)
        server?.expectPeer(pid: process.processIdentifier)
        return process
    }

    /// A process that only waits, standing in for the Lyra app.
    private func launchStandInParent() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\ping.exe")
        process.arguments = ["-n", "120", "127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        children.append(process)
        return process
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) -> TimeInterval? {
        let start = Date()
        return wait(timeout: timeout) { !process.isRunning } ? Date().timeIntervalSince(start) : nil
    }

    func testHandshakeStateAndShutdown() throws {
        let agent = try launchAgent(parentPID: ProcessInfo.processInfo.processIdentifier)
        XCTAssertTrue(wait(timeout: 30) { events.ready != nil }, "ready never arrived")
        XCTAssertEqual(events.ready, agent.processIdentifier)

        // audioProcessesChanged right after ready; the tree starts at the helper itself.
        XCTAssertTrue(wait(timeout: 10) { !events.processLists.isEmpty })
        XCTAssertEqual(events.processLists.first?.first, agent.processIdentifier)

        // requestState answers with a playbackState (even for an idle page).
        server?.send(.requestState)
        XCTAssertTrue(wait(timeout: 30) { !events.playbackStates.isEmpty }, "no playbackState after requestState")
        if case .playbackState(let deck, let isPlaying, _, _, let rate, _, _, _, _, let service)? = events.playbackStates.first {
            XCTAssertEqual(deck, .a)
            XCTAssertFalse(isPlaying)
            XCTAssertEqual(rate, 1.0)
            XCTAssertEqual(service, .youtubeMusic)
        }

        // The WebView2 browser appears as descendants once the page loads.
        _ = wait(timeout: 15) { (events.processLists.last?.count ?? 0) > 1 }
        XCTAssertGreaterThan(events.processLists.last?.count ?? 0, 1, "msedgewebview2 children expected in the process tree")

        server?.send(.shutdown)
        let took = waitForExit(agent, timeout: 15)
        XCTAssertNotNil(took, "the helper did not exit after shutdown")
        XCTAssertEqual(agent.terminationStatus, 0)
    }

    func testExitsAboutThreeSecondsAfterTheLinkDrops() throws {
        let agent = try launchAgent(parentPID: ProcessInfo.processInfo.processIdentifier)
        XCTAssertTrue(wait(timeout: 30) { events.ready != nil })
        server?.stop()
        let dropped = Date()
        let took = waitForExit(agent, timeout: 15)
        XCTAssertNotNil(took, "the helper outlived its studio")
        let seconds = Date().timeIntervalSince(dropped)
        XCTAssertGreaterThan(seconds, 2.5, "must wait about 3 s before giving up")
        XCTAssertLessThan(seconds, 8)
        XCTAssertEqual(agent.terminationStatus, 0)
    }

    func testExitsWhenTheParentDies() throws {
        let parent = try launchStandInParent()
        let agent = try launchAgent(parentPID: parent.processIdentifier)
        XCTAssertTrue(wait(timeout: 30) { events.ready != nil })
        XCTAssertTrue(agent.isRunning)
        parent.terminate()
        // The link is still up, so this is the parent watch, not the 3 s link rule.
        let took = waitForExit(agent, timeout: 6)
        XCTAssertNotNil(took, "the helper outlived its parent")
        XCTAssertLessThan(took ?? 99, 2.5)
        XCTAssertEqual(agent.terminationStatus, 0)
    }

    func testExitsImmediatelyWhenTheParentIsAlreadyGone() throws {
        let parent = try launchStandInParent()
        let pid = parent.processIdentifier
        parent.terminate()
        parent.waitUntilExit()
        let agent = try launchAgent(parentPID: pid)
        let took = waitForExit(agent, timeout: 15)
        XCTAssertNotNil(took, "an orphaned helper must not stay")
        XCTAssertEqual(agent.terminationStatus, 0)
    }
}
