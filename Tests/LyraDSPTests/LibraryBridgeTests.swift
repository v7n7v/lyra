import XCTest
@testable import LyraCore

/// Phase D / S3: validation of everything a streaming Library page may tell the app, the session
/// capture scoping, and the enabled-services setting.
final class LibraryBridgeTests: XCTestCase {
    private let spotifyID = "6dOtVTDdiauQNBQEDOtlAB"

    // MARK: Sender trust

    func testTrustedSenderRequiresMainFrameHttpsAndPlayerOrigin() {
        XCTAssertTrue(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "open.spotify.com", isMainFrame: true))
        XCTAssertTrue(LibraryBridge.isTrustedSender(service: .spotify, scheme: "HTTPS", host: "OPEN.SPOTIFY.COM", isMainFrame: true))
        XCTAssertTrue(LibraryBridge.isTrustedSender(service: .appleMusic, scheme: "https", host: "music.apple.com", isMainFrame: true))

        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "open.spotify.com", isMainFrame: false), "sub-frames are untrusted")
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "http", host: "open.spotify.com", isMainFrame: true), "https only")
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "accounts.spotify.com", isMainFrame: true), "login pages never talk to the bridge")
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "evil.open.spotify.com", isMainFrame: true))
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "open.spotify.com.evil.net", isMainFrame: true))
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .spotify, scheme: "https", host: "music.apple.com", isMainFrame: true), "another service's origin")
        XCTAssertFalse(LibraryBridge.isTrustedSender(service: .appleMusic, scheme: "https", host: "", isMainFrame: true))
    }

    // MARK: Deck and track ID parsing

    func testDeckParsing() {
        XCTAssertEqual(LibraryBridge.parseDeck("A"), .a)
        XCTAssertEqual(LibraryBridge.parseDeck("B"), .b)
        XCTAssertNil(LibraryBridge.parseDeck("a"))
        XCTAssertNil(LibraryBridge.parseDeck("C"))
        XCTAssertNil(LibraryBridge.parseDeck(""))
        XCTAssertNil(LibraryBridge.parseDeck(nil))
        XCTAssertNil(LibraryBridge.parseDeck(1))
    }

    func testTrackIDValidationPerService() {
        XCTAssertEqual(LibraryBridge.parseTrackID(spotifyID, service: .spotify), spotifyID)
        XCTAssertNil(LibraryBridge.parseTrackID(spotifyID, service: .appleMusic), "IDs are per service")
        XCTAssertNil(LibraryBridge.parseTrackID("short", service: .spotify))
        XCTAssertNil(LibraryBridge.parseTrackID("\(spotifyID.dropLast())'", service: .spotify))
        XCTAssertNil(LibraryBridge.parseTrackID("../../etc/passwd", service: .spotify))
        XCTAssertNil(LibraryBridge.parseTrackID(42, service: .spotify))
        XCTAssertEqual(LibraryBridge.parseTrackID("1440857786", service: .appleMusic), "1440857786")
        XCTAssertEqual(LibraryBridge.parseTrackID("i.ZVgPZJmTqqYJQ", service: .appleMusic), "i.ZVgPZJmTqqYJQ")
        XCTAssertNil(LibraryBridge.parseTrackID("1440857786\";alert(1);\"", service: .appleMusic))
    }

    // MARK: Action parsing

    func testLoadAction() {
        let body: [String: Any] = [
            "action": "load", "deck": "B", "trackID": spotifyID,
            "title": "  Some\n  Song  ", "artist": "An Artist",
            "artworkURL": "https://i.scdn.co/image/abc", "autoPlay": true
        ]
        guard case .load(let deck, let trackID, let title, let artist, let artwork, let autoPlay)? =
                LibraryBridge.parse(body, service: .spotify) else {
            return XCTFail("a valid load message must parse")
        }
        XCTAssertEqual(deck, .b)
        XCTAssertEqual(trackID, spotifyID)
        XCTAssertEqual(title, "Some Song", "whitespace collapsed")
        XCTAssertEqual(artist, "An Artist")
        XCTAssertEqual(artwork, "https://i.scdn.co/image/abc")
        XCTAssertEqual(autoPlay, true)
    }

    func testLoadActionRejectsBadFieldsAndCleansOptionalOnes() {
        var body: [String: Any] = ["action": "load", "deck": "A", "trackID": spotifyID, "title": "", "artworkURL": "http://x.example/a.png"]
        guard case .load(_, _, let title, let artist, let artwork, let autoPlay)? = LibraryBridge.parse(body, service: .spotify) else {
            return XCTFail("optional fields must not reject a load")
        }
        XCTAssertEqual(title, "Spotify Track", "an empty title gets a default")
        XCTAssertEqual(artist, "")
        XCTAssertNil(artwork, "non-https artwork is dropped")
        XCTAssertNil(autoPlay)

        body["trackID"] = "nope"
        XCTAssertNil(LibraryBridge.parse(body, service: .spotify), "invalid track ID")
        body["trackID"] = spotifyID
        body["deck"] = "Z"
        XCTAssertNil(LibraryBridge.parse(body, service: .spotify), "invalid deck")
        body.removeValue(forKey: "deck")
        XCTAssertNil(LibraryBridge.parse(body, service: .spotify), "missing deck")
    }

    func testTitleIsBounded() {
        let body: [String: Any] = ["action": "load", "deck": "A", "trackID": spotifyID, "title": String(repeating: "x", count: 5000)]
        guard case .load(_, _, let title, _, _, _)? = LibraryBridge.parse(body, service: .spotify) else {
            return XCTFail("must parse")
        }
        XCTAssertLessThanOrEqual(title.count, 200)
    }

    func testUnknownAndMalformedMessagesAreRejected() {
        XCTAssertNil(LibraryBridge.parse("load", service: .spotify))
        XCTAssertNil(LibraryBridge.parse(["action": 5], service: .spotify))
        XCTAssertNil(LibraryBridge.parse(["action": "eval", "code": "alert(1)"], service: .spotify))
        XCTAssertNil(LibraryBridge.parse([String: Any](), service: .spotify))
    }

    func testQueueItemsAction() {
        let body: [String: Any] = ["action": "queueItems", "source": " My\nPlaylist ", "items": [["trackID": spotifyID, "title": "T"]]]
        guard case .queueItems(let source, _)? = LibraryBridge.parse(body, service: .spotify) else {
            return XCTFail("a queueItems message must parse")
        }
        XCTAssertEqual(source, "My Playlist")
        XCTAssertNil(LibraryBridge.parse(["action": "queueItems", "items": "not an array"], service: .spotify))
    }

    func testDragActions() {
        guard case .dragStart(let title, let trackID)? = LibraryBridge.parse(
            ["action": "dragStart", "title": "Song", "trackID": spotifyID], service: .spotify) else {
            return XCTFail("dragStart must parse")
        }
        XCTAssertEqual(title, "Song")
        XCTAssertEqual(trackID, spotifyID)

        guard case .dragStart(_, let badID)? = LibraryBridge.parse(
            ["action": "dragStart", "title": "Song", "trackID": "bad"], service: .spotify) else {
            return XCTFail("a bad optional trackID must not reject the drag")
        }
        XCTAssertNil(badID)

        guard case .dragEnd? = LibraryBridge.parse(["action": "dragEnd"], service: .spotify) else {
            return XCTFail("dragEnd must parse")
        }
    }

    func testCopyLinkMustStayOnTheServicesDomains() {
        let good = "https://open.spotify.com/track/\(spotifyID)"
        guard case .copyLink(let url)? = LibraryBridge.parse(["action": "copyLink", "url": good], service: .spotify) else {
            return XCTFail("a link on the service's domain must parse")
        }
        XCTAssertEqual(url, good)
        XCTAssertNil(LibraryBridge.parse(["action": "copyLink", "url": "https://evil.example/x"], service: .spotify))
        XCTAssertNil(LibraryBridge.parse(["action": "copyLink", "url": "http://open.spotify.com/x"], service: .spotify))
        XCTAssertNil(LibraryBridge.parse(["action": "copyLink", "url": "javascript:alert(1)"], service: .spotify))
        XCTAssertNil(LibraryBridge.parse(["action": "copyLink", "url": good], service: .appleMusic))
    }

    func testArtworkURLRules() {
        XCTAssertNotNil(LibraryBridge.safeArtworkURL("https://is1-ssl.mzstatic.com/image/a.jpg"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("http://is1-ssl.mzstatic.com/a.jpg"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("https://user:pw@host.example/a.jpg"))
        XCTAssertNil(LibraryBridge.safeArtworkURL("file:///etc/passwd"))
        XCTAssertNil(LibraryBridge.safeArtworkURL(""))
        XCTAssertNil(LibraryBridge.safeArtworkURL(nil))
        XCTAssertNil(LibraryBridge.safeArtworkURL("https://host.example/" + String(repeating: "a", count: 3000)))
    }

    // MARK: Dropped links

    func testDroppedStreamingLinks() {
        // The exact payload the Library page scripts put on a drag (ServicePageScripts.payloadURL).
        let dragged = LibraryBridge.droppedTrack(from: "lyra://load?service=spotify&v=\(spotifyID)&title=X&artist=Y&art=")
        XCTAssertEqual(dragged?.service, .spotify)
        XCTAssertEqual(dragged?.trackID, spotifyID)
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "lyra://load?service=appleMusic&v=1440857786&title=&artist=&art=")?.trackID,
                       "1440857786")
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "https://open.spotify.com/track/\(spotifyID)?si=abc")?.service, .spotify)
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "https://open.spotify.com/intl-de/track/\(spotifyID)")?.trackID, spotifyID)
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "spotify:track:\(spotifyID)")?.trackID, spotifyID)
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "https://music.apple.com/us/album/some-album/1440857000?i=1440857786")?.trackID, "1440857786")
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "https://music.apple.com/us/song/some-song/1440857786")?.service, .appleMusic)
        XCTAssertEqual(LibraryBridge.droppedTrack(from: "lyra://load?service=spotify&id=\(spotifyID)&title=x")?.service, .spotify)

        XCTAssertNil(LibraryBridge.droppedTrack(from: "https://open.spotify.com/track/short"))
        XCTAssertNil(LibraryBridge.droppedTrack(from: "https://open.spotify.com/playlist/\(spotifyID)"))
        XCTAssertNil(LibraryBridge.droppedTrack(from: "https://evil.example/track/\(spotifyID)"))
        XCTAssertNil(LibraryBridge.droppedTrack(from: "http://open.spotify.com/track/\(spotifyID)"))
        XCTAssertNil(LibraryBridge.droppedTrack(from: "lyra://load?v=yhKSV2aE3lU"), "YouTube links stay on their own path")
        XCTAssertNil(LibraryBridge.droppedTrack(from: "lyra://load?service=youtubeMusic&id=yhKSV2aE3lU"))
        XCTAssertNil(LibraryBridge.droppedTrack(from: "lyra://load?service=spotify&id=bad"))
    }

    // MARK: Adapter errors

    func testAdapterStatusLines() {
        XCTAssertEqual(
            LibraryBridge.adapterStatus(service: .spotify, message: "adapter:no-media"),
            "Spotify's player changed; this Lyra version can't control it (no-media)"
        )
        XCTAssertEqual(
            LibraryBridge.adapterStatus(service: .appleMusic, message: "adapter:no-player-api: MusicKit missing"),
            "Apple Music's player changed; this Lyra version can't control it (no-player-api)"
        )
        XCTAssertTrue(LibraryBridge.adapterStatus(service: .spotify, message: "adapter:not-signed-in")?.contains("not signed in") == true)
        XCTAssertEqual(
            LibraryBridge.adapterStatus(service: nil, message: "adapter:no-media"),
            "The streaming service's player changed; this Lyra version can't control it (no-media)"
        )
        // The helper's format names the service first: the code is the part after it.
        XCTAssertEqual(
            LibraryBridge.adapterStatus(service: .appleMusic, message: "adapter:appleMusic:no-media"),
            "Apple Music's player changed; this Lyra version can't control it (no-media)"
        )
        XCTAssertTrue(LibraryBridge.adapterStatus(service: .spotify, message: "adapter:spotify:off-player")?
            .contains("sign in to Spotify") == true)
        XCTAssertNotNil(LibraryBridge.adapterStatus(service: .spotify, message: "adapter:"))
        XCTAssertNil(LibraryBridge.adapterStatus(service: .spotify, message: "Failed to load page"))
    }

    // MARK: Session capture

    private func cookie(_ name: String, _ domain: String) -> SerializableCookie {
        SerializableCookie(name: name, value: "secret", domain: domain, path: "/")
    }

    func testOnlyTheServicesSessionCookiesAreShared() {
        let jar = [
            cookie("sp_dc", ".spotify.com"), cookie("sp_t", "open.spotify.com"),
            cookie("media-user-token", ".apple.com"), cookie("SAPISID", ".youtube.com"),
            cookie("session", "evil.example"), cookie("x", ".notspotify.com")
        ]
        XCTAssertEqual(Set(LibraryBridge.sessionCookies(jar, for: .spotify).map(\.name)), ["sp_dc", "sp_t"])
        XCTAssertEqual(LibraryBridge.sessionCookies(jar, for: .appleMusic).map(\.name), ["media-user-token"])
        XCTAssertEqual(LibraryBridge.sessionCookies(jar, for: .youtubeMusic).map(\.name), ["SAPISID"])
    }

    func testStorageDumpMustComeFromAPlayerOrigin() throws {
        let good: [String: Any] = ["host": "open.spotify.com", "data": ["token": "abc", "n": "1"]]
        let parsed = try XCTUnwrap(LibraryBridge.parseStorageDump(good, service: .spotify))
        XCTAssertEqual(parsed.origin, "open.spotify.com")
        XCTAssertEqual(parsed.entries, ["token": "abc", "n": "1"])

        XCTAssertNil(LibraryBridge.parseStorageDump(good, service: .appleMusic), "dump from another service's origin")
        XCTAssertNil(LibraryBridge.parseStorageDump(["host": "accounts.spotify.com", "data": ["a": "b"]], service: .spotify))
        XCTAssertNil(LibraryBridge.parseStorageDump(["host": "evil.example", "data": ["a": "b"]], service: .spotify))
        XCTAssertNil(LibraryBridge.parseStorageDump(["data": ["a": "b"]], service: .spotify))
        XCTAssertNil(LibraryBridge.parseStorageDump("not a dump", service: .spotify))
        XCTAssertNil(LibraryBridge.parseStorageDump(nil, service: .spotify))
    }

    func testStorageDumpIsBounded() throws {
        var data: [String: Any] = ["ok": "v", "number": 5, "huge": String(repeating: "x", count: LibraryBridge.maxStorageValueLength + 1)]
        for i in 0..<(LibraryBridge.maxStorageEntries + 50) { data["k\(i)"] = "v" }
        let parsed = try XCTUnwrap(LibraryBridge.parseStorageDump(["host": "music.apple.com", "data": data], service: .appleMusic))
        XCTAssertLessThanOrEqual(parsed.entries.count, LibraryBridge.maxStorageEntries)
        XCTAssertNil(parsed.entries["huge"], "oversized values are skipped")
        XCTAssertNil(parsed.entries["number"], "non-string values are skipped")
    }

    func testSignInHintUsesCookieNamesOnTheServicesDomains() {
        XCTAssertTrue(LibraryBridge.looksSignedIn(service: .spotify, cookies: [cookie("sp_dc", ".spotify.com")]))
        XCTAssertFalse(LibraryBridge.looksSignedIn(service: .spotify, cookies: [cookie("sp_t", ".spotify.com")]))
        XCTAssertFalse(LibraryBridge.looksSignedIn(service: .spotify, cookies: [cookie("sp_dc", ".evil.example")]))
        XCTAssertTrue(LibraryBridge.looksSignedIn(service: .appleMusic, cookies: [cookie("media-user-token", ".apple.com")]))
        XCTAssertFalse(LibraryBridge.looksSignedIn(service: .appleMusic, cookies: []))
    }

    // MARK: Settings

    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    func testDefaultsToYouTubeMusicOnly() {
        XCTAssertEqual(StudioSettings().enabledServices, [.youtubeMusic])
    }

    func testOlderSettingsWithoutServicesDecodeToYouTubeMusic() throws {
        let settings = try decode(#"{"defaultStartOffsetSeconds": 9, "autoPlayOnLoad": true}"#)
        XCTAssertEqual(settings.enabledServices, [.youtubeMusic])
        XCTAssertEqual(settings.defaultStartOffsetSeconds, 9)
        XCTAssertEqual(try decode("{}").enabledServices, [.youtubeMusic])
    }

    func testEnabledServicesPersistAndRoundTrip() throws {
        let settings = StudioSettings(enabledServices: [.youtubeMusic, .spotify, .appleMusic])
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: data)
        XCTAssertEqual(decoded.enabledServices, [.youtubeMusic, .spotify, .appleMusic])
        XCTAssertEqual(decoded, settings)
    }

    func testEnabledServicesAreNormalized() throws {
        // Unknown services (a newer file) are skipped, duplicates collapse, YouTube Music is always there.
        XCTAssertEqual(
            try decode(#"{"enabledServices": ["spotify", "tidal", "spotify", "appleMusic"]}"#).enabledServices,
            [.youtubeMusic, .spotify, .appleMusic]
        )
        XCTAssertEqual(try decode(#"{"enabledServices": []}"#).enabledServices, [.youtubeMusic])
        XCTAssertEqual(try decode(#"{"enabledServices": 7}"#).enabledServices, [.youtubeMusic], "a damaged key resets only itself")
        XCTAssertEqual(StudioSettings(enabledServices: [.appleMusic, .appleMusic]).enabledServices, [.youtubeMusic, .appleMusic])
    }

    func testSettingsStorePersistsEnabledServices() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = StudioSettingsStore(storageURL: url)
        store.save(StudioSettings(enabledServices: [.youtubeMusic, .appleMusic]))
        XCTAssertEqual(StudioSettingsStore(storageURL: url).load().enabledServices, [.youtubeMusic, .appleMusic])
    }
}
