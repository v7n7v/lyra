import XCTest
import LyraCore

/// Pure geometry behind the hardware feel (plan C5): keycap wall and poses, slot tick scales, fader cap
/// construction and travel, knob LED rings.
final class HardwareFeelGeometryTests: XCTestCase {

    // MARK: Keycap

    private func key(width: Double = 96, height: Double = 40, radius: Double = 11) -> KeycapGeometry {
        KeycapGeometry(width: width, height: height, cornerRadius: radius, wallHeight: 6, latchedDrop: 4)
    }

    func testRestWallIsSixPointOnTallKeys() {
        let g = key(height: 40)
        XCTAssertEqual(g.wall, 6, accuracy: 0.0001)
        XCTAssertEqual(g.faceHeight, 34, accuracy: 0.0001)
        XCTAssertEqual(g.drop(isLatched: false, isPressed: false), 0)
        XCTAssertEqual(g.visibleWall(drop: 0), 6, accuracy: 0.0001)
    }

    func testWallNeverTakesMoreThanAFifthOfASmallKey() {
        let g = key(height: 20)
        XCTAssertEqual(g.wall, 4, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(g.faceHeight, 16)
        let tiny = key(height: 0)
        XCTAssertEqual(tiny.wall, 0)
        XCTAssertEqual(tiny.faceHeight, 0)
    }

    func testLatchedFaceSitsFourPointsLowerOnAFullWall() {
        let g = key(height: 40)
        XCTAssertEqual(g.drop(isLatched: true, isPressed: false), 4, accuracy: 0.0001)
        XCTAssertEqual(g.visibleWall(drop: 4), 2, accuracy: 0.0001)
    }

    func testLatchedDropKeepsItsShareOnAShrunkWall() {
        let g = key(height: 20)   // wall 4 of the nominal 6
        XCTAssertEqual(g.drop(isLatched: true, isPressed: false), 4 * (4.0 / 6.0), accuracy: 0.0001)
    }

    func testPressedIsFullySunkEvenWhenLatched() {
        let g = key(height: 40)
        XCTAssertEqual(g.drop(isLatched: false, isPressed: true), 6, accuracy: 0.0001)
        XCTAssertEqual(g.drop(isLatched: true, isPressed: true), 6, accuracy: 0.0001)
        XCTAssertEqual(g.visibleWall(drop: 6), 0, accuracy: 0.0001)
    }

    func testPosesNeverMoveTheFaceOutsideTheFrame() {
        for height in stride(from: 8.0, through: 120.0, by: 4.0) {
            let g = key(height: height)
            for (latched, pressed) in [(false, false), (true, false), (false, true), (true, true)] {
                let drop = g.drop(isLatched: latched, isPressed: pressed)
                XCTAssertLessThanOrEqual(drop + g.faceHeight, g.height + 0.0001, "face leaves the frame at \(height)")
                XCTAssertGreaterThanOrEqual(drop, 0)
            }
        }
    }

    func testLegendFollowsTheFace() {
        let g = key(height: 40)
        // At rest the face centre is above the frame centre by half the wall.
        XCTAssertEqual(g.contentShift(drop: 0), -3, accuracy: 0.0001)
        // Latched: 4 pt lower than at rest. Pressed: 6 pt lower.
        XCTAssertEqual(g.contentShift(drop: 4) - g.contentShift(drop: 0), 4, accuracy: 0.0001)
        XCTAssertEqual(g.contentShift(drop: 6) - g.contentShift(drop: 0), 6, accuracy: 0.0001)
    }

    func testFaceCornerRadiusFitsTheFace() {
        let pill = key(width: 32, height: 32, radius: 16)
        XCTAssertLessThanOrEqual(pill.faceCornerRadius, pill.faceHeight / 2 + 0.0001)
        let wide = key(width: 200, height: 60, radius: 11)
        XCTAssertEqual(wide.faceCornerRadius, 11, accuracy: 0.0001)
    }

    func testLEDSitsInsideTheFaceAtEveryPose() {
        let g = key(height: 40)
        for drop in [0.0, 4.0, 6.0] {
            let y = g.ledCenterY(drop: drop, ledHeight: 3)
            XCTAssertGreaterThan(y, drop)
            XCTAssertLessThan(y + 1.5, drop + g.faceHeight)
        }
    }

    // MARK: Slot ticks

    func testElevenTicksEveryFifthAreMajor() {
        let ticks = SlotTickLayout.ticks(count: 11, majorEvery: 5, extent: 200, endInset: 10)
        XCTAssertEqual(ticks.count, 11)
        XCTAssertEqual(ticks.map(\.isMajor), [true, false, false, false, false, true, false, false, false, false, true])
        XCTAssertEqual(ticks.first?.position ?? -1, 10, accuracy: 0.0001)
        XCTAssertEqual(ticks.last?.position ?? -1, 190, accuracy: 0.0001)
        XCTAssertEqual(ticks[5].position, 100, accuracy: 0.0001)
    }

    func testTicksAreEvenlySpacedAndMajorsAreLonger() {
        let ticks = SlotTickLayout.ticks(count: 11, majorEvery: 5, extent: 200, endInset: 10)
        let gaps = zip(ticks.dropFirst(), ticks).map { $0.position - $1.position }
        for gap in gaps { XCTAssertEqual(gap, 18, accuracy: 0.0001) }
        XCTAssertTrue(ticks.allSatisfy { $0.length == ($0.isMajor ? SlotTickLayout.majorLength : SlotTickLayout.minorLength) })
        XCTAssertGreaterThan(SlotTickLayout.majorLength, SlotTickLayout.minorLength)
    }

    func testFirstAndLastTicksAreAlwaysMajor() {
        let ticks = SlotTickLayout.ticks(count: 9, majorEvery: 5, extent: 100, endInset: 5)
        XCTAssertTrue(ticks.first!.isMajor)
        XCTAssertTrue(ticks.last!.isMajor)
        XCTAssertFalse(ticks[1].isMajor)
    }

    func testTickEdgeCases() {
        XCTAssertTrue(SlotTickLayout.ticks(count: 0, majorEvery: 5, extent: 100, endInset: 5).isEmpty)
        XCTAssertTrue(SlotTickLayout.ticks(count: 5, majorEvery: 5, extent: 0, endInset: 5).isEmpty)
        let one = SlotTickLayout.ticks(count: 1, majorEvery: 5, extent: 100, endInset: 5)
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0].position, 50, accuracy: 0.0001)
        // majorEvery 0 must not divide by zero; every tick is then major.
        XCTAssertTrue(SlotTickLayout.ticks(count: 4, majorEvery: 0, extent: 100, endInset: 5).allSatisfy(\.isMajor))
        // An end inset larger than the track collapses the scale to its centre instead of inverting it.
        let squeezed = SlotTickLayout.ticks(count: 3, majorEvery: 1, extent: 10, endInset: 40)
        XCTAssertEqual(squeezed.map(\.position), [5, 5, 5])
    }

    // MARK: Fader travel

    func testCapStopsAtBothEndsOfTheTrack() {
        XCTAssertEqual(FaderTravel.capOrigin(norm: 0, trackLength: 120, capLength: 20), 0, accuracy: 0.0001)
        XCTAssertEqual(FaderTravel.capOrigin(norm: 1, trackLength: 120, capLength: 20), 100, accuracy: 0.0001)
        XCTAssertEqual(FaderTravel.capOrigin(norm: 2, trackLength: 120, capLength: 20), 100, accuracy: 0.0001)
        XCTAssertEqual(FaderTravel.capOrigin(norm: -1, trackLength: 120, capLength: 20), 0, accuracy: 0.0001)
    }

    func testPointerAndCapRoundTrip() {
        for n in stride(from: 0.0, through: 1.0, by: 0.125) {
            let origin = FaderTravel.capOrigin(norm: n, trackLength: 180, capLength: 28)
            let pointer = origin + 28 / 2
            XCTAssertEqual(FaderTravel.norm(forPointer: pointer, trackLength: 180, capLength: 28), n, accuracy: 0.0001)
        }
        XCTAssertEqual(FaderTravel.norm(forPointer: -50, trackLength: 180, capLength: 28), 0)
        XCTAssertEqual(FaderTravel.norm(forPointer: 500, trackLength: 180, capLength: 28), 1)
    }

    func testTinyTrackDoesNotDivideByZero() {
        XCTAssertEqual(FaderTravel.travel(trackLength: 10, capLength: 20), 1)
        XCTAssertEqual(FaderTravel.norm(forPointer: 5, trackLength: 10, capLength: 20), 0)
    }

    // MARK: Fader cap

    func testThreeContactShadowsGrowDarkerAndTighter() {
        let shadows = FaderCapGeometry.contactShadows
        XCTAssertEqual(shadows.map(\.opacity), [0.15, 0.50, 0.80])
        XCTAssertEqual(shadows.map(\.opacity), shadows.map(\.opacity).sorted())
        XCTAssertEqual(shadows.map(\.spread), shadows.map(\.spread).sorted(by: >))
        XCTAssertEqual(shadows.map(\.drop), shadows.map(\.drop).sorted(by: >))
    }

    func testCapFaceIsInsideTheChamferRing() {
        let cap = FaderCapGeometry(width: 34, height: 20, isHorizontalTravel: false)
        XCTAssertEqual(cap.faceInset, 1.5, accuracy: 0.0001)
        XCTAssertLessThan(cap.cornerRadius, 10)
        let thin = FaderCapGeometry(width: 4, height: 4, isHorizontalTravel: true)
        XCTAssertLessThan(thin.faceInset * 2, 4)
    }

    func testGripLinesStayOnTheFaceAndMirrorAroundTheIndicator() {
        let cap = FaderCapGeometry(width: 34, height: 20, isHorizontalTravel: false)
        let offsets = cap.gripOffsets(perSide: 3)
        XCTAssertFalse(offsets.isEmpty)
        XCTAssertEqual(offsets, offsets.sorted())
        XCTAssertEqual(offsets, offsets.map { -$0 }.sorted())
        XCTAssertTrue(offsets.allSatisfy { abs($0) <= cap.height / 2 - cap.faceInset })
        XCTAssertTrue(offsets.allSatisfy { abs($0) >= 4 })
        let small = FaderCapGeometry(width: 14, height: 16, isHorizontalTravel: true)
        XCTAssertTrue(small.gripOffsets(perSide: 5).allSatisfy { abs($0) <= small.width / 2 - small.faceInset })
        XCTAssertTrue(FaderCapGeometry(width: 34, height: 20, isHorizontalTravel: false).gripOffsets(perSide: 0).isEmpty)
    }

    func testIndicatorAndGripFitAcrossTheCap() {
        let vertical = FaderCapGeometry(width: 34, height: 20, isHorizontalTravel: false)
        XCTAssertEqual(vertical.indicatorLength, 34 - 2 * (1.5 + 2), accuracy: 0.0001)
        XCTAssertLessThan(vertical.gripLength, vertical.indicatorLength)
        let horizontal = FaderCapGeometry(width: 28, height: 36, isHorizontalTravel: true)
        XCTAssertEqual(horizontal.indicatorLength, 36 - 2 * (1.5 + 2), accuracy: 0.0001)
        XCTAssertEqual(FaderCapGeometry(width: 4, height: 4, isHorizontalTravel: true).gripLength, 0)
    }

    // MARK: Knob ring

    func testUnipolarRingLightsFromTheStart() {
        let half = KnobRingGeometry.litRange(normalized: 0.5, isBipolar: false)
        XCTAssertEqual(half.start, 0)
        XCTAssertEqual(half.end, 0.5, accuracy: 0.0001)
        let empty = KnobRingGeometry.litRange(normalized: 0, isBipolar: false)
        XCTAssertEqual(empty.end, KnobRingGeometry.minimumLitFraction, accuracy: 0.0001)
        let full = KnobRingGeometry.litRange(normalized: 3, isBipolar: false)
        XCTAssertEqual(full.end, 1, accuracy: 0.0001)
    }

    func testBipolarRingLightsFromTheCentreDetent() {
        let up = KnobRingGeometry.litRange(normalized: 0.8, isBipolar: true)
        XCTAssertEqual(up.start, 0.5, accuracy: 0.0001)
        XCTAssertEqual(up.end, 0.8, accuracy: 0.0001)
        let down = KnobRingGeometry.litRange(normalized: 0.2, isBipolar: true)
        XCTAssertEqual(down.start, 0.2, accuracy: 0.0001)
        XCTAssertEqual(down.end, 0.5, accuracy: 0.0001)
        let centre = KnobRingGeometry.litRange(normalized: 0.5, isBipolar: true)
        XCTAssertLessThan(centre.start, centre.end, "the centre keeps a visible sliver")
        for n in stride(from: 0.0, through: 1.0, by: 0.05) {
            let r = KnobRingGeometry.litRange(normalized: n, isBipolar: true)
            XCTAssertLessThanOrEqual(r.start, r.end)
            XCTAssertGreaterThanOrEqual(r.start, 0)
            XCTAssertLessThanOrEqual(r.end, 1)
        }
    }

    func testPointerSweepsTwoHundredSeventyDegrees() {
        XCTAssertEqual(KnobRingGeometry.pointerDegrees(normalized: 0), -135, accuracy: 0.0001)
        XCTAssertEqual(KnobRingGeometry.pointerDegrees(normalized: 0.5), 0, accuracy: 0.0001)
        XCTAssertEqual(KnobRingGeometry.pointerDegrees(normalized: 1), 135, accuracy: 0.0001)
        XCTAssertEqual(KnobRingGeometry.pointerDegrees(normalized: 9), 135, accuracy: 0.0001)
    }

    func testRingTicksSpanTheArcWithMajorsAtEndsAndCentre() {
        let ticks = KnobRingGeometry.tickAngles()
        XCTAssertEqual(ticks.count, 11)
        XCTAssertEqual(ticks.first!.degrees, 135, accuracy: 0.0001)
        XCTAssertEqual(ticks.last!.degrees, 405, accuracy: 0.0001)
        XCTAssertEqual(ticks.filter(\.isMajor).count, 3)
        XCTAssertTrue(ticks[5].isMajor)
        XCTAssertTrue(KnobRingGeometry.tickAngles(count: 1).isEmpty)
    }
}
