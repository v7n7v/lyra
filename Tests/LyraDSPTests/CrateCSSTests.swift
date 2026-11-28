import Foundation
import XCTest
import LyraCore

// U3: the crate (Library) web views hide the services' own player bars to give laptop screens more rows.
// The rules must live only in the crate scripts, never in the deck helpers (LyraAgent) or in the AI DJ's
// hidden YouTube Music search page. LyraApp is not importable from tests, so the YouTube Music crate
// script (a Swift string in LibraryDrawerView) and the other-side sources are checked as source text.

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
        let src = try source("Sources/LyraApp/Views/LibraryDrawerView.swift")
        XCTAssertTrue(src.contains("ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS"),
                      "the crate's injected style must include the player-bar rules")
        // The player bar is hidden, so it is no longer a hover-action / drag row.
        let rowLine = try XCTUnwrap(src.split(separator: "\n").first { $0.contains("const ROW_SELECTOR") })
        XCTAssertFalse(rowLine.contains("ytmusic-player-bar"))
        for row in ["ytmusic-responsive-list-item-renderer", "ytmusic-list-item-renderer", "ytmusic-two-row-item-renderer"] {
            XCTAssertTrue(rowLine.contains(row), "list rows keep their hover actions and drag: \(row)")
        }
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
        XCTAssertTrue(apple.contains("amp-chrome-player"))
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
        let others = ["Sources/LyraAgent/YouTubeAdapter.swift",
                      "Sources/LyraAgent/SpotifyAdapter.swift",
                      "Sources/LyraAgent/AppleMusicAdapter.swift",
                      "Sources/LyraAgent/ServiceAdapter.swift",
                      "Sources/LyraAgent/main.swift",
                      "Sources/LyraApp/AIDJ/YouTubeMusicSearchScript.swift",
                      "Sources/LyraApp/AIDJ/YouTubeMusicResolver.swift"]
        for path in others {
            let src = try source(path)
            XCTAssertFalse(src.contains(marker), "\(path) must not carry the crate hiding rules")
            XCTAssertFalse(src.contains("ServicePageScripts.youtubeMusicCrateHidePlayerBarCSS"), path)
            XCTAssertFalse(src.contains("--ytmusic-player-bar-height"), path)
            XCTAssertFalse(src.contains("CRATE_HIDE_CSS"), path)
        }
    }
}
