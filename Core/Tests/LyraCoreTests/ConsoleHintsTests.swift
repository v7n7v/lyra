import XCTest
@testable import LyraCore

/// The explanations on the top line: short, plain, and about what a press does.
final class ConsoleHintsTests: XCTestCase {
    private var all: [String] {
        var texts = [ConsoleHints.aiDJOptions, ConsoleHints.volume, ConsoleHints.help, ConsoleHints.recording,
                     ConsoleHints.lanes, ConsoleHints.songStrip(), ConsoleHints.songStrip(isWaiting: true), ConsoleHints.platter, ConsoleHints.opening, ConsoleHints.songTempo, ConsoleHints.savedSpots,
                     ConsoleHints.sounds(keys: "Z X C V"), ConsoleHints.effectMenu, ConsoleHints.speed, ConsoleHints.loudness,
                     ConsoleHints.crossfader, ConsoleHints.sources, ConsoleHints.search, ConsoleHints.filter, ConsoleHints.addAll,
                     ConsoleHints.rowAdd, ConsoleHints.upNextMenu, ConsoleHints.upNextHide, ConsoleHints.upNextShow, ConsoleHints.addedByAIDJ,
                     ConsoleHints.pageAddAll, ConsoleHints.pageMenu, ConsoleHints.pageSite]
        for flag in [false, true] {
            texts += [ConsoleHints.aiDJ(isOn: flag, picksSongs: false), ConsoleHints.aiDJ(isOn: flag, picksSongs: true),
                      ConsoleHints.more(isCasting: flag), ConsoleHints.drawer(isOpen: flag),
                      ConsoleHints.toneDrawer(isOpen: flag), ConsoleHints.listSize(isBig: flag),
                      ConsoleHints.pin(isPinned: flag), ConsoleHints.whenSongsRunOut(keepsGoing: flag),
                      ConsoleHints.mixNow(isReady: flag, isAIDJOn: false), ConsoleHints.mixNow(isReady: flag, isAIDJOn: true),
                      ConsoleHints.mixNow(isReady: false, isAIDJOn: false, isMixing: flag),
                      ConsoleHints.mixNow(isReady: true, isAIDJOn: true, isMixing: flag), ConsoleHints.skip(isMixing: flag)]
            texts += ConsoleHints.Tone.allCases.map { ConsoleHints.cut($0, isCut: flag) }
            texts += DeckFXMode.allCases.map { ConsoleHints.effect($0, isOn: flag) }
        }
        for deck in DeckID.allCases {
            texts += [ConsoleHints.matchSpeed(deck), ConsoleHints.matchSpeed(deck, isMatched: true), ConsoleHints.deckVolume(deck), ConsoleHints.headphones(deck), ConsoleHints.toneReset(deck),
                      ConsoleHints.play(deck, isPlaying: false, hasSong: false), ConsoleHints.play(deck, isPlaying: false, hasSong: true),
                      ConsoleHints.play(deck, isPlaying: true, hasSong: true),
                      ConsoleHints.rowKey(deck, startsAtOnce: true), ConsoleHints.rowKey(deck, startsAtOnce: false), ConsoleHints.pageKey(deck)]
        }
        for site in StreamingService.allCases.map(\.displayName) {
            texts += [ConsoleHints.pageTabs(site), ConsoleHints.pageSignIn(site)]
        }
        texts += [ConsoleHints.spot(at: nil), ConsoleHints.spot(at: "1:24")]
        texts.append(ConsoleHints.soundPad(nil, isHeld: false, key: "Z"))
        for name in ["Air Horn", "My very long recording from the summer party 2026 (final)"] {
            texts += [true, false].map { ConsoleHints.soundPad(name, isHeld: $0, key: "Z") }
        }
        texts += MixerMove.allCases.map(ConsoleHints.move)
        texts += DeckFXMode.allCases.map(ConsoleHints.effectMeaning)
        for verdict in [nil, HarmonicBadge.unknown, .match, .boost, .clash] {
            texts += [true, false].map { ConsoleHints.songKey("F sharp minor", isSure: $0, verdict) }
        }
        texts += ConsoleHints.Tone.allCases.map(ConsoleHints.tone)
        texts += SongTableColumn.allCases.map(ConsoleHints.heading)
        return texts
    }

    /// One or two sentences that fit on the top line's two rows.
    func testEveryExplanationIsShort() {
        for text in all {
            XCTAssertLessThanOrEqual(text.count, 115, text)
            XCTAssertTrue(text.hasSuffix("."), text)
            XCTAssertTrue(text.first?.isUppercase ?? false, text)
            XCTAssertLessThanOrEqual(text.components(separatedBy: ". ").count, 3, text)
        }
    }

    /// A DJ's own word appears only as "DJs call …", so nobody meets it without its meaning.
    func testNoWordNeedsADJToExplainIt() {
        let jargon = ["sync", "cue", "gain", "tempo", "eq", "fx", "hpf", "lpf", "wet", "beatmatch", "phrase", "trim", "crate", "stem",
                      "transition", "autopilot", "queue", "analysis", "telemetry", "tap"]
        for text in all {
            let plain = text.components(separatedBy: "DJs call").first ?? text
            let words = Set(plain.lowercased().split { !$0.isLetter }.map(String.init))
            for word in jargon where words.contains(word) {
                XCTAssertTrue(word == "tempo" && text == ConsoleHints.filter, "\"\(word)\" in: \(text)")
            }
        }
    }

    func testAKeySaysWhatThePressDoesNow() {
        XCTAssertTrue(ConsoleHints.aiDJ(isOn: true, picksSongs: false).hasPrefix("Stops"))
        XCTAssertTrue(ConsoleHints.aiDJ(isOn: false, picksSongs: false).contains("Up next"), "it plays your songs unless you say otherwise")
        XCTAssertTrue(ConsoleHints.aiDJ(isOn: false, picksSongs: true).contains("picks"))
        XCTAssertTrue(ConsoleHints.play(.a, isPlaying: true, hasSong: true).hasPrefix("Pauses"))
        XCTAssertTrue(ConsoleHints.play(.a, isPlaying: false, hasSong: true).hasPrefix("Plays"))
        XCTAssertTrue(ConsoleHints.play(.b, isPlaying: false, hasSong: false).contains("press B on a song"))
        XCTAssertTrue(ConsoleHints.rowKey(.a, startsAtOnce: true).contains("now"))
        XCTAssertTrue(ConsoleHints.rowKey(.a, startsAtOnce: false).contains("waits"))
        XCTAssertTrue(ConsoleHints.mixNow(isReady: false, isAIDJOn: false).contains("first"), "says what is missing")
        XCTAssertTrue(ConsoleHints.matchSpeed(.a).contains("Deck B's speed"))
        XCTAssertTrue(ConsoleHints.matchSpeed(.a, isMatched: true).contains("same speed"))
    }

    func testEveryHeadingIsExplained() {
        let texts = SongTableColumn.allCases.map(ConsoleHints.heading)
        XCTAssertEqual(Set(texts).count, texts.count)
    }

    // MARK: Which explanation is shown

    func testTheInnermostControlIsExplained() {
        var stack = ConsoleHintStack()
        XCTAssertNil(stack.current)
        XCTAssertTrue(stack.enter("deck", text: "The deck"))
        XCTAssertTrue(stack.enter("play", text: "Plays"))
        XCTAssertEqual(stack.current, "Plays")
        stack.leave("play")
        XCTAssertEqual(stack.current, "The deck")
        stack.leave("deck")
        XCTAssertNil(stack.current)
    }

    func testLeavingInAnyOrderLeavesNothingBehind() {
        var stack = ConsoleHintStack()
        stack.enter("deck", text: "The deck")
        stack.enter("play", text: "Plays")
        stack.leave("deck")
        XCTAssertEqual(stack.current, "Plays")
        stack.leave("play")
        stack.leave("play")
        XCTAssertNil(stack.current)
    }

    /// A pressed key changes its text under the pointer: that is not a new visit, so the message of the press stays in front.
    func testANewTextUnderThePointerIsNotANewVisit() {
        var stack = ConsoleHintStack()
        XCTAssertTrue(stack.enter("play", text: "Plays"))
        XCTAssertFalse(stack.enter("play", text: "Pauses"))
        XCTAssertEqual(stack.current, "Pauses")
        XCTAssertFalse(stack.enter("play", text: ""))
        XCTAssertNil(stack.current)
    }
}
