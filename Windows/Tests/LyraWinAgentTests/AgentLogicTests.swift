import Foundation
import LyraCore
import XCTest
@testable import LyraWinAgentCore

/// The pure parts of the Windows streaming helper: argument parsing, the navigation allow-list, cookie dates,
/// WebView2 script-result unwrapping and metadata parsing.
final class AgentLogicTests: XCTestCase {
    // MARK: Arguments

    func testDeckArgument() {
        XCTAssertEqual(AgentArguments.parse(["x.exe", "--deck", "B"]).deck, .b)
        XCTAssertEqual(AgentArguments.parse(["x.exe", "--deck", "b"]).deck, .b)
        XCTAssertEqual(AgentArguments.parse(["x.exe", "--deck", "A"]).deck, .a)
        XCTAssertEqual(AgentArguments.parse(["x.exe", "--deck", "Z"]).deck, .a)   // like the Mac: anything but B is A
        XCTAssertEqual(AgentArguments.parse(["x.exe"]).deck, .a)
        XCTAssertEqual(AgentArguments.parse(["x.exe"], defaultDeck: .b).deck, .b)
        XCTAssertEqual(AgentArguments.parse(["x.exe", "--deck"], defaultDeck: .b).deck, .b)
    }

    func testParentPIDArgument() {
        XCTAssertEqual(AgentArguments.parse(["x", "--deck", "A", "--parent-pid", "1234"]).parentPID, 1234)
        XCTAssertNil(AgentArguments.parse(["x", "--parent-pid", "abc"]).parentPID)
        XCTAssertNil(AgentArguments.parse(["x", "--parent-pid", "0"]).parentPID)
        XCTAssertNil(AgentArguments.parse(["x"]).parentPID)
    }

    func testUserDataFolder() {
        XCTAssertEqual(AgentPaths.userDataFolder(deck: .a, environment: ["LOCALAPPDATA": "C:\\Users\\u\\AppData\\Local"]),
                       "C:\\Users\\u\\AppData\\Local\\Lyra\\WebView2\\DeckA")
        XCTAssertEqual(AgentPaths.userDataFolder(deck: .b, environment: ["LOCALAPPDATA": "C:\\L", "LYRA_WEBVIEW2_USER_DATA": "D:\\scratch\\"]),
                       "D:\\scratch\\DeckB")
    }

    // MARK: Navigation allow-list

    private func allowed(_ url: String, _ service: StreamingService = .youtubeMusic, popup: Bool = false,
                         signIn: Bool = false, visible: Bool = false) -> Bool {
        NavigationPolicy.allowsNavigation(url, service: service, isPopup: popup, signInActive: signIn, windowVisible: visible)
    }

    func testMainFrameAllowList() {
        XCTAssertTrue(allowed("https://music.youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertTrue(allowed("https://www.youtube.com/watch?v=x"))
        XCTAssertTrue(allowed("about:blank"))
        XCTAssertFalse(allowed("http://music.youtube.com/"), "https only")
        XCTAssertFalse(allowed("https://evil.example.com/"))
        XCTAssertFalse(allowed("https://notyoutube.com/"), "suffix must be a real subdomain")
        XCTAssertFalse(allowed("https://music.youtube.com.evil.com/"))
        XCTAssertFalse(allowed("file:///C:/Windows/win.ini"))
        XCTAssertFalse(allowed("javascript:alert(1)"))
        XCTAssertFalse(allowed("data:text/html,hi"))
        XCTAssertFalse(allowed("not a url"))
        XCTAssertFalse(allowed("https://open.spotify.com/", .youtubeMusic), "another service's origin is off-list")
        XCTAssertTrue(allowed("https://open.spotify.com/track/abc", .spotify))
        XCTAssertTrue(allowed("https://music.apple.com/song/1", .appleMusic))
    }

    func testSingleSignOnOnlyDuringSignIn() {
        let sso = "https://appleid.apple.com/auth"
        XCTAssertFalse(allowed(sso, .spotify), "never during playback")
        XCTAssertFalse(allowed(sso, .spotify, signIn: true, visible: false), "sign-in flag alone is not enough")
        XCTAssertFalse(allowed(sso, .spotify, signIn: false, visible: true), "a visible window alone is not enough")
        XCTAssertTrue(allowed(sso, .spotify, signIn: true, visible: true))
        XCTAssertTrue(allowed("https://accounts.google.com/signin", .spotify, popup: true), "pop-ups always get SSO")
        XCTAssertFalse(allowed("https://evil.example.com/", .spotify, popup: true))
    }

    func testPopupRules() {
        let url = "https://accounts.google.com/o/oauth2"
        XCTAssertTrue(NavigationPolicy.allowsPopup(url, service: .youtubeMusic, windowVisible: true, openPopups: 0))
        XCTAssertTrue(NavigationPolicy.allowsPopup(url, service: .youtubeMusic, windowVisible: true, openPopups: 1))
        XCTAssertFalse(NavigationPolicy.allowsPopup(url, service: .youtubeMusic, windowVisible: true, openPopups: 2), "at most two")
        XCTAssertFalse(NavigationPolicy.allowsPopup(url, service: .youtubeMusic, windowVisible: false, openPopups: 0), "hidden window: no pop-ups")
        XCTAssertFalse(NavigationPolicy.allowsPopup("https://evil.example.com/", service: .youtubeMusic, windowVisible: true, openPopups: 0))
        XCTAssertTrue(NavigationPolicy.allowsPopup("", service: .youtubeMusic, windowVisible: true, openPopups: 0), "window.open() without a URL")
        XCTAssertFalse(NavigationPolicy.allowsPopup("not a url", service: .youtubeMusic, windowVisible: true, openPopups: 0))
    }

    func testNavigationErrorText() {
        XCTAssertEqual(NavigationErrorText.message(status: 14, blockedByPolicy: true), "Frame load interrupted")
        XCTAssertEqual(NavigationErrorText.message(status: 14, blockedByPolicy: false), "cancelled")
        XCTAssertEqual(NavigationErrorText.message(status: 13, blockedByPolicy: false), "A server with the specified hostname could not be found.")
        XCTAssertEqual(NavigationErrorText.message(status: 11, blockedByPolicy: false), "The Internet connection appears to be offline.")
        XCTAssertFalse(NavigationErrorText.message(status: 0, blockedByPolicy: false).isEmpty)
    }

    // MARK: Cookies

    func testCookieDateConversion() {
        // `Date` decodes the wire value (seconds since 2001-01-01); WebView2 wants seconds since 1970.
        XCTAssertEqual(CookieConversion.expiresUnixSeconds(Date(timeIntervalSinceReferenceDate: 0)), 978_307_200)
        XCTAssertEqual(CookieConversion.expiresUnixSeconds(Date(timeIntervalSince1970: 1_800_000_000)), 1_800_000_000)
        XCTAssertEqual(CookieConversion.expiresUnixSeconds(nil), -1, "session cookie")
        XCTAssertEqual(CookieConversion.expiresUnixSeconds(Date(timeIntervalSince1970: -5)), -1)

        // End to end through the IPC encoding the app uses.
        let cookie = SerializableCookie(name: "SID", value: "v", domain: ".youtube.com", path: "/",
                                        expiresDate: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let data = try! JSONEncoder().encode(cookie)
        let json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual((json["expiresDate"] as? NSNumber)?.doubleValue, 800_000_000)   // 2001-based on the wire
        let decoded = try! JSONDecoder().decode(SerializableCookie.self, from: data)
        XCTAssertEqual(CookieConversion.expiresUnixSeconds(decoded.expiresDate), 800_000_000 + 978_307_200)
    }

    // MARK: Script results

    func testDecodeSingleEncodedObject() {
        let value = ScriptResult.decode(#"{"paused":true,"currentTime":12.5,"duration":200,"title":"T","n":null}"#)
        let info = value as? [String: Any]
        XCTAssertNotNil(info)
        XCTAssertEqual(ScriptResult.bool(info?["paused"]), true)
        XCTAssertEqual(ScriptResult.double(info?["currentTime"]), 12.5)
        XCTAssertEqual(ScriptResult.double(info?["duration"]), 200)
        XCTAssertEqual(info?["title"] as? String, "T")
    }

    func testDecodeDoubleEncodedObject() {
        // A script ending in JSON.stringify({...}): WebView2 returns a JSON string holding JSON.
        let raw = #""{\"title\":\"Song\",\"artist\":\"A\",\"duration\":201.5}""#
        let value = ScriptResult.decode(raw)
        XCTAssertEqual(value as? String, #"{"title":"Song","artist":"A","duration":201.5}"#)
        let dictionary = ScriptResult.dictionary(value)
        XCTAssertEqual(dictionary?["title"] as? String, "Song")
        // Both forms give the same metadata.
        let single = DeckAgent.parseMetadata(ScriptResult.decode(#"{"title":"Song","artist":"A","duration":201.5}"#))
        let double = DeckAgent.parseMetadata(value)
        XCTAssertEqual(single?.title, "Song")
        XCTAssertEqual(single?.title, double?.title)
        XCTAssertEqual(single?.duration, double?.duration)
    }

    func testDecodeScalarsAndNull() {
        XCTAssertEqual(ScriptResult.bool(ScriptResult.decode("true")), true)
        XCTAssertEqual(ScriptResult.bool(ScriptResult.decode("false")), false)
        XCTAssertEqual(ScriptResult.double(ScriptResult.decode("3.25")), 3.25)
        XCTAssertEqual(ScriptResult.decode(#""text""#) as? String, "text")
        XCTAssertNil(ScriptResult.decode("null"), "undefined / null")
        XCTAssertNil(ScriptResult.decode(nil), "failed script")
        XCTAssertNil(ScriptResult.decode(""))
        XCTAssertNil(ScriptResult.decode("{broken"))
        XCTAssertNil(ScriptResult.dictionary("not json"))
        XCTAssertNil(ScriptResult.dictionary(nil))
    }

    func testMetadataBounds() {
        let long = String(repeating: "x", count: 500)
        let meta = DeckAgent.parseMetadata(ScriptResult.decode(#"{"title":"  \#(long)  ","artist":"A","artworkURL":"http://insecure/a.png","duration":-3}"#))
        XCTAssertEqual(meta?.title.count, 300)
        XCTAssertNil(meta?.artworkURL, "only https artwork")
        XCTAssertEqual(meta?.duration, 0)
        let ok = DeckAgent.parseMetadata(ScriptResult.decode(#"{"title":"t","artworkURL":"https://i.example/a.png"}"#))
        XCTAssertEqual(ok?.artworkURL, "https://i.example/a.png")
    }

    func testErrorCodeSanitising() {
        XCTAssertEqual(DeckAgent.sanitizedCode("no-media"), "no-media")
        XCTAssertEqual(DeckAgent.sanitizedCode("bad code!"), "unknown")
        XCTAssertEqual(DeckAgent.sanitizedCode(String(repeating: "a", count: 41)), "unknown")
        XCTAssertEqual(DeckAgent.sanitizedCode(nil), "unknown")
    }
}
