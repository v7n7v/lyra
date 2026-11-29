import XCTest
@testable import LyraCore

/// Phase D session-sync scoping and storage-injection script (S1).
final class SessionSyncTests: XCTestCase {

    private func cookie(_ name: String, _ domain: String) -> SerializableCookie {
        SerializableCookie(name: name, value: "v-\(name)", domain: domain, path: "/")
    }

    func testCookiesAreScopedPerService() {
        let all = [cookie("a", ".spotify.com"), cookie("b", "open.spotify.com"), cookie("c", ".apple.com"),
                   cookie("d", ".youtube.com"), cookie("e", ".google.com"), cookie("f", ".evil-spotify.com"),
                   cookie("g", ".example.com")]
        XCTAssertEqual(SessionSync.filterCookies(all, for: .spotify).map(\.name), ["a", "b"])
        XCTAssertEqual(SessionSync.filterCookies(all, for: .appleMusic).map(\.name), ["c"])
        XCTAssertEqual(SessionSync.filterCookies(all, for: .youtubeMusic).map(\.name), ["d", "e"])
        XCTAssertTrue(SessionSync.filterCookies([cookie("", ".spotify.com")], for: .spotify).isEmpty)
    }

    func testStorageIsLimitedToThePlayerOrigins() {
        let storage = ["open.spotify.com": ["k": "v"], "evil.com": ["k": "v"], "music.apple.com": ["t": "x"],
                       "OPEN.Spotify.com": ["k2": "v2"]]
        let spotify = SessionSync.filterStorage(storage, for: .spotify)
        XCTAssertEqual(Set(spotify.keys), ["open.spotify.com"])
        XCTAssertEqual(spotify["open.spotify.com"], ["k": "v", "k2": "v2"])
        XCTAssertEqual(SessionSync.filterStorage(storage, for: .appleMusic), ["music.apple.com": ["t": "x"]])
        XCTAssertTrue(SessionSync.filterStorage(storage, for: .youtubeMusic).isEmpty)
    }

    func testStorageBoundsAreEnforced() {
        let tooLongKey = String(repeating: "k", count: SessionSync.maxStorageKeyLength + 1)
        let tooLongValue = String(repeating: "v", count: SessionSync.maxStorageValueLength + 1)
        let items = [tooLongKey: "x", "big": tooLongValue, "": "empty-key", "ok": "1"]
        XCTAssertEqual(SessionSync.filterStorage(["open.spotify.com": items], for: .spotify),
                       ["open.spotify.com": ["ok": "1"]])
        var many: [String: String] = [:]
        for i in 0..<(SessionSync.maxStorageKeysPerOrigin + 50) { many["key\(i)"] = "v" }
        XCTAssertEqual(SessionSync.filterStorage(["open.spotify.com": many], for: .spotify)["open.spotify.com"]?.count,
                       SessionSync.maxStorageKeysPerOrigin)
    }

    func testInjectionScriptHasHostnameGuardAndSkipsEqualValues() throws {
        let script = try XCTUnwrap(SessionSync.storageInjectionScript(origin: "open.spotify.com", items: ["token": "abc"]))
        XCTAssertTrue(script.contains("location.hostname !== \"open.spotify.com\""))
        XCTAssertTrue(script.contains("localStorage.getItem(k) !== v"), "equal values are not rewritten")
        XCTAssertTrue(script.contains("[\"token\",\"abc\"]"))
        // The guard comes before any write.
        let guardIndex = try XCTUnwrap(script.range(of: "location.hostname")).lowerBound
        let writeIndex = try XCTUnwrap(script.range(of: "setItem")).lowerBound
        XCTAssertLessThan(guardIndex, writeIndex)
    }

    func testInjectionScriptEscapesHostileValues() throws {
        let hostile = "\"; alert(1); //</script><script>evil()</script>\\ 'q' \u{2028}\u{2029} é 日本 \u{1F3B5}\n"
        let script = try XCTUnwrap(SessionSync.storageInjectionScript(
            origin: "open.spotify.com", items: ["k\"</script>": hostile, "__proto__": "x"]))
        XCTAssertFalse(script.contains("</script"), "no raw </script>")
        XCTAssertFalse(script.contains("<script"))
        XCTAssertFalse(script.contains("\u{2028}"))
        XCTAssertFalse(script.contains("\u{2029}"))
        XCTAssertFalse(script.contains("alert(1); //</"))
        XCTAssertTrue(script.contains("\\u003c/script\\u003e") || script.contains("\\u003c\\/script\\u003e"))
        XCTAssertTrue(script.contains("\\\""), "quotes are backslash-escaped")
        XCTAssertTrue(script.contains("é"), "plain unicode survives")
        XCTAssertTrue(script.contains("[\"__proto__\",\"x\"]"), "pairs are data, not object keys")
    }

    func testScriptLiteralRoundTripsThroughJSON() throws {
        let samples = ["plain", "a\"b", "</script>", "line\nbreak", "\u{2028}", "emoji \u{1F3B5}", "back\\slash", "<>&"]
        for sample in samples {
            let literal = SessionSync.scriptLiteral(sample)
            let decoded = try JSONDecoder().decode(String.self, from: Data(literal.utf8))
            XCTAssertEqual(decoded, sample)
            XCTAssertFalse(literal.contains("<"))
            XCTAssertFalse(literal.contains(">"))
        }
    }

    func testScriptsAreBuiltOnlyForAllowedOrigins() {
        let storage = ["open.spotify.com": ["a": "1"], "evil.com": ["b": "2"], "music.apple.com": ["c": "3"]]
        let scripts = SessionSync.storageInjectionScripts(for: .spotify, storage: storage)
        XCTAssertEqual(Set(scripts.keys), ["open.spotify.com"])
        XCTAssertFalse(scripts.values.contains { $0.contains("evil.com") || $0.contains("music.apple.com") })
        XCTAssertTrue(SessionSync.storageInjectionScripts(for: .youtubeMusic, storage: storage).isEmpty)
        XCTAssertNil(SessionSync.storageInjectionScript(origin: "", items: ["a": "1"]))
        XCTAssertNil(SessionSync.storageInjectionScript(origin: "open.spotify.com", items: [:]))
    }
}
