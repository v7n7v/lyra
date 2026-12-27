import Foundation
import XCTest
import LyraCore

// U3: the crate (Library) web views hide the services' own player bars to give laptop screens more rows.
// The rules must live only in the crate scripts, never in the deck helpers (LyraAgent) or in the AI DJ's
// hidden YouTube Music search page. LyraApp is not importable from tests, so the YouTube Music crate
// script (a Swift string in SharedYTMusicWebStore, split out of LibraryDrawerView by the overhaul scaffold) and the other-side sources are checked as source text.

final class CrateCSSTests: XCTestCase {
    private static var repoRoot: URL {
        // Tests/LyraDSPTests/CrateCSSTests.swift -> repository root
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let marker = ServicePageScripts.crateHideMarker

    func testYouTubeMusicCrateRulesHidePlayerBarAndReclaimSpace() {
        let css = ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS
        XCTAssertTrue(css.contains(marker))
        XCTAssertTrue(css.contains("ytmusic-player-bar"))
        XCTAssertTrue(css.contains("display: none !important"))
        XCTAssertTrue(css.contains("--ytmusic-player-bar-height: 0px !important"))
        XCTAssertFalse(css.contains("\\("), "CSS must be fully interpolated")
        XCTAssertFalse(css.contains("`") || css.contains("${"), "CSS goes inside a JS template literal")
        XCTAssertFalse(css.contains("remove()"), "CSS only, no DOM removal")
    }

    func testYouTubeMusicCrateScriptInjectsRulesAndKeepsRowActions() throws {
        let src = try source("Sources/LyraApp/Views/Crate/SharedYTMusicWebStore.swift")
        XCTAssertTrue(src.contains("ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS"),
                      "the crate's injected style must include the player-bar rules")
        // The bar is only hidden while the crate is silent; while it is visible (a preview is playing) its
        // Deck 1 / Deck 2 pills keep working, so it stays a hover-action row and its pill rules stay.
        let rowLine = try XCTUnwrap(src.split(separator: "\n").first { $0.contains("const ROW_SELECTOR") })
        for row in ["ytmusic-responsive-list-item-renderer", "ytmusic-list-item-renderer",
                    "ytmusic-two-row-item-renderer", "ytmusic-player-bar"] {
            XCTAssertTrue(rowLine.contains(row), "row selector keeps \(row)")
        }
        XCTAssertTrue(src.contains("ytmusic-player-bar:hover .gd-hover-actions"))
        XCTAssertTrue(src.contains("ytmusic-player-bar .gd-hover-actions"))
        XCTAssertTrue(src.contains("ServicePageScripts.crateAudibleJS"),
                      "the YouTube Music crate script must toggle the audible class")
        XCTAssertTrue(src.contains(".gd-hover-actions"))
    }

    func testSpotifyAndAppleMusicCrateScriptsContainHidingRules() throws {
        let spotify = try XCTUnwrap(ServicePageScripts.libraryScript(for: .spotify))
        XCTAssertTrue(spotify.contains(marker))
        XCTAssertTrue(spotify.contains("[data-testid=\"now-playing-bar\"]"))
        XCTAssertTrue(spotify.contains("display: none !important"))
        XCTAssertTrue(spotify.contains("CRATE_HIDE_CSS"))
        XCTAssertFalse(spotify.contains("\\#("), "script must be fully interpolated")

        let apple = try XCTUnwrap(ServicePageScripts.libraryScript(for: .appleMusic))
        XCTAssertTrue(apple.contains(marker))
        XCTAssertTrue(apple.contains("[data-testid=\"player-bar\"]"), "the live outer bar")
        XCTAssertTrue(apple.contains(".player-bar.player-bar__floating-player"))
        XCTAssertTrue(apple.contains("amp-chrome-player"), "fallback for older builds")
        XCTAssertTrue(apple.contains("display: none !important"))
        XCTAssertTrue(apple.contains("CRATE_HIDE_CSS"))
        XCTAssertFalse(apple.contains("\\#("), "script must be fully interpolated")
    }

    func testCrateRulesNeverHideBrowseSearchSignInOrConsent() {
        let all = [ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS,
                   ServicePageScripts.spotifyCrateHidePlayerBarCSS,
                   ServicePageScripts.appleMusicCrateHidePlayerBarCSS]
        for css in all {
            // Selectors only: drop the declaration blocks and the marker comment.
            let selectors = css.components(separatedBy: "{").dropLast().joined(separator: " ")
                .replacingOccurrences(of: marker, with: "")
                .lowercased()
            for needle in ["nav", "search", "sign", "login", "consent", "dialog", "header", "main", "footer", "body"] {
                XCTAssertFalse(selectors.contains(needle), "rule must not touch '\(needle)': \(css)")
            }
        }
    }

    func testDeckHelpersAndSearchScriptDoNotContainCrateRules() throws {
        let others = ["Core/Sources/LyraStreamingAdapters/YouTubeAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/SpotifyAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/AppleMusicAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/ServiceAdapter.swift",
                      "Sources/LyraAgent/main.swift",
                      "Core/Sources/LyraCore/AIDJ/Popularity/YouTubeMusicSearchScript.swift",
                      "Sources/LyraApp/AIDJ/YouTubeMusicResolver.swift"]
        for path in others {
            let src = try source(path)
            XCTAssertFalse(src.contains(marker), "\(path) must not carry the crate hiding rules")
            XCTAssertFalse(src.contains("ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS"), path)
            XCTAssertFalse(src.contains("--ytmusic-player-bar-height"), path)
            XCTAssertFalse(src.contains("CRATE_HIDE_CSS"), path)
        }
    }

    // MARK: Silent-only hiding (crate previews can play audio)

    private var audibleClass: String { ServicePageScripts.crateAudibleClass }

    /// Selector lists of a CSS string (text before each `{`), split into individual selectors.
    private func selectors(of css: String) -> [String] {
        css.components(separatedBy: "{").dropLast()
            .map { $0.components(separatedBy: "}").last ?? $0 }
            .flatMap { $0.components(separatedBy: ",") }
            .map { $0.replacingOccurrences(of: "/* \(marker) */", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func testEveryHideRuleIsScopedUnderTheNotAudibleSelector() {
        XCTAssertEqual(ServicePageScripts.crateSilentSelector, "html:not(.\(audibleClass))")
        let all = [ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS,
                   ServicePageScripts.spotifyCrateHidePlayerBarCSS,
                   ServicePageScripts.appleMusicCrateHidePlayerBarCSS]
        for css in all {
            let list = selectors(of: css)
            XCTAssertFalse(list.isEmpty)
            for selector in list {
                XCTAssertTrue(selector.hasPrefix(ServicePageScripts.crateSilentSelector),
                              "unscoped hide selector: \(selector)")
            }
        }
        // The bar-height override is scoped too, so a playing preview gets its reserved space back.
        let yt = ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS
        XCTAssertTrue(yt.contains("--ytmusic-player-bar-height: 0px !important"))
        XCTAssertFalse(yt.contains("\nhtml,"), "html selector must be scoped")
    }

    func testCrateScriptsContainTheAudibleToggle() throws {
        let js = ServicePageScripts.crateAudibleJS
        XCTAssertTrue(js.contains(audibleClass))
        for event in ["'playing'", "'pause'", "'ended'", "'emptied'"] {
            XCTAssertTrue(js.contains(event), "listens for \(event)")
        }
        XCTAssertTrue(js.contains("document.addEventListener(type, onEvent, true)"), "capture phase on document")
        XCTAssertTrue(js.contains("document.documentElement"))
        XCTAssertFalse(js.contains("setInterval"), "event driven, no polling timer")
        // Only the removal of the class is delayed: one setTimeout, cancelled when playback resumes.
        XCTAssertTrue(js.contains("const HIDE_DELAY_MS = 2000"), "hide delay constant")
        XCTAssertEqual(js.components(separatedBy: "setTimeout(").count - 1, 1, "a single hide timeout")
        XCTAssertTrue(js.contains("clearTimeout(hideTimer)"), "playing cancels the pending hide")
        XCTAssertTrue(js.contains("classList.add(AUDIBLE_CLASS)"), "the class is added immediately")
        XCTAssertFalse(js.contains("classList.toggle"), "no immediate toggle off")
        XCTAssertTrue(js.contains("classList.remove(AUDIBLE_CLASS)"))
        XCTAssertFalse(js.contains("\\") || js.contains("`") || js.contains("${"),
                       "snippet is spliced into a Swift string and a raw string")

        for service in [StreamingService.spotify, .appleMusic] {
            let script = try XCTUnwrap(ServicePageScripts.libraryScript(for: service))
            XCTAssertTrue(script.contains(js), "\(service) crate script includes the audible tracker")
            XCTAssertTrue(script.contains("html:not(.\(audibleClass))"), "\(service) hide rules are scoped")
        }
        let src = try source("Sources/LyraApp/Views/Crate/SharedYTMusicWebStore.swift")
        XCTAssertTrue(src.contains("ServicePageScripts.crateAudibleJS"))
        XCTAssertTrue(src.contains("ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS"))
    }

    func testAudibleDetectionAlsoUsesServicePlayingState() throws {
        let js = ServicePageScripts.crateAudibleJS
        XCTAssertTrue(js.contains("navigator.mediaSession.playbackState === 'playing'"),
                      "detached media elements: use the Media Session playing state")
        XCTAssertTrue(js.contains("[data-testid=\"now-playing-bar\"] [data-testid=\"control-button-pause\"]"),
                      "Spotify: a visible pause button means playing")
        XCTAssertTrue(js.contains("aria-label*=\"ause\""))
        XCTAssertTrue(js.contains("window.__lyraCrateAudibleSync = sync"))
        // Spotify / Apple Music re-run the check from their throttled MutationObserver scan.
        for service in [StreamingService.spotify, .appleMusic] {
            let script = try XCTUnwrap(ServicePageScripts.libraryScript(for: service))
            XCTAssertTrue(script.contains("window.__lyraCrateAudibleSync()"), "\(service) scan re-runs sync")
        }
    }

    func testAgentAndResolverSourcesHaveNeitherHideRulesNorAudibleToggle() throws {
        let others = ["Core/Sources/LyraStreamingAdapters/YouTubeAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/SpotifyAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/AppleMusicAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/ServiceAdapter.swift",
                      "Sources/LyraAgent/main.swift",
                      "Core/Sources/LyraCore/AIDJ/Popularity/YouTubeMusicSearchScript.swift",
                      "Sources/LyraApp/AIDJ/YouTubeMusicResolver.swift"]
        for path in others {
            let src = try source(path)
            XCTAssertFalse(src.contains(audibleClass), path)
            XCTAssertFalse(src.contains("crateAudibleJS"), path)
            XCTAssertFalse(src.contains("crateSilentSelector"), path)
            XCTAssertFalse(src.contains("html:not(."), path)
        }
    }

    // MARK: Site sidebars (U5 fix: the crate hides each site's own navigation column too)

    private var sidebarCSS: [(StreamingService, String)] {
        [(.youtubeMusic, ServicePageScripts.youtubeMusicCrateHideSidebarCSS),
         (.spotify, ServicePageScripts.spotifyCrateHideSidebarCSS),
         (.appleMusic, ServicePageScripts.appleMusicCrateHideSidebarCSS)]
    }

    func testSidebarRulesPinEachServicesNavigationSelectors() {
        let yt = ServicePageScripts.youtubeMusicCrateHideSidebarCSS
        for sel in ["ytmusic-guide-renderer", "#guide-wrapper", "#mini-guide", "tp-yt-app-drawer#guide"] {
            XCTAssertTrue(yt.contains(sel), "YT Music guide: \(sel)")
        }
        XCTAssertTrue(yt.contains("--ytmusic-guide-width: 0px !important"))
        let sp = ServicePageScripts.spotifyCrateHideSidebarCSS
        XCTAssertTrue(sp.contains(".Root__nav-bar"))
        XCTAssertTrue(sp.contains("[data-testid=\"left-sidebar\"]"))
        XCTAssertTrue(sp.contains("--left-sidebar-width: 0px !important"))
        let am = ServicePageScripts.appleMusicCrateHideSidebarCSS
        XCTAssertTrue(am.contains("[data-testid=\"navigation\"]") || am.contains("[data-testid=\"sidebar\"]"))
        for (_, css) in sidebarCSS {
            XCTAssertTrue(css.contains(marker))
            XCTAssertTrue(css.contains("display: none !important"))
            XCTAssertFalse(css.contains("\\("), "CSS must be fully interpolated")
            XCTAssertFalse(css.contains("`") || css.contains("${"), "CSS goes inside a JS template literal")
            XCTAssertFalse(css.contains("remove()"), "CSS only, no DOM removal")
        }
    }

    func testSidebarRulesNeverHideSearchSignInConsentOrContent() {
        for (service, css) in sidebarCSS {
            let list = selectors(of: css).joined(separator: " ").lowercased()
            for needle in ["search", "sign", "login", "consent", "dialog", "header", "main", "footer", "body"] {
                XCTAssertFalse(list.contains(needle), "\(service) sidebar rule must not touch '\(needle)'")
            }
        }
    }

    func testCrateHideCSSCombinesPlayerBarAndSidebarForEveryService() {
        XCTAssertEqual(ServicePageScripts.crateHideCSS(for: .youtubeMusic),
                       ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS + "\n" + ServicePageScripts.youtubeMusicCrateHideSidebarCSS)
        for (service, sidebar) in sidebarCSS {
            let all = ServicePageScripts.crateHideCSS(for: service)
            XCTAssertTrue(all.contains(sidebar), "\(service)")
            XCTAssertTrue(all.contains(ServicePageScripts.crateSilentSelector), "\(service) keeps the silent-only player bar rules")
        }
    }

    func testSpotifyAndAppleMusicCrateScriptsInjectTheSidebarRules() throws {
        let spotify = try XCTUnwrap(ServicePageScripts.libraryScript(for: .spotify))
        XCTAssertTrue(spotify.contains(".Root__nav-bar"))
        XCTAssertTrue(spotify.contains("--left-sidebar-width: 0px !important"))
        let apple = try XCTUnwrap(ServicePageScripts.libraryScript(for: .appleMusic))
        XCTAssertTrue(apple.contains("amp-sidebar"))
        XCTAssertFalse(spotify.contains("\\#("))
        XCTAssertFalse(apple.contains("\\#("))
    }

    func testYouTubeMusicCrateScriptInjectsSidebarRulesAndOnlyThere() throws {
        let src = try source("Sources/LyraApp/Views/Crate/SharedYTMusicWebStore.swift")
        XCTAssertTrue(src.contains("ServicePageScripts.youtubeMusicCrateHideSidebarCSS"))
        let others = ["Core/Sources/LyraStreamingAdapters/YouTubeAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/SpotifyAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/AppleMusicAdapter.swift",
                      "Core/Sources/LyraStreamingAdapters/ServiceAdapter.swift",
                      "Sources/LyraAgent/main.swift",
                      "Core/Sources/LyraCore/AIDJ/Popularity/YouTubeMusicSearchScript.swift",
                      "Sources/LyraApp/AIDJ/YouTubeMusicResolver.swift"]
        for path in others {
            let text = try source(path)
            XCTAssertFalse(text.contains("CrateHideSidebarCSS"), path)
            XCTAssertFalse(text.contains("crateHideCSS"), path)
            XCTAssertFalse(text.contains("--left-sidebar-width"), path)
            XCTAssertFalse(text.contains("--ytmusic-guide-width"), path)
            XCTAssertFalse(text.contains("ytmusic-guide-renderer"), path)
        }
    }
}
