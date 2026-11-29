import Foundation
import LyraCore

/// Command-line arguments of a helper: `--deck A|B` and, optionally, `--parent-pid <pid>`.
public struct AgentArguments: Equatable, Sendable {
    public var deck: DeckID
    /// The launching Lyra process when the app passed it; otherwise the helper finds its parent itself.
    public var parentPID: Int32?
    /// Lyra's master / cue output endpoint ids (`--master-device`, `--cue-device`): never muted by the direct-audio
    /// routing. Without `--master-device` the default render endpoint counts as the master.
    public var masterDeviceID: String? = nil
    public var cueDeviceID: String? = nil

    /// Same rule as the Mac helper: anything but `B` after `--deck` is deck A. `defaultDeck` is used when
    /// `--deck` is absent (the `LyraAgentB` image defaults to deck B).
    public static func parse(_ arguments: [String], defaultDeck: DeckID = .a) -> AgentArguments {
        var deck = defaultDeck
        if let index = arguments.firstIndex(of: "--deck"), index + 1 < arguments.count {
            deck = arguments[index + 1].uppercased() == "B" ? .b : .a
        }
        var parent: Int32?
        if let index = arguments.firstIndex(of: "--parent-pid"), index + 1 < arguments.count,
           let pid = Int32(arguments[index + 1]), pid > 0 {
            parent = pid
        }
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count, !arguments[index + 1].isEmpty else { return nil }
            return arguments[index + 1]
        }
        return AgentArguments(deck: deck, parentPID: parent, masterDeviceID: value("--master-device"), cueDeviceID: value("--cue-device"))
    }
}

/// The navigation rules of `DeckAgentController` (security rules that hold for every service):
///  - main-frame navigation is limited to the current service's allow-list;
///  - single-sign-on providers are allowed in pop-ups, and in the main frame only while the user is signing
///    in (the window is visible); never during playback;
///  - pop-ups exist only while the window is visible and fewer than two are open, and are allow-listed.
public enum NavigationPolicy {
    public static let maxPopups = 2

    /// A main-frame (or pop-up) navigation to `urlString`.
    public static func allowsNavigation(
        _ urlString: String,
        service: StreamingService,
        isPopup: Bool,
        signInActive: Bool,
        windowVisible: Bool
    ) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let allowSSO = isPopup || (signInActive && windowVisible)
        return service.allowsNavigation(to: url, inSignInPopup: allowSSO)
    }

    /// A page asked to open a window at `urlString` (empty = `window.open()` without a URL).
    public static func allowsPopup(_ urlString: String, service: StreamingService, windowVisible: Bool, openPopups: Int) -> Bool {
        guard windowVisible, openPopups < maxPopups else { return false }
        if urlString.isEmpty { return true }
        guard let url = URL(string: urlString) else { return false }
        return service.allowsNavigation(to: url, inSignInPopup: true)
    }
}

public enum CookieConversion {
    /// WebView2 wants a cookie expiry as seconds since 1970-01-01; `SerializableCookie.expiresDate` is a
    /// `Date` (JSON-encoded on the wire as seconds since 2001-01-01, which `Date` already decoded).
    /// Negative means a session cookie (no expiry).
    public static func expiresUnixSeconds(_ date: Date?) -> Double {
        guard let date else { return -1 }
        let seconds = date.timeIntervalSince1970
        return seconds >= 0 ? seconds : -1
    }
}

public enum NavigationErrorText {
    /// Plain-English text for a failed navigation, in the wording of the NSURLError descriptions the Mac helper
    /// forwarded. `status` is COREWEBVIEW2_WEB_ERROR_STATUS; `blockedByPolicy` marks a cancel that the
    /// allow-list caused (WebKit reports that as "Frame load interrupted", a superseded load as "cancelled").
    public static func message(status: Int32, blockedByPolicy: Bool) -> String {
        switch status {
        case 1, 2, 3, 4, 5:
            return "The certificate for this server is invalid."
        case 6, 12:
            return "Could not connect to the server."
        case 7:
            return "The request timed out."
        case 8:
            return "The server returned an invalid response."
        case 9, 10:
            return "The network connection was lost."
        case 11:
            return "The Internet connection appears to be offline."
        case 13:
            return "A server with the specified hostname could not be found."
        case 14:
            return blockedByPolicy ? "Frame load interrupted" : "cancelled"
        case 15:
            return "Too many redirects."
        case 17, 18:
            return "Authentication is required."
        default:
            return "The operation couldn't be completed."
        }
    }
}

/// Opt-in diagnostics on stderr (`LYRA_AGENT_TRACE=1`). Never logs cookies, storage values or page content.
enum AgentTrace {
    static let enabled: Bool = ProcessInfo.processInfo.environment["LYRA_AGENT_TRACE"] != nil

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data("[agent] \(message())\n".utf8))
    }
}

/// Test hook: `LYRA_AGENT_TEST_PAGE_DIR` + `LYRA_AGENT_TEST_PAGE` make the helper serve a local folder at
/// `https://lyra-test.test/` and open that page instead of the service's home page (the tests' tone page).
/// `LYRA_AGENT_TEST_PAGE_HOST` names another host (the session-sync test serves its cookie page from a host inside
/// youtube.com, so the cookie falls inside the service's session domains).
/// Only the launching process controls the environment; the navigation policy allows nothing else new.
enum AgentTestPage {
    static var host: String {
        let value = ProcessInfo.processInfo.environment["LYRA_AGENT_TEST_PAGE_HOST"]
        return (value?.isEmpty == false) ? value! : "lyra-test.test"
    }
    static var folder: String? {
        let value = ProcessInfo.processInfo.environment["LYRA_AGENT_TEST_PAGE_DIR"]
        return (value?.isEmpty == false) ? value : nil
    }
    static var url: String? {
        guard folder != nil, let page = ProcessInfo.processInfo.environment["LYRA_AGENT_TEST_PAGE"], !page.isEmpty else { return nil }
        return "https://\(host)/\(page)"
    }
    static func allows(_ urlString: String) -> Bool {
        guard folder != nil, let url = URL(string: urlString) else { return false }
        return url.scheme == "https" && url.host == host
    }
}
