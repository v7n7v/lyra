import XCTest
import LyraCore

final class LibraryCrateLayoutTests: XCTestCase {
    private let all: [StreamingService] = [.youtubeMusic, .appleMusic, .spotify]

    private func slot(_ s: StreamingService, _ p: CratePage) -> CratePaneSlot { CratePaneSlot(service: s, page: p) }

    // MARK: Defaults

    func testDefaultLayoutPerTabIsToday() {
        for tab in StreamingService.allCases {
            let layout = CrateLayout.defaultLayout(for: tab)
            XCTAssertEqual(layout.mode, .split)
            XCTAssertEqual(layout.left, slot(tab, .browse))
            XCTAssertEqual(layout.right, slot(tab, .search))
            XCTAssertEqual(layout.visibleServices, [tab])
        }
        let layouts = LibraryCrateLayouts()
        XCTAssertEqual(layouts.layout(for: .spotify, enabled: all), CrateLayout.defaultLayout(for: .spotify))
    }

    func testVisibleSidesPerMode() {
        let base = CrateLayout.defaultLayout(for: .youtubeMusic)
        XCTAssertEqual(base.visibleSides, [.left, .right])
        XCTAssertEqual(base.settingMode(.leftOnly).visibleSlots, [slot(.youtubeMusic, .browse)])
        XCTAssertEqual(base.settingMode(.rightOnly).visibleSlots, [slot(.youtubeMusic, .search)])
    }

    // MARK: Any service in any slot

    func testAnyEnabledServiceFitsAnySlotIncludingYouTube() {
        for tab in all {
            for side in CrateSide.allCases {
                for service in all {
                    let layout = CrateLayout.defaultLayout(for: tab)
                        .settingService(service, on: side, enabled: all)
                    XCTAssertEqual(layout.slot(side).service, service, "tab \(tab) side \(side)")
                    XCTAssertNotEqual(layout.left, layout.right)
                }
            }
        }
        // A Spotify tab can show YouTube Music on the left and Apple Music on the right.
        let mixed = CrateLayout.defaultLayout(for: .spotify)
            .settingService(.youtubeMusic, on: .left, enabled: all)
            .settingService(.appleMusic, on: .right, enabled: all)
        XCTAssertEqual(mixed.left, slot(.youtubeMusic, .browse))
        XCTAssertEqual(mixed.right, slot(.appleMusic, .search))
        XCTAssertEqual(mixed.visibleServices, [.youtubeMusic, .appleMusic])
    }

    func testDisabledServiceCannotBeChosen() {
        let layout = CrateLayout.defaultLayout(for: .youtubeMusic)
        let result = layout.settingService(.spotify, on: .left, enabled: [.youtubeMusic])
        XCTAssertEqual(result, layout)
    }

    // MARK: Same service twice

    func testSameServiceBrowseAndSearchOnBothPanes() {
        let layout = CrateLayout.defaultLayout(for: .appleMusic)
            .settingService(.spotify, on: .left, enabled: all)
            .settingService(.spotify, on: .right, enabled: all)
        XCTAssertEqual(layout.left, slot(.spotify, .browse))
        XCTAssertEqual(layout.right, slot(.spotify, .search))
        XCTAssertEqual(layout.visibleServices, [.spotify])
    }

    // MARK: (service, page) uniqueness

    func testChoosingThePageTheOtherPaneShowsSwapsThePages() {
        let layout = CrateLayout.defaultLayout(for: .youtubeMusic)
        let swapped = layout.settingPage(.search, on: .left, enabled: all)
        XCTAssertEqual(swapped.left, slot(.youtubeMusic, .search))
        XCTAssertEqual(swapped.right, slot(.youtubeMusic, .browse))
        let swappedBack = swapped.settingPage(.search, on: .right, enabled: all)
        XCTAssertEqual(swappedBack.left, slot(.youtubeMusic, .browse))
        XCTAssertEqual(swappedBack.right, slot(.youtubeMusic, .search))
    }

    func testChoosingTheServiceTheOtherPaneShowsOnThatPageSwapsTheSlots() {
        // left YT browse, right Spotify browse; set left -> Spotify: collision with (Spotify, browse).
        let layout = CrateLayout(mode: .split, left: slot(.youtubeMusic, .browse), right: slot(.spotify, .browse))
        let result = layout.settingService(.spotify, on: .left, enabled: all)
        XCTAssertEqual(result.left, slot(.spotify, .browse))
        XCTAssertEqual(result.right, slot(.youtubeMusic, .browse))
    }

    func testAnyEditSequenceKeepsSlotsUnique() {
        var layout = CrateLayout.defaultLayout(for: .appleMusic)
        var state: UInt64 = 0x1234_5678
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        for _ in 0..<500 {
            let side = CrateSide.allCases[next(2)]
            switch next(3) {
            case 0: layout = layout.settingService(all[next(3)], on: side, enabled: all)
            case 1: layout = layout.settingPage(CratePage.allCases[next(2)], on: side, enabled: all)
            default: layout = layout.setting(slot(all[next(3)], CratePage.allCases[next(2)]), on: side, enabled: all)
            }
            XCTAssertNotEqual(layout.left, layout.right)
        }
    }

    // MARK: Fallback when a service is removed

    func testRemovedServiceFallsBackToTheTabDefaultSlot() {
        let layout = CrateLayout(mode: .split, left: slot(.spotify, .browse), right: slot(.appleMusic, .search))
        let result = layout.normalized(tab: .appleMusic, enabled: [.youtubeMusic, .appleMusic])
        XCTAssertEqual(result.left, slot(.appleMusic, .browse))   // Spotify gone -> tab default (left browse)
        XCTAssertEqual(result.right, slot(.appleMusic, .search))  // still enabled
    }

    func testFallbackCollisionIsResolvedToDistinctSlots() {
        // Left falls back to (Apple, browse) while the right already shows (Apple, browse).
        let layout = CrateLayout(mode: .split, left: slot(.spotify, .search), right: slot(.appleMusic, .browse))
        let result = layout.normalized(tab: .appleMusic, enabled: [.youtubeMusic, .appleMusic])
        XCTAssertNotEqual(result.left, result.right)
        XCTAssertEqual(result.left, slot(.appleMusic, .browse))
        XCTAssertEqual(result.right.service, .appleMusic)
    }

    func testTabServiceItselfRemovedFallsBackToYouTube() {
        let layout = CrateLayout.defaultLayout(for: .spotify)
        let result = layout.normalized(tab: .spotify, enabled: [.youtubeMusic])
        XCTAssertEqual(result.left, slot(.youtubeMusic, .browse))
        XCTAssertEqual(result.right, slot(.youtubeMusic, .search))
    }

    func testStoredLayoutIsNormalizedOnRead() {
        let layouts = LibraryCrateLayouts().with(
            CrateLayout(mode: .split, left: slot(.spotify, .browse), right: slot(.spotify, .search)), for: .youtubeMusic)
        let result = layouts.layout(for: .youtubeMusic, enabled: [.youtubeMusic])
        XCTAssertEqual(result.left, slot(.youtubeMusic, .browse))
        XCTAssertEqual(result.right, slot(.youtubeMusic, .search))
    }

    // MARK: Reveal (sign-in must load into a visible web view)

    func testRevealKeepsVisibleSlotAndOtherwiseSwitchesPaneOnThatService() {
        let layout = CrateLayout.defaultLayout(for: .spotify)
        XCTAssertEqual(layout.revealing(slot(.spotify, .search), enabled: all), layout)

        let single = layout.settingMode(.leftOnly)
        let revealed = single.revealing(slot(.spotify, .search), enabled: all)
        XCTAssertEqual(revealed.left, slot(.spotify, .search))
        XCTAssertEqual(revealed.right, slot(.spotify, .browse))

        let other = single.revealing(slot(.appleMusic, .browse), enabled: all)
        XCTAssertEqual(other.left, slot(.appleMusic, .browse))
        XCTAssertNotEqual(other.left, other.right)
    }

    // MARK: Labels

    func testModeLabels() {
        XCTAssertEqual(CrateLayout.defaultLayout(for: .youtubeMusic).modeLabels().left, "Library")
        XCTAssertEqual(CrateLayout.defaultLayout(for: .youtubeMusic).modeLabels().right, "Search")
        let twoBrowse = CrateLayout(mode: .split, left: slot(.youtubeMusic, .browse), right: slot(.spotify, .browse))
        XCTAssertEqual(twoBrowse.modeLabels().left, "YouTube")
        XCTAssertEqual(twoBrowse.modeLabels().right, "Spotify")
    }

    // MARK: JSON

    func testJSONRoundTrip() {
        let layouts = LibraryCrateLayouts()
            .with(CrateLayout(mode: .rightOnly, left: slot(.spotify, .browse), right: slot(.youtubeMusic, .search)), for: .appleMusic)
            .with(CrateLayout.defaultLayout(for: .spotify).settingMode(.leftOnly), for: .spotify)
        let decoded = LibraryCrateLayouts.decoded(from: layouts.encoded())
        XCTAssertEqual(decoded, layouts)
    }

    func testUserDefaultsRoundTripAndKey() throws {
        let suite = "lyra.test.crateLayouts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LibraryCrateLayouts.defaultsKey, "lyra.libraryCrateLayouts")
        let layouts = LibraryCrateLayouts().with(
            CrateLayout.defaultLayout(for: .appleMusic).settingMode(.rightOnly), for: .appleMusic)
        layouts.save(to: defaults)
        XCTAssertEqual(LibraryCrateLayouts.load(from: defaults), layouts)
    }

    func testGarbageFallsBackToDefaults() {
        XCTAssertEqual(LibraryCrateLayouts.decoded(from: nil), LibraryCrateLayouts())
        XCTAssertEqual(LibraryCrateLayouts.decoded(from: Data("not json".utf8)), LibraryCrateLayouts())
        XCTAssertEqual(LibraryCrateLayouts.decoded(from: Data("[1,2,3]".utf8)), LibraryCrateLayouts())
        XCTAssertEqual(LibraryCrateLayouts.decoded(from: Data(#"{"spotify": 7}"#.utf8)), LibraryCrateLayouts())
    }

    func testUnknownServiceFallsBackOnlyForThatEntry() {
        let json = """
        {
          "spotify": {"mode": "split", "left": {"service": "tidal", "page": "browse"}, "right": {"service": "spotify", "page": "search"}},
          "appleMusic": {"mode": "leftOnly", "left": {"service": "youtubeMusic", "page": "search"}, "right": {"service": "appleMusic", "page": "browse"}},
          "napster": {"mode": "split", "left": {"service": "spotify", "page": "browse"}, "right": {"service": "spotify", "page": "search"}}
        }
        """
        let decoded = LibraryCrateLayouts.decoded(from: Data(json.utf8))
        XCTAssertEqual(decoded.layout(for: .spotify, enabled: all), CrateLayout.defaultLayout(for: .spotify))
        XCTAssertEqual(decoded.layout(for: .appleMusic, enabled: all).left, slot(.youtubeMusic, .search))
        XCTAssertEqual(decoded.layout(for: .appleMusic, enabled: all).mode, .leftOnly)
        XCTAssertEqual(decoded.layout(for: .youtubeMusic, enabled: all), CrateLayout.defaultLayout(for: .youtubeMusic))
    }

    func testUnknownModeOrPageFallsBackToDefault() {
        let json = #"{"spotify": {"mode": "triple", "left": {"service": "spotify", "page": "browse"}, "right": {"service": "spotify", "page": "search"}}}"#
        XCTAssertEqual(LibraryCrateLayouts.decoded(from: Data(json.utf8)), LibraryCrateLayouts())
    }
}
