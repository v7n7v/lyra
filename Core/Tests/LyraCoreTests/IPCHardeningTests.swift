#if canImport(Darwin)
// Darwin sockets; the Windows IPC is covered by WindowsIPCTests.
import Darwin
import Foundation
import XCTest
@testable import LyraCore

// Audit #3 / #11: deck-helper IPC hardening. Real Unix sockets in a private
// temp directory; the test process itself plays the helper (its PID is the
// one the server is told to expect).

/// Thread-safe collector for server callbacks.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [AgentEvent] = []
    private var _disconnects: [pid_t] = []

    var events: [AgentEvent] { lock.lock(); defer { lock.unlock() }; return _events }
    var disconnects: [pid_t] { lock.lock(); defer { lock.unlock() }; return _disconnects }
    func add(_ event: AgentEvent) { lock.lock(); _events.append(event); lock.unlock() }
    func addDisconnect(_ pid: pid_t) { lock.lock(); _disconnects.append(pid); lock.unlock() }
}

final class IPCHardeningTests: XCTestCase {
    private var directory: URL!
    private var socketPath: String { directory.appendingPathComponent("s.sock").path }

    override func setUpWithError() throws {
        // Short path: sun_path holds only 104 bytes.
        directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("lyt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Helpers

    /// Starts a server whose callbacks record into `recorder` and fulfil the given expectations.
    private func makeServer(
        _ recorder: Recorder,
        onEvent: XCTestExpectation? = nil,
        onDisconnect: XCTestExpectation? = nil
    ) throws -> DeckIPCServer {
        // A late callback (a retried event, or a socket closing as the test ends) must not abort the whole run
        // with an over-fulfilment API violation; the counts that matter are asserted on the recorder.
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

    /// Connects a raw client socket (SIGPIPE suppressed, 5 s receive timeout).
    private func rawConnect() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 104) { dest in
                for (i, b) in bytes.enumerated() { dest[i] = CChar(bitPattern: b) }
                dest[bytes.count] = 0
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw DeckIPCError.connectFailed(errno)
        }
        return fd
    }

    private func readyFrame() throws -> Data {
        var data = try JSONEncoder().encode(AgentEvent.ready(deck: .a, pid: getpid()))
        data.append(0x0A)
        return data
    }

    @discardableResult
    private func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }

    /// Blocks until the peer closes (`recv` returns 0 or fails). False on timeout.
    private func waitForPeerClose(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        while true {
            let n = recv(fd, &byte, 1, 0)
            if n == 0 { return true }
            if n < 0 { return errno != EAGAIN && errno != EWOULDBLOCK }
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
        XCTAssertEqual(backoff.nextDelay(afterUptime: 59), 4, "under a minute keeps climbing")
        XCTAssertEqual(backoff.nextDelay(afterUptime: 60), 1, "a minute up resets the schedule")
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
        XCTAssertEqual(feed("\n\nf\ng"), ["de", "f"], "empty lines are skipped")
        XCTAssertEqual(framer.pendingByteCount, 1)
    }

    func testFramerFlagsOverflowButKeepsCompleteLines() {
        var framer = IPCLineFramer(maxLineBytes: 8)
        let first = Array("ok\n12345678".utf8)
        let a = framer.append(first, count: first.count)
        XCTAssertEqual(a.lines.count, 1)
        XCTAssertFalse(a.overflow, "exactly the limit is still allowed")
        let more = Array("9".utf8)
        let b = framer.append(more, count: more.count)
        XCTAssertTrue(b.overflow)
        XCTAssertEqual(IPCLineFramer.defaultMaxLineBytes, 8 * 1024 * 1024)
    }

    // MARK: Server: peer PID gate

    func testServerRejectsEveryConnectionUntilAPeerIsExpected() throws {
        let recorder = Recorder()
        let noEvent = expectation(description: "no event before expectPeer")
        noEvent.isInverted = true
        let server = try makeServer(recorder, onEvent: noEvent)
        defer { server.stop() }

        let fd = try rawConnect()
        defer { close(fd) }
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

        // launchd's PID is never ours.
        server.expectPeer(pid: 1)
        let wrong = try rawConnect()
        write(wrong, try readyFrame())
        XCTAssertTrue(waitForPeerClose(wrong))
        close(wrong)

        // Clearing the expectation goes back to rejecting everyone.
        server.expectPeer(pid: nil)
        let cleared = try rawConnect()
        write(cleared, try readyFrame())
        XCTAssertTrue(waitForPeerClose(cleared))
        close(cleared)
        XCTAssertTrue(recorder.events.isEmpty)

        server.expectPeer(pid: getpid())
        let right = try rawConnect()
        defer { close(right) }
        write(right, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
        XCTAssertEqual(recorder.events, [.ready(deck: .a, pid: getpid())])
    }

    func testRealClientRoundTripsWithTheExpectedPID() async throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "event")
        let server = try makeServer(recorder, onEvent: gotEvent)
        defer { server.stop() }
        server.expectPeer(pid: getpid())

        let gotCommand = expectation(description: "command")
        let client = DeckIPCClient(socketPath: socketPath) { command in
            if command == .shutdown { gotCommand.fulfill() }
        }
        defer { client.disconnect() }
        let connected = await client.connectWithRetry(maxAttempts: 10, delayMs: 50)
        XCTAssertTrue(connected)
        client.send(.ready(deck: .b, pid: getpid()))
        await fulfillment(of: [gotEvent], timeout: 5)
        server.send(.shutdown)
        await fulfillment(of: [gotCommand], timeout: 5)
    }

    // MARK: Server: disconnect detection

    func testOnDisconnectFiresWithThePeerPIDWhenTheClientGoesAway() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        let gone = expectation(description: "disconnect")
        let server = try makeServer(recorder, onEvent: gotEvent, onDisconnect: gone)
        defer { server.stop() }
        server.expectPeer(pid: getpid())

        let fd = try rawConnect()
        write(fd, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
        close(fd)
        wait(for: [gone], timeout: 5)
        XCTAssertEqual(recorder.disconnects, [getpid()])
    }

    func testStopDoesNotReportADisconnect() throws {
        let recorder = Recorder()
        let gotEvent = expectation(description: "accepted")
        let noDisconnect = expectation(description: "no disconnect on stop")
        noDisconnect.isInverted = true
        let server = try makeServer(recorder, onEvent: gotEvent, onDisconnect: noDisconnect)
        server.expectPeer(pid: getpid())

        let fd = try rawConnect()
        defer { close(fd) }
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
        server.expectPeer(pid: getpid())

        let fd = try rawConnect()
        defer { close(fd) }
        write(fd, try readyFrame())

        // 9 MB with no newline, written off the test thread (the server stops reading at 8 MB).
        let flood = Data(repeating: UInt8(ascii: "a"), count: 9 * 1024 * 1024)
        let writer = Thread { [fd] in
            flood.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if n <= 0 { break }
                    offset += n
                }
            }
        }
        writer.start()
        wait(for: [gone], timeout: 20)
        XCTAssertEqual(recorder.disconnects, [getpid()])
        XCTAssertTrue(waitForPeerClose(fd))

        // The server itself keeps running: the next helper can still connect.
        let again = try rawConnect()
        defer { close(again) }
        write(again, try readyFrame())
        wait(for: [gotEvent], timeout: 5)
    }
}
#endif
