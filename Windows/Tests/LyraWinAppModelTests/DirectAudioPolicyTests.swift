import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// Streaming players that play outside Lyra's mixer (protected media on Windows): the deck says so, nothing is
/// beat-matched into or out of such a deck, and the other platform-service rules around the helpers.
final class DirectAudioPolicyTests: XCTestCase {
    override func tearDown() {
        for deck in DeckID.allCases { DirectAudioDecks.set(deck, false) }
    }

    func testAProtectedPlayerIsReportedOnItsDeckAndBlocksStreamBeatMatching() async {
        await Self.protectedPlayerScenario()
    }

    @MainActor
    private static func protectedPlayerScenario() {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        defer { model.shutdown() }

        model.setBeatMatchStreams(true)
        XCTAssertTrue(model.autopilot.beatMatchStreamingIncoming, "requested and nothing bypasses the mixer")

        model.loadSpotifyOrYouTubeTrackForTest(deck: .a)
        DirectAudioDecks.set(.a, true)
        model.refreshDirectAudioNotices()
        let status = model.deckAdapterStatus[.a]
        XCTAssertEqual(status?.hasSuffix("plays outside Lyra's mixer on Windows — faders and effects don't apply"), true, "\(String(describing: status))")
        XCTAssertFalse(model.autopilot.beatMatchStreamingIncoming, "no beat-matched blend into or out of a deck that bypasses the mixer")
        XCTAssertNil(model.liveBeat(.a), "nothing is captured, so there is no beat knowledge for it")
        XCTAssertFalse(model.deckA.isTapActive)

        DirectAudioDecks.set(.a, false)
        model.refreshDirectAudioNotices()
        XCTAssertNil(model.deckAdapterStatus[.a], "the line goes away with the condition")
        XCTAssertTrue(model.autopilot.beatMatchStreamingIncoming, "what the AI DJ asked for applies again")
    }

    func testAMissingWebViewRuntimeIsSaidOnBothDecks() async {
        await Self.missingRuntimeScenario()
    }

    @MainActor
    private static func missingRuntimeScenario() {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.reportWebView2RuntimeMissing()
        XCTAssertTrue(model.webView2RuntimeMissing)
        for deck in DeckID.allCases {
            XCTAssertEqual(model.deckAdapterStatus[deck], "Install the Microsoft Edge WebView2 Runtime to play streaming services")
        }
    }

    func testCredentialBlobsAreUTF16ButOlderUTF8ValuesStillRead() {
        let key = "sk-test_ÄÖ-12345"
        let blob = CredentialManagerSecretStore.encodeBlob(key)
        XCTAssertEqual(blob.count, key.utf16.count * 2)
        XCTAssertTrue(blob.contains(0), "the ASCII range has a zero byte per character, as Windows' own tools store it")
        XCTAssertEqual(CredentialManagerSecretStore.decodeBlob(Data(blob)), key)
        XCTAssertEqual(CredentialManagerSecretStore.decodeBlob(Data(key.utf8)), key, "a value written by an older build (UTF-8)")
        XCTAssertEqual(CredentialManagerSecretStore.decodeBlob(Data("plain-ascii-key".utf8)), "plain-ascii-key")
    }
}

private extension StudioViewModel {
    /// A streaming (non-local) deck with a Spotify track, without a helper.
    func loadSpotifyOrYouTubeTrackForTest(deck: DeckID) {
        modifyDeck(deck) { state in
            state.track = TrackMetadata(id: "sp:0123456789012345678901", title: "Protected", artist: "Test",
                                        artworkURL: nil, duration: 200,
                                        source: .stream(service: .spotify, trackID: "0123456789012345678901", url: "https://open.spotify.com/track/0123456789012345678901"))
        }
    }
}
