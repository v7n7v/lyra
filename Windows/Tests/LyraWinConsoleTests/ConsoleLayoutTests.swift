import XCTest
import LyraCore
import LyraWinUI
import LyraWinAppModel
@testable import LyraWinConsole

/// The shell's layout is a pure function of the window size (spec §2.2, §2.8, §2.10), so it is tested directly.
final class ConsoleLayoutTests: XCTestCase {
    @MainActor private func plan(_ w: Double, _ h: Double, mode: InterfaceMode = .advanced, crate: CrateBrowseState = .collapsed,
                      compact: Bool = false, setActive: Bool = false) -> ConsoleLayoutPlan {
        ConsoleLayoutPlan.make(size: Size(w, h), mode: mode, requested: crate, userChoseCompact: compact, setActive: setActive)
    }

    @MainActor func testCollapsedAt1440x900() async {
        let p = plan(1440, 900)
        XCTAssertEqual(p.header, Rect(14, 10, 1412, 56))
        // Below 920 the stage is the compact one, sized to the room: here the standard 140 dp.
        XCTAssertEqual(p.stage, Rect(14, 76, 1412, 140))
        let d = try! XCTUnwrap(p.decks)
        XCTAssertEqual(d[0].width, 486)
        XCTAssertEqual(d[1].width, 412)
        XCTAssertEqual(d[2].width, 486)
        XCTAssertEqual(d[0].height, 516)
        XCTAssertEqual(d[0].y, 226)
        XCTAssertEqual(d[1].x, d[0].maxX + 14)
        XCTAssertEqual(d[2].x, d[1].maxX + 14)
        XCTAssertEqual(d[2].maxX, 1440 - 14)
        XCTAssertEqual(p.crate, Rect(14, 850, 1412, 40))
        XCTAssertNil(p.folded)
        XCTAssertNil(p.liteHost)
    }

    @MainActor func testCollapsedAtTheMinimumSize() async {
        let p = plan(1320, 840)
        let d = try! XCTUnwrap(p.decks)
        XCTAssertEqual(d[0].width, 426)
        XCTAssertEqual(d[1].width, 412)
        XCTAssertEqual(p.crate.maxY, 830)
        XCTAssertNotNil(p.stage, "the compact stage keeps the waveforms visible at 1320 x 840")
        XCTAssertLessThanOrEqual(d[0].maxY + 10, p.crate.y, "the decks never run into the crate line")
    }

    @MainActor func testCollapsedAt1920x1080HasTheExpandedStage() async {
        let p = plan(1920, 1080)
        XCTAssertEqual(p.stage?.height, 244)
        let d = try! XCTUnwrap(p.decks)
        XCTAssertEqual(d[0].width, 726)
        XCTAssertEqual(d[0].y, 76 + 244 + 10)
    }

    @MainActor func testStandardStageBetween920And1060() async {
        let p = plan(1440, 960)
        XCTAssertEqual(p.stage?.height, 140)
        XCTAssertEqual(p.decks?[0].y, 226)
    }

    @MainActor func testCompactLayoutDropsTheStage() async {
        let p = plan(1440, 1000, compact: true)
        XCTAssertNil(p.stage)
        XCTAssertEqual(p.decks?[0].y, 76)
    }

    @MainActor func testBrowseFoldsTheDecksAndKeepsTheStageOnTop() async {
        let p = plan(1440, 1000, crate: .browse)
        XCTAssertNil(p.decks)
        XCTAssertEqual(p.stage, Rect(14, 76, 1412, 140))
        XCTAssertEqual(p.folded, Rect(14, 226, 1412, 40))
        XCTAssertEqual(p.crate.y, 276)
        XCTAssertEqual(p.crate.maxY, 990)
    }

    @MainActor func testBrowseAt1440x900HasA614dpCrate() async {
        // A requested Browse is shown as Full below 900 dp, so use exactly 900 (not below).
        let p = plan(1440, 900, crate: .browse)
        XCTAssertEqual(p.crate.height, 614)
        XCTAssertEqual(p.folded?.height, 40)
    }

    @MainActor func testBrowseBecomesFullAtTheMinimumWindow() async {
        let p = plan(1320, 840, crate: .browse)
        XCTAssertTrue(p.shell.isForcedFull)
        XCTAssertEqual(p.stage?.height, 55)               // two overviews and a gap
        XCTAssertEqual(p.crate.height, 639)               // spec 2.8
    }

    @MainActor func testLiteHasNoStageAndAHostForItsConsole() async {
        let p = plan(1440, 900, mode: .lite)
        XCTAssertNil(p.stage)
        XCTAssertNil(p.decks)
        let host = try! XCTUnwrap(p.liteHost)
        XCTAssertEqual(host.y, 76)
        XCTAssertEqual(host.maxY, p.crate.y - 10)
        let full = plan(1440, 900, mode: .lite, crate: .full)
        XCTAssertNil(full.liteHost, "Lite's Full crate is alone under the header")
        XCTAssertEqual(full.crate.y, 76)
    }

    /// Lite Browse: the decks fold into the one-line bar (Mac `LiteFoldedDecks`) and the Lite console is not drawn. It used
    /// to be squeezed into a 40 dp host, where its cards and AI DJ column spilled over the header and the crate.
    @MainActor func testLiteBrowseFoldsTheDecksIntoTheLineAndDropsTheLiteConsole() async {
        let p = plan(1440, 900, mode: .lite, crate: .browse)
        XCTAssertNil(p.liteHost)
        XCTAssertNil(p.decks)
        XCTAssertNil(p.stage)
        let folded = try! XCTUnwrap(p.folded)
        XCTAssertEqual(folded, Rect(14, 76, 1412, 40))
        XCTAssertEqual(p.crate.y, folded.maxY + 10)
        XCTAssertEqual(p.crate.maxY, 890)
    }

    @MainActor func testTheLiveStripSitsInTheSlackAboveTheCrateLine() async {
        let p = plan(1440, 1100, setActive: true)
        let strip = try! XCTUnwrap(p.aiDJStrip)
        XCTAssertEqual(strip.height, 36)
        XCTAssertEqual(strip.maxY + 6, p.crate.y)
        XCTAssertNil(plan(1440, 1100, setActive: false).aiDJStrip)
        // On a short window the compact plan keeps room for the strip between the decks and the crate line.
        let short = plan(1440, 900, setActive: true)
        let s = try! XCTUnwrap(short.aiDJStrip)
        XCTAssertGreaterThanOrEqual(s.y, short.decks![0].maxY)
        XCTAssertEqual(s.maxY + 6, short.crate.y)
    }

    @MainActor func testHeaderItemsFitAndDoNotOverlap() async {
        for w in [1320.0, 1440, 1920] {
            let inner = w - 28
            let f = HeaderView.frames(width: inner, showsRecord: true, isRecording: false)
            let items = [f.lyra, f.aiDJ, f.strip, f.master, f.record, f.cast, f.more]
            for (a, b) in zip(items, items.dropFirst()) { XCTAssertEqual(b.x - a.maxX, 12, accuracy: 0.001) }
            XCTAssertLessThanOrEqual(f.more.maxX, inner - 14 + 0.001)
            XCTAssertGreaterThanOrEqual(f.aiDJ.width, 240)
            XCTAssertLessThanOrEqual(f.aiDJ.width, 360)
            XCTAssertGreaterThanOrEqual(f.strip.width, 280)
            XCTAssertEqual(f.lyra.width, 112)
            XCTAssertEqual(f.master.width, 200)
        }
        let rec = HeaderView.frames(width: 1412, showsRecord: true, isRecording: true)
        XCTAssertEqual(rec.record.width, 88, "the Record key widens while recording")
        let lite = HeaderView.frames(width: 1412, showsRecord: false, isRecording: false)
        XCTAssertEqual(lite.record.width, 0, "Lite's header leaves Record out")
    }

    @MainActor func testDeckFramesUseTheCompactMetricsBelow560() async {
        let c = DeckView.frames(size: Size(486, 516))
        XCTAssertTrue(c.isCompact)
        XCTAssertEqual(c.platter.width, 160)
        XCTAssertEqual(c.artwork.width, 72)
        XCTAssertEqual(c.padding, 16)
        XCTAssertLessThanOrEqual(c.tray.maxY, 516 - 16 + 0.001)
        let r = DeckView.frames(size: Size(726, 516))
        XCTAssertFalse(r.isCompact)
        XCTAssertEqual(r.platter.width, 192)
        XCTAssertEqual(r.artwork.width, 88)
        // Blocks never overlap, top to bottom.
        let blocks = [c.header, c.platter, c.tempo, c.progress, c.transport, c.tray]
        for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertLessThan(a.maxY, b.y) }
    }

    @MainActor func testMixerRowsAdd516() async {
        let r = MixerView.rows()
        XCTAssertEqual(r.headers.height, 24)
        XCTAssertEqual(r.knobs1.height, 70)
        XCTAssertEqual(r.knobs2.height, 68)
        XCTAssertEqual(r.faders.height, 128)
        XCTAssertEqual(r.crossfader.height, 46)
        XCTAssertEqual(r.aiDJ.height, 48)
        XCTAssertEqual(r.moves.height, 44)
        XCTAssertEqual(r.moves.maxY + 16, 516, "16 dp padding top and bottom inside the 516 console row")
        XCTAssertEqual(r.headers.width, 380)
    }
}
