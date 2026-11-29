import Foundation
import LyraCore
import LyraWinSessionExport
import XCTest

/// One sign-in for both decks, with the real helpers: two `LyraAgentA.exe` processes (WebView2, a scratch profile
/// each) as deck A and deck B. A local page on a host inside youtube.com sets a login cookie in deck A's profile (the
/// stand-in for Google's sign-in); deck A exports it (`SessionExport`), it is pushed to deck B with `syncSession`, and
/// deck B's own cookie store then reports it. No account is touched and the page is served from a scratch folder.
/// Uses both deck sockets, so it cannot run next to the Lyra app.
final class SessionSyncProcessTests: XCTestCase {
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []
        private var readyCount = 0
        func add(_ event: AgentEvent) {
            lock.lock(); defer { lock.unlock() }
            switch event {
            case .ready: readyCount += 1
            case .error(_, let message): messages.append(message)
            default: break
            }
        }
        var ready: Bool { lock.lock(); defer { lock.unlock() }; return readyCount > 0 }
        /// The newest session report, parsed.
        var latestReport: SessionExport.Reply? {
            lock.lock(); defer { lock.unlock() }
            for message in messages.reversed() { if let reply = SessionExport.parse(message) { return reply } }
            return nil
        }
        var sessionReportCount: Int {
            lock.lock(); defer { lock.unlock() }
            return messages.filter { SessionExport.parse($0) != nil }.count
        }
        /// Any non-session error text (there should be none).
        var otherErrors: [String] {
            lock.lock(); defer { lock.unlock() }
            return messages.filter { SessionExport.parse($0) == nil }
        }
    }

    private let inboxA = Inbox()
    private let inboxB = Inbox()
    private var serverA: DeckIPCServer?
    private var serverB: DeckIPCServer?
    private var children: [Process] = []
    private var scratch: URL!
    private var pageDir: URL!

    private static let testHost = "lyra-test.youtube.com"
    private static let cookieValue = "lyra-test-value-\(UUID().uuidString.prefix(8))"

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-session-test-\(UUID().uuidString)")
        pageDir = scratch.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: pageDir, withIntermediateDirectories: true)
        // A signed-in Google page would set these; the test page sets the account cookie from a youtube.com host.
        let cookie = """
        <!doctype html><title>cookie page</title><script>
        document.cookie = "SAPISID=\(Self.cookieValue); domain=.youtube.com; path=/; max-age=3600; secure; samesite=none";
        </script>
        """
        try cookie.write(to: pageDir.appendingPathComponent("cookie.html"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>blank</title>".write(to: pageDir.appendingPathComponent("blank.html"), atomically: true, encoding: .utf8)
        let a = inboxA, b = inboxB
        serverA = DeckIPCServer(socketPath: DeckID.a.socketPath, onEvent: { a.add($0) }, onDisconnect: { _ in })
        serverB = DeckIPCServer(socketPath: DeckID.b.socketPath, onEvent: { b.add($0) }, onDisconnect: { _ in })
        try serverA?.start()
        try serverB?.start()
    }

    override func tearDown() {
        serverA?.send(.shutdown)
        serverB?.send(.shutdown)
        Thread.sleep(forTimeInterval: 1)
        for child in children where child.isRunning { child.terminate() }
        serverA?.stop()
        serverB?.stop()
        children = []
        try? FileManager.default.removeItem(at: scratch)
    }

    private func agentURL() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["LYRA_AGENT_EXE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { directory.deleteLastPathComponent() }
        let build = directory.appendingPathComponent(".build")
        for triple in (try? FileManager.default.contentsOfDirectory(atPath: build.path)) ?? [] {
            for configuration in ["debug", "release"] {
                let candidate = build.appendingPathComponent(triple).appendingPathComponent(configuration).appendingPathComponent("LyraAgentA.exe")
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        throw XCTSkip("LyraAgentA.exe not found; build the Windows package first or set LYRA_AGENT_EXE")
    }

    private func launch(deck: String, page: String, server: DeckIPCServer?) throws {
        let process = Process()
        process.executableURL = try agentURL()
        process.arguments = ["--deck", deck, "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)]
        var environment = ProcessInfo.processInfo.environment
        environment["LYRA_WEBVIEW2_USER_DATA"] = scratch.appendingPathComponent("profile-\(deck)").path
        environment["LYRA_AGENT_TEST_PAGE_DIR"] = pageDir.path
        environment["LYRA_AGENT_TEST_PAGE"] = page
        environment["LYRA_AGENT_TEST_PAGE_HOST"] = Self.testHost
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        children.append(process)
        server?.expectPeer(pid: process.processIdentifier)
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return condition()
    }

    /// Asks a helper for its session until a report with `predicate` true arrives.
    private func exportUntil(_ server: DeckIPCServer?, _ inbox: Inbox, timeout: TimeInterval = 40,
                             _ predicate: (SessionExport.Reply) -> Bool) -> SessionExport.Reply? {
        let deadline = Date().addingTimeInterval(timeout)
        var seen = inbox.sessionReportCount
        while Date() < deadline {
            server?.send(SessionExport.request(for: .youtubeMusic))
            _ = wait(timeout: 3) { inbox.sessionReportCount > seen }
            seen = inbox.sessionReportCount
            if let reply = inbox.latestReport, predicate(reply) { return reply }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    func testALoginCookieMovesFromOneHelpersProfileToTheOthers() throws {
        try launch(deck: "A", page: "cookie.html", server: serverA)
        try launch(deck: "B", page: "blank.html", server: serverB)
        XCTAssertTrue(wait(timeout: 60) { inboxA.ready && inboxB.ready }, "both helpers should say ready")

        // Deck A's page set the login cookie: A's export carries it, and only session-domain cookies.
        let fromA = exportUntil(serverA, inboxA) { $0.cookies.contains { $0.name == "SAPISID" } }
        let exported = try XCTUnwrap(fromA, "deck A never exported the login cookie")
        XCTAssertEqual(exported.service, .youtubeMusic)
        XCTAssertEqual(exported.reason, .state)
        let login = try XCTUnwrap(exported.cookies.first { $0.name == "SAPISID" })
        XCTAssertEqual(login.value, Self.cookieValue)
        XCTAssertTrue(login.domain.hasSuffix("youtube.com"))
        XCTAssertTrue(login.isSecure)
        XCTAssertTrue(exported.cookies.allSatisfy { StreamingService.youtubeMusic.isSessionCookieDomain($0.domain) },
                      "the export is limited to the session domains")
        XCTAssertTrue(SessionExport.hasYouTubeLogin(exported.cookies))

        // Deck B starts without it.
        let beforeB = exportUntil(serverB, inboxB) { _ in true }
        XCTAssertNotNil(beforeB, "deck B should answer")
        XCTAssertFalse(beforeB?.cookies.contains { $0.name == "SAPISID" } ?? true, "deck B's profile starts without the login")

        // The app copies the session (plus an HttpOnly Google cookie, which a page cannot set) into deck B ...
        let httpOnly = SerializableCookie(name: "__Secure-3PAPISID", value: "lyra-test-http-only", domain: ".google.com", path: "/",
                                          expiresDate: Date().addingTimeInterval(3600), isSecure: true, isHTTPOnly: true)
        serverB?.send(.syncSession(service: .youtubeMusic, cookies: exported.cookies + [httpOnly], storage: [:]))

        // ... and deck B's own cookie store now holds both.
        let fromB = exportUntil(serverB, inboxB) { reply in
            reply.cookies.contains { $0.name == "SAPISID" } && reply.cookies.contains { $0.name == "__Secure-3PAPISID" }
        }
        let imported = try XCTUnwrap(fromB, "deck B never reported the copied cookies")
        XCTAssertEqual(imported.cookies.first { $0.name == "SAPISID" }?.value, Self.cookieValue)
        let http = try XCTUnwrap(imported.cookies.first { $0.name == "__Secure-3PAPISID" })
        XCTAssertTrue(http.isHTTPOnly, "HttpOnly survives the copy")
        XCTAssertTrue(http.isSecure)
        XCTAssertTrue(SessionExport.hasYouTubeLogin(imported.cookies))

        XCTAssertTrue(inboxA.otherErrors.isEmpty, "unexpected helper errors on deck A: \(inboxA.otherErrors)")
        XCTAssertTrue(inboxB.otherErrors.isEmpty, "unexpected helper errors on deck B: \(inboxB.otherErrors)")
    }
}
