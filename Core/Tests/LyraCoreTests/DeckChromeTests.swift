import XCTest
import LyraCore

// Overhaul U3 (plan C4 and the folded deck line): the pure parts of the decluttered deck. The BPM long-press menu,
// the one effect key and its menu, the folded one-line deck's text and the fold animation's maths.

final class DeckChromeTests: XCTestCase {
    // MARK: Beat fraction

    func testBeatFractionLegends() {
        XCTAssertEqual(DeckBeatFraction.symbol(for: 0.5), "½")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 0.75), "¾")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 1.0), "1")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 0.25), "¼")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 1.5), "1½")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 2), "2")
        XCTAssertEqual(DeckBeatFraction.symbol(for: 0.6), "0.6")
    }

    func testBeatFractionLabelsAreSingularUpToOneBeat() {
        XCTAssertEqual(DeckBeatFraction.label(for: 0.5), "½ beat")
        XCTAssertEqual(DeckBeatFraction.label(for: 0.75), "¾ beat")
        XCTAssertEqual(DeckBeatFraction.label(for: 1.0), "1 beat")
        XCTAssertEqual(DeckBeatFraction.label(for: 2.0), "2 beats")
    }

    func testBeatFractionLegendFallsBackOnBadValues() {
        XCTAssertEqual(DeckBeatFraction.symbol(for: .nan), "1")
        XCTAssertEqual(DeckBeatFraction.symbol(for: -3), "1")
        XCTAssertEqual(DeckBeatFraction.symbol(for: .infinity), "1")
        XCTAssertEqual(DeckBeatFraction.label(for: .nan), "1 beat")
    }

    func testNearestBeatOption() {
        XCTAssertEqual(DeckBeatFraction.nearestOption(to: 0.5), 0.5)
        XCTAssertEqual(DeckBeatFraction.nearestOption(to: 0.6), 0.5)
        XCTAssertEqual(DeckBeatFraction.nearestOption(to: 0.7), 0.75)
        XCTAssertEqual(DeckBeatFraction.nearestOption(to: 4), 1.0)
        XCTAssertEqual(DeckBeatFraction.nearestOption(to: .nan), 1.0)
    }

    // MARK: Effect key

    func testEffectKeyText() {
        let off = DeckEffectKeyText.make(mode: .echoOut, beatFraction: 0.5)
        XCTAssertEqual(off.title, "Echo Out")
        XCTAssertEqual(off.detail, "½ beat · tap to switch on")
        XCTAssertEqual(off.summary, "Echo Out · ½ beat")
        XCTAssertEqual(off.stateSummary, "Echo Out · ½ beat · off")
        XCTAssertTrue(off.toggleHelp.contains("Click to switch the effect on"))

        let on = DeckEffectKeyText.make(mode: .echoOut, beatFraction: 0.5, isOn: true)
        XCTAssertEqual(on.title, "Echo Out")
        XCTAssertEqual(on.detail, "½ beat · on")
        XCTAssertEqual(on.summary, "Echo Out · ½ beat", "the summary does not change with the switch")
        XCTAssertEqual(on.stateSummary, "Echo Out · ½ beat · on")
        XCTAssertTrue(on.toggleHelp.contains("Click to switch the effect off"))
    }

    func testEffectKeyMenuHelpNamesTheMenuContents() {
        XCTAssertTrue(DeckEffectKeyText.menuHelp.contains("20 effects"))
        XCTAssertTrue(DeckEffectKeyText.menuHelp.contains("XY pad"))
    }

    func testEffectKeyTextCoversEveryEffect() {
        for mode in DeckFXMode.allCases {
            let text = DeckEffectKeyText.make(mode: mode, beatFraction: 0.75)
            XCTAssertEqual(text.title, mode.rawValue)
            XCTAssertTrue(text.summary.hasSuffix("¾ beat"))
            XCTAssertEqual(DeckEffectKeyText.make(mode: mode, beatFraction: 0.75, isOn: true).detail, "¾ beat · on")
        }
    }

    // MARK: Effect bank

    func testNormalizedSlotsAlwaysFour() {
        XCTAssertEqual(DeckEffectBank.normalizedSlots([]), DeckFXMode.defaultFavoriteSlots)
        XCTAssertEqual(DeckEffectBank.normalizedSlots([.gate, .phaser]), DeckFXMode.defaultFavoriteSlots)
        let five: [DeckFXMode] = [.gate, .phaser, .chorus, .bitCrush, .reverb]
        XCTAssertEqual(DeckEffectBank.normalizedSlots(five), Array(five.prefix(4)))
        XCTAssertEqual(DeckEffectBank.normalizedSlots(DeckFXMode.defaultFavoriteSlots).count, 4)
    }

    func testBankListsEveryEffectExactlyOnce() {
        let sections = DeckEffectBank.sections(slots: DeckFXMode.defaultFavoriteSlots, current: .echoOut)
        XCTAssertEqual(sections.map(\.category), DeckFXCategory.allCases)
        let all = sections.flatMap { $0.entries.map(\.mode) }
        XCTAssertEqual(all.count, 20)
        XCTAssertEqual(Set(all).count, 20)
        for section in sections {
            XCTAssertFalse(section.entries.isEmpty)
            XCTAssertTrue(section.entries.allSatisfy { $0.mode.category == section.category })
        }
    }

    func testBankMarksCurrentEffectAndSlots() {
        let slots: [DeckFXMode] = [.echoOut, .flanger, .beatRepeat, .hpWash]
        let entries = DeckEffectBank.sections(slots: slots, current: .flanger).flatMap(\.entries)
        XCTAssertEqual(entries.filter(\.isCurrent).map(\.mode), [.flanger])
        XCTAssertEqual(entries.first { $0.mode == .hpWash }?.slotIndex, 3)
        XCTAssertEqual(entries.first { $0.mode == .echoOut }?.slotIndex, 0)
        XCTAssertNil(entries.first { $0.mode == .reverb }?.slotIndex)
        XCTAssertEqual(entries.compactMap(\.slotIndex).sorted(), [0, 1, 2, 3])
    }

    func testTargetSlotFollowsTheCurrentEffect() {
        let slots: [DeckFXMode] = [.echoOut, .flanger, .beatRepeat, .hpWash]
        XCTAssertEqual(DeckEffectBank.targetSlot(current: .beatRepeat, slots: slots, previous: 0), 2)
        XCTAssertEqual(DeckEffectBank.targetSlot(current: .reverb, slots: slots, previous: 3), 3)
        XCTAssertEqual(DeckEffectBank.targetSlot(current: .reverb, slots: slots, previous: 99), 3)
        XCTAssertEqual(DeckEffectBank.targetSlot(current: .reverb, slots: slots, previous: -5), 0)
    }

    func testClampedSlot() {
        XCTAssertEqual(DeckEffectBank.clampedSlot(-1), 0)
        XCTAssertEqual(DeckEffectBank.clampedSlot(2), 2)
        XCTAssertEqual(DeckEffectBank.clampedSlot(4), 3)
    }

    // MARK: BPM long-press menu

    func testTempoFixChoiceFromMultiplier() {
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 0.5), .half)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 1), .normal)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 2), .double)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 0.74), .half)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 1.4), .normal)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 1.6), .double)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: .nan), .normal)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: 0), .normal)
        XCTAssertEqual(DeckTempoFixChoice(multiplier: -2), .normal)
    }

    func testTempoFixChoiceRoundTripsItsMultiplier() {
        for choice in DeckTempoFixChoice.allCases {
            XCTAssertEqual(DeckTempoFixChoice(multiplier: choice.multiplier), choice)
        }
    }

    func testTempoFixMenuTextIsDistinct() {
        let titles = DeckTempoFixChoice.allCases.map(\.menuTitle)
        XCTAssertEqual(Set(titles).count, 3)
        XCTAssertEqual(DeckTempoFixChoice.half.shortTitle, "÷2")
        XCTAssertEqual(DeckTempoFixChoice.double.shortTitle, "×2")
        XCTAssertTrue(DeckTempoFixChoice.allCases.allSatisfy { !$0.explanation.isEmpty })
    }

    // MARK: Clock

    func testClockText() {
        XCTAssertEqual(DeckClockText.clock(0), "0:00")
        XCTAssertEqual(DeckClockText.clock(101.9), "1:41")
        XCTAssertEqual(DeckClockText.clock(3725), "62:05")
        XCTAssertEqual(DeckClockText.clock(-1), "—:——")
        XCTAssertEqual(DeckClockText.clock(.nan), "—:——")
    }

    func testRemainingText() {
        XCTAssertEqual(DeckClockText.remaining(elapsed: 101, duration: 136), "−0:35")
        XCTAssertEqual(DeckClockText.remaining(elapsed: 0, duration: 255), "−4:15")
        XCTAssertEqual(DeckClockText.remaining(elapsed: 300, duration: 255), "−0:00")
        XCTAssertEqual(DeckClockText.remaining(elapsed: 10, duration: 0), "—:——")
        XCTAssertEqual(DeckClockText.remaining(elapsed: .nan, duration: 100), "—:——")
    }

    // MARK: Key fit word

    func testKeyFitWords() {
        XCTAssertEqual(DeckKeyFitWord.word(for: .match), "fits")
        XCTAssertEqual(DeckKeyFitWord.word(for: .boost), "lifts")
        XCTAssertEqual(DeckKeyFitWord.word(for: .clash), "clashes")
        XCTAssertNil(DeckKeyFitWord.word(for: .unknown))
        XCTAssertNil(DeckKeyFitWord.word(for: nil))
        XCTAssertEqual(DeckKeyFitWord.badgeText(camelot: "8A", verdict: .match), "8A fits")
        XCTAssertEqual(DeckKeyFitWord.badgeText(camelot: "8A", verdict: nil), "8A")
    }

    // MARK: Folded deck line

    func testFoldedLineText() {
        let text = FoldedDeckLineText.make(title: "Flying Temple", currentTime: 101, duration: 136, bpm: 128, keyCamelot: "8B")
        XCTAssertEqual(text.name, "Flying Temple")
        XCTAssertTrue(text.hasTrack)
        XCTAssertEqual(text.elapsed, "1:41")
        XCTAssertEqual(text.remaining, "−0:35")
        XCTAssertEqual(text.bpm, "128.0 BPM")
        XCTAssertEqual(text.key, "8B")
    }

    func testFoldedLineWithoutASong() {
        let text = FoldedDeckLineText.make(title: nil, currentTime: 0, duration: 0, bpm: nil, keyCamelot: nil)
        XCTAssertEqual(text.name, FoldedDeckLineText.emptyName)
        XCTAssertFalse(text.hasTrack)
        XCTAssertEqual(text.bpm, "— BPM")
        XCTAssertNil(text.key)
        XCTAssertEqual(text.remaining, "—:——")
        let blank = FoldedDeckLineText.make(title: "  \n\t ", currentTime: 0, duration: 10, bpm: 0, keyCamelot: "")
        XCTAssertFalse(blank.hasTrack)
        XCTAssertEqual(blank.bpm, "— BPM")
        XCTAssertNil(blank.key)
    }

    func testFoldedLineTreatsTitlesAsUntrusted() {
        let messy = "  Blue\u{0}Nile\n\n  Tizita\t(live)\u{7}  "
        let text = FoldedDeckLineText.make(title: messy, currentTime: 0, duration: 0, bpm: 120, keyCamelot: nil)
        XCTAssertEqual(text.name, "Blue Nile Tizita (live)")
        let long = String(repeating: "x", count: 5_000)
        let capped = FoldedDeckLineText.make(title: long, currentTime: 0, duration: 0, bpm: 120, keyCamelot: String(repeating: "9", count: 100))
        XCTAssertEqual(capped.name.count, FoldedDeckLineText.maxNameLength)
        XCTAssertEqual(capped.key?.count, FoldedDeckLineText.maxKeyLength)
    }

    func testFoldedLineKeepsEthiopicAndEmojiTitles() {
        let text = FoldedDeckLineText.make(title: "ተመችሽ ዌይ 🎶", currentTime: 5, duration: 60, bpm: 99.96, keyCamelot: "10A")
        XCTAssertEqual(text.name, "ተመችሽ ዌይ 🎶")
        XCTAssertEqual(text.bpm, "100.0 BPM")
    }

    // MARK: Fold maths

    func testFoldEndpoints() {
        let open = DeckFoldMath.frame(progress: 0)
        XCTAssertEqual(open.deckScaleY, 1, accuracy: 1e-9)
        XCTAssertEqual(open.deckOpacity, 1, accuracy: 1e-9)
        XCTAssertEqual(open.lineOpacity, 0, accuracy: 1e-9)
        let folded = DeckFoldMath.frame(progress: 1)
        XCTAssertEqual(folded.deckOpacity, 0, accuracy: 1e-9)
        XCTAssertLessThan(folded.deckScaleY, 0.2)
        XCTAssertEqual(folded.lineOpacity, 1, accuracy: 1e-9)
        XCTAssertEqual(folded.lineScaleY, 1, accuracy: 1e-9)
    }

    func testFoldIsMonotonicAndNeverShowsBothAtFullStrength() {
        var previous = DeckFoldMath.frame(progress: 0)
        for step in 1...100 {
            let frame = DeckFoldMath.frame(progress: Double(step) / 100)
            XCTAssertLessThanOrEqual(frame.deckOpacity, previous.deckOpacity + 1e-12)
            XCTAssertLessThanOrEqual(frame.deckScaleY, previous.deckScaleY + 1e-12)
            XCTAssertGreaterThanOrEqual(frame.lineOpacity, previous.lineOpacity - 1e-12)
            XCTAssertGreaterThanOrEqual(frame.lineScaleY, previous.lineScaleY - 1e-12)
            XCTAssertLessThan(frame.deckOpacity + frame.lineOpacity, 1.2)
            previous = frame
        }
    }

    func testFoldClampsBadProgress() {
        XCTAssertEqual(DeckFoldMath.frame(progress: -5), DeckFoldMath.frame(progress: 0))
        XCTAssertEqual(DeckFoldMath.frame(progress: 9), DeckFoldMath.frame(progress: 1))
        XCTAssertEqual(DeckFoldMath.frame(progress: .nan), DeckFoldMath.frame(progress: 0))
        XCTAssertGreaterThan(DeckFoldMath.duration, 0.1)
        XCTAssertLessThan(DeckFoldMath.duration, 0.6)
    }
}
