import XCTest
import JavaScriptCore
@testable import LyraCore
@testable import LyraStreamingAdapters

/// Phase D (S2): the Apple Music / Spotify adapters, the Library page scripts and the stream import parser.
/// The page scripts cannot run against the real services here, so the tests (1) parse every script with
/// JavaScriptCore (a syntax error would silently disable a whole service) and (2) run the synchronous
/// query scripts against small fake `window` / `document` objects to pin the stable output shapes.
final class StreamAdaptersTests: XCTestCase {

    // MARK: Fixtures

    private let spotifyID = "6dOtVTDdiauQNBQEDOtlAB"
    private let appleID = "1440857786"

    private func item(_ id: String, title: String = "T", artist: String = "A",
                       duration: Any? = 200, art: Any? = nil) -> [String: Any] {
        var dict: [String: Any] = ["trackID": id, "title": title, "artist": artist]
        if let duration { dict["durationSeconds"] = duration }
        if let art { dict["artworkURL"] = art }
        return dict
    }

    private func spotifyIDs(_ count: Int) -> [String] {
        (0..<count).map { n in
            let suffix = String(n)
            return String(repeating: "a", count: 22 - suffix.count) + suffix
        }
    }

    // MARK: streamItems

    func testStreamItemsAcceptsValidItemsForEachService() {
        let spotify = QueueImportParser.streamItems(service: .spotify, from: [item(spotifyID, title: "luther", artist: "Kendrick Lamar, SZA")])
        XCTAssertEqual(spotify.count, 1)
        XCTAssertEqual(spotify[0].source, .stream(service: .spotify, trackID: spotifyID))
        XCTAssertEqual(spotify[0].trackID, "sp:" + spotifyID)
        XCTAssertEqual(spotify[0].title, "luther")
        XCTAssertEqual(spotify[0].durationSeconds, 200)

        let apple = QueueImportParser.streamItems(service: .appleMusic, from: [item(appleID), item("i.ZVgPZJmTqqYJQ")])
        XCTAssertEqual(apple.map(\.source), [.stream(service: .appleMusic, trackID: appleID),
                                             .stream(service: .appleMusic, trackID: "i.ZVgPZJmTqqYJQ")])
        XCTAssertEqual(apple[0].trackID, "am:" + appleID)
    }

    func testStreamItemsRejectsBadIDsAndWrongTypes() {
        let raw: [Any] = [
            item("short"),                               // wrong length
            item(spotifyID + "x"),                       // too long
            item("6dOtVTDdiauQNBQEDOtlA'"),              // injection-ish character
            item("6dOtVTDdiauQNBQEDOtlA\""),
            item(appleID),                               // an Apple ID is not a Spotify ID
            "not a dictionary",
            ["trackID": 12345],                          // wrong type
            ["title": "no id"],
            item(spotifyID)                              // the only valid one
        ]
        let items = QueueImportParser.streamItems(service: .spotify, from: raw)
        XCTAssertEqual(items.map(\.trackID), ["sp:" + spotifyID])

        let apple = QueueImportParser.streamItems(service: .appleMusic, from: [
            item("1440857786;alert(1)"), item("i.abc"), item("1234567890123"), item("i.ZVgPZJmTqqYJQ")
        ])
        XCTAssertEqual(apple.map(\.trackID), ["am:i.ZVgPZJmTqqYJQ"])
    }

    func testStreamItemsDeDuplicatesAndCaps() {
        let dupes = QueueImportParser.streamItems(service: .spotify, from: [item(spotifyID), item(spotifyID, title: "again")])
        XCTAssertEqual(dupes.count, 1)
        XCTAssertEqual(dupes[0].title, "T", "the first occurrence wins")

        let many = spotifyIDs(600).map { item($0) as Any }
        let capped = QueueImportParser.streamItems(service: .spotify, from: many)
        XCTAssertEqual(capped.count, QueueImportParser.maxItems)
        XCTAssertEqual(capped.first?.trackID, "sp:" + spotifyIDs(1)[0])
    }

    func testStreamItemsTitleFallbackAndTextCleaning() {
        let spotify = QueueImportParser.streamItems(service: .spotify, from: [item(spotifyID, title: "  \n ", artist: "  Two\n  Words ")])
        XCTAssertEqual(spotify[0].title, "Spotify Track")
        XCTAssertEqual(spotify[0].artist, "Two Words")

        let apple = QueueImportParser.streamItems(service: .appleMusic, from: [["trackID": appleID]])
        XCTAssertEqual(apple[0].title, "Apple Music Track")
        XCTAssertEqual(apple[0].artist, "")

        let long = String(repeating: "x", count: 1000)
        XCTAssertEqual(QueueImportParser.streamItems(service: .spotify, from: [item(spotifyID, title: long)])[0].title.count, 200)
    }

    func testStreamItemsBoundsDurations() {
        func duration(_ value: Any?) -> Double? {
            QueueImportParser.streamItems(service: .spotify, from: [item(spotifyID, duration: value)])[0].durationSeconds
        }
        XCTAssertEqual(duration(215.5), 215.5)
        XCTAssertNil(duration(0))
        XCTAssertNil(duration(-3))
        XCTAssertNil(duration(Double.nan))
        XCTAssertNil(duration(Double.infinity))
        XCTAssertNil(duration(7 * 3600))
        XCTAssertNil(duration("200"), "strings are not numbers")
        XCTAssertNil(duration(nil))
    }

    func testStreamItemsFiltersArtworkHostsPerService() {
        func art(_ service: StreamingService, _ id: String, _ url: String?) -> String? {
            QueueImportParser.streamItems(service: service, from: [item(id, art: url)])[0].artworkURL
        }
        let spotifyArt = "https://i.scdn.co/image/ab67616d00001e02abcdef"
        XCTAssertEqual(art(.spotify, spotifyID, spotifyArt), spotifyArt)
        XCTAssertEqual(art(.spotify, spotifyID, "https://image-cdn-ak.spotifycdn.com/image/x"), "https://image-cdn-ak.spotifycdn.com/image/x")
        XCTAssertNil(art(.spotify, spotifyID, "http://i.scdn.co/image/x"), "https only")
        XCTAssertNil(art(.spotify, spotifyID, "https://evilscdn.co/image/x"), "a string suffix is not a subdomain")
        XCTAssertNil(art(.spotify, spotifyID, "https://scdn.co.evil.com/x"))
        XCTAssertNil(art(.spotify, spotifyID, "https://is1-ssl.mzstatic.com/image/x"), "another service's host")
        XCTAssertNil(art(.spotify, spotifyID, "javascript:alert(1)"))
        XCTAssertNil(art(.spotify, spotifyID, nil))

        let appleArt = "https://is1-ssl.mzstatic.com/image/thumb/Music/x/300x300bb.jpg"
        XCTAssertEqual(art(.appleMusic, appleID, appleArt), appleArt)
        XCTAssertNil(art(.appleMusic, appleID, spotifyArt), "another service's host")
        XCTAssertNil(art(.appleMusic, appleID, "https://notmzstatic.com/x.jpg"))
        XCTAssertNil(art(.appleMusic, appleID, "https://" + String(repeating: "a", count: 2100) + ".mzstatic.com/x"), "over-long URLs are dropped")
    }

    func testStreamItemsForYouTubeProducesTheLegacySource() {
        let items = QueueImportParser.streamItems(service: .youtubeMusic, from: [item("yhKSV2aE3lU", art: "https://i.ytimg.com/vi/x/hq.jpg")])
        XCTAssertEqual(items[0].source, .youtube(videoID: "yhKSV2aE3lU"))
        XCTAssertEqual(items[0].title, "T")
        XCTAssertNotNil(items[0].artworkURL)
    }

    // MARK: Adapter load plans

    func testAppleMusicLoadPlanNavigatesToTheSongPageWhenNotOnService() throws {
        let plan = AppleMusicAdapter().loadPlan(trackID: appleID, autoPlay: true, startSeconds: 12.5, pageIsOnService: false)
        guard case .navigate(let url, let script?) = plan else { return XCTFail("expected navigate with an after-load script, got \(plan)") }
        XCTAssertEqual(url.absoluteString, "https://music.apple.com/song/" + appleID)
        XCTAssertTrue(script.contains("\"" + appleID + "\""), "the ID is embedded as a JSON string literal")
        XCTAssertTrue(script.contains("const AUTOPLAY = true"))
        XCTAssertTrue(script.contains("const START = 12.500"))
        XCTAssertTrue(script.contains("setQueue"))
        XCTAssertTrue(script.contains("seekToTime"))
        XCTAssertTrue(script.contains("10000"), "waits up to ~10 s for the player")
        try assertParses(script)
    }

    func testAppleMusicLoadPlanUsesThePlayerApiWhenAlreadyOnService() throws {
        let plan = AppleMusicAdapter().loadPlan(trackID: appleID, autoPlay: false, startSeconds: 0, pageIsOnService: true)
        guard case .script(let script) = plan else { return XCTFail("expected an in-page script, got \(plan)") }
        XCTAssertTrue(script.contains("const AUTOPLAY = false"))
        XCTAssertTrue(script.contains("MusicKit"))
        try assertParses(script)
    }

    func testAppleMusicLibraryIDsHaveNoSongPage() throws {
        let plan = AppleMusicAdapter().loadPlan(trackID: "i.ZVgPZJmTqqYJQ", autoPlay: true, startSeconds: 0, pageIsOnService: false)
        guard case .navigate(let url, let script?) = plan else { return XCTFail("expected navigate, got \(plan)") }
        XCTAssertEqual(url, StreamingService.appleMusic.homeURL, "library songs load through the player API on any player page")
        XCTAssertTrue(script.contains("\"i.ZVgPZJmTqqYJQ\""))
        try assertParses(script)
    }

    func testAdaptersRefuseInvalidIDs() {
        for bad in ["", "../../x", "1;alert(1)", "x\"y"] {
            guard case .script(let s) = AppleMusicAdapter().loadPlan(trackID: bad, autoPlay: true, startSeconds: 0, pageIsOnService: true) else {
                return XCTFail("Apple Music must not build a load for \(bad)")
            }
            XCTAssertEqual(s, "void 0")
            guard case .script(let t) = SpotifyAdapter().loadPlan(trackID: bad, autoPlay: true, startSeconds: 0, pageIsOnService: false) else {
                return XCTFail("Spotify must not build a load for \(bad)")
            }
            XCTAssertEqual(t, "void 0")
        }
    }

    func testSpotifyLoadPlanNavigatesToTheTrackPage() throws {
        for onService in [false, true] {
            let plan = SpotifyAdapter().loadPlan(trackID: spotifyID, autoPlay: true, startSeconds: 30, pageIsOnService: onService)
            guard case .navigate(let url, let script?) = plan else { return XCTFail("expected navigate, got \(plan)") }
            XCTAssertEqual(url.absoluteString, "https://open.spotify.com/track/" + spotifyID)
            XCTAssertTrue(script.contains("\"" + spotifyID + "\""))
            XCTAssertTrue(script.contains("const AUTOPLAY = true"))
            XCTAssertTrue(script.contains("const START = 30.000"))
            XCTAssertTrue(script.contains("data-testid=\"play-button\""))
            XCTAssertTrue(script.contains("progress-bar"), "seeks through the progress bar")
            try assertParses(script)
        }
        guard case .navigate(_, let cued?) = SpotifyAdapter().loadPlan(trackID: spotifyID, autoPlay: false, startSeconds: 0, pageIsOnService: false) else {
            return XCTFail("expected navigate")
        }
        XCTAssertTrue(cued.contains("const AUTOPLAY = false"))
        XCTAssertTrue(cued.contains("pausePlayback"), "a cued load pauses right after starting")
    }

    func testSeekScriptsEmbedOnlySanitisedNumbers() throws {
        XCTAssertTrue(AppleMusicAdapter().seekScript(seconds: 83.25).contains("83.250"))
        XCTAssertTrue(AppleMusicAdapter().seekScript(seconds: -5).contains("const t = 0.000"))
        XCTAssertTrue(AppleMusicAdapter().seekScript(seconds: .nan).contains("const t = 0.000"))
        XCTAssertTrue(AppleMusicAdapter().seekScript(seconds: .infinity).contains("const t = 0.000"))
        XCTAssertTrue(SpotifyAdapter().seekScript(seconds: 83.25).contains("83.250"))
        XCTAssertFalse(SpotifyAdapter().seekScript(seconds: .nan).contains("nan"))
        // Spotify must prefer its progress bar; the element's currentTime is only the no-service-path fallback.
        let spotifySeek = SpotifyAdapter().seekScript(seconds: 10)
        XCTAssertTrue(spotifySeek.contains("data-testid=\"progress-bar\""))
        XCTAssertTrue(spotifySeek.contains("dispatchEvent"))
        try assertParses(spotifySeek)
        try assertParses(AppleMusicAdapter().seekScript(seconds: 10))
    }

    // MARK: Scripts parse (a syntax error would silently disable a service)

    func testEveryAdapterScriptParses() throws {
        let adapters: [any ServiceAdapter] = [AppleMusicAdapter(), SpotifyAdapter()]
        for adapter in adapters {
            for script in [adapter.playScript, adapter.pauseScript, adapter.metadataScript, adapter.signedInScript, adapter.signedOutScript,
                           adapter.selfTestScript] {
                try assertParses(script, "\(adapter.service)")
            }
        }
    }

    func testLibraryScriptsExistAndParse() throws {
        for service in StreamingService.allCases {
            let script = ServicePageScripts.libraryScript(for: service)
            XCTAssertTrue(script.contains("window.webkit.messageHandlers.lyra.postMessage"))
            for action in ["'load'", "'queueItems'", "'dragStart'", "'dragEnd'"] {
                XCTAssertTrue(script.contains("action: " + action), "\(service) script must post \(action)")
            }
            XCTAssertTrue(script.contains(service == .youtubeMusic ? "window.__lyraQueuePage" : "window.__lyraQueuePlaylist"))
            XCTAssertTrue(script.contains("MutationObserver"))
            XCTAssertTrue(script.contains(service == .youtubeMusic ? "videoID" : "trackID"))
            XCTAssertTrue(script.contains(service.playerOrigins[0]))
            XCTAssertFalse(script.contains("fetch("), "no network requests")
            XCTAssertFalse(script.contains("XMLHttpRequest"))
            try assertParses(script, "\(service)")
        }
        XCTAssertTrue(ServicePageScripts.libraryScript(for: .spotify).contains("tracklist-row"))
        XCTAssertTrue(ServicePageScripts.libraryScript(for: .appleMusic).contains("songs-list-row"))
    }

    // MARK: Query scripts against fake pages

    private func evaluate(_ script: String, setup: String) throws -> JSValue {
        let context = try XCTUnwrap(JSContext())
        var failure: String?
        context.exceptionHandler = { _, exception in failure = exception?.toString() }
        context.evaluateScript("var window = this; var navigator = {}; var document = { querySelector: () => null, querySelectorAll: () => [] };")
        context.evaluateScript(setup)
        XCTAssertNil(failure, "setup failed: \(failure ?? "")")
        let value = context.evaluateScript(script)
        XCTAssertNil(failure, "script threw: \(failure ?? "")")
        return try XCTUnwrap(value)
    }

    private func decode(_ value: JSValue) throws -> [String: Any] {
        let text = try XCTUnwrap(value.toString())
        let data = Data(text.utf8)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Only a page that says so counts as signed out: one that is still opening, or that changed, does not.
    func testAMissingSignInIsToldApartFromAPageThatChanged() throws {
        let logIn = "document.querySelector = q => q.includes('login-button') ? {} : null;"
        XCTAssertEqual(try evaluate(SpotifyAdapter().signedOutScript, setup: logIn).toString(), "signed-out")
        XCTAssertEqual(try evaluate(SpotifyAdapter().signedOutScript, setup: "").toString(), "")
        for (authorized, code) in [("false", "preview"), ("true", ""), ("undefined", "")] {
            let kit = "window.MusicKit = { getInstance: () => ({ isAuthorized: \(authorized) }) };"
            XCTAssertEqual(try evaluate(AppleMusicAdapter().signedOutScript, setup: kit).toString(), code, authorized)
        }
        XCTAssertEqual(try evaluate(AppleMusicAdapter().signedOutScript, setup: "").toString(), "")
        XCTAssertEqual(try evaluate(ServiceAdapters.adapter(for: .youtubeMusic).signedOutScript, setup: "").toString(), "", "plays without a sign-in")
    }

    func testAppleMusicMetadataPrefersMediaSessionThenMusicKit() throws {
        let mediaSession = """
        navigator.mediaSession = { metadata: { title: 'Song', artist: 'Artist',
          artwork: [{ src: 'https://is1-ssl.mzstatic.com/a/100x100bb.jpg', sizes: '100x100' },
                    { src: 'https://is1-ssl.mzstatic.com/a/600x600bb.jpg', sizes: '600x600' }] } };
        window.MusicKit = { getInstance: () => ({ nowPlayingItem: { id: '1440857786',
          attributes: { name: 'Other', artistName: 'Other Artist', durationInMillis: 119000 } },
          currentPlaybackDuration: 0 }) };
        window.__lyraActiveMedia = () => ({ duration: 118.7 });
        """
        let dict = try decode(evaluate(AppleMusicAdapter().metadataScript, setup: mediaSession))
        XCTAssertEqual(dict["title"] as? String, "Song")
        XCTAssertEqual(dict["artist"] as? String, "Artist")
        XCTAssertEqual(dict["artworkURL"] as? String, "https://is1-ssl.mzstatic.com/a/600x600bb.jpg")
        XCTAssertEqual(dict["trackID"] as? String, "1440857786")
        XCTAssertEqual(dict["duration"] as? Double, 118.7)

        let musicKitOnly = """
        window.MusicKit = { getInstance: () => ({ nowPlayingItem: { id: 'i.ZVgPZJmTqqYJQ',
          attributes: { name: 'Lib Song', artistName: 'Lib Artist', durationInMillis: 200000,
                        artwork: { url: 'https://is1-ssl.mzstatic.com/x/{w}x{h}bb.{f}' } } } }) };
        window.__lyraActiveMedia = () => null;
        """
        let fallback = try decode(evaluate(AppleMusicAdapter().metadataScript, setup: musicKitOnly))
        XCTAssertEqual(fallback["title"] as? String, "Lib Song")
        XCTAssertEqual(fallback["artist"] as? String, "Lib Artist")
        XCTAssertEqual(fallback["artworkURL"] as? String, "https://is1-ssl.mzstatic.com/x/600x600bb.jpg")
        XCTAssertEqual(fallback["trackID"] as? String, "i.ZVgPZJmTqqYJQ")
        XCTAssertEqual(fallback["duration"] as? Double, 200)
    }

    func testAppleMusicMetadataRejectsUnsafeIDsAndNonHTTPSArtwork() throws {
        let setup = """
        window.MusicKit = { getInstance: () => ({ nowPlayingItem: { id: "1'; alert(1); '",
          attributes: { name: 'S', artistName: 'A', artwork: { url: 'http://insecure.example/{w}x{h}.jpg' } } } }) };
        """
        let dict = try decode(evaluate(AppleMusicAdapter().metadataScript, setup: setup))
        XCTAssertTrue(dict["trackID"] is NSNull)
        XCTAssertTrue(dict["artworkURL"] is NSNull)
        XCTAssertTrue(dict["duration"] is NSNull)
    }

    func testAppleMusicSelfTestCodes() throws {
        func code(_ setup: String) throws -> (Bool, String) {
            let dict = try decode(evaluate(AppleMusicAdapter().selfTestScript, setup: setup))
            return (dict["ok"] as? Bool ?? true, dict["code"] as? String ?? "")
        }
        XCTAssertEqual(try code("").1, "no-musickit")
        XCTAssertEqual(try code("window.MusicKit = { getInstance: () => null };").1, "no-player-instance")
        XCTAssertEqual(try code("window.MusicKit = { getInstance: () => ({}) };").1, "no-player-api")
        // An instance reachable only through getInstances() still counts.
        XCTAssertEqual(try code("window.MusicKit = { getInstance: () => null, getInstances: () => [{ setQueue() {}, seekToTime() {} }] };").1,
                       "no-media")
        let mk = "window.MusicKit = { getInstance: () => ({ setQueue() {}, seekToTime() {}, nowPlayingItem: { attributes: { name: 'S' } } }) };"
        XCTAssertEqual(try code(mk).1, "no-media")
        let ok = try code(mk + "window.__lyraActiveMedia = () => ({ duration: 100 });")
        XCTAssertEqual(ok.1, "ok")
        XCTAssertTrue(ok.0)
        XCTAssertEqual(try code("window.MusicKit = { getInstance: () => ({ setQueue() {}, seekToTime() {} }) }; window.__lyraActiveMedia = () => ({});").1,
                       "no-metadata")
        XCTAssertEqual(try code("window.MusicKit = { getInstance: () => ({ isAuthorized: false, setQueue() {}, seekToTime() {} }) }; window.__lyraActiveMedia = () => ({});").1,
                       "not-signed-in")
    }

    func testAppleMusicSignedIn() throws {
        func signedIn(_ setup: String) throws -> Bool {
            try evaluate(AppleMusicAdapter().signedInScript, setup: setup).toBool()
        }
        XCTAssertTrue(try signedIn("window.MusicKit = { getInstance: () => ({ isAuthorized: true }) };"))
        XCTAssertFalse(try signedIn("window.MusicKit = { getInstance: () => ({ isAuthorized: false }) };"))
        XCTAssertFalse(try signedIn(""), "an unrendered page is not signed in")
    }

    func testSpotifyMetadataAndSelfTest() throws {
        let setup = """
        navigator.mediaSession = { metadata: { title: 'luther (with sza)', artist: 'Kendrick Lamar, SZA',
          artwork: [{ src: 'https://i.scdn.co/image/small', sizes: '64x64' }, { src: 'https://i.scdn.co/image/big', sizes: '640x640' }] } };
        const link = { getAttribute: () => '/track/6dOtVTDdiauQNBQEDOtlAB', textContent: 'luther' };
        const widget = { querySelector: s => /context-item-link/.test(s) ? link : null, querySelectorAll: () => [] };
        document.querySelector = s => /now-playing-widget/.test(s) ? widget : null;
        window.__lyraActiveMedia = () => ({ duration: 178 });
        """
        let dict = try decode(evaluate(SpotifyAdapter().metadataScript, setup: setup))
        XCTAssertEqual(dict["title"] as? String, "luther (with sza)")
        XCTAssertEqual(dict["artist"] as? String, "Kendrick Lamar, SZA")
        XCTAssertEqual(dict["artworkURL"] as? String, "https://i.scdn.co/image/big")
        XCTAssertEqual(dict["trackID"] as? String, "6dOtVTDdiauQNBQEDOtlAB")
        XCTAssertEqual(dict["duration"] as? Double, 178)

        let selfTest = try decode(evaluate(SpotifyAdapter().selfTestScript, setup: ""))
        XCTAssertEqual(selfTest["code"] as? String, "no-media")
        XCTAssertEqual(selfTest["ok"] as? Bool, false)
    }

    func testSpotifySignedIn() throws {
        func signedIn(_ selectorHit: String) throws -> Bool {
            let setup = "document.querySelector = s => (\(selectorHit)).test(s) ? {} : null;"
            return try evaluate(SpotifyAdapter().signedInScript, setup: setup).toBool()
        }
        XCTAssertTrue(try signedIn("/user-widget/"))
        XCTAssertFalse(try signedIn("/login-button/"))
        XCTAssertFalse(try signedIn("/nothing-matches-this-zzz/"))
    }

    // MARK: Every script, every time

    /// A deck runs the same scripts on the same page again and again. What a script declares outside a function stays
    /// there, and declaring it a second time is an error: until 2026-12-27 only the first jump in a YouTube song worked.
    func testEveryScriptWorksASecondTime() throws {
        for service in StreamingService.allCases {
            let adapter = ServiceAdapters.adapter(for: service)
            let scripts = ["play": adapter.playScript, "pause": adapter.pauseScript, "seek": adapter.seekScript(seconds: 60),
                           "metadata": adapter.metadataScript, "signed in": adapter.signedInScript, "self-test": adapter.selfTestScript,
                           "tracker": ServiceAdapterJS.mediaTracker, "end": YouTubeAdapter().endHoldScript]
            for (name, script) in scripts {
                let context = try XCTUnwrap(JSContext())
                var failure: String?
                context.exceptionHandler = { _, exception in failure = exception?.toString() }
                for _ in 0..<2 {
                    failure = nil
                    context.evaluateScript(script)
                    // There is no page here, so a script may stumble over what it looks for, but never over itself.
                    XCTAssertFalse(failure?.contains("SyntaxError") ?? false, "\(service.displayName), \(name): \(failure ?? "")")
                }
            }
        }
    }

    func testAYouTubeDeckCanBeMovedAgainAndAgain() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var song = { currentTime: 0 }; var document = { querySelector: () => song };")
        for place in [60.0, 120, 30] {
            context.evaluateScript(YouTubeAdapter().seekScript(seconds: place))
            XCTAssertEqual(context.evaluateScript("song.currentTime")?.toDouble(), place)
        }
    }

    /// The timer never fires here. In a page nobody sees it comes about once a second, so until 2026-12-28 a song often ran
    /// past its end, and YouTube Music put on one of its own. Every run of the script has to be a look.
    func testAYouTubeSongIsHeldRightBeforeItsEnd() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var window = {}, timers = 0, setInterval = () => { timers += 1; };
        var song = { currentTime: 0, duration: 177, playbackRate: 1, paused: false, pause() { this.paused = true; } };
        var isAdvert = false, player = { classList: { contains: (name) => isAdvert && name === 'ad-showing' } };
        var document = { querySelector: () => song, getElementById: () => player };
        """)
        func isHeld(at time: Double) -> Bool? {
            context.evaluateScript("song.paused = false; song.currentTime = \(time);")
            context.evaluateScript(YouTubeAdapter().endHoldScript)
            return context.evaluateScript("song.paused")?.toBool()
        }
        XCTAssertEqual(isHeld(at: 60), false)
        XCTAssertEqual(isHeld(at: 176.6), false)
        XCTAssertEqual(isHeld(at: 176.75), true)
        XCTAssertEqual(isHeld(at: 176.95), true)
        context.evaluateScript("song.playbackRate = 1.5")
        XCTAssertEqual(isHeld(at: 176.6), true, "a faster song gets there sooner")
        context.evaluateScript("isAdvert = true")
        XCTAssertEqual(isHeld(at: 176.95), false, "after an advert that is held, the song would never start")
        XCTAssertEqual(context.evaluateScript("timers")?.toInt32(), 1)
    }

    // MARK: Helpers

    /// The syntax error JavaScriptCore reports for `script`, or nil when it parses (parsed, never executed).
    private func parseError(_ script: String) -> String? {
        guard let context = JSContext() else { return "no JSContext" }
        var failure: String?
        context.exceptionHandler = { _, exception in failure = exception?.toString() }
        context.setObject(script, forKeyedSubscript: "src" as NSString)
        context.evaluateScript("new Function(src)")
        return failure
    }

    /// Fails when `script` is not syntactically valid JavaScript.
    private func assertParses(_ script: String, _ label: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertNil(parseError(script), "script \(label) does not parse", file: file, line: line)
    }

    func testParseCheckCatchesSyntaxErrors() {
        XCTAssertNotNil(parseError("(() => { const x = ; })()"))
        XCTAssertNil(parseError("(() => { return 1; })()"))
    }
}
