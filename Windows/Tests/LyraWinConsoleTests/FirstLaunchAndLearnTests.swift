import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
@testable import LyraWinConsole

/// The first-launch choice, the tour offer and the Learn Lyra overlay (tour step progression and spotlight geometry).
@MainActor
final class FirstLaunchAndLearnTests: XCTestCase {
    private func host(_ model: StudioViewModel) -> (Window, ConsoleOverlayHost) {
        let window = OverlayEnv.window(1440, 900)
        ConsoleOverlays.attach(to: window.rootView, model: model)
        OverlayEnv.render(window)
        let host = window.rootView.subviews.compactMap { $0 as? ConsoleOverlayHost }.first!
        return (window, host)
    }

    // MARK: First launch

    func testChoiceShowsUntilAModeIsChosenAndLiteAppliesItsDefaults() async {
        let model = OverlayEnv.makeModel()
        let (_, host) = host(model)
        await OverlayEnv.flush()
        XCTAssertTrue(model.needsInterfaceModeChoice)
        XCTAssertFalse(host.choice.isHidden)

        InterfaceModeChoiceView.choose(.lite, model: model)
        await OverlayEnv.flush()
        XCTAssertFalse(model.needsInterfaceModeChoice)
        XCTAssertEqual(model.interfaceMode, .lite)
        XCTAssertEqual(model.settings.autopilot.style, .smart, "Lite starts on style Auto (smart)")
        XCTAssertTrue(model.settings.autopilot.continueWhenQueueEnds)
        XCTAssertTrue(host.choice.isHidden)
        XCTAssertFalse(host.tourOffer.isHidden, "the tour offer follows the choice")
    }

    func testEscChoosesTheFullConsole() async {
        let model = OverlayEnv.makeModel()
        XCTAssertTrue(ConsoleOverlays.handleEscape(model: model))
        XCTAssertEqual(model.interfaceMode, .advanced)
        XCTAssertFalse(model.needsInterfaceModeChoice)
    }

    func testTourOfferIsMadeOnceAndEscDeclinesIt() async {
        let model = OverlayEnv.makeChosenModel()
        XCTAssertFalse(model.tourOffer.isVisible)
        model.tourOffer.presentIfNeeded()
        XCTAssertTrue(model.tourOffer.isVisible)
        XCTAssertTrue(ConsoleOverlays.handleEscape(model: model))
        XCTAssertFalse(model.tourOffer.isVisible)
        model.tourOffer.presentIfNeeded()
        XCTAssertFalse(model.tourOffer.isVisible, "an offer that was declined is never made again")
    }

    func testStartTourFromOfferStartsTheTour() async {
        let model = OverlayEnv.makeChosenModel()
        model.tourOffer.presentIfNeeded()
        let (_, host) = host(model)
        await OverlayEnv.flush()
        XCTAssertFalse(host.tourOffer.isHidden)
        model.startTourFromOffer()
        await OverlayEnv.flush()
        guard case .running(_, _, _, _, let tour) = model.tutorial.state else { return XCTFail("the tour should be running") }
        XCTAssertTrue(tour)
        XCTAssertTrue(host.tourOffer.isHidden)
        XCTAssertTrue(host.learn.isShowingCard)
        model.tutorial.exit()
    }

    // MARK: Tour steps

    private func lessonWithAnchoredStep(_ model: StudioViewModel) -> (TutorialLesson, Int, TutorialAnchor)? {
        for lesson in model.tutorial.lessons(for: .advanced) {
            for (i, step) in lesson.steps.enumerated() {
                if let anchor = step.anchor, lesson.steps.count > i + 1 { return (lesson, i, anchor) }
            }
        }
        return nil
    }

    func testStepProgressionThroughTheCard() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, host) = host(model)
        guard let lesson = model.tutorial.lessons(for: .advanced).first(where: { $0.steps.count > 1 }) else { return XCTFail("no lesson") }
        model.tutorial.console = .advanced
        model.tutorial.start(lessonID: lesson.id)
        await OverlayEnv.flush()
        XCTAssertTrue(host.learn.isShowingCard)
        XCTAssertEqual(host.learn.card.titleText, lesson.steps[0].title)
        XCTAssertEqual(host.learn.card.buttonTitles.first, "Back")
        XCTAssertEqual(host.learn.card.buttonTitles.last, "Next")

        model.tutorial.next()
        await OverlayEnv.flush()
        guard case .running(_, let index, _, _, _) = model.tutorial.state else { return XCTFail("still running") }
        XCTAssertEqual(index, 1)
        XCTAssertEqual(host.learn.card.titleText, lesson.steps[1].title)

        model.tutorial.back()
        await OverlayEnv.flush()
        XCTAssertEqual(host.learn.card.titleText, lesson.steps[0].title)

        // Walk to the end: the last step offers Finish, then the finished card follows.
        for _ in 1..<lesson.steps.count { model.tutorial.next() }
        await OverlayEnv.flush()
        XCTAssertEqual(host.learn.card.buttonTitles.last, "Finish")
        model.tutorial.next()
        await OverlayEnv.flush()
        guard case .finished(let id) = model.tutorial.state else { return XCTFail("the lesson should be complete") }
        XCTAssertEqual(id, lesson.id)
        XCTAssertTrue(host.learn.card.buttonTitles.contains("Done"))
        XCTAssertTrue(model.tutorial.completedLessons.contains(lesson.id))
        model.tutorial.exit()
        await OverlayEnv.flush()
        XCTAssertFalse(host.learn.isShowingCard)
    }

    func testEscStopsAndExitsLearnLyra() async {
        let model = OverlayEnv.makeChosenModel()
        TutorialEntry.openPicker(model)
        XCTAssertEqual(model.tutorial.state, .picker)
        XCTAssertTrue(ConsoleOverlays.handleEscape(model: model))
        XCTAssertEqual(model.tutorial.state, .idle)
        XCTAssertFalse(ConsoleOverlays.handleEscape(model: model), "nothing left to close")
    }

    func testPickerListsTheLessonsForTheConsoleOnScreen() async {
        let model = OverlayEnv.makeChosenModel(mode: .advanced)
        let (_, host) = host(model)
        TutorialEntry.openPicker(model)
        await OverlayEnv.flush()
        XCTAssertFalse(host.learn.picker.isHidden)
        let expected = model.tutorial.lessons(for: .advanced).count
            + model.tutorial.lessons(for: .lite).filter { $0.console != .both }.count
        XCTAssertEqual(host.learn.picker.lessonRowCount, expected)
        model.tutorial.exit()
        await OverlayEnv.flush()
        XCTAssertTrue(host.learn.picker.isHidden)
    }

    // MARK: Spotlight geometry

    func testCutoutIsTheAnchorInflatedBySix() async {
        let cutout = LearnGeometry.cutout(anchor: Rect(100, 200, 80, 40), container: Size(1440, 900))
        XCTAssertEqual(cutout, Rect(94, 194, 92, 52))
    }

    func testNoCutoutWhenTheAnchorIsOffScreenOrEmpty() async {
        XCTAssertNil(LearnGeometry.cutout(anchor: nil, container: Size(1440, 900)))
        XCTAssertNil(LearnGeometry.cutout(anchor: Rect(2000, 10, 50, 20), container: Size(1440, 900)))
        XCTAssertNil(LearnGeometry.cutout(anchor: Rect(10, 10, 0, 0), container: Size(1440, 900)))
    }

    func testCardPlacementPrefersBelowThenAboveThenSides() async {
        let card = Size(340, 220)
        let container = Size(1440, 900)
        let below = LearnGeometry.placement(container: container, cutout: Rect(300, 100, 100, 40), card: card)
        XCTAssertEqual(below.side, .below)
        XCTAssertEqual(below.origin.y, 140 + 14, "14 dp under the cut-out")
        let above = LearnGeometry.placement(container: container, cutout: Rect(300, 800, 100, 40), card: card)
        XCTAssertEqual(above.side, .above)
        XCTAssertEqual(above.origin.y, 800 - 14 - 220)
        let centred = LearnGeometry.placement(container: container, cutout: nil, card: card)
        XCTAssertEqual(centred.side, .centered)
        XCTAssertEqual(centred.origin, Point((1440 - 340) / 2, (900 - 220) / 2))
        // Never outside the window: 12 dp edge inset.
        let corner = LearnGeometry.placement(container: container, cutout: Rect(0, 0, 40, 40), card: card)
        XCTAssertGreaterThanOrEqual(corner.origin.x, 12)
        XCTAssertGreaterThanOrEqual(corner.origin.y, 12)
    }

    func testGlideEasesBetweenTheEndpoints() async {
        let a = Rect(0, 0, 100, 40), b = Rect(200, 100, 50, 80)
        XCTAssertEqual(LearnGeometry.glide(from: a, to: b, t: 0), a)
        XCTAssertEqual(LearnGeometry.glide(from: a, to: b, t: 1), b)
        let mid = LearnGeometry.glide(from: a, to: b, t: 0.5)
        XCTAssertEqual(mid.x, 100, accuracy: 0.001)
        XCTAssertEqual(mid.width, 75, accuracy: 0.001)
        // Ease in-out: a quarter of the time covers less than a quarter of the way.
        XCTAssertLessThan(LearnGeometry.glide(from: a, to: b, t: 0.25).x, 50)
        XCTAssertEqual(LearnGeometry.glideSeconds, 0.28, accuracy: 1e-9)
    }

    func testDimPathPunchesAHoleOnlyWhenThereIsACutout() async {
        let plain = LearnGeometry.dimPath(container: Size(800, 600), cutout: nil)
        let holed = LearnGeometry.dimPath(container: Size(800, 600), cutout: Rect(100, 100, 200, 80))
        XCTAssertEqual(plain.elements.count, 5)
        XCTAssertGreaterThan(holed.elements.count, plain.elements.count, "the cut-out is a second sub-path of the same path")
    }

    func testSpotlightFollowsTheAnchorOfTheStep() async throws {
        let model = OverlayEnv.makeChosenModel()
        let (window, host) = host(model)
        let (lesson, stepIndex, anchor) = try XCTUnwrap(lessonWithAnchoredStep(model), "a lesson with an anchored step")
        let target = View(frame: Rect(300, 120, 160, 40))
        window.rootView.addSubview(target)
        ConsoleOverlays.anchors.register(anchor, view: target)
        model.tutorial.console = .advanced
        model.tutorial.start(lessonID: lesson.id)
        for _ in 0..<stepIndex { model.tutorial.next() }
        await OverlayEnv.flush()
        OverlayEnv.render(window)
        XCTAssertEqual(model.tutorial.spotlight, anchor)
        XCTAssertEqual(host.learn.currentCutout(), Rect(294, 114, 172, 52))
        XCTAssertEqual(host.learn.spotlight.target, Rect(294, 114, 172, 52))
        // The ring is the cut-out; the card sits next to it, below (there is room).
        XCTAssertGreaterThan(host.learn.card.frame.y, 114 + 52)

        // The anchor leaves the screen (control hidden): no cut-out, the card centres.
        target.isHidden = true
        OverlayEnv.render(window)
        XCTAssertNil(host.learn.currentCutout())
        XCTAssertNil(host.learn.spotlight.target)
        XCTAssertEqual(host.learn.card.frame.x, (1440 - 340) / 2, accuracy: 0.5)
        model.tutorial.exit()
    }

    func testTheOverlayNeverTakesClicksOutsideTheCard() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, host) = host(model)
        guard let lesson = model.tutorial.lessons(for: .advanced).first else { return XCTFail("no lesson") }
        model.tutorial.console = .advanced
        model.tutorial.start(lessonID: lesson.id)
        await OverlayEnv.flush()
        OverlayEnv.render(window)
        XCTAssertTrue(window.rootView.hitTest(Point(5, 5)) === window.rootView, "the dim layer is transparent to the mouse: only the window itself is hit")
        let inCard = Point(host.learn.card.frame.midX, host.learn.card.frame.y + 8)
        XCTAssertNotNil(window.rootView.hitTest(inCard))
        model.tutorial.exit()
    }

    func testAnchorsRegistryResolvesFramesInRootCoordinates() async {
        let window = OverlayEnv.window(400, 300)
        let panel = View(frame: Rect(50, 40, 200, 100))
        let child = View(frame: Rect(10, 20, 30, 30))
        window.rootView.addSubview(panel)
        panel.addSubview(child)
        let registry = TutorialAnchorRegistry()
        registry.register(.crossfader, view: child)
        XCTAssertEqual(registry.frame(of: .crossfader, in: window.rootView), Rect(60, 60, 30, 30))
        XCTAssertNil(registry.frame(of: .mixNow, in: window.rootView))
        panel.isHidden = true
        XCTAssertNil(registry.frame(of: .crossfader, in: window.rootView))
    }
}
