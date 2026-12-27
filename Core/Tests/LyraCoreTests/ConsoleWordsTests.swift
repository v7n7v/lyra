import XCTest
@testable import LyraCore

/// The one console's plain status lines and the settings it keeps.
final class ConsoleWordsTests: XCTestCase {
    private func lane(song: Bool = true, local: Bool = false, waveform: Bool = false, percent: Int? = nil, read: Bool = false,
                      heard: Bool = false) -> String? {
        ConsoleWords.lane(hasSong: song, isLocal: local, hasWaveform: waveform, readingPercent: percent, isRead: read, isHeard: heard)
    }

    func testALaneSaysNothingWhenItIsEmptyOrFinished() {
        XCTAssertNil(lane(song: false, percent: 40))
        XCTAssertNil(lane(local: true, waveform: true))
        XCTAssertNil(lane(waveform: true, read: true, heard: true))
        XCTAssertNil(lane(waveform: true))
    }

    func testALaneExplainsAMissingWaveform() {
        XCTAssertEqual(lane(local: true), "Reading the song")
        XCTAssertEqual(lane(percent: 0), "Reading ahead 0%")
        XCTAssertEqual(lane(waveform: true, percent: 45, heard: true), "Reading ahead 45%")
        XCTAssertEqual(lane(waveform: true, percent: 140), "Reading ahead 100%")
        XCTAssertEqual(lane(waveform: true, heard: true), "Drawing as it plays")
        XCTAssertEqual(lane(), "Not read yet")
    }

    func testTempoReadsAsAChangeInPercent() {
        XCTAssertEqual(ConsoleWords.tempo(rate: 1), "0.0%")
        XCTAssertEqual(ConsoleWords.tempo(rate: 1.0002), "0.0%")
        XCTAssertEqual(ConsoleWords.tempo(rate: 1.023), "+2.3%")
        XCTAssertEqual(ConsoleWords.tempo(rate: 0.96), "\u{2212}4.0%")
        XCTAssertEqual(ConsoleWords.tempo(rate: 0), "0.0%")
        XCTAssertEqual(ConsoleWords.tempo(rate: .nan), "0.0%")
    }

    /// Each move belongs to its deck's drawer: nothing to aim, so the tooltip only says what it does.
    func testAMoveSaysWhatItDoesAndNothingAboutAiming() {
        for move in MixerMove.allCases {
            let text = ConsoleWords.move(move)
            XCTAssertFalse(text.contains("aim") || text.contains("Deck"), text)
            XCTAssertLessThan(text.count, 80)
        }
    }

    func testGainReadsInWholeDecibels() {
        XCTAssertEqual(ConsoleWords.gain(decibels: 0.3), "0 dB")
        XCTAssertEqual(ConsoleWords.gain(decibels: 3), "+3 dB")
        XCTAssertEqual(ConsoleWords.gain(decibels: -5.6), "\u{2212}6 dB")
        XCTAssertEqual(ConsoleWords.gain(decibels: .infinity), "0 dB")
    }

    // MARK: The song list's sources

    private var sections: [CrateSidebarSection] {
        CrateSidebarBuilder.sections(crates: [], folders: [], counts: CrateSourceCounts(), enabledServices: [.youtubeMusic, .spotify],
                                     includesSounds: true)
    }

    func testTheSourcesHavePlainNames() {
        let plain = ConsoleWords.sources(sections)
        XCTAssertEqual(plain.map(\.kind), sections.map(\.kind))
        XCTAssertEqual(plain.map { $0.rows.map(\.source) }, sections.map { $0.rows.map(\.source) }, "only names change")
        XCTAssertEqual(plain.first?.title, "Songs")
        XCTAssertEqual(ConsoleWords.sourceTitle(.searchEverything, in: plain), "All songs")
        XCTAssertEqual(ConsoleWords.sourceTitle(.library, in: plain), "Files on this Mac")
        XCTAssertEqual(ConsoleWords.sourceTitle(.upNext, in: plain), "Up next")
    }

    func testASourceThatIsGoneReadsAsAllSongs() {
        XCTAssertEqual(ConsoleWords.sourceTitle(.crate(UUID()), in: ConsoleWords.sources(sections)), "All songs")
    }

    func testTheSearchFieldSaysWhatItSearches() {
        let everything = "Search your music and YouTube Music"
        XCTAssertEqual(ConsoleWords.searchPrompt(.searchEverything, title: "All songs"), everything)
        XCTAssertEqual(ConsoleWords.searchPrompt(.streaming(.youtubeMusic), title: "YouTube Music"), everything)
        XCTAssertEqual(ConsoleWords.searchPrompt(.sounds, title: "Sounds"), everything)
        XCTAssertEqual(ConsoleWords.searchPrompt(.library, title: "Files on this Mac"), "Search Files on this Mac")
    }

    func testTheCountSaysWhatIsThereAndWhatIsComing() {
        XCTAssertEqual(ConsoleWords.songCount(0, streaming: .idle, asksStreaming: false), "No songs")
        XCTAssertEqual(ConsoleWords.songCount(1, streaming: .searching, asksStreaming: false), "1 song")
        XCTAssertEqual(ConsoleWords.songCount(12_410, streaming: .ready(count: 12_410), asksStreaming: true), "12,410 songs")
        XCTAssertEqual(ConsoleWords.songCount(3, streaming: .searching, asksStreaming: true),
                       "3 songs \u{00B7} searching YouTube Music\u{2026}")
        XCTAssertEqual(ConsoleWords.songCount(0, streaming: .unavailable, asksStreaming: true),
                       "No songs \u{00B7} YouTube Music did not answer")
    }

    func testAnOriginIsOneWord() {
        XCTAssertEqual(ConsoleWords.origin(.local(path: "/a.mp3")), "File")
        XCTAssertEqual(ConsoleWords.origin(.youtube(videoID: "a")), "YouTube")
        XCTAssertEqual(ConsoleWords.origin(.stream(service: .spotify, trackID: "a")), "Spotify")
        XCTAssertEqual(ConsoleWords.origin(.stream(service: .appleMusic, trackID: "a")), "Apple")
    }

    // MARK: Settings

    func testTheThreeWaysASongStartsKeepTheirTwoSwitches() {
        for choice in SongStartChoice.allCases {
            var settings = StudioSettings()
            choice.apply(to: &settings)
            XCTAssertEqual(SongStartChoice(settings), choice)
            XCTAssertFalse(choice.title.isEmpty || choice.caption.isEmpty)
        }
        XCTAssertEqual(SongStartChoice(StudioSettings()), .whenNothingPlays)
        var both = StudioSettings()
        both.autoPlayOnLoad = true
        both.songsWaitForPlay = true
        XCTAssertEqual(SongStartChoice(both), .never, "waiting is the safe reading of two switches that disagree")
    }

    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    func testANewInstallStartsPlainAndOwesNoTip() {
        let fresh = StudioSettings()
        XCTAssertFalse(fresh.songsWaitForPlay)
        XCTAssertEqual(fresh.openDeckDrawers, [])
        XCTAssertTrue(fresh.consoleTipShown)
    }

    func testAnOlderFileIsOwedTheTipOnce() throws {
        var old = try decode(#"{"interfaceMode": "advanced", "autoPlayOnLoad": false}"#)
        XCTAssertFalse(old.consoleTipShown)
        XCTAssertFalse(old.songsWaitForPlay, "the first song still starts with one click")
        XCTAssertEqual(old.openDeckDrawers, [])
        old.consoleTipShown = true
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(old))
        XCTAssertTrue(back.consoleTipShown)
    }

    func testTheConsoleSettingsSurviveARoundTrip() throws {
        var settings = StudioSettings()
        settings.songsWaitForPlay = true
        settings.openDeckDrawers = [.b]
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(back.songsWaitForPlay)
        XCTAssertEqual(back.openDeckDrawers, [.b])
        XCTAssertEqual(back, settings)
    }

    func testDamagedValuesResetOnlyThemselves() throws {
        let settings = try decode(#"{"songsWaitForPlay": "yes", "openDeckDrawers": ["B", "Z", "A", "B"], "crateListHidden": true}"#)
        XCTAssertFalse(settings.songsWaitForPlay)
        XCTAssertEqual(settings.openDeckDrawers, [.a, .b])
        XCTAssertTrue(settings.crateListHidden)
    }
}
