import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import LyraCore

final class TutorialLayoutTests: XCTestCase {
    private let container = CGSize(width: 1320, height: 840)
    private let card = CGSize(width: 340, height: 220)
    private let gap = TutorialLayout.gap
    private let inset = TutorialLayout.edgeInset

    private func cardRect(_ p: TutorialCardPlacement) -> CGRect { CGRect(origin: p.origin, size: card) }

    // MARK: sides

    func testPrefersBelowWithGapAndCentredOnAnchor() {
        let anchor = CGRect(x: 600, y: 100, width: 120, height: 40)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.side, .below)
        XCTAssertEqual(p.origin.y, anchor.maxY + gap, accuracy: 0.001)
        XCTAssertEqual(p.origin.x, anchor.midX - card.width / 2, accuracy: 0.001)
    }

    func testUsesAboveWhenBelowDoesNotFit() {
        let anchor = CGRect(x: 600, y: 700, width: 120, height: 40)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.side, .above)
        XCTAssertEqual(p.origin.y, anchor.minY - gap - card.height, accuracy: 0.001)
    }

    func testUsesRightWhenNeitherBelowNorAboveFit() {
        // Tall, narrow anchor on the left spanning the full height: only the right side has room.
        let anchor = CGRect(x: 20, y: 0, width: 80, height: 840)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.side, .right)
        XCTAssertEqual(p.origin.x, anchor.maxX + gap, accuracy: 0.001)
        XCTAssertFalse(cardRect(p).intersects(anchor))
    }

    func testUsesLeftWhenOnlyLeftFits() {
        let anchor = CGRect(x: 1220, y: 0, width: 80, height: 840)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.side, .left)
        XCTAssertEqual(p.origin.x, anchor.minX - gap - card.width, accuracy: 0.001)
        XCTAssertFalse(cardRect(p).intersects(anchor))
    }

    func testBelowBeatsAboveWhenBothFit() {
        let anchor = CGRect(x: 600, y: 400, width: 100, height: 40)
        XCTAssertEqual(TutorialLayout.place(container: container, anchor: anchor, card: card).side, .below)
    }

    // MARK: clamping

    func testClampsHorizontallyAtLeftEdge() {
        let anchor = CGRect(x: 0, y: 100, width: 30, height: 30)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.side, .below)
        XCTAssertEqual(p.origin.x, inset, accuracy: 0.001)
    }

    func testClampsHorizontallyAtRightEdge() {
        let anchor = CGRect(x: 1290, y: 100, width: 30, height: 30)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertEqual(p.origin.x, container.width - inset - card.width, accuracy: 0.001)
    }

    func testClampsVerticallyForSideCards() {
        // A card nearly as tall as the container fits on neither the top nor the bottom of a short anchor,
        // so it goes to the side, vertically clamped against the top edge.
        let tall = CGSize(width: 340, height: 780)
        let anchor = CGRect(x: 20, y: 0, width: 80, height: 40)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: tall)
        XCTAssertEqual(p.side, .right)
        XCTAssertGreaterThanOrEqual(p.origin.y, inset)
        XCTAssertLessThanOrEqual(p.origin.y + tall.height, container.height - inset + 0.001)
    }

    func testCardStaysInsideContainerAndClearOfAnchor() {
        let anchors = [CGRect(x: 0, y: 0, width: 50, height: 30), CGRect(x: 1270, y: 810, width: 50, height: 30),
                       CGRect(x: 650, y: 420, width: 20, height: 20), CGRect(x: 0, y: 810, width: 1320, height: 30)]
        for anchor in anchors {
            let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
            let rect = cardRect(p)
            XCTAssertGreaterThanOrEqual(rect.minX, inset - 0.001, "\(anchor)")
            XCTAssertGreaterThanOrEqual(rect.minY, inset - 0.001, "\(anchor)")
            XCTAssertLessThanOrEqual(rect.maxX, container.width - inset + 0.001, "\(anchor)")
            XCTAssertLessThanOrEqual(rect.maxY, container.height - inset + 0.001, "\(anchor)")
            XCTAssertFalse(rect.intersects(anchor), "card must not overlap \(anchor)")
        }
    }

    // MARK: no anchor, tiny and huge

    /// An open panel (its control included) is one thing to stand beside: the card goes to its right, or to its left where
    /// there is no room, and only then below it.
    func testBesideAnOpenPanelTheCardGoesToASide() {
        let wide = CGSize(width: 1440, height: 900)
        let card = CGSize(width: 340, height: 250)
        // A deck's touch pad, partly outside the window's left edge.
        let pad = CGRect(x: -98, y: 222, width: 470, height: 423)
        let right = TutorialLayout.place(container: wide, anchor: pad, card: card, sidesFirst: true)
        XCTAssertEqual(right.side, .right)
        XCTAssertEqual(right.origin.x, pad.maxX + TutorialLayout.gap)
        XCTAssertFalse(CGRect(origin: right.origin, size: card).intersects(pad))
        // The same panel at the right edge.
        let atTheRight = CGRect(x: 1000, y: 222, width: 430, height: 423)
        XCTAssertEqual(TutorialLayout.place(container: wide, anchor: atTheRight, card: card, sidesFirst: true).side, .left)
        // Too wide for either side: below, as always.
        let across = CGRect(x: 200, y: 40, width: 1040, height: 200)
        XCTAssertEqual(TutorialLayout.place(container: wide, anchor: across, card: card, sidesFirst: true).side, .below)
        // Without a panel nothing changes: a control at the top has its card below it.
        XCTAssertEqual(TutorialLayout.place(container: wide, anchor: CGRect(x: 240, y: 40, width: 110, height: 30), card: card).side, .below)
    }

    func testNoAnchorCentres() {
        let p = TutorialLayout.place(container: container, anchor: nil, card: card)
        XCTAssertEqual(p.side, .centered)
        XCTAssertEqual(p.origin.x, (container.width - card.width) / 2, accuracy: 0.001)
        XCTAssertEqual(p.origin.y, (container.height - card.height) / 2, accuracy: 0.001)
    }

    func testEmptyAnchorCountsAsNoAnchor() {
        let p = TutorialLayout.place(container: container, anchor: .zero, card: card)
        XCTAssertEqual(p.side, .centered)
    }

    func testTinyContainerCentresTheCardInsteadOfCrashing() {
        let tiny = CGSize(width: 200, height: 150)
        let p = TutorialLayout.place(container: tiny, anchor: CGRect(x: 80, y: 60, width: 40, height: 30), card: card)
        XCTAssertTrue(p.origin.x.isFinite && p.origin.y.isFinite)
        XCTAssertEqual(p.origin.x, (tiny.width - card.width) / 2, accuracy: 0.001)
        XCTAssertEqual(p.origin.y, (tiny.height - card.height) / 2, accuracy: 0.001)
    }

    func testHugeAnchorFallsBackInsideTheContainer() {
        // The anchor covers almost everything; nothing fits, so the card is clamped in, not lost.
        let anchor = CGRect(x: 10, y: 10, width: 1300, height: 700)
        let p = TutorialLayout.place(container: container, anchor: anchor, card: card)
        XCTAssertGreaterThanOrEqual(p.origin.x, inset - 0.001)
        XCTAssertGreaterThanOrEqual(p.origin.y, inset - 0.001)
        XCTAssertLessThanOrEqual(p.origin.y + card.height, container.height - inset + 0.001)
    }

    func testZeroContainerIsFinite() {
        let p = TutorialLayout.place(container: .zero, anchor: CGRect(x: 0, y: 0, width: 10, height: 10), card: card)
        XCTAssertTrue(p.origin.x.isFinite && p.origin.y.isFinite)
    }

    // MARK: spotlight helpers

    func testSpotlightRectPadsBySixPoints() {
        let r = TutorialLayout.spotlightRect(for: CGRect(x: 100, y: 100, width: 50, height: 20))
        XCTAssertEqual(r, CGRect(x: 94, y: 94, width: 62, height: 32))
    }

    func testVisibleAnchorRejectsMissingEmptyAndOffscreen() {
        XCTAssertNil(TutorialLayout.visibleAnchor(nil, in: container))
        XCTAssertNil(TutorialLayout.visibleAnchor(CGRect(x: 10, y: 10, width: 0, height: 20), in: container))
        XCTAssertNil(TutorialLayout.visibleAnchor(CGRect(x: 5000, y: 10, width: 50, height: 20), in: container))
        XCTAssertNotNil(TutorialLayout.visibleAnchor(CGRect(x: 10, y: 10, width: 50, height: 20), in: container))
    }

    // MARK: wording and order

    func testStepAndTourLabels() {
        XCTAssertEqual(TutorialFlow.stepLabel(stepIndex: 2, stepCount: 6), "Step 3 of 6")
        XCTAssertEqual(TutorialFlow.stepLabel(stepIndex: 99, stepCount: 6), "Step 6 of 6")
        XCTAssertEqual(TutorialFlow.stepLabel(stepIndex: -1, stepCount: 0), "Step 1 of 1")
        XCTAssertEqual(TutorialFlow.tourLabel(lessonIndex: 2, lessonCount: 8), "Tour · Lesson 3 of 8")
    }

    func testTourProgress() {
        let counts = [4, 6, 2]
        XCTAssertEqual(TutorialFlow.tourProgress(stepCounts: counts, lessonIndex: 0, stepIndex: 0), 1.0 / 12, accuracy: 1e-9)
        XCTAssertEqual(TutorialFlow.tourProgress(stepCounts: counts, lessonIndex: 1, stepIndex: 2), 7.0 / 12, accuracy: 1e-9)
        XCTAssertEqual(TutorialFlow.tourProgress(stepCounts: counts, lessonIndex: 2, stepIndex: 1), 1, accuracy: 1e-9)
        XCTAssertEqual(TutorialFlow.tourProgress(stepCounts: [], lessonIndex: 0, stepIndex: 0), 0)
        XCTAssertEqual(TutorialFlow.tourProgress(stepCounts: counts, lessonIndex: 9, stepIndex: 0), 0)
    }

    func testNextLessonID() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(TutorialFlow.nextLessonID(after: "a", in: ids), "b")
        XCTAssertNil(TutorialFlow.nextLessonID(after: "c", in: ids))
        XCTAssertNil(TutorialFlow.nextLessonID(after: "zzz", in: ids))
    }

    func testMinutesLabel() {
        XCTAssertEqual(TutorialFlow.minutesLabel(3), "3 min")
        XCTAssertEqual(TutorialFlow.minutesLabel(0), "1 min")
    }
}
