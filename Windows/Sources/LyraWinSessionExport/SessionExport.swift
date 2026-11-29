import Foundation
import LyraCore

/// One sign-in for both decks (Windows only).
///
/// The Mac captures the session in a Library web view and pushes it to the helpers with `syncSession`. The Windows
/// app has no Library web view: the user signs in inside a deck helper's own WebView2 window, and the helper hands
/// the session cookies back so the app can copy them into the other deck's profile (two helpers cannot share one
/// WebView2 user-data folder, so cookies are copied instead).
///
/// The wire is the shared `AgentCommand` / `AgentEvent` enums, which this package may not extend. Two reserved
/// forms ride on them, both ignored by the Mac:
///  - request: `syncSession(service, cookies: [], storage: [:])`. A real sync always carries cookies; an empty one
///    used to do nothing, so it now means "send me your session for this service".
///  - reply: `error(deck, "lyra-session:<service>:<reason>:<base64 JSON [SerializableCookie]>")`, which the app
///    intercepts before it would show the text. Only cookies inside the service's session domains are ever sent.
/// Cookie values are secrets: nothing here logs them.
public enum SessionExport {
    public static let prefix = "lyra-session:"

    /// Why the helper is sending its session.
    public enum Reason: String, Sendable {
        /// The user just finished signing in on this deck: copy it to the other deck.
        case signIn = "signin"
        /// The app asked (a helper started): report it, copy only to a deck known to have none.
        case state
    }

    public struct Reply: Sendable, Equatable {
        public var service: StreamingService
        public var reason: Reason
        public var cookies: [SerializableCookie]
        public init(service: StreamingService, reason: Reason, cookies: [SerializableCookie]) {
            self.service = service; self.reason = reason; self.cookies = cookies
        }
    }

    /// The command that asks a helper for its session.
    public static func request(for service: StreamingService) -> AgentCommand {
        .syncSession(service: service, cookies: [], storage: [:])
    }

    /// The service when `command` is an export request.
    public static func requestedService(_ command: AgentCommand) -> StreamingService? {
        if case .syncSession(let service, let cookies, let storage) = command, cookies.isEmpty, storage.isEmpty { return service }
        return nil
    }

    /// The reply message; the cookies are scoped to the service's session domains first.
    public static func message(_ reply: Reply) -> String? {
        let scoped = SessionSync.filterCookies(reply.cookies, for: reply.service)
        guard let data = try? JSONEncoder().encode(scoped) else { return nil }
        return "\(prefix)\(reply.service.rawValue):\(reply.reason.rawValue):\(data.base64EncodedString())"
    }

    /// Nil for any message that is not a session reply (an ordinary error text).
    public static func parse(_ message: String) -> Reply? {
        guard message.hasPrefix(prefix) else { return nil }
        let parts = message.dropFirst(prefix.count).split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let service = StreamingService(rawValue: String(parts[0])),
              let reason = Reason(rawValue: String(parts[1])),
              let data = Data(base64Encoded: String(parts[2])),
              let cookies = try? JSONDecoder().decode([SerializableCookie].self, from: data) else { return nil }
        return Reply(service: service, reason: reason, cookies: SessionSync.filterCookies(cookies, for: service))
    }

    /// True when the cookies carry a Google / YouTube login (the account cookies, not just consent cookies).
    public static func hasYouTubeLogin(_ cookies: [SerializableCookie]) -> Bool {
        let names: Set<String> = ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "LOGIN_INFO"]
        return cookies.contains { names.contains($0.name) && ($0.domain.contains("youtube.com") || $0.domain.contains("google.com")) }
    }
}
