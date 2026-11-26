import XCTest
import LyraCore

/// Persistence of `AutopilotSettings` inside `StudioSettings` (B4): round trip, old files
/// without the block, and damaged blocks that must never reset the rest of the settings.
final class StudioSettingsAutopilotTests: XCTestCase {

    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    func testDefaultsCarryDefaultAutopilotSettings() {
        XCTAssertEqual(StudioSettings().autopilot, AutopilotSettings())
    }

    func testRoundTripPreservesAutopilotSettings() throws {
        var settings = StudioSettings()
        settings.autopilot = AutopilotSettings(
            style: .variety, arc: .peakThenCool, preferredLengthBeats: 16,
            smartOrderOnStart: true, localSyncRange: 0.05, prerollSeconds: 60, targetLUFS: -12
        )
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: data)
        XCTAssertEqual(decoded.autopilot, settings.autopilot)
        XCTAssertEqual(decoded, settings)
    }

    func testOldSettingsFileWithoutAutopilotDecodesToDefaults() throws {
        let decoded = try decode("""
        {"defaultStartOffsetSeconds": 12, "autoPlayOnLoad": true, "autoMixFadeInSeconds": 5}
        """)
        XCTAssertEqual(decoded.autopilot, AutopilotSettings())
        XCTAssertEqual(decoded.defaultStartOffsetSeconds, 12)
        XCTAssertTrue(decoded.autoPlayOnLoad)
        XCTAssertEqual(decoded.autoMixFadeInSeconds, 5)
    }

    func testDamagedAutopilotBlockOnlyResetsAutopilot() throws {
        let decoded = try decode("""
        {"defaultStartOffsetSeconds": 9, "autopilot": {"style": "no-such-style"}}
        """)
        XCTAssertEqual(decoded.autopilot, AutopilotSettings())
        XCTAssertEqual(decoded.defaultStartOffsetSeconds, 9)
    }

    func testOutOfRangeAutopilotValuesAreClamped() {
        var wild = AutopilotSettings()
        wild.preferredLengthBeats = 4000
        wild.localSyncRange = 0.9
        wild.prerollSeconds = -5
        wild.targetLUFS = 20
        let settings = StudioSettings(autopilot: wild)
        XCTAssertLessThanOrEqual(settings.autopilot.preferredLengthBeats, 64)
        XCTAssertLessThanOrEqual(settings.autopilot.localSyncRange, 0.08)
        XCTAssertGreaterThanOrEqual(settings.autopilot.prerollSeconds, 10)
        XCTAssertLessThanOrEqual(settings.autopilot.targetLUFS, -6)
    }

    func testStoreSavesAndLoadsAutopilotSettings() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b4-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = StudioSettingsStore(storageURL: url)
        var settings = StudioSettings()
        settings.autopilot.style = .classic
        settings.autopilot.arc = .build
        store.save(settings)
        let loaded = StudioSettingsStore(storageURL: url).load()
        XCTAssertEqual(loaded.autopilot.style, .classic)
        XCTAssertEqual(loaded.autopilot.arc, .build)
    }
}
