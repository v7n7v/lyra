import XCTest
@testable import LyraCore

/// Sound pad sets: create (empty or a copy of the current one), rename (any set), delete (only the user's own).
final class SoundPadSetTests: XCTestCase {
    private func roundTrip(_ settings: StudioSettings) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
    }

    // MARK: Names

    func testNamesAreTrimmedCollapsedAndCut() {
        XCTAssertEqual(SoundPadBank.cleanedName("  Peak hour \n"), "Peak hour")
        XCTAssertEqual(SoundPadBank.cleanedName("Late   night\tset"), "Late night set")
        XCTAssertNil(SoundPadBank.cleanedName(""))
        XCTAssertNil(SoundPadBank.cleanedName("  \n\t "))
        let long = String(repeating: "a", count: 80)
        XCTAssertEqual(SoundPadBank.cleanedName(long)?.count, SoundPadBank.maxNameLength)
    }

    // MARK: Create

    func testNewSetStartsEmptyAndBecomesActive() throws {
        var s = StudioSettings()
        let id = try XCTUnwrap(s.addSoundBank(named: "  Warm-up "))
        XCTAssertEqual(s.soundBanks.count, 4)
        XCTAssertEqual(s.activeSoundBankID, id)
        let bank = try XCTUnwrap(s.soundBanks.last)
        XCTAssertEqual(bank.id, id)
        XCTAssertEqual(bank.name, "Warm-up")
        XCTAssertEqual(bank.slots, Array(repeating: "", count: SoundPadBank.slotCount))
        XCTAssertFalse(bank.isBuiltIn)
    }

    func testDuplicatingCopiesTheSlotsOfTheChosenSet() throws {
        var s = StudioSettings()
        let id = try XCTUnwrap(s.addSoundBank(named: "Party 2", duplicating: SoundPadBank.partyID))
        let party = try XCTUnwrap(s.soundBanks.first { $0.id == SoundPadBank.partyID })
        let copy = try XCTUnwrap(s.soundBanks.first { $0.id == id })
        XCTAssertEqual(copy.slots, party.slots)
        // Editing the copy leaves the original alone.
        XCTAssertTrue(s.assignSound("horn-classic", toSlot: 7, inBank: id))
        XCTAssertEqual(s.soundBanks.first { $0.id == SoundPadBank.partyID }?.slots, party.slots)
        // An unknown source gives an empty set.
        let empty = try XCTUnwrap(s.addSoundBank(named: "Empty", duplicating: "nope"))
        XCTAssertEqual(s.soundBanks.first { $0.id == empty }?.slots, Array(repeating: "", count: 8))
    }

    func testAnEmptyNameCreatesNothing() {
        var s = StudioSettings()
        let before = s
        XCTAssertNil(s.addSoundBank(named: "   "))
        XCTAssertNil(s.addSoundBank(named: ""))
        XCTAssertEqual(s.soundBanks, before.soundBanks)
        XCTAssertEqual(s.activeSoundBankID, before.activeSoundBankID)
    }

    func testIDsAreUniqueEvenWhenTheNamesRepeatOrTheGeneratorCollides() throws {
        var s = StudioSettings()
        var ids = Set(s.soundBanks.map(\.id))
        for _ in 0..<50 {
            let id = try XCTUnwrap(s.addSoundBank(named: "Same name"))
            XCTAssertTrue(ids.insert(id).inserted, "a new ID every time")
        }
        XCTAssertEqual(Set(s.soundBanks.map(\.id)).count, s.soundBanks.count)
        // A generator that keeps answering with a taken ID (a built-in's) still gets a fresh one.
        let forced = try XCTUnwrap(s.addSoundBank(named: "Collide", makeID: { SoundPadBank.partyID }))
        XCTAssertNotEqual(forced, SoundPadBank.partyID)
        XCTAssertEqual(Set(s.soundBanks.map(\.id)).count, s.soundBanks.count)
        // An empty ID is never kept either.
        let blank = try XCTUnwrap(s.addSoundBank(named: "Blank", makeID: { "" }))
        XCTAssertFalse(blank.isEmpty)
    }

    // MARK: Rename

    func testAnySetCanBeRenamedBuiltInsToo() throws {
        var s = StudioSettings()
        XCTAssertTrue(s.renameSoundBank(SoundPadBank.buildUpID, to: "  Risers \n"))
        XCTAssertEqual(s.soundBanks.first { $0.id == SoundPadBank.buildUpID }?.name, "Risers")
        XCTAssertTrue(s.soundBanks.first { $0.id == SoundPadBank.buildUpID }?.isBuiltIn == true, "still built in by its ID")
        let id = try XCTUnwrap(s.addSoundBank(named: "Mine"))
        XCTAssertTrue(s.renameSoundBank(id, to: "Yours"))
        XCTAssertEqual(s.soundBanks.last?.name, "Yours")
        XCTAssertEqual(s.soundBanks.last?.id, id, "the ID does not change with the name")
    }

    func testRenameRefusesAnEmptyNameAndAnUnknownSet() {
        var s = StudioSettings()
        let before = s.soundBanks
        XCTAssertFalse(s.renameSoundBank(SoundPadBank.partyID, to: "   "))
        XCTAssertFalse(s.renameSoundBank("nope", to: "Name"))
        XCTAssertEqual(s.soundBanks, before)
    }

    // MARK: Delete

    func testBuiltInSetsCannotBeDeleted() {
        var s = StudioSettings()
        for id in SoundPadBank.builtInIDs {
            XCTAssertFalse(s.deleteSoundBank(id), id)
        }
        XCTAssertEqual(s.soundBanks.map(\.id), SoundPadBank.builtInIDs)
        XCTAssertFalse(s.deleteSoundBank("unknown"))
    }

    func testDeletingAnInactiveSetKeepsTheActiveOne() throws {
        var s = StudioSettings()
        let mine = try XCTUnwrap(s.addSoundBank(named: "Mine"))
        s.activeSoundBankID = SoundPadBank.buildUpID
        XCTAssertTrue(s.deleteSoundBank(mine))
        XCTAssertEqual(s.soundBanks.map(\.id), SoundPadBank.builtInIDs)
        XCTAssertEqual(s.activeSoundBankID, SoundPadBank.buildUpID)
    }

    func testDeletingTheActiveSetFallsBackToParty() throws {
        var s = StudioSettings()
        let mine = try XCTUnwrap(s.addSoundBank(named: "Mine"))
        XCTAssertEqual(s.activeSoundBankID, mine)
        XCTAssertTrue(s.deleteSoundBank(mine))
        XCTAssertEqual(s.activeSoundBankID, SoundPadBank.partyID)
        XCTAssertFalse(s.soundBanks.contains { $0.id == mine })
        XCTAssertTrue(s.soundBanks.contains { $0.id == s.activeSoundBankID }, "the active set always exists")
    }

    func testTheFallbackIsTheFirstSetWhenPartyIsMissing() {
        var s = StudioSettings(soundBanks: [SoundPadBank(id: "x", name: "X"), SoundPadBank(id: "y", name: "Y")],
                               activeSoundBankID: "y")
        XCTAssertTrue(s.deleteSoundBank("y"))
        XCTAssertEqual(s.activeSoundBankID, "x")
    }

    // MARK: Persistence

    func testSetsSurviveASettingsRoundTrip() throws {
        var s = StudioSettings()
        let mine = try XCTUnwrap(s.addSoundBank(named: "Warm-up", duplicating: SoundPadBank.buildUpID))
        s.renameSoundBank(SoundPadBank.yourDropsID, to: "Drops")
        let back = try roundTrip(s)
        XCTAssertEqual(back.soundBanks, s.soundBanks)
        XCTAssertEqual(back.activeSoundBankID, mine)
        XCTAssertEqual(back.soundBanks.first { $0.id == SoundPadBank.yourDropsID }?.name, "Drops")

        // Delete the active one, save, load: back on Party and still gone.
        XCTAssertTrue(s.deleteSoundBank(mine))
        let after = try roundTrip(s)
        XCTAssertEqual(after.soundBanks.map(\.id), SoundPadBank.builtInIDs)
        XCTAssertEqual(after.activeSoundBankID, SoundPadBank.partyID)
    }

    func testAnActiveSetThatIsGoneInTheFileFallsBackOnLoad() throws {
        var s = StudioSettings()
        let mine = try XCTUnwrap(s.addSoundBank(named: "Mine"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        object["soundBanks"] = (object["soundBanks"] as? [[String: Any]])?.filter { ($0["id"] as? String) != mine }
        let data = try JSONSerialization.data(withJSONObject: object)
        let back = try JSONDecoder().decode(StudioSettings.self, from: data)
        XCTAssertEqual(back.activeSoundBankID, SoundPadBank.builtInIDs[0], "an unknown active ID is repaired on load")
    }
}
