import XCTest
@testable import LyraCore

/// The words on the one console's buttons, its short lines and the settings it keeps.
final class ConsoleWordsTests: XCTestCase {
    // MARK: Buttons

    /// What a press does, never a state: "Stop AI DJ" while it runs.
    func testAKeyThatTogglesSaysWhatThePressDoes() {
        XCTAssertEqual(ConsoleWords.aiDJKey(isOn: false), "Start AI DJ")
        XCTAssertEqual(ConsoleWords.aiDJKey(isOn: true), "Stop AI DJ")
        XCTAssertEqual(ConsoleWords.playKey(isPlaying: false), "Play")
        XCTAssertEqual(ConsoleWords.playKey(isPlaying: true), "Pause")
    }

    func testTheClosedMixerDrawerSaysWhatIsTurned() {
        XCTAssertNil(ConsoleWords.toneChanged(on: []))
        XCTAssertEqual(ConsoleWords.toneChanged(on: [.b]), "Changed on Deck B")
        XCTAssertEqual(ConsoleWords.toneChanged(on: [.a, .b]), "Changed on both decks")
    }

    // MARK: The next step

    private func next(_ a: (song: Bool, plays: Bool), _ b: (song: Bool, plays: Bool), title: String = "", isMixing: Bool = false) -> String {
        ConsoleWords.nextStep(a: .init(hasSong: a.song, isPlaying: a.plays, title: title),
                              b: .init(hasSong: b.song, isPlaying: b.plays, title: title), isMixing: isMixing)
    }

    func testTheTopLineNamesTheOneNextStep() {
        let none = (song: false, plays: false), waits = (song: true, plays: false), plays = (song: true, plays: true)
        XCTAssertEqual(next(none, none), "Press A or B on a song to play it")
        XCTAssertEqual(next(waits, none), "Press Play on Deck A")
        XCTAssertEqual(next(none, waits), "Press Play on Deck B")
        XCTAssertEqual(next(plays, none), "Next: press B on the song you want to hear after this one")
        XCTAssertEqual(next(none, plays), "Next: press A on the song you want to hear after this one")
        XCTAssertEqual(next(waits, waits), "Press Play on the deck you want to hear first")
        XCTAssertEqual(next(plays, waits, title: "Ascend"), "Press Mix now to blend into \u{201C}Ascend\u{201D}")
        XCTAssertEqual(next(waits, plays, title: "  "), "Press Mix now to blend into the other song")
        XCTAssertEqual(next(plays, plays), "Both songs are playing. Slide the crossfader to the one you want to hear")
    }

    /// A new user has no songs yet: "press A on a song" would point at nothing.
    func testWithoutAnySongTheNextStepIsToFindOne() {
        let empty = ConsoleWords.Deck(hasSong: false, isPlaying: false, title: ""), full = ConsoleWords.Deck(hasSong: true, isPlaying: false, title: "x")
        XCTAssertEqual(ConsoleWords.nextStep(a: empty, b: empty, isMixing: false, hasSongs: false),
                       "Find a song first: type its name in the search below")
        XCTAssertEqual(ConsoleWords.nextStep(a: full, b: empty, isMixing: false, hasSongs: false), "Press Play on Deck A")
        XCTAssertEqual(ConsoleWords.aiDJStarted(hasSongs: false), ConsoleWords.aiDJLine(phase: .waitingForTracks, session: .playing, next: nil))
        XCTAssertNotEqual(ConsoleWords.aiDJStarted(hasSongs: true), ConsoleWords.aiDJStarted(hasSongs: false))
    }

    func testTheTopLineSaysHowToStopAMix() {
        XCTAssertEqual(next((true, true), (true, false), isMixing: true), next((true, true), (true, true), isMixing: true))
        XCTAssertTrue(next((true, true), (true, true), isMixing: true).contains("stop"))
    }

    func testTheMixKeyCountsDownToItsBeat() {
        func key(_ stage: ConsoleWords.MixStage) -> String {
            let words = ConsoleWords.mixKey(stage)
            return [words.name, words.detail].compactMap { $0 }.joined(separator: " / ")
        }
        XCTAssertEqual(key(.ready(into: nil)), "Mix now")
        XCTAssertEqual(key(.ready(into: .b)), "Mix now / into Deck B")
        XCTAssertEqual(key(.waiting(seconds: nil)), "Mixing / getting ready")
        XCTAssertEqual(key(.waiting(seconds: 8)), "Mixing / in 8 s")
        XCTAssertEqual(key(.mixing(percent: 45)), "Mixing / 45%")
        XCTAssertEqual(key(.mixing(percent: 104)), "Mixing / 100%")
    }

    func testTheWaitForAMixIsInWholeSeconds() {
        XCTAssertEqual(ConsoleWords.mixWait(.playing(secondsToMix: 7.2)), 8)
        XCTAssertEqual(ConsoleWords.mixWait(.armed(secondsToStart: 0.4)), 1)
        XCTAssertEqual(ConsoleWords.mixWait(.armed(secondsToStart: 0)), 0)
        XCTAssertNil(ConsoleWords.mixWait(.playing(secondsToMix: nil)))
        XCTAssertNil(ConsoleWords.mixWait(.playing(secondsToMix: .infinity)))
        XCTAssertNil(ConsoleWords.mixWait(.armed(secondsToStart: -1)))
        XCTAssertNil(ConsoleWords.mixWait(.transitioning(beat: 3, lengthBeats: 16)))
        XCTAssertNil(ConsoleWords.mixWait(nil))
    }

    // MARK: Lines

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

    func testAKeyIsWrittenOut() {
        XCTAssertEqual(ConsoleWords.keyName(MusicalKey(pitchClass: 7, isMinor: true)), "G minor")
        XCTAssertEqual(ConsoleWords.keyName(MusicalKey(pitchClass: 3, isMinor: false)), "E♭ major")
        XCTAssertEqual(ConsoleWords.keyName(MusicalKey(pitchClass: 6, isMinor: true)), "F♯ minor")
    }

    func testTheSpeedsMatchWhenBothDecksShowTheSameTempo() {
        XCTAssertTrue(ConsoleWords.isSameTempo(126.9, 126.9))
        XCTAssertTrue(ConsoleWords.isSameTempo(130.4 * 0.9731, 126.9))
        XCTAssertFalse(ConsoleWords.isSameTempo(130.4, 126.9))
        XCTAssertFalse(ConsoleWords.isSameTempo(128.2, 128))
        XCTAssertFalse(ConsoleWords.isSameTempo(0, 0), "nothing is known yet")
        XCTAssertFalse(ConsoleWords.isSameTempo(.nan, 128))
    }

    func testAToneKnobReadsInWords() {
        XCTAssertEqual(ConsoleWords.tone(1), "Normal")
        XCTAssertEqual(ConsoleWords.tone(1.004), "Normal")
        XCTAssertEqual(ConsoleWords.tone(1.35), "+35%")
        XCTAssertEqual(ConsoleWords.tone(0.6), "\u{2212}40%")
        XCTAssertEqual(ConsoleWords.tone(0), "Off")
        XCTAssertEqual(ConsoleWords.tone(9), "+100%")
    }

    func testTheFilterSaysWhatIsMissing() {
        XCTAssertEqual(ConsoleWords.filter(0), "Filter off")
        XCTAssertEqual(ConsoleWords.filter(-0.4), "Highs cut 40%")
        XCTAssertEqual(ConsoleWords.filter(0.4), "Bass cut 40%")
    }

    func testAMatchSaysWhoseSpeedAndHowFast() {
        XCTAssertEqual(ConsoleWords.matched(.b, bpm: 124), "Deck B now plays at Deck A's speed, 124.0 BPM")
    }

    func testASongsKeySaysWhetherItFits() {
        XCTAssertEqual(ConsoleWords.songKey("8A", verdict: nil), "Key 8A")
        XCTAssertEqual(ConsoleWords.songKey("8A", verdict: .match), "Key 8A fits")
        XCTAssertEqual(ConsoleWords.songKey("8A", verdict: .clash), "Key 8A clashes")
    }

    func testAPlayedSongSaysSo() {
        XCTAssertEqual(ConsoleWords.played(artist: "Tricks & Traps"), "Tricks & Traps \u{00B7} played")
        XCTAssertEqual(ConsoleWords.played(artist: ""), "Played")
    }

    // MARK: Labels on the waveforms

    func testTheMixLabelCountsDownAndSaysHowLong() {
        let out = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 112, endSeconds: 127, lengthBars: 8)
        XCTAssertEqual(ConsoleWords.mixTag(for: out, deck: .a, position: 100, rate: 1), "The mix starts in 0:12 · 15 seconds long")
        // A song that plays faster gets there sooner, and its part is over sooner.
        XCTAssertEqual(ConsoleWords.mixTag(for: out, deck: .a, position: 100, rate: 1.5), "The mix starts in 0:08 · 10 seconds long")
        XCTAssertEqual(ConsoleWords.mixTag(for: out, deck: .a, position: 115, rate: 1), "The mix is on · 15 seconds long")
        XCTAssertEqual(ConsoleWords.mixTag(for: out, deck: .a, position: 100, rate: .nan), "The mix starts in 0:12 · 15 seconds long")
        let cut = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 112, endSeconds: 112.9)
        XCTAssertEqual(ConsoleWords.mixTag(for: cut, deck: .a, position: 100, rate: 1), "The mix starts in 0:12 · 1 second long")
        let incoming = LaneMixWindow(role: .incoming, source: .plan, startSeconds: 8, endSeconds: 23)
        XCTAssertEqual(ConsoleWords.mixTag(for: incoming, deck: .b, position: 4, rate: 1), "Deck B comes in here")
    }

    func testAPlaceYouChoseSaysWhatItIsFor() {
        let leave = LaneMixWindow(role: .outgoing, source: .userPoint, startSeconds: 161, endSeconds: 176)
        XCTAssertEqual(ConsoleWords.mixTag(for: leave, deck: .a, position: 0, rate: 1), "Mixes leave here · 2:41")
        let start = LaneMixWindow(role: .incoming, source: .userPoint, startSeconds: 12, endSeconds: 27)
        XCTAssertEqual(ConsoleWords.mixTag(for: start, deck: .a, position: 0, rate: 1), "Mixes start here · 0:12")
        XCTAssertEqual(ConsoleWords.ownMixPlace(.outgoing, at: 161), "Mixes leave here · 2:41", "the same words while you drag it")
        XCTAssertEqual(ConsoleWords.mixPlaceSet(.a, isStart: true, at: "0:12", clearedOther: false),
                       "Deck A: mixes start this song at 0:12")
        XCTAssertEqual(ConsoleWords.mixPlaceSet(.b, isStart: false, at: "2:41", clearedOther: true),
                       "Deck B: mixes leave this song at 2:41. They were to start it later, so that is cleared")
        XCTAssertEqual(Set(ConsoleWords.MixPlace.allCases.map(\.menuTitle)).count, 3)
        XCTAssertEqual(ConsoleWords.waitingPlaceSet(.b, at: "0:45"), "Deck B: the next mix starts this song at 0:45")
        XCTAssertTrue(ConsoleWords.waitingPlaceSet(.b, at: nil).contains("at its beginning"))
    }

    func testAPartWithoutBassSaysHowLong() {
        XCTAssertEqual(ConsoleWords.breakdownTag(WaveformBreakdown(startSeconds: 60, endSeconds: 67.6, bars: 4)), "No bass for 8 seconds")
        XCTAssertEqual(ConsoleWords.breakdownTag(WaveformBreakdown(startSeconds: 60, endSeconds: 60.4)), "No bass for 1 second")
    }

    func testAKeysSecondLineIsShort() {
        for move in MixerMove.allCases { XCTAssertLessThanOrEqual(ConsoleWords.moveDetail(move).count, 12) }
        XCTAssertEqual(ConsoleWords.spot(at: nil), "Save here")
        XCTAssertEqual(ConsoleWords.spot(at: "1:24"), "1:24")
        XCTAssertEqual(ConsoleWords.mixTarget(.b), "into Deck B")
        XCTAssertEqual(ConsoleWords.effect(.echoOut, isOn: true), "Echo Out \u{00B7} on")
        for mode in DeckFXMode.allCases { XCTAssertLessThanOrEqual(ConsoleWords.effect(mode, isOn: false).count, 20, mode.rawValue) }
    }

    // MARK: The AI DJ's options

    func testTheAIDJsChoicesUseTheListsOwnName() {
        XCTAssertEqual(ConsoleWords.aiDJSource(.yourQueue), "Up next")
        XCTAssertEqual(ConsoleWords.aiDJSource(.pickForMe), "Pick for me")
        XCTAssertNotEqual(ConsoleWords.aiDJMode(.handsFree), ConsoleWords.aiDJMode(.coPilot))
    }

    func testAMixIsMeasuredInSeconds() {
        XCTAssertEqual(AIDJMixingSetup.blendChoices.map { ConsoleWords.mixLength(beats: $0) },
                       ["4 seconds", "8 seconds", "15 seconds", "30 seconds"])
    }

    /// Every choice has its own short name (four of them fit side by side) and one sentence.
    func testEveryChoiceHasItsOwnNameAndASentence() {
        let groups: [[(name: String, caption: String)]] = [
            AIDJSetupPanelModel.sources.map { (ConsoleWords.aiDJSource($0), ConsoleWords.aiDJSourceCaption($0)) },
            AIDJSetupPanelModel.modes.map { (ConsoleWords.aiDJMode($0), ConsoleWords.aiDJModeCaption($0)) },
            AIDJSetupPanelModel.styles.map { (ConsoleWords.mixStyle($0), ConsoleWords.mixStyleCaption($0)) },
            AIDJSetupPanelModel.tempoModes.map { (ConsoleWords.songSpeed($0), ConsoleWords.songSpeedCaption($0)) },
            AIDJSetupPanelModel.arcs.map { (ConsoleWords.energy($0), ConsoleWords.energyCaption($0)) },
        ]
        for group in groups {
            XCTAssertEqual(Set(group.map(\.name)).count, group.count)
            for (name, caption) in group {
                XCTAssertLessThanOrEqual(name.count, 22, name)
                XCTAssertTrue(caption.hasSuffix("."), caption)
                XCTAssertLessThanOrEqual(caption.count, 90, caption)
            }
        }
    }

    func testTheOptionsFitInOneLine() {
        var setup = AIDJSetup()
        setup.mixing.blendBeats = 16
        XCTAssertEqual(ConsoleWords.aiDJSummary(setup), "Plays Up next \u{00B7} mixes of 8 seconds")
        setup.source = .pickForMe
        setup.request.genre = .ethiopian
        setup.mixing.style = .cut
        XCTAssertEqual(ConsoleWords.aiDJSummary(setup), "Plays Ethiopian \u{00B7} quick cut")
    }

    func testWhatHappensWhenTheSongsRunOut() {
        XCTAssertEqual(ConsoleWords.whenSongsRunOut(.stop, genre: "Ethiopian"), "Stops after the last song.")
        XCTAssertEqual(ConsoleWords.whenSongsRunOut(.keepGoing, genre: nil), "Goes on with songs like the last ones.")
        XCTAssertEqual(ConsoleWords.whenSongsRunOut(.keepGoing, genre: "Ethiopian"), "Goes on with songs like the last ones (now Ethiopian).")
    }

    func testTheXYPadSaysWhatIsCut() {
        XCTAssertEqual(ConsoleWords.xyPad(filter: 0, wet: 0.5, isEffectOn: false), "Filter off · Effect off")
        XCTAssertEqual(ConsoleWords.xyPad(filter: -0.4, wet: 0.65, isEffectOn: true), "Highs cut 40% · Effect 65%")
        XCTAssertEqual(ConsoleWords.xyPad(filter: 1, wet: 1, isEffectOn: true), "Bass cut 100% · Effect 100%")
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
        XCTAssertEqual(ConsoleWords.songCount(2, streaming: .unavailable, asksStreaming: true),
                       "2 songs \u{00B7} YouTube Music did not answer")
        // The middle of the empty list says it.
        XCTAssertEqual(ConsoleWords.songCount(0, streaming: .searching, asksStreaming: true), "")
        XCTAssertEqual(ConsoleWords.songCount(0, streaming: .unavailable, asksStreaming: true), "No songs")
    }

    func testAnEmptySearchSaysWhyAndOffersTheButtonThatHelps() {
        func says(_ status: StreamingSearchStatus, asks: Bool = true, filters: Bool = false, all: Bool = true) -> ConsoleWords.NothingFound {
            ConsoleWords.nothingFound(streaming: status, asksStreaming: asks, hasFilters: filters, isAllSongs: all)
        }
        XCTAssertTrue(says(.searching).isSearching)
        XCTAssertEqual(says(.searching).title, "Searching YouTube Music\u{2026}")
        XCTAssertNil(says(.searching).button, "nothing to press while it is still looking")
        XCTAssertEqual(says(.unavailable).button, .tryAgain)
        XCTAssertNil(says(.ready(count: 0)).button)
        XCTAssertEqual(says(.ready(count: 0), filters: true).button, .clearFilters)
        XCTAssertEqual(says(.idle, asks: false, all: false).button, .searchAllSongs, "Up next, History or a playlist")
        XCTAssertEqual(says(.idle, asks: false, filters: true, all: false).button, .clearFilters)
        // A search of one list never blames YouTube Music, whatever the last search there did.
        XCTAssertEqual(says(.unavailable, asks: false, all: false).title, "Not in this list")
    }

    func testTheNoteAboutWhatMovedNamesTheButtonsOnTheScreen() {
        for name in [ConsoleWords.matchSpeed, ConsoleWords.effectsAndSounds, ConsoleWords.bassAndTreble] {
            XCTAssertTrue(ConsoleWords.whatMoved.contains(name), name)
        }
        XCTAssertEqual(ConsoleWords.whatMoved.split(separator: "\n").count, 4, "four short lines")
        XCTAssertFalse(ConsoleWords.whatMoved.contains("  "))
    }

    // MARK: The AI DJ's line

    func testTheAIDJsLightIsGreenWhileItWorks() {
        for phase in [AutopilotPhase.off, .playing(secondsToMix: 40), .preparing(nextTitle: "A"), .armed(secondsToStart: 1),
                      .transitioning(beat: 1, lengthBeats: 16)] {
            XCTAssertEqual(ConsoleWords.aiDJLight(phase: phase, session: .playing), .green, "\(phase)")
        }
        XCTAssertEqual(ConsoleWords.aiDJLight(phase: .waitingForTracks, session: .playing), .amber)
        XCTAssertEqual(ConsoleWords.aiDJLight(phase: .recovering(reason: "paused by user"), session: .playing), .amber)
        XCTAssertEqual(ConsoleWords.aiDJLight(phase: .off, session: .failed("No songs")), .red)
    }

    func testTheAIDJSaysWhatComesNextAndWhen() {
        func line(_ phase: AutopilotPhase, next: String? = "Lost Utopia", session: AIDJPhase = .playing) -> String {
            ConsoleWords.aiDJLine(phase: phase, session: session, next: next)
        }
        XCTAssertEqual(line(.playing(secondsToMix: 85.4)), "Next: Lost Utopia, in 1:25")
        XCTAssertEqual(line(.playing(secondsToMix: nil)), "Next: Lost Utopia")
        XCTAssertEqual(line(.playing(secondsToMix: 5), next: nil), "The next song comes in 0:05")
        XCTAssertEqual(line(.playing(secondsToMix: .infinity), next: nil), "Playing")
        XCTAssertEqual(line(.preparing(nextTitle: "Ascend")), "Getting Ascend ready")
        XCTAssertEqual(line(.preparing(nextTitle: "")), "Getting the next song ready")
        XCTAssertEqual(line(.armed(secondsToStart: 3)), "Mixing into Lost Utopia")
        XCTAssertEqual(line(.transitioning(beat: 3, lengthBeats: 32), next: nil), "Mixing into the next song")
        XCTAssertTrue(line(.waitingForTracks, next: nil).contains("Press + on a song"), "what makes it go")
        XCTAssertEqual(line(.playing(secondsToMix: 5), session: .warmingUp("Finding songs")), "Finding songs")
        let long = String(repeating: "Very long name ", count: 8)
        XCTAssertLessThanOrEqual(line(.playing(secondsToMix: 599), next: long).count, 60)
    }

    /// Every reason the mixing engine gives, said without its own words for things.
    func testEveryHiccupIsASentenceAnybodyUnderstands() {
        let reasons = ["both decks playing (manual mix)", "paused by user", "loading Ascend timed out: skipping",
                       "outgoing ended before the mix: starting the next track", "could not load Ascend: skipping",
                       "engine busy: retrying the transition", "audio device reset", "transition cancelled",
                       "stream stalled: retrying Ascend", "stream stalled: skipping Ascend"]
        for reason in reasons {
            let text = ConsoleWords.aiDJHiccup(reason)
            XCTAssertTrue(text.hasSuffix(".") && text.first?.isUppercase == true, text)
            for word in ["outgoing", "incoming", "stream", "engine", "transition", "track", "user", "skipping", "device"] {
                XCTAssertFalse(text.contains(word), "\(text) says \(word)")
            }
            XCTAssertEqual(reason.contains("Ascend"), text.contains("Ascend"), text)
        }
        XCTAssertEqual(ConsoleWords.aiDJHiccup("something new"), "Something new", "an unknown reason is shown as it is")
        XCTAssertEqual(ConsoleWords.mixStopped("the incoming stream stalled"), "The mix stopped: the next song stopped loading")
        XCTAssertEqual(ConsoleWords.mixStopped("could not load Ascend"), "The mix stopped: Ascend can't be played")
        XCTAssertEqual(ConsoleWords.mixStopped("something new"), "The mix stopped: something new")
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
        XCTAssertFalse(fresh.isToneDrawerOpen)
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
        settings.isToneDrawerOpen = true
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(back.songsWaitForPlay)
        XCTAssertEqual(back.openDeckDrawers, [.b])
        XCTAssertTrue(back.isToneDrawerOpen)
        XCTAssertEqual(back, settings)
    }

    func testDamagedValuesResetOnlyThemselves() throws {
        let settings = try decode(#"{"songsWaitForPlay": "yes", "openDeckDrawers": ["B", "Z", "A", "B"], "isToneDrawerOpen": 3, "crateListHidden": true}"#)
        XCTAssertFalse(settings.songsWaitForPlay)
        XCTAssertEqual(settings.openDeckDrawers, [.a, .b])
        XCTAssertFalse(settings.isToneDrawerOpen)
        XCTAssertTrue(settings.crateListHidden)
    }

    // MARK: Streaming

    func testADeckSaysWhyAStreamingSiteDoesNotPlay() throws {
        let signedOut = try XCTUnwrap(ConsoleWords.streamProblem(service: .spotify, message: "adapter:spotify:signed-out"))
        XCTAssertEqual(signedOut.short, "Sign in to Spotify first")
        XCTAssertTrue(signedOut.text.contains("click Sign in"), "says what to do")
        XCTAssertFalse(signedOut.staysWhilePlaying)
        XCTAssertEqual(ConsoleWords.streamProblem(service: .spotify, message: "adapter:spotify:off-player"), signedOut)

        let preview = try XCTUnwrap(ConsoleWords.streamProblem(service: .appleMusic, message: "adapter:appleMusic:preview"))
        XCTAssertTrue(preview.staysWhilePlaying, "still true while the start of the song plays")

        let changed = try XCTUnwrap(ConsoleWords.streamProblem(service: .appleMusic, message: "adapter:appleMusic:no-player-api: MusicKit missing"))
        XCTAssertTrue(changed.text.contains("(no-player-api)"), "the code helps whoever fixes it")
        XCTAssertFalse(changed.text.contains("MusicKit"))
        XCTAssertNotNil(ConsoleWords.streamProblem(service: nil, message: "adapter:"))
        XCTAssertNil(ConsoleWords.streamProblem(service: .spotify, message: "Failed to load page"))
        let stuck = ConsoleWords.Deck(hasSong: true, title: "Alone Again", problem: signedOut.text), playing = ConsoleWords.Deck(hasSong: true, isPlaying: true, title: "Tezeta")
        for other in [ConsoleWords.Deck(), playing] {
            XCTAssertEqual(ConsoleWords.nextStep(a: other, b: stuck, isMixing: false), "Deck B: \(signedOut.text)", "Play and Mix now would not help")
        }
        for problem in [signedOut, preview, changed] {
            XCTAssertLessThanOrEqual(problem.short.count, 30)
            XCTAssertLessThanOrEqual("Deck A: \(problem.text)".count, 130)
        }
    }

    func testADeckSaysWhyASongDoesNotComeOn() throws {
        func problem(_ code: String, _ service: StreamingService = .youtubeMusic) throws -> ConsoleWords.StreamProblem {
            try XCTUnwrap(ConsoleWords.streamProblem(service: service, message: "adapter:\(service.rawValue):\(code)"))
        }
        let refused = try problem(SongRefusal.unplayable), signIn = try problem(SongRefusal.signInRequired)
        let asks = try problem(SongRefusal.elsewhere), away = try problem(SongRefusal.unreachable), crashing = try problem(SongRefusal.crashing)
        XCTAssertTrue(refused.isOnlyThisSong, "the AI DJ goes on to the next song at once")
        for other in [signIn, asks, away, crashing] { XCTAssertFalse(other.isOnlyThisSong, "the next song would not play either") }
        XCTAssertTrue(signIn.text.contains("click Sign in"))
        XCTAssertTrue(away.text.contains("keeps trying"))
        for other in [away, crashing] { XCTAssertTrue(other.isTriedAgain, "a short gap costs the AI DJ no song") }
        for other in [refused, signIn, asks] { XCTAssertFalse(other.isTriedAgain) }
        for found in [refused, signIn, asks, away, crashing] {
            XCTAssertFalse(found.isOver(isPlaying: false, hasLength: false))
            XCTAssertTrue(found.isOver(isPlaying: false, hasLength: true), "the song stands ready after all")
            XCTAssertTrue(found.isOver(isPlaying: true, hasLength: true))
            XCTAssertLessThanOrEqual(found.short.count, 30)
            XCTAssertLessThanOrEqual("Deck A: \(found.text)".count, 130)
        }
        let spotify = try problem("sign-in-required", .spotify)
        XCTAssertFalse(spotify.isOver(isPlaying: false, hasLength: true), "Spotify shows a length before anybody is signed in")
        XCTAssertFalse(try problem("preview", .appleMusic).isOver(isPlaying: true, hasLength: true))
        for service in StreamingService.allCases {
            XCTAssertLessThanOrEqual(try problem(SongRefusal.unreachable, service).short.count, 30)
        }
    }
}
