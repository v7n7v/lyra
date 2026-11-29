import XCTest
import LyraCore

/// Pure logic behind the header (overhaul package U2): the ⋯ menu, the A ▸ B strip and its messages, the AI DJ
/// key's second line and the automatic Compact layout.
final class HeaderModelTests: XCTestCase {

    // MARK: ⋯ menu

    func testAdvancedMenuHasViewRoutingCompactSettingsLearn() {
        let rows = HeaderMenuModel.entries(mode: .advanced, isCompact: false)
        XCTAssertEqual(rows.map(\.item), [.viewLite, .viewAdvanced, .routing, .compact, .settings, .learn])
        XCTAssertEqual(rows.first { $0.item == .viewLite }?.shortcut, "⌘1")
        XCTAssertEqual(rows.first { $0.item == .viewAdvanced }?.shortcut, "⌘2")
        XCTAssertEqual(rows.first { $0.item == .viewAdvanced }?.isChecked, true)
        XCTAssertEqual(rows.first { $0.item == .viewLite }?.isChecked, false)
        XCTAssertEqual(rows.first { $0.item == .compact }?.isChecked, false)
    }

    func testLiteMenuHasNoCompactRowAndChecksLite() {
        let rows = HeaderMenuModel.entries(mode: .lite, isCompact: true)
        XCTAssertFalse(rows.contains { $0.item == .compact })
        XCTAssertEqual(rows.first { $0.item == .viewLite }?.isChecked, true)
        XCTAssertTrue(rows.contains { $0.item == .routing })
        XCTAssertTrue(rows.contains { $0.item == .settings })
        XCTAssertTrue(rows.contains { $0.item == .learn })
    }

    func testEveryItemIsReachableInAdvanced() {
        let items = Set(HeaderMenuModel.entries(mode: .advanced, isCompact: false).map(\.item))
        XCTAssertEqual(items, Set(HeaderMenuItem.allCases))
    }

    func testCompactRowSaysAutomaticOnlyWhenTheWindowSwitchedItOn() {
        let auto = HeaderMenuModel.entries(mode: .advanced, isCompact: true, isAutomatic: true)
        XCTAssertEqual(auto.first { $0.item == .compact }?.title, "Compact Layout (automatic)")
        XCTAssertEqual(auto.first { $0.item == .compact }?.isChecked, true)
        let manual = HeaderMenuModel.entries(mode: .advanced, isCompact: true, isAutomatic: false)
        XCTAssertEqual(manual.first { $0.item == .compact }?.title, "Compact Layout")
        let off = HeaderMenuModel.entries(mode: .advanced, isCompact: false, isAutomatic: true)
        XCTAssertEqual(off.first { $0.item == .compact }?.title, "Compact Layout")
    }

    func testGroupsSplitViewFromLayoutFromWindows() {
        let groups = HeaderMenuModel.groups(mode: .advanced, isCompact: false)
        XCTAssertEqual(groups.map { $0.map(\.item) }, [[.viewLite, .viewAdvanced], [.routing, .compact], [.settings, .learn]])
        let lite = HeaderMenuModel.groups(mode: .lite, isCompact: false)
        XCTAssertEqual(lite.map { $0.map(\.item) }, [[.viewLite, .viewAdvanced], [.routing], [.settings, .learn]])
        XCTAssertEqual(groups.flatMap { $0 }.count, HeaderMenuModel.entries(mode: .advanced, isCompact: false).count)
    }

    func testOnlyRoutingOpensAPresentation() {
        XCTAssertTrue(HeaderMenuModel.opensPresentation(.routing))
        for item in HeaderMenuItem.allCases where item != .routing {
            XCTAssertFalse(HeaderMenuModel.opensPresentation(item))
        }
    }

    // MARK: Automatic Compact

    func testShortWindowSwitchesCompactOnOnce() {
        var policy = AutoCompactPolicy()
        XCTAssertNil(policy.evaluate(height: 1000, isCompact: false))
        XCTAssertEqual(policy.evaluate(height: 840, isCompact: false), true)
        XCTAssertTrue(policy.engagedAutomatically)
        // Already compact: nothing more to do however the window moves below the threshold.
        XCTAssertNil(policy.evaluate(height: 830, isCompact: true))
        XCTAssertNil(policy.evaluate(height: 900, isCompact: true))
    }

    func testTallWindowReleasesOnlyAnAutomaticCompactAndOnlyPastTheMargin() {
        var policy = AutoCompactPolicy()
        XCTAssertEqual(policy.evaluate(height: 840, isCompact: false), true)
        // Just past the threshold but inside the margin: stays compact (no flicker).
        XCTAssertNil(policy.evaluate(height: HeaderMenuModel.autoCompactBelowHeight + 5, isCompact: true))
        XCTAssertNil(policy.evaluate(height: HeaderMenuModel.autoCompactBelowHeight + HeaderMenuModel.autoCompactReleaseMargin - 1, isCompact: true))
        XCTAssertEqual(policy.evaluate(height: HeaderMenuModel.autoCompactBelowHeight + HeaderMenuModel.autoCompactReleaseMargin, isCompact: true), false)
        XCTAssertFalse(policy.engagedAutomatically)
    }

    func testCompactTheUserChoseIsNeverReleasedByTheWindow() {
        var policy = AutoCompactPolicy()
        policy.userSet(compact: true, height: 1200)
        XCTAssertNil(policy.evaluate(height: 1400, isCompact: true))
        XCTAssertNil(policy.evaluate(height: 1000, isCompact: true))
        XCTAssertFalse(policy.engagedAutomatically)
    }

    func testUserTurningCompactOffOnAShortWindowKeepsItOffUntilTheWindowWasTall() {
        var policy = AutoCompactPolicy()
        XCTAssertEqual(policy.evaluate(height: 840, isCompact: false), true)
        policy.userSet(compact: false, height: 840)
        XCTAssertNil(policy.evaluate(height: 830, isCompact: false))      // declined: stays off
        XCTAssertNil(policy.evaluate(height: 700, isCompact: false))
        XCTAssertNil(policy.evaluate(height: 1000, isCompact: false))     // tall again: forgets the decline
        XCTAssertEqual(policy.evaluate(height: 800, isCompact: false), true)
    }

    func testCompactTurnedOffElsewhereCountsAsTheUsersChoice() {
        var policy = AutoCompactPolicy()
        XCTAssertEqual(policy.evaluate(height: 840, isCompact: false), true)
        // Something other than the policy switched it off (no userSet call).
        XCTAssertNil(policy.evaluate(height: 835, isCompact: false))
        XCTAssertFalse(policy.engagedAutomatically)
        XCTAssertTrue(policy.userDeclined)
    }

    func testBadHeightsAreIgnored() {
        var policy = AutoCompactPolicy()
        XCTAssertNil(policy.evaluate(height: 0, isCompact: false))
        XCTAssertNil(policy.evaluate(height: -5, isCompact: false))
        XCTAssertNil(policy.evaluate(height: .nan, isCompact: false))
        XCTAssertNil(policy.evaluate(height: .infinity, isCompact: false))
        XCTAssertFalse(policy.engagedAutomatically)
    }

    func testTheMinimumWindowIsCompactAndTheDefaultWindowIsNot() {
        var policy = AutoCompactPolicy()
        XCTAssertEqual(policy.evaluate(height: 820, isCompact: false), true)      // minimum window height
        var roomy = AutoCompactPolicy()
        XCTAssertNil(roomy.evaluate(height: 940, isCompact: false))               // default window height
    }

    // MARK: The strip

    func testStripShowsTheMessageOnlyUntilItExpires() {
        let now = Date(timeIntervalSince1970: 1_000)
        let until = now.addingTimeInterval(4)
        let during = HeaderStatusStrip.make(deckATitle: "Flying Temple", deckBTitle: "Starting Over", liveDeck: .a,
                                            mixProgress: nil, message: "AI DJ on", messageUntil: until, now: now.addingTimeInterval(1))
        XCTAssertEqual(during.message, "AI DJ on")
        let after = HeaderStatusStrip.make(deckATitle: "Flying Temple", deckBTitle: "Starting Over", liveDeck: .a,
                                           mixProgress: nil, message: "AI DJ on", messageUntil: until, now: now.addingTimeInterval(4))
        XCTAssertNil(after.message)
        XCTAssertEqual(after.deckATitle, "Flying Temple")
        XCTAssertEqual(after.deckBTitle, "Starting Over")
        let noDeadline = HeaderStatusStrip.make(deckATitle: "", deckBTitle: "", liveDeck: nil, mixProgress: nil,
                                                message: "x", messageUntil: nil, now: now)
        XCTAssertNil(noDeadline.message)
    }

    func testStripCleansUntrustedTitlesAndMessages() {
        let strip = HeaderStatusStrip.make(
            deckATitle: "  Line one\nline\ttwo \u{0007} ", deckBTitle: String(repeating: "x", count: 500),
            liveDeck: nil, mixProgress: nil, message: "Hello\r\n  world\u{202E}", messageUntil: .distantFuture)
        XCTAssertEqual(strip.deckATitle, "Line one line two")
        XCTAssertEqual(strip.deckBTitle.count, HeaderStatusStrip.maxTitleLength)
        XCTAssertEqual(strip.message, "Hello world")
        XCTAssertNil(HeaderStatusStrip.sanitized("   \n\t "))
        XCTAssertNil(HeaderStatusStrip.sanitized(""))
        XCTAssertEqual(HeaderStatusStrip.sanitized(String(repeating: "a", count: 400))?.count, HeaderStatusStrip.maxMessageLength)
    }

    func testMixProgressIsClampedAndNonFiniteDropped() {
        func progress(_ p: Double?) -> Double? {
            HeaderStatusStrip.make(deckATitle: "", deckBTitle: "", liveDeck: nil, mixProgress: p, message: nil, messageUntil: nil).mixProgress
        }
        XCTAssertEqual(progress(0.4), 0.4)
        XCTAssertEqual(progress(1.7), 1)
        XCTAssertEqual(progress(-0.2), 0)
        XCTAssertNil(progress(.nan))
        XCTAssertNil(progress(nil))
    }

    func testMessageDurationGrowsWithLengthWithinBounds() {
        XCTAssertEqual(HeaderStatusStrip.messageDuration(for: "Autopilot on"), HeaderStatusStrip.messageSeconds)
        let long = Array(repeating: "word", count: 14).joined(separator: " ")
        XCTAssertGreaterThan(HeaderStatusStrip.messageDuration(for: long), HeaderStatusStrip.messageSeconds)
        let huge = Array(repeating: "word", count: 200).joined(separator: " ")
        XCTAssertEqual(HeaderStatusStrip.messageDuration(for: huge), 9)
        XCTAssertGreaterThanOrEqual(HeaderStatusStrip.messageDuration(for: ""), HeaderStatusStrip.messageSeconds)
    }

    func testMarkerPositionFollowsTheCrossfader() {
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: -1), 0)
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: 0), 0.5)
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: 1), 1)
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: 3), 1)
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: -3), 0)
        XCTAssertEqual(HeaderStatusStrip.markerPosition(crossfader: .nan), 0.5)
    }

    func testTrackFractionNeedsAKnownDuration() {
        XCTAssertEqual(HeaderStatusStrip.trackFraction(position: 30, duration: 120), 0.25)
        XCTAssertEqual(HeaderStatusStrip.trackFraction(position: 500, duration: 120), 1)
        XCTAssertEqual(HeaderStatusStrip.trackFraction(position: -4, duration: 120), 0)
        XCTAssertNil(HeaderStatusStrip.trackFraction(position: 3, duration: 0))
        XCTAssertNil(HeaderStatusStrip.trackFraction(position: .nan, duration: 120))
    }

    func testSpokenSummary() {
        let idle = HeaderStatusStrip(deckATitle: "Flying Temple", deckBTitle: "", liveDeck: .a, mixProgress: nil, message: nil)
        XCTAssertEqual(idle.spokenSummary, "Deck A: Flying Temple. Deck B: empty. Deck A is on air.")
        let mixing = HeaderStatusStrip(deckATitle: "A", deckBTitle: "B", liveDeck: .b, mixProgress: 0.5, message: nil)
        XCTAssertTrue(mixing.spokenSummary.contains("Mixing, 50 percent."))
        let message = HeaderStatusStrip(deckATitle: "A", deckBTitle: "B", liveDeck: nil, mixProgress: nil, message: "AI DJ off")
        XCTAssertEqual(message.spokenSummary, "AI DJ off")
    }

    // MARK: Messages that arrive in one turn

    func testASwappedMessageThatIsPutBackShowsNothing() {
        XCTAssertNil(HeaderStatusBurst.resolve(previous: "Ready", burst: ["Already in the queue", "Ready"]))
    }

    func testTheLastMessageOfABurstWins() {
        XCTAssertEqual(HeaderStatusBurst.resolve(previous: "Ready", burst: ["Queued: A", "Queued: B"]), "Queued: B")
        XCTAssertEqual(HeaderStatusBurst.resolve(previous: nil, burst: ["AI DJ on"]), "AI DJ on")
    }

    func testARepeatedSingleMessageIsShownAgain() {
        XCTAssertEqual(HeaderStatusBurst.resolve(previous: "Autopilot on", burst: ["Autopilot on"]), "Autopilot on")
    }

    func testAnEmptyBurstOrBlankMessageShowsNothing() {
        XCTAssertNil(HeaderStatusBurst.resolve(previous: "x", burst: []))
        XCTAssertNil(HeaderStatusBurst.resolve(previous: "x", burst: ["   "]))
    }

    // MARK: AI DJ key

    func testKeySubtitleShowsWhatItDoesNext() {
        let on = AIDJKeyStatus(isOn: true, led: .green, detail: "Ethiopian · mix in 1:25 · echo out")
        XCTAssertEqual(HeaderAIDJKeyCopy.subtitle(for: on), "Ethiopian · mix in 1:25 · echo out")
        XCTAssertEqual(HeaderAIDJKeyCopy.subtitle(for: AIDJKeyStatus(isOn: true, led: .amber, detail: "  ")), "On")
        XCTAssertEqual(HeaderAIDJKeyCopy.subtitle(for: .off), "Off · tap to set up")
    }

    func testKeyHelpNamesTheSetupAndTheSwitch() {
        XCTAssertTrue(HeaderAIDJKeyCopy.help(for: .off).contains("setup"))
        XCTAssertTrue(HeaderAIDJKeyCopy.help(for: .off).contains("turn it on"))
        let on = AIDJKeyStatus(isOn: true, led: .green, detail: "x")
        XCTAssertTrue(HeaderAIDJKeyCopy.help(for: on).contains("skip"))
    }

    // MARK: Layout

    func testTheHeaderFitsTheMinimumWindowWithRoomForTheStrip() {
        for narrow in [true, false] {
            let fixed = HeaderLayoutMetrics.fixedWidth(isNarrow: narrow, showsRecord: true)
            XCTAssertLessThanOrEqual(fixed + HeaderLayoutMetrics.stripMinWidth, 1320, "narrow=\(narrow)")
        }
        // The strip gets a generous share at the minimum width.
        XCTAssertGreaterThan(1320 - HeaderLayoutMetrics.fixedWidth(isNarrow: true, showsRecord: true), 300)
    }

    func testKeysFitInsideTheHeader() {
        XCTAssertLessThanOrEqual(HeaderLayoutMetrics.keyHeight + 8, HeaderLayoutMetrics.height)
    }
}
