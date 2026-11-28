#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import LyraCore

// Windows counterpart of LyraDSPTests/IPCHardeningTests (which needs Darwin sockets and is not built on Windows),
// plus ProcessTree coverage. Real AF_UNIX sockets under the per-user IPC directory; the test process itself plays
// the helper (its PID is the one the server is told to expect). This whole file compiles to nothing on macOS.

/// Thread-safe collector for server callbacks.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [AgentEvent] = []
    private var _disconnects: [Int32] = []

    var events: [AgentEvent] { lock.lock(); defer { lock.unlock() }; return _events }
    var disconnects: [Int32] { lock.lock(); defer { lock.unlock() }; return _disconnects }
    func add(_ event: AgentEvent) { lock.lock(); _events.append(event); lock.unlock() }
    func addDisconnect(_ pid: Int32) { lock.lock(); _disconnects.append(pid); lock.unlock() }
}

private let ownPID = Int32(truncatingIfNeeded: GetCurrentProcessId())

final class WindowsIPCTests: XCTestCase {
    private var socketPath = ""

    override func setUpWithError() throws {
        XCTAssertTrue(IPCSecurity.prepareSocketDirectory(), "per-user IPC directory must be creatable and owned by us")
        socketPath = IPCSecurity.socketDirectory
            .appendingPathComponent("t-\(UUID().uuidString.prefix(8)).sock").path
            .replacingOccurrences(of: "/", with: "\\")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    // MARK: Helpers

    private func makeServer(
        _ recorder: Recorder,
        onEvent: XCTestExpectation? = nil,
        onDisconnect: XCTestExpectation? = nil
    ) throws -> DeckIPCServer {
        onEvent?.assertForOverFulfill = false
        onDisconnect?.assertForOverFulfill = false
        let server = DeckIPCServer(socketPath: socketPath, onEvent: { event in
            recorder.add(event)
            onEvent?.fulfill()
        }, onDisconnect: { pid in
            recorder.addDisconnect(pid)
            onDisconnect?.fulfill()
        })
        try server.start()
        return server
    }

    /// Connects a raw client socket with a 5 s receive timeout.
    private func rawConnect() throws -> SOCKET {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(0x0202, &data), 0)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertNotEqual(fd, INVALID_SOCKET)
        var timeoutMs: DWORD = 5000
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutMs, Int32(MemoryLayout<DWORD>.size))

        var address = sockaddr_un()
        address.sun_family = ADDRESS_FAMILY(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        XCTAssertLessThan(bytes.count, capacity)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { dest in
                for (i, b) in bytes.enumerated() { dest[i] = CChar(bitPattern: b) }
                dest[bytes.count] = 0
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, Int32(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = Int32(WSAGetLastError())
            closesocket(fd)
            throw DeckIPCError.connectFailed(code)
        }
        return fd
    }

    private func readyFrame() throws -> Data {
        var data = try JSONEncoder().encode(AgentEvent.ready(deck: .a, pid: ownPID))
        data.append(0x0A)
        return data
    }

    @discardableResult
    private func write(_ fd: SOCKET, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let chunk = Int32(min(raw.count - offset, 1 << 20))
                let n = send(fd, raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self), chunk, 0)
                if n <= 0 { return false }
                offset += Int(n)
            }
            return true
        }
    }

    /// Blocks until the peer closes (`recv` returns 0 or fails other than by timeout). False on timeout.
    private func waitForPeerClose(_ fd: SOCKET) -> Bool {
        var byte: CChar = 0
        while true {
            let n = recv(fd, &byte, 1, 0)
            if n == 0 { return true }
            if n < 0 {
                let error = WSAGetLastError()
                return error != WSAETIMEDOUT && error != WSAEWOULDBLOCK
            }
        }
    }

    // MARK: Backoff

    func testBackoffDoublesFromOneSecondAndCapsAtThirty() {
        var backoff = HelperRestartBackoff()
        let delays = (0..<8).map { _ in backoff.nextDelay(afterUptime: 2) }
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30, 30])
        XCTAssertEqual(backoff.consecutiveFailures, 8)
    }

    func testBackoffStartsOverAfterAMinuteOfUptime() {
        var backoff = HelperRestartBackoff()
        _ = backoff.nextDelay(afterUptime: 0)
        _ = backoff.nextDelay(afterUptime: 0)
        XCTAssertEqual(backoff.nextDelay(afterUptime: 59), 4)
        XCTAssertEqual(backoff.nextDelay(afterUptime: 60), 1)
        XCTAssertEqual(backoff.nextDelay(afterUptime: 3), 2)
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(afterUptime: 0), 1)
    }

    func testBackoffNeverOverflowsAfterManyFailures() {
        var backoff = HelperRestartBackoff()
        for _ in 0..<500 { XCTAssertLessThanOrEqual(backoff.nextDelay(afterUptime: 0), 30) }
    }

    // MARK: Line framing

    func testFramerSplitsLinesAcrossChunksAndDropsCarriageReturns() {
        var framer = IPCLineFramer()
        func feed(_ s: String) -> [String] {
            let bytes = Array(s.utf8)
            return framer.append(bytes, count: bytes.count).lines.map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(feed("ab"), [])
        XCTAssertEqual(feed("c\r\nde"), ["abc"])
        XCTAssertEqual(feed("\n\nf\ng"), ["de", "f"])
        XCTAssertEqual(framer.pendingByteCount, 1)
    }

    func testFramerFlagsOverflowButKeepsCompleteLines() {
        var framer = IPCLineFramer(maxLineBytes: 8)
        let first = Array("ok\n12345678".utf8)
        let a = framer.append(first, count: first.count)
        XCTAssertEqual(a.lines.count, 1)
        XCTAssertFalse(a.overflow)
        let more = Array("9".utf8)
        XCTAssertTrue(framer.append(more, count: more.count).overflow)
        XCTAssertEqual(IPCLineFramer.defaultMaxLineBytes, 8 * 1024 * 1024)
    }

    // MARK: Security helpers

    func testPeerIdentityOfAnAcceptedConnectionIsThisProcess() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        let server = try makeServer(recorder, onEvent: gotEvent)
        defer { server.stop() }
        server.expectPeer(pid: ownPID)
        let fd = try rawConnect()
        defer { closesocket(fd) }
        XCTAssertEqual(IPCSecurity.peerPID(Int32(bitPattern: UInt32(truncatingIfNeeded: fd))), ownPID,
                       "the client end reports the server (this process) as its peer")
        write(fd, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
    }

    // MARK: Server: peer PID gate

    func testServerRejectsEveryConnectionUntilAPeerIsExpected() throws {
        let recorder = Recorder()
        let noEvent = expectation(description: "no event before expectPeer")
        noEvent.isInverted = true
        let server = try makeServer(recorder, onEvent: noEvent)
        defer { server.stop() }

        let fd = try rawConnect()
        defer { closesocket(fd) }
        write(fd, try readyFrame())
        XCTAssertTrue(waitForPeerClose(fd), "server must close a connection it did not expect")
        wait(for: [noEvent], timeout: 0.5)
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertTrue(recorder.disconnects.isEmpty, "a rejected peer never counted as connected")
    }

    func testServerRejectsTheWrongPIDAndAcceptsTheExpectedOne() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "ready from the expected peer")
        let server = try makeServer(recorder, onEvent: gotEvent)
        defer { server.stop() }

        // PID 4 (System) is never ours.
        server.expectPeer(pid: 4)
        let wrong = try rawConnect()
        write(wrong, try readyFrame())
        XCTAssertTrue(waitForPeerClose(wrong))
        closesocket(wrong)

        server.expectPeer(pid: nil)
        let cleared = try rawConnect()
        write(cleared, try readyFrame())
        XCTAssertTrue(waitForPeerClose(cleared))
        closesocket(cleared)
        XCTAssertTrue(recorder.events.isEmpty)

        server.expectPeer(pid: ownPID)
        let right = try rawConnect()
        defer { closesocket(right) }
        write(right, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
        XCTAssertEqual(recorder.events, [.ready(deck: .a, pid: ownPID)])
    }

    func testRealClientRoundTripsWithTheExpectedPID() async throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "event")
        let server = try makeServer(recorder, onEvent: gotEvent)
        defer { server.stop() }
        server.expectPeer(pid: ownPID)

        let gotCommand = expectation(description: "command")
        let client = DeckIPCClient(socketPath: socketPath) { command in
            if command == .shutdown { gotCommand.fulfill() }
        }
        defer { client.disconnect() }
        let connected = await client.connectWithRetry(maxAttempts: 10, delayMs: 50)
        XCTAssertTrue(connected)
        client.send(.ready(deck: .b, pid: ownPID))
        await fulfillment(of: [gotEvent], timeout: 5)
        server.send(.shutdown)
        await fulfillment(of: [gotCommand], timeout: 5)
    }

    func testClientDoesNotConnectWhenNothingListens() async throws {
        let client = DeckIPCClient(socketPath: socketPath) { _ in }
        let connected = await client.connectWithRetry(maxAttempts: 2, delayMs: 20)
        XCTAssertFalse(connected)
        XCTAssertFalse(client.isConnected)
    }

    // MARK: Server: disconnect detection

    func testOnDisconnectFiresWithThePeerPIDWhenTheClientGoesAway() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        let gone = expectation(description: "disconnect")
        let server = try makeServer(recorder, onEvent: gotEvent, onDisconnect: gone)
        defer { server.stop() }
        server.expectPeer(pid: ownPID)

        let fd = try rawConnect()
        write(fd, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
        closesocket(fd)
        wait(for: [gone], timeout: 5)
        XCTAssertEqual(recorder.disconnects, [ownPID])
    }

    func testStopDoesNotReportADisconnect() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        let noDisconnect = expectation(description: "no disconnect on stop")
        noDisconnect.isInverted = true
        let server = try makeServer(recorder, onEvent: gotEvent, onDisconnect: noDisconnect)
        server.expectPeer(pid: ownPID)

        let fd = try rawConnect()
        defer { closesocket(fd) }
        write(fd, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
        server.stop()
        wait(for: [noDisconnect], timeout: 0.5)
    }

    func testOverlongLineWithoutNewlineDisconnectsTheClient() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        gotEvent.expectedFulfillmentCount = 2
        let gone = expectation(description: "disconnect")
        let server = try makeServer(recorder, onEvent: gotEvent, onDisconnect: gone)
        defer { server.stop() }
        server.expectPeer(pid: ownPID)

        let fd = try rawConnect()
        defer { closesocket(fd) }
        write(fd, try readyFrame())

        // 9 MB with no newline, written off the test thread (the server stops reading at 8 MB).
        let flood = Data(repeating: UInt8(ascii: "a"), count: 9 * 1024 * 1024)
        let writer = Thread { [fd] in
            flood.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let chunk = Int32(min(raw.count - offset, 1 << 20))
                    let n = send(fd, raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: CChar.self), chunk, 0)
                    if n <= 0 { break }
                    offset += Int(n)
                }
            }
        }
        writer.start()
        wait(for: [gone], timeout: 20)
        XCTAssertEqual(recorder.disconnects, [ownPID])
        XCTAssertTrue(waitForPeerClose(fd))

        // The server itself keeps running: the next helper can still connect.
        let again = try rawConnect()
        defer { closesocket(again) }
        write(again, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
    }
}

final class WindowsProcessTreeTests: XCTestCase {

    // MARK: Pure tree walk over an injected snapshot

    func testDescendantsWalkBreadthFirstWithSortedSiblings() {
        let parents: [Int32: Int32] = [10: 1, 12: 10, 11: 10, 20: 12, 99: 5]
        let times: [Int32: UInt64] = [1: 1, 10: 10, 11: 20, 12: 20, 20: 30, 99: 40, 5: 1]
        XCTAssertEqual(ProcessTree.descendants(of: 10, parents: parents, creationTimes: times), [10, 11, 12, 20])
    }

    func testStaleParentPIDReuseDoesNotCreateFalseEdges() {
        // Process 200 was started by an earlier process that held PID 100 and has since exited; Windows then handed
        // PID 100 to the new agent (created at t=500). 200 (t=100) and its child 300 (t=150) must not be adopted.
        let parents: [Int32: Int32] = [100: 4, 200: 100, 300: 200, 201: 100, 301: 201]
        let times: [Int32: UInt64] = [100: 500, 200: 100, 300: 150, 201: 600, 301: 700, 4: 1]
        XCTAssertEqual(ProcessTree.descendants(of: 100, parents: parents, creationTimes: times), [100, 201, 301])
    }

    func testChildCreatedAtTheSameInstantAsItsParentIsKept() {
        XCTAssertEqual(ProcessTree.descendants(of: 1, parents: [2: 1], creationTimes: [1: 7, 2: 7]), [1, 2])
    }

    func testEdgesWithAnUnknownCreationTimeAreUnverifiedAndDropped() {
        let parents: [Int32: Int32] = [2: 1, 3: 1, 4: 2]
        // 3 has no creation time; 2 does, so 4 (child of 2) is kept but 3 is not.
        let times: [Int32: UInt64] = [1: 1, 2: 2, 4: 3]
        XCTAssertEqual(ProcessTree.descendants(of: 1, parents: parents, creationTimes: times), [1, 2, 4])
        XCTAssertEqual(ProcessTree.descendants(of: 1, parents: parents, creationTimes: [:]), [1])
    }

    func testCyclesAndNonPositiveRootsAreSafe() {
        let times: [Int32: UInt64] = [1: 5, 2: 5]
        XCTAssertEqual(ProcessTree.descendants(of: 1, parents: [1: 2, 2: 1], creationTimes: times), [1, 2])
        XCTAssertEqual(ProcessTree.descendants(of: 0, parents: [:], creationTimes: [:]), [])
        XCTAssertEqual(ProcessTree.descendants(of: -3, parents: [:], creationTimes: [:]), [])
    }

    // MARK: Live process table

    func testDescendantsOfNonPositivePIDAreEmpty() {
        XCTAssertEqual(ProcessTree.descendantPIDs(of: 0), [])
        XCTAssertEqual(ProcessTree.descendantPIDs(of: -1), [])
    }

    func testOwnProcessIsAliveAndImpossiblePIDIsNot() {
        XCTAssertTrue(ProcessTree.isProcessAlive(ownPID))
        XCTAssertFalse(ProcessTree.isProcessAlive(0))
        XCTAssertFalse(ProcessTree.isProcessAlive(-5))
    }

    func testSpawnedChildIsADescendantAndCanBeTerminated() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe")
        child.arguments = ["/c", "ping -n 30 127.0.0.1 >nul"]
        try child.run()
        let pid = child.processIdentifier
        defer { if child.isRunning { ProcessTree.terminateProcess(pid) } }

        let tree = ProcessTree.descendantPIDs(of: ownPID)
        XCTAssertEqual(tree.first, ownPID)
        XCTAssertTrue(tree.contains(pid), "a process we just spawned is in our tree")
        XCTAssertTrue(ProcessTree.isProcessAlive(pid))

        XCTAssertTrue(ProcessTree.terminateProcess(pid))
        child.waitUntilExit()
        XCTAssertFalse(ProcessTree.isProcessAlive(pid))
    }

    func testOrphanedDeckHelpersDoesNotIncludeThisProcess() {
        XCTAssertFalse(ProcessTree.orphanedDeckHelpers().contains(ownPID))
    }
}
#endif
