import Foundation
import LyraCore
import LyraWinSessionExport

// Test helper: stands in for LyraAgentA.exe / LyraAgentB.exe. It connects to the deck IPC socket, says `ready`
// with its own PID, and then obeys a few environment switches so tests can exercise the view model's agent
// handling without a browser.
//
//   --deck A|B                      which deck's socket to join (default A)
//   LYRA_FAKE_AGENT_LOG=<prefix>    every received command is appended to <prefix>.A / <prefix>.B as one line,
//                                   "[A] " + the command's description
//   LYRA_FAKE_AGENT_CRASH_AFTER_MS  exit with code 3 this long after `ready` (a crashed helper)
//   LYRA_FAKE_AGENT_CRASH_ONCE=<prefix>  with the above: crash only when `<prefix>.<deck>` does not exist yet
//                                   (it is created first), so the respawned helper stays up
//   LYRA_FAKE_AGENT_NO_READY=1      connect but never say `ready`
//   LYRA_FAKE_AGENT_EXIT_AFTER_CONNECT=1  exit 0 right after connecting (a helper that quits at once)
//   LYRA_FAKE_AGENT_LOGIN=A,B       the decks whose (fake) profile already holds a YouTube login: they answer the app's
//                                   session request (`SessionExport`) with a login cookie, the others with none
//   LYRA_FAKE_AGENT_SIGNIN_OK=1     a `signIn` command "succeeds": the helper reports its session with the sign-in reason
//
// It exits 0 on a `shutdown` command or when the link drops, like the real helper.

setvbuf(stdout, nil, _IONBF, 0)

let arguments = CommandLine.arguments

// `--defaults-set <suite> <key> <value>` / `--defaults-get <suite> <key>`: a separate process writes / reads
// a UserDefaults suite, so a test can check that preferences survive a process exit.
if let index = arguments.firstIndex(of: "--defaults-set"), index + 3 < arguments.count {
    let defaults = UserDefaults(suiteName: arguments[index + 1])
    defaults?.set(arguments[index + 3], forKey: arguments[index + 2])
    defaults?.synchronize()
    exit(0)
}
if let index = arguments.firstIndex(of: "--defaults-get"), index + 2 < arguments.count {
    let defaults = UserDefaults(suiteName: arguments[index + 1])
    print(defaults?.string(forKey: arguments[index + 2]) ?? "<nil>")
    exit(0)
}

var deck = DeckID.a
if let index = arguments.firstIndex(of: "--deck"), index + 1 < arguments.count {
    deck = arguments[index + 1].uppercased() == "B" ? .b : .a
}
let deckLabel = deck.rawValue
let environment = ProcessInfo.processInfo.environment
let logPath = environment["LYRA_FAKE_AGENT_LOG"].map { $0 + "." + deckLabel }   // one file per deck (no cross-process append races)
let logLock = NSLock()

func appendLog(_ line: String) {
    guard let logPath else { return }
    logLock.lock(); defer { logLock.unlock() }
    let url = URL(fileURLWithPath: logPath)
    let data = Data(("[" + deckLabel + "] " + line + "\n").utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: url)
    }
}

let semaphore = DispatchSemaphore(value: 0)
let loginDecks = (environment["LYRA_FAKE_AGENT_LOGIN"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }

/// What this fake helper's profile holds for YouTube: a login cookie when it "is signed in" (a test value).
func fakeSessionCookies(signedIn: Bool) -> [SerializableCookie] {
    var cookies = [SerializableCookie(name: "CONSENT", value: "yes", domain: ".youtube.com", path: "/")]
    if signedIn {
        cookies.append(SerializableCookie(name: "SAPISID", value: "fake-sapisid-\(deckLabel)", domain: ".youtube.com", path: "/"))
        cookies.append(SerializableCookie(name: "__Secure-3PAPISID", value: "fake-3p-\(deckLabel)", domain: ".google.com", path: "/"))
    }
    return cookies
}

final class ClientBox: @unchecked Sendable { var client: DeckIPCClient? }
let clientBox = ClientBox()
let thisDeck = deck
let client = DeckIPCClient(socketPath: deck.socketPath) { command in
    appendLog("\(command)")
    if case .shutdown = command { semaphore.signal() }
    if let service = SessionExport.requestedService(command) {
        let reply = SessionExport.Reply(service: service, reason: .state, cookies: fakeSessionCookies(signedIn: loginDecks.contains(deckLabel)))
        if let message = SessionExport.message(reply) { clientBox.client?.send(.error(deck: thisDeck, message: message)) }
    }
    if case .signIn(let service) = command, environment["LYRA_FAKE_AGENT_SIGNIN_OK"] == "1" {
        let reply = SessionExport.Reply(service: service, reason: .signIn, cookies: fakeSessionCookies(signedIn: true))
        if let message = SessionExport.message(reply) { clientBox.client?.send(.error(deck: thisDeck, message: message)) }
    }
}
clientBox.client = client

let connected = await client.connectWithRetry(maxAttempts: 100, delayMs: 100)
guard connected else {
    appendLog("connect-failed")
    exit(2)
}
appendLog("connected")

if environment["LYRA_FAKE_AGENT_EXIT_AFTER_CONNECT"] == "1" { exit(0) }

if environment["LYRA_FAKE_AGENT_NO_READY"] != "1" {
    client.send(.ready(deck: deck, pid: ProcessInfo.processInfo.processIdentifier))
}

if let ms = environment["LYRA_FAKE_AGENT_CRASH_AFTER_MS"].flatMap(Double.init) {
    var shouldCrash = true
    if let prefix = environment["LYRA_FAKE_AGENT_CRASH_ONCE"] {
        let marker = "\(prefix).\(deck.rawValue)"
        if FileManager.default.fileExists(atPath: marker) {
            shouldCrash = false
        } else {
            FileManager.default.createFile(atPath: marker, contents: Data())
        }
    }
    if shouldCrash { DispatchQueue.global().asyncAfter(deadline: .now() + ms / 1000) { exit(3) } }
}

// Block until `shutdown`. The IPC client exposes no "link dropped" signal, so the studio terminating this
// process (tests always do) and the 60 s safety net end it otherwise.
_ = semaphore.wait(timeout: .now() + 60)
client.disconnect()
exit(0)
