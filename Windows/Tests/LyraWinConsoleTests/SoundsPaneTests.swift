import XCTest
import LyraCore
import LyraWinUI
@testable import LyraDSPCore
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The crate's Sounds pane: the source's row, what the pane shows for the model's bank and library, and its mouse
/// handling (preview, the Assign menu, dragging a sound onto a slot, the set-name prompt, the options card).
final class SoundsPaneTests: XCTestCase {
    /// Three imports ("Kick one" ... ) so the list has rows; they are tiny WAV files.
    @MainActor
    private static func scenario(_ box: ConsoleSandbox) throws -> (model: StudioViewModel, window: Window, crate: CrateView, pane: SoundsPaneView) {
        let model = CrateScenario.model(in: box)
        for (name, seconds) in [("Kick one", 0.4), ("Air blast", 1.5), ("Long riser", 12.0)] {
            let frames = Int(seconds * 48_000)
            let samples = (0..<frames * 2).map { Int16(12_000 * sin(Double($0 / 2) * 2 * .pi * 440 / 48_000)) }
            let url = box.directory.appendingPathComponent(name + ".wav")
            try NarrationDecoder.wavData(samples: samples, channels: 2, sampleRate: 48_000).write(to: url)
            try model.importSound(from: url)
        }
        // Start from an empty set so the slots are ours.
        XCTAssertTrue(model.createSoundBank(named: "Mine", duplicatingActive: false))
        model.selectCrateSource(.sounds)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let pane = crate.centre.soundsPane
        pane.refresh()
        window.rootView.layoutIfNeeded()
        return (model, window, crate, pane)
    }

    @MainActor
    private func click(_ window: Window, _ pane: View, at p: Point, button: MouseButton = .left) {
        let w = pane.convertToWindow(p)
        window.dispatchMouseDown(at: w, button: button)
        window.dispatchMouseUp(at: w, button: button)
    }

    @MainActor func testTheSoundsRowOpensThePaneInPlaceOfTheSongTable() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, crate, pane) = try Self.scenario(box)
        let rows = model.crateSidebarSections().flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.source == .sounds }?.title, "Sounds")
        XCTAssertEqual(model.crateShell.source, .sounds)
        XCTAssertFalse(pane.isHidden)
        XCTAssertTrue(crate.centre.table.isHidden)
        XCTAssertEqual(model.crateSourceName, "Sounds")
        XCTAssertFalse(crate.header.showsFilters, "the Sounds pane has its own search and no song filters")
        model.selectCrateSource(.library)
        crate.refresh()
        window.rootView.layoutIfNeeded()
        XCTAssertTrue(pane.isHidden)
        XCTAssertFalse(crate.centre.table.isHidden)
        XCTAssertTrue(crate.header.showsFilters)
    }

    @MainActor func testTheLayoutKeepsTheEightSlotsAndTheListApartAtEveryWidth() async {
        for width in [420.0, 600, 760, 1000] {
            let layout = SoundsPaneLayout(size: Size(width, 320), bannerHeight: 0)
            XCTAssertEqual(layout.cells.count, 8)
            XCTAssertLessThanOrEqual(layout.grid.width, SoundsPaneLayout.idealGridWidth)
            for (i, a) in layout.cells.enumerated() {
                XCTAssertGreaterThan(a.width, 40)
                XCTAssertLessThanOrEqual(a.maxX, layout.grid.maxX + 0.5)
                for b in layout.cells[(i + 1)...] { XCTAssertFalse(a.intersects(b), "slots \(i) overlap at \(width)") }
            }
            XCTAssertGreaterThanOrEqual(layout.list.x, layout.grid.maxX + 12)
            XCTAssertLessThanOrEqual(layout.list.maxX, width + 0.5)
        }
        let wide = SoundsPaneLayout(size: Size(1000, 320), bannerHeight: 0)
        XCTAssertEqual(wide.grid.width, SoundsPaneLayout.idealGridWidth, "four slots of 86 with 6 gaps when there is room")
        XCTAssertEqual(wide.cells[4].y - wide.cells[0].y, SoundsPaneLayout.padCellHeight + SoundsPaneLayout.padGap)
    }

    @MainActor func testThePaneShowsTheModelsBankSlotsAndSearchedList() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        XCTAssertEqual(pane.state.activeBankName, "Mine")
        XCTAssertEqual(pane.state.slots.count, 8)
        XCTAssertEqual(pane.state.groups.map(\.category), [.voice])
        XCTAssertEqual(pane.state.groups[0].rows.map(\.name), ["Air blast", "Kick one", "Long riser"], "sorted by name inside a group")
        XCTAssertEqual(pane.state.groups[0].rows.map(\.durationText), ["1.5 s", "0.4 s", "12 s"])
        XCTAssertTrue(pane.state.groups[0].rows.allSatisfy(\.isImported), "imports carry the yours tag")
        XCTAssertEqual(pane.listLayout.items.count, 4, "a group header and three rows")

        pane.searchField.text = "kick"
        pane.refresh()
        XCTAssertEqual(pane.state.groups.flatMap(\.rows).map(\.name), ["Kick one"])
        pane.searchField.text = "nothing like it"
        pane.refresh()
        XCTAssertEqual(pane.state.emptyTitle, "No sounds match")
        pane.searchField.text = ""

        // A change made through the model reaches the pane at the next refresh.
        model.assignSound(model.soundCatalogItems[0].id, toSlot: 1)
        pane.refresh()
        XCTAssertEqual(pane.state.slots[1].soundName, model.soundCatalogItems[0].name)
        XCTAssertNotNil(window.renderToBitmap(), "it draws")
    }

    @MainActor func testTheRowsPlayKeyAuditionsTheSoundOnTheMaster() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        let kick = try XCTUnwrap(model.soundCatalogItems.first { $0.name == "Kick one" })
        let index = try XCTUnwrap(pane.listLayout.items.firstIndex { $0.item == .row(SoundsPaneRow(id: kick.id, name: "Kick one", category: .voice, durationText: "0.4 s", isImported: true)) })
        click(window, pane, at: Point(pane.playRect(pane.rowRect(index)).midX, pane.playRect(pane.rowRect(index)).midY))
        for _ in 0..<200 where !model.engine.isSoundLoaded(id: kick.id) { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.engine.isSoundLoaded(id: kick.id), "a preview loads the sound")
        // The load finishes first; the preview itself starts right after, on the main actor.
        for _ in 0..<50 where !model.engine.soundPlayer.isSlotPlaying(SoundPadPlayer.previewSlot) {
            try await Task.sleep(nanoseconds: 20_000_000)
            _ = model.engine.renderOfflineForTesting(frames: 480)
        }
        let out = model.engine.renderOfflineForTesting(frames: 4800)
        let peak = zip(out.left, out.right).reduce(Float(0)) { max($0, abs($1.0), abs($1.1)) }
        XCTAssertGreaterThan(peak, 0.01, "no headphone output here, so it is heard quietly on the master")
    }

    @MainActor func testTheAssignMenuPutsTheSoundOnAPadAndRemovesAnImport() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        let row = try XCTUnwrap(pane.state.groups.first?.rows.first { $0.name == "Air blast" })
        let items = pane.assignMenuItems(for: row)
        XCTAssertEqual(items.filter { $0.kind == .header }.map(\.title), ["Assign to Deck A", "Assign to Deck B"])
        XCTAssertEqual(items.filter { $0.kind == .action }.map(\.title), ["A1", "A2", "A3", "A4", "B1", "B2", "B3", "B4", "Remove"])
        items.first { $0.title == "B2" }?.action?()
        XCTAssertEqual(model.activeSoundBank.slots[5], row.id)
        XCTAssertEqual(pane.state.slots[5].legend, "Air blast", "the pane followed")
        XCTAssertEqual(pane.assignMenuItems(for: row).first { $0.title.hasPrefix("B2") }?.title, "B2 \u{B7} Air blast")

        // The Assign key opens that menu.
        let index = try XCTUnwrap(pane.listLayout.items.firstIndex { $0.item == .row(row) })
        let r = pane.assignRect(pane.rowRect(index))
        click(window, pane, at: Point(r.midX, r.midY))
        XCTAssertNotNil(FlatMenuHost.current(in: window))
        FlatMenuHost.dismiss(in: window)

        items.first { $0.title == "Remove" }?.action?()
        XCTAssertFalse(model.soundCatalogItems.contains { $0.id == row.id })
        XCTAssertEqual(model.activeSoundBank.slots[5], "", "the slot that held it is emptied")
        XCTAssertEqual(pane.state.groups.flatMap(\.rows).count, 2)
    }

    @MainActor func testDraggingASoundOntoASlotAssignsItAndASlotsMenuChangesOrClearsIt() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        let row = try XCTUnwrap(pane.state.groups.first?.rows.first { $0.name == "Long riser" })
        let index = try XCTUnwrap(pane.listLayout.items.firstIndex { $0.item == .row(row) })
        let r = pane.rowRect(index)
        let start = pane.convertToWindow(Point(r.x + 120, r.midY))
        window.dispatchMouseDown(at: start)
        window.dispatchMouseMove(at: Point(start.x + 2, start.y))
        XCTAssertNil(pane.dragging, "a couple of points is still a click")
        let target = pane.layout.cells[2]
        let end = pane.convertToWindow(Point(target.midX, target.midY))
        window.dispatchMouseMove(at: end)
        XCTAssertEqual(pane.dragging?.soundID, row.id)
        XCTAssertEqual(pane.dropSlot, 2, "the slot under the sound lights")
        window.dispatchMouseUp(at: end)
        XCTAssertEqual(model.activeSoundBank.slots[2], row.id)
        XCTAssertNil(pane.dragging)
        XCTAssertNil(pane.dropSlot)

        // A drop on nothing assigns nothing.
        let miss = pane.convertToWindow(Point(pane.layout.grid.midX, pane.layout.grid.maxY + 3))
        window.dispatchMouseDown(at: start)
        window.dispatchMouseMove(at: Point(start.x + 30, start.y))
        window.dispatchMouseMove(at: miss)
        window.dispatchMouseUp(at: miss)
        XCTAssertEqual(model.activeSoundBank.slots.filter { !$0.isEmpty }.count, 1)

        // Right-click on the slot: Change sound > a category > a sound, and Clear.
        let menu = pane.slotMenuItems(slot: 2)
        XCTAssertEqual(menu.map(\.title), ["Change sound", "Clear"])
        XCTAssertTrue(menu[1].isEnabled)
        click(window, pane, at: Point(target.midX, target.midY), button: .right)
        XCTAssertNotNil(FlatMenuHost.current(in: window))
        FlatMenuHost.dismiss(in: window)
        let voice = try XCTUnwrap(menu[0].children.first { $0.title == "Voice" })
        voice.children.first { $0.title == "Kick one" }?.action?()
        XCTAssertEqual(model.padSound(.a, index: 2)?.name, "Kick one")
        pane.slotMenuItems(slot: 2)[1].action?()
        XCTAssertNil(model.padSound(.a, index: 2))
        XCTAssertFalse(pane.slotMenuItems(slot: 2)[1].isEnabled, "nothing left to clear")
    }

    @MainActor func testTheBankMenuListsTheSetsAndNewSetRenameAndDeleteWork() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        var items = pane.bankMenuItems()
        XCTAssertEqual(items.filter { $0.kind == .action }.map(\.title),
                       ["Party", "Build-up", "Your drops", "Mine", "New set\u{2026}", "Rename\u{2026}", "Delete set"])
        XCTAssertEqual(items.first { $0.isChecked }?.title, "Mine")
        XCTAssertTrue(items.first { $0.title == "Delete set" }?.isEnabled ?? false, "a set the user made can go")
        items.first { $0.title == "Build-up" }?.action?()
        XCTAssertEqual(model.activeSoundBank.id, SoundPadBank.buildUpID)
        XCTAssertFalse(pane.bankMenuItems().first { $0.title == "Delete set" }?.isEnabled ?? true, "the built-in sets stay")

        // New set: the inline prompt, the keyboard rule for the crate, Create.
        pane.beginPrompt(.create)
        window.rootView.layoutIfNeeded()
        XCTAssertFalse(pane.nameField.isHidden)
        XCTAssertTrue(pane.searchField.isHidden)
        XCTAssertTrue(CrateSearchFocus.isNaming)
        XCTAssertEqual(pane.namePrompt?.message, "Starts empty, or as a copy of the current set.")
        XCTAssertFalse(pane.duplicateButton.isHidden)
        pane.nameField.text = "Warm-up"
        pane.commitPrompt(duplicating: true)
        XCTAssertNil(pane.namePrompt)
        XCTAssertFalse(CrateSearchFocus.isNaming)
        XCTAssertEqual(model.activeSoundBank.name, "Warm-up")
        XCTAssertEqual(model.activeSoundBank.slots, model.soundBanks.first { $0.id == SoundPadBank.buildUpID }?.slots, "Duplicate Current copied the set")
        XCTAssertEqual(pane.state.activeBankName, "Warm-up")

        // Rename starts with the current name, Esc leaves it alone.
        pane.beginPrompt(.rename)
        XCTAssertEqual(pane.nameField.text, "Warm-up")
        window.rootView.layoutIfNeeded()
        XCTAssertTrue(pane.duplicateButton.isHidden)
        pane.nameField.text = "Dropped"
        pane.cancelPrompt()
        XCTAssertEqual(model.activeSoundBank.name, "Warm-up")
        pane.beginPrompt(.rename)
        pane.nameField.text = "Closing"
        pane.commitPrompt(duplicating: false)
        XCTAssertEqual(model.activeSoundBank.name, "Closing")

        // Delete set asks first.
        items = pane.bankMenuItems()
        items.first { $0.title == "Delete set" }?.action?()
        let confirm = try XCTUnwrap(FlatMenuHost.current(in: window))
        XCTAssertTrue(confirm.isOpen)
        FlatMenuHost.dismiss(in: window)
        XCTAssertEqual(model.activeSoundBank.name, "Closing", "nothing is deleted until it is confirmed")
        XCTAssertTrue(model.deleteActiveSoundBank())
        pane.refresh()
        XCTAssertEqual(pane.state.activeBankName, "Party", "the pads go back to Party")
    }

    @MainActor func testAnImportThatFailsIsExplainedAndDismissed() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        let junk = box.directory.appendingPathComponent("readme.txt")
        try Data("not sound".utf8).write(to: junk)
        let before = model.soundCatalogItems.count
        pane.importSounds(urls: [junk])
        XCTAssertEqual(pane.importProblem, "readme.txt: Sounds can be WAV, AIFF, MP3 or M4A files (not .txt).")
        XCTAssertEqual(model.soundCatalogItems.count, before)
        window.rootView.layoutIfNeeded()
        XCTAssertGreaterThan(pane.layout.banner.height, 0, "a notice row appears under the toolbar")
        XCTAssertNotNil(window.renderToBitmap())
        // OK dismisses it.
        let dismiss = pane.layout.banner
        click(window, pane, at: Point(dismiss.maxX - 34, dismiss.y + 15))
        window.rootView.layoutIfNeeded()
        XCTAssertNil(pane.importProblem)
        XCTAssertEqual(pane.layout.banner.height, 0)
        let wav = box.directory.appendingPathComponent("Air blast.wav")
        pane.importSounds(urls: [wav])
        XCTAssertNil(pane.importProblem)
        XCTAssertEqual(model.soundCatalogItems.count, before + 1)
    }

    @MainActor func testTheOptionsCardSetsTheVolumeLiveThenSavesAndTogglesTheBeat() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let (model, window, _, pane) = try Self.scenario(box)
        XCTAssertTrue(pane.quantizeToggle.isHidden)
        click(window, pane, at: Point(pane.optionsButton.frame.midX, pane.optionsButton.frame.midY))
        XCTAssertTrue(pane.optionsOpen)
        window.rootView.layoutIfNeeded()
        XCTAssertFalse(pane.quantizeToggle.isHidden)
        XCTAssertEqual(model.settings.soundsVolume, 0.8, accuracy: 0.001)

        let track = pane.layout.volumeTrack
        let half = pane.convertToWindow(Point(track.x + track.width * 0.5, track.midY))
        window.dispatchMouseDown(at: half)
        XCTAssertEqual(model.engine.soundPlayer.currentVolume, 0.5, accuracy: 0.01, "the engine follows at once")
        XCTAssertEqual(model.settings.soundsVolume, 0.8, accuracy: 0.001, "the settings wait for the end of the drag")
        let quarter = pane.convertToWindow(Point(track.x + track.width * 0.25, track.midY))
        window.dispatchMouseMove(at: quarter)
        window.dispatchMouseUp(at: quarter)
        XCTAssertEqual(model.settings.soundsVolume, 0.25, accuracy: 0.01)
        XCTAssertEqual(pane.state.volume, 0.25, accuracy: 0.01)

        let toggle = pane.quantizeToggle.frame
        XCTAssertFalse(model.settings.soundsQuantize)
        click(window, pane, at: Point(toggle.midX, toggle.midY))
        XCTAssertTrue(model.settings.soundsQuantize)
        click(window, pane, at: Point(toggle.midX, toggle.midY))
        XCTAssertFalse(model.settings.soundsQuantize)

        // A click elsewhere in the pane closes the card.
        click(window, pane, at: Point(10, pane.layout.list.maxY - 4))
        XCTAssertFalse(pane.optionsOpen)
    }
}
