import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

// MARK: - YouTube Music resolver

/// A page host that plays back scripted `run` results (what the search page script would return).
@MainActor
private final class ScriptedSearchHost: YouTubeMusicSearching {
    var loads: [URL] = []
    var results: [String]
    var quietCalls = 0
    var tornDown = false
    init(results: [String]) { self.results = results }

    func load(_ url: URL, timeout: TimeInterval) async throws -> Bool { loads.append(url); return true }
    func run(_ script: String) async throws -> String? { results.count > 1 ? results.removeFirst() : results.first }
    func quiet() { quietCalls += 1 }
    func tearDown() { tornDown = true }
}

private struct FakeTransport: PopularityHTTPTransport {
    let body: String
    let counter: Counter
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        counter.value += 1
        return (Data(body.utf8), 200)
    }
}

final class YouTubeMusicResolverTests: XCTestCase {
    private func pageJSON(query: String) -> String {
        #"{"state":"ready","q":"\#(query)","rows":[{"videoID":"abcdefghijk","title":"Tizita","artist":"Mahmoud Ahmed","album":"Ere Mela Mela","durationText":"6:12","playsText":"1.2M plays","shelf":"songs"}]}"#
    }

    func testTheWindowsHostIsATodoThatThrowsNotAvailableYet() async throws {
        try await Self.todoHostScenario()
    }

    @MainActor
    private static func todoHostScenario() async throws {
        let host = UnavailableYouTubeMusicSearchHost()
        do {
            _ = try await host.load(URL(string: "https://music.youtube.com/search?q=x")!, timeout: 1)
            XCTFail("the placeholder host must throw")
        } catch {
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "YouTube Music search is not available yet on Windows")
        }
        do { _ = try await host.run("1"); XCTFail("must throw") } catch {}
    }

    func testUnavailableHostGivesNilAndIsNeverCachedAsNotFound() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.unavailableScenario(box)
    }

    @MainActor
    private static func unavailableScenario(_ box: Sandbox) async throws {
        let cache = ResolverCache(url: box.directory.appendingPathComponent("ai_cache.json"))
        let resolver = YouTubeMusicResolver(secrets: InMemorySecretStore(), cache: cache, transport: FakeTransport(body: "{}", counter: Counter()))
        let query = SongQuery(title: "Tizita", artist: "Mahmoud Ahmed")
        let found = try await resolver.resolve(query)
        XCTAssertNil(found)
        XCTAssertEqual(cache.lookup(query), .miss, "a page that could not answer must not be remembered as 'not found'")
    }

    func testDataAPIFallbackAnswersWhenThePageCannot() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.fallbackScenario(box)
    }

    @MainActor
    private static func fallbackScenario(_ box: Sandbox) async throws {
        let secrets = InMemorySecretStore()
        try secrets.setSecret("dummy-api-key", for: .youtubeDataAPI)
        let calls = Counter()
        let body = #"{"items":[{"id":{"videoId":"abcdefghijk"},"snippet":{"title":"Tizita","channelTitle":"Mahmoud Ahmed - Topic"}}]}"#
        let cache = ResolverCache(url: box.directory.appendingPathComponent("ai_cache.json"))
        let resolver = YouTubeMusicResolver(secrets: secrets, cache: cache, transport: FakeTransport(body: body, counter: calls))
        let found = try await resolver.resolve(SongQuery(title: "Tizita", artist: "Mahmoud Ahmed"))
        XCTAssertEqual(found?.videoID, "abcdefghijk")
        XCTAssertEqual(calls.value, 1)
    }

    func testAScriptedPageIsReadAndPickedThroughTheSharedRules() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.pageScenario(box, json: pageJSON(query: "Mahmoud Ahmed Tizita"))
    }

    @MainActor
    private static func pageScenario(_ box: Sandbox, json: String) async throws {
        let host = ScriptedSearchHost(results: [json])
        let cache = ResolverCache(url: box.directory.appendingPathComponent("ai_cache.json"))
        let resolver = YouTubeMusicResolver(secrets: InMemorySecretStore(), cache: cache,
                                            transport: FakeTransport(body: "{}", counter: Counter()),
                                            makeHost: { _ in host })
        let query = SongQuery(title: "Tizita", artist: "Mahmoud Ahmed")
        let found = try await resolver.resolve(query)
        XCTAssertEqual(found?.videoID, "abcdefghijk")
        XCTAssertEqual(found?.title, "Tizita")
        XCTAssertEqual(host.loads.first?.absoluteString, "https://music.youtube.com/search?q=Mahmoud%20Ahmed%20Tizita")
        XCTAssertGreaterThan(host.quietCalls, 0, "the page is silenced once rows are read")

        // The answer is cached: a second call needs no page.
        host.loads.removeAll()
        let again = try await resolver.resolve(query)
        XCTAssertEqual(again?.videoID, "abcdefghijk")
        XCTAssertTrue(host.loads.isEmpty)
        XCTAssertEqual(cache.lookup(query), .found(try XCTUnwrap(found)))
    }

    func testAConsentPageCountsAsFailedNotAsNotFound() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.consentScenario(box)
    }

    @MainActor
    private static func consentScenario(_ box: Sandbox) async throws {
        let host = ScriptedSearchHost(results: [#"{"state":"interstitial","q":null,"rows":[]}"#])
        let cache = ResolverCache(url: box.directory.appendingPathComponent("ai_cache.json"))
        let resolver = YouTubeMusicResolver(secrets: InMemorySecretStore(), cache: cache,
                                            transport: FakeTransport(body: "{}", counter: Counter()),
                                            makeHost: { _ in host })
        let query = SongQuery(title: "Anything", artist: "Anyone")
        let found = try await resolver.resolve(query)
        XCTAssertNil(found)
        XCTAssertEqual(cache.lookup(query), .miss)
    }
}

// MARK: - Narration

/// Records what the narrator asked to play; a line "plays" until `finish()` (or `stop()`).
@MainActor
private final class RecordingPlayer: NarrationClipPlayer {
    var played: [NarrationClip] = []
    var stops = 0
    private var pending: CheckedContinuation<Void, Never>?
    var autoFinish = true

    func play(_ clip: NarrationClip) async {
        played.append(clip)
        guard !autoFinish else { return }
        await withCheckedContinuation { pending = $0 }
    }

    func stop() {
        stops += 1
        finish()
    }

    func finish() {
        let c = pending
        pending = nil
        c?.resume()
    }
}

final class NarrationTests: XCTestCase {
    func testWavEncoderWritesACanonicalHeader() {
        let wav = NarrationDecoder.wavData(samples: [0, 1000, -1000, 32767], channels: 2, sampleRate: 24_000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        func u32(_ o: Int) -> UInt32 { wav[o..<o + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) } }
        func u16(_ o: Int) -> UInt16 { UInt16(wav[o]) | UInt16(wav[o + 1]) << 8 }
        XCTAssertEqual(u32(4), 36 + 8)
        XCTAssertEqual(u16(20), 1)          // PCM
        XCTAssertEqual(u16(22), 2)          // channels
        XCTAssertEqual(u32(24), 24_000)     // rate
        XCTAssertEqual(u32(28), 24_000 * 4) // byte rate
        XCTAssertEqual(u16(32), 4)          // block align
        XCTAssertEqual(u16(34), 16)
        XCTAssertEqual(u32(40), 8)
    }

    func testDecoderTurnsAFileIntoAClipOfTheRightLength() throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeTone(named: "tone", seconds: 1.5, rate: 24_000, amplitude: 0.5, in: box.directory)
        let clip = try XCTUnwrap(NarrationDecoder.decode(url))
        XCTAssertEqual(clip.duration, 1.5, accuracy: 0.05)
        XCTAssertGreaterThan(clip.wav.count, 44 + Int(1.4 * 24_000 * 4))
        XCTAssertNil(NarrationDecoder.decode(box.directory.appendingPathComponent("missing.m4a")))
    }

    func testWinMMPlayerPlaysSilenceToTheEndAndStopsPromptly() async throws {
        try await Self.winmmScenario()
    }

    @MainActor
    private static func winmmScenario() async throws {
        let player = WinMMNarrationClipPlayer()
        // 0.15 s of silence plays to its end.
        let short = NarrationClip(wav: NarrationDecoder.wavData(samples: [Int16](repeating: 0, count: 2 * 7_200), channels: 2, sampleRate: 48_000),
                                  duration: 0.15)
        let started = Date()
        await player.play(short)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        // 5 s of silence is cut short by stop().
        let long = NarrationClip(wav: NarrationDecoder.wavData(samples: [Int16](repeating: 0, count: 2 * 48_000 * 5), channels: 2, sampleRate: 48_000),
                                 duration: 5)
        let playing = Task { @MainActor in await player.play(long) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let stopAt = Date()
        player.stop()
        await playing.value
        XCTAssertLessThan(Date().timeIntervalSince(stopAt), 1.5, "stop() ends the line at once")
    }

    func testNarratorPlaysTheRecordedLineAndSkipsALineWithoutARecording() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let text = "Welcome to Lyra."
        let folder = box.directory.appendingPathComponent("Narration/female", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A recording named like the real ones (.m4a); the decoder reads by content.
        _ = try TestAudio.writeTone(named: "placeholder", seconds: 0.5, rate: 24_000, in: folder)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("placeholder.wav"),
                                         to: folder.appendingPathComponent(TutorialNarration.id(for: text) + ".m4a"))
        try await Self.narratorScenario(box, text)
    }

    @MainActor
    private static func narratorScenario(_ box: Sandbox, _ text: String) async throws {
        let player = RecordingPlayer()
        var voice = TutorialVoice.female
        let narrator = TutorialVoiceNarrator(voice: { voice }, player: player,
                                             root: box.directory.appendingPathComponent("Narration", isDirectory: true))
        await narrator.speak(text)
        XCTAssertEqual(player.played.count, 1)
        XCTAssertEqual(player.played.first?.duration ?? 0, 0.5, accuracy: 0.05)

        await narrator.speak("A line nobody recorded.")
        XCTAssertEqual(player.played.count, 1, "no recording: skipped")

        voice = .off
        await narrator.speak(text)
        XCTAssertEqual(player.played.count, 1, "voice off: skipped")

        // A new line stops the previous one; stopSpeaking returns a pending speak.
        voice = .female
        player.autoFinish = false
        let before = player.stops
        let speaking = Task { @MainActor in await narrator.speak(text) }
        await waitUntil(5, "line playing") { player.played.count == 2 }
        narrator.stopSpeaking()
        await speaking.value
        XCTAssertGreaterThan(player.stops, before)
    }
}

// MARK: - Tutorial / voice / modes (small view-model behaviours)

final class ViewModelSmallBehaviourTests: XCTestCase {
    func testTutorialVoiceTogglesAndRemembersTheLastVoice() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.voiceScenario(box)
    }

    @MainActor
    private static func voiceScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.lastTutorialVoice, .female, "female by default")
        model.setTutorialVoice(.male)
        XCTAssertEqual(model.settings.tutorialVoice, .male)
        model.toggleTutorialNarration()           // mute
        XCTAssertEqual(model.settings.tutorialVoice, .off)
        XCTAssertEqual(model.lastTutorialVoice, .male)
        model.toggleTutorialNarration()           // unmute: back to the last voice
        XCTAssertEqual(model.settings.tutorialVoice, .male)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testInterfaceModeAndCompactAndLibraryDefaultsMatchTheMac() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.defaultsScenario(box)
    }

    @MainActor
    private static func defaultsScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.statusMessage, "Ready — Load a YT Music or local track")
        XCTAssertEqual(model.selectedLibraryTab, .youtubeMusic)
        XCTAssertTrue(model.isLibraryExpanded)
        XCTAssertFalse(model.isCompactMode)
        XCTAssertEqual(model.colorTheme, .prismNeon)
        XCTAssertEqual(model.deckA.waveformHistory.count, 240)
        XCTAssertEqual(model.deckA.playbackRate, 1.0)
        model.cycleColorTheme()
        XCTAssertEqual(model.colorTheme, .cyberSunset)
        XCTAssertEqual(LibraryTab.streaming(.youtubeMusic), .youtubeMusic)
        XCTAssertEqual(LibraryTab.localFiles.id, "localFiles")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testBPMNudgeTempoFixAndSongRangeStayInTheCueStore() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let url = try TestAudio.writeClickTrack(named: "tempo", bpm: 100, seconds: 20, in: box.directory)
        try await Self.tempoScenario(box, url)
    }

    @MainActor
    private static func tempoScenario(_ box: Sandbox, _ url: URL) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "load") { model.deckA.localOverview != nil }
        await waitUntil(20, "tempo known") { model.deckA.displayBPM > 0 }
        model.setTempoMultiplier(.a, 2)
        XCTAssertEqual(model.deckA.tempoMultiplier, 2)
        model.setTempoMultiplier(.a, 1)
        XCTAssertEqual(model.deckA.tempoMultiplier, 1)
        model.nudgeBPM(.a, by: 1)
        let nudged = try XCTUnwrap(model.deckA.bpmOverride)
        XCTAssertEqual(model.deckA.displayBPM, nudged, accuracy: 0.0001)
        // Stored per track: a second view model on the same store sees it.
        let second = StudioViewModel(environment: .isolated(directory: box.directory))
        second.loadLocalFile(deck: .a, url: url, autoPlay: false, startAt: 0)
        await waitUntil(15, "reload") { second.deckA.localOverview != nil }
        XCTAssertEqual(second.deckA.bpmOverride ?? 0, nudged, accuracy: 0.0001)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
