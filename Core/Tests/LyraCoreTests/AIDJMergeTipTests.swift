import XCTest
@testable import LyraCore

/// The one-time tip after the AI DJ merge (plan §8): only for settings older than the merge, never on a fresh install,
/// and only once.
final class AIDJMergeTipTests: XCTestCase {
    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    private func roundTrip(_ settings: StudioSettings) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
    }

    // MARK: Who gets it

    func testASettingsFileFromBeforeTheMergeOwesTheTip() throws {
        // An AI DJ block without a setup version: written before the merge (version 0).
        let old = try decode(#"{"autoPlayOnLoad": true, "aiDJ": {"sessionTokenCap": 123}}"#)
        XCTAssertEqual(old.aiDJ.setupVersion, AIDJSetupMigration.currentVersion, "the migration still stamps the version")
        XCTAssertFalse(old.mergeTipShown)
        XCTAssertTrue(AIDJMergeTip.isDue(old, needsInterfaceModeChoice: false))
    }

    func testAnExplicitVersionZeroAndAFileWithoutAnAIDJBlockOweTheTip() throws {
        XCTAssertFalse(try decode(#"{"aiDJ": {"setupVersion": 0}}"#).mergeTipShown)
        XCTAssertFalse(try decode(#"{"autopilot": {"style": "classic"}, "interfaceMode": "advanced"}"#).mergeTipShown,
                       "a file from before the AI DJ existed is older than the merge too")
    }

    func testAFreshInstallNeverSeesTheTip() {
        let fresh = StudioSettings()
        XCTAssertTrue(fresh.mergeTipShown)
        XCTAssertFalse(AIDJMergeTip.isDue(fresh, needsInterfaceModeChoice: false))
        var settings = fresh
        XCTAssertNil(AIDJMergeTip.take(from: &settings, needsInterfaceModeChoice: false))
        XCTAssertEqual(settings, fresh)
    }

    func testAFileAlreadyOnTheMergedSetupDoesNotSeeTheTip() throws {
        let current = try decode(#"{"aiDJ": {"setupVersion": \#(AIDJSetupMigration.currentVersion)}}"#)
        XCTAssertTrue(current.mergeTipShown)
        XCTAssertNil({ var s = current; return AIDJMergeTip.take(from: &s, needsInterfaceModeChoice: false) }())
        // Saved by a fresh install and read back: still nothing to tell.
        XCTAssertTrue(try roundTrip(StudioSettings()).mergeTipShown)
    }

    func testANewerFileIsLeftAlone() throws {
        XCTAssertTrue(try decode(#"{"aiDJ": {"setupVersion": 99}}"#).mergeTipShown)
    }

    // MARK: Once

    func testTheTipShowsOnceAndStaysShownAcrossASave() throws {
        var settings = try decode(#"{"aiDJ": {"sessionTokenCap": 5000}}"#)
        XCTAssertEqual(AIDJMergeTip.take(from: &settings, needsInterfaceModeChoice: false), AIDJMergeTip.message)
        XCTAssertTrue(settings.mergeTipShown)
        XCTAssertNil(AIDJMergeTip.take(from: &settings, needsInterfaceModeChoice: false), "only once")
        let reloaded = try roundTrip(settings)
        XCTAssertTrue(reloaded.mergeTipShown, "the shown flag is saved")
        XCTAssertEqual(reloaded.aiDJ.sessionTokenCap, 5000)
        XCTAssertFalse(AIDJMergeTip.isDue(reloaded, needsInterfaceModeChoice: false))
    }

    func testAStoredFlagWinsOverTheVersionRule() throws {
        XCTAssertTrue(try decode(#"{"mergeTipShown": true, "aiDJ": {"setupVersion": 0}}"#).mergeTipShown)
        XCTAssertFalse(try decode(#"{"mergeTipShown": false, "aiDJ": {"setupVersion": 1}}"#).mergeTipShown)
        XCTAssertFalse(try decode(#"{"mergeTipShown": "yes", "aiDJ": {"setupVersion": 0}}"#).mergeTipShown,
                       "a damaged flag falls back to the version rule")
    }

    func testTheTipWaitsForTheFirstLaunchChoiceAndStaysOwed() throws {
        var settings = try decode(#"{"aiDJ": {}}"#)
        XCTAssertNil(AIDJMergeTip.take(from: &settings, needsInterfaceModeChoice: true))
        XCTAssertFalse(settings.mergeTipShown, "not marked while it waits")
        XCTAssertNotNil(AIDJMergeTip.take(from: &settings, needsInterfaceModeChoice: false))
    }

    // MARK: Copy

    func testTheMessageIsPlainAndFitsTheHeaderLimits() {
        let message = AIDJMergeTip.message
        XCTAssertTrue(message.contains("AI DJ"))
        XCTAssertTrue(message.contains("deck you touched last"))
        XCTAssertLessThanOrEqual(message.count, HeaderStatusStrip.maxMessageLength)
        XCTAssertEqual(HeaderStatusStrip.sanitized(message), message, "one clean line")
    }
}
