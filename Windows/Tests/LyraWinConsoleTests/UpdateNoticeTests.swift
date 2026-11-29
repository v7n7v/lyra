import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The quiet "a newer version is out" note in the header, and its Settings switch. The fetch is a fixture: no network.
final class UpdateNoticeTests: XCTestCase {
    private static let latest = Data("""
    {"tag_name": "v1.2.0", "html_url": "https://github.com/v7n7v/lyra/releases/tag/v1.2.0", "draft": false, "prerelease": false,
     "assets": [{"name": "Lyra-1.2.0-windows-x64.zip"}]}
    """.utf8)

    @MainActor private func make(width: Double = 1440) -> (StudioViewModel, ConsoleRootView, Window, UpdateChecker) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-update-notice-" + UUID().uuidString)
        let model = StudioViewModel(environment: .isolated(directory: dir))
        model.updateSettings { $0.interfaceModeChosen = true; $0.interfaceMode = .advanced }
        let checker = UpdateChecker(currentVersion: AppVersion("1.1.0"), defaults: model.defaults, isPackaged: { false },
                                    fetch: { UpdateNoticeTests.latest })
        model.installUpdateChecker(checker)
        let window = Window(headlessGraphics: ConsoleTestEnv.graphics, size: Size(width, 900))
        let console = ConsoleRootView(model: model)
        window.rootView.addSubview(console)
        console.frame = window.rootView.bounds
        console.attach(to: window)
        window.rootView.layoutIfNeeded()
        return (model, console, window, checker)
    }

    @MainActor func testHeaderLayoutLeavesRoomForTheNoteAndChangesNothingWithoutOne() {
        for w in [1320.0, 1440, 1920] {
            let plain = HeaderView.frames(width: w - 28, showsRecord: true, isRecording: false)
            XCTAssertEqual(plain.notice, .zero)
            XCTAssertEqual(plain, HeaderView.frames(width: w - 28, showsRecord: true, isRecording: false, noticeWidth: 0))
            let f = HeaderView.frames(width: w - 28, showsRecord: true, isRecording: false, noticeWidth: 360)
            XCTAssertEqual(f.notice.width, 360)
            XCTAssertEqual(f.notice.x - f.strip.maxX, 12, accuracy: 0.001)
            XCTAssertEqual(f.master.x - f.notice.maxX, 12, accuracy: 0.001)
            XCTAssertLessThanOrEqual(f.more.maxX, w - 28 - 14 + 0.001)
            XCTAssertGreaterThanOrEqual(f.aiDJ.width, 240)
        }
    }

    @MainActor func testNoteTextShortensAsTheHeaderNarrows() {
        let update = AvailableUpdate(version: "1.2.0", pageURL: URL(string: "https://github.com/v7n7v/lyra/releases/tag/v1.2.0")!)
        XCTAssertNil(HeaderView.noticeLayout(for: nil, headerWidth: 1440))
        XCTAssertEqual(HeaderView.noticeLayout(for: update, headerWidth: 1440)?.text, "Lyra 1.2.0 is available \u{2014} download it from GitHub Releases")
        XCTAssertEqual(HeaderView.noticeLayout(for: update, headerWidth: 1100)?.text, "Lyra 1.2.0 is available")
        XCTAssertEqual(HeaderView.noticeLayout(for: update, headerWidth: 900)?.text, "Update 1.2.0")
    }

    @MainActor func testHeaderShowsTheNoteAndClickingOpensTheReleasePage() async {
        let (model, console, window, checker) = make()
        let header = console.header
        XCTAssertTrue(header.updateNotice.isHidden, "nothing to say yet")
        var opened: [URL] = []
        checker.openPage = { opened.append($0) }

        let ran = await checker.checkIfDue()
        XCTAssertTrue(ran)
        console.syncNow()
        window.rootView.layoutIfNeeded()
        XCTAssertFalse(header.updateNotice.isHidden)
        XCTAssertEqual(header.updateNotice.text, "Lyra 1.2.0 is available \u{2014} download it from GitHub Releases")
        XCTAssertGreaterThan(header.updateNotice.frame.width, 300)
        XCTAssertLessThanOrEqual(header.updateNotice.frame.maxX, header.master.frame.x)
        OverlayEnv.shot(window, "header-update-note")

        let p = header.updateNotice.convertToWindow(Point(header.updateNotice.bounds.midX, header.updateNotice.bounds.midY))
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/v7n7v/lyra/releases/tag/v1.2.0"])

        // Switching the check off takes the note away.
        model.setUpdateChecksEnabled(false)
        console.syncNow()
        window.rootView.layoutIfNeeded()
        XCTAssertTrue(header.updateNotice.isHidden)
    }

    @MainActor func testSettingsSwitchReachesTheModel() async {
        let (model, _, _, _) = make()
        let window = OverlayEnv.window(900, 700)
        ConsoleOverlays.attach(to: window.rootView, model: model)
        OverlayEnv.render(window)
        let host = window.rootView.subviews.compactMap { $0 as? ConsoleOverlayHost }.first!
        let tab = host.settings.tab(0) as! GeneralSettingsTab
        XCTAssertTrue(tab.updateRow.isOn, "on by default")
        tab.updateRow.toggle.onChange?(false)
        XCTAssertFalse(model.updateChecksEnabled)
        XCTAssertEqual(model.defaults.object(forKey: UpdateChecker.enabledKey) as? Bool, false)
        tab.refresh()
        XCTAssertFalse(tab.updateRow.isOn)
    }
}
