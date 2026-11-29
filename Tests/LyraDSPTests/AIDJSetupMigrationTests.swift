import XCTest
@testable import LyraCore

/// The merged AI DJ's setup storage: "Keep playing" becomes "When the queue ends", AutopilotSettings are the "Mixing"
/// part of the setup, "What to play" is new. Old settings files must migrate without dropping any stored value.
final class AIDJSetupMigrationTests: XCTestCase {
    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    // MARK: Version stamp

    func testCodeBuiltSettingsAreAlreadyCurrentAndMigrationIsTheIdentity() {
        let settings = StudioSettings()
        XCTAssertEqual(settings.aiDJ.setupVersion, AIDJSetupMigration.currentVersion)
        XCTAssertEqual(AIDJSetupMigration.migrated(settings), settings)
        var edited = settings
        edited.autopilot.style = .variety
        edited.aiDJ.source = .pickForMe
        XCTAssertEqual(AIDJSetupMigration.migrated(edited), edited)
    }

    func testAFileWithoutTheVersionDecodesToTheCurrentOne() throws {
        let old = try decode(#"{"autoPlayOnLoad": true, "aiDJ": {"sessionTokenCap": 123}}"#)
        XCTAssertEqual(old.aiDJ.setupVersion, AIDJSetupMigration.currentVersion)
        XCTAssertEqual(old.aiDJ.sessionTokenCap, 123)
        XCTAssertTrue(old.autoPlayOnLoad)
    }

    func testMigratingFromVersionZeroStampsTheVersionAndNothingElse() {
        var settings = StudioSettings()
        settings.aiDJ.setupVersion = 0
        settings.autopilot.style = .classic
        settings.autopilot.continueWhenQueueEnds = false
        let migrated = AIDJSetupMigration.migrated(settings)
        XCTAssertEqual(migrated.aiDJ.setupVersion, AIDJSetupMigration.currentVersion)
        var expected = settings
        expected.aiDJ.setupVersion = AIDJSetupMigration.currentVersion
        XCTAssertEqual(migrated, expected)
    }

    func testMigrationIsIdempotent() {
        var settings = StudioSettings()
        settings.aiDJ.setupVersion = 0
        let once = AIDJSetupMigration.migrated(settings)
        XCTAssertEqual(AIDJSetupMigration.migrated(once), once)
    }

    func testAFileFromANewerBuildIsLeftAlone() throws {
        let newer = try decode(#"{"aiDJ": {"setupVersion": 99, "source": "pickForMe"}, "autopilot": {"continueWhenQueueEnds": false}}"#)
        XCTAssertEqual(newer.aiDJ.setupVersion, 99)
        XCTAssertEqual(newer.aiDJ.source, .pickForMe)
        var settings = StudioSettings()
        settings.aiDJ.setupVersion = 99
        XCTAssertEqual(AIDJSetupMigration.migrated(settings).aiDJ.setupVersion, 99)
    }

    // MARK: Keep playing -> When the queue ends

    func testKeepPlayingFalseBecomesStop() throws {
        let settings = try decode(#"{"autopilot": {"continueWhenQueueEnds": false}}"#)
        XCTAssertEqual(AIDJSetup(settings: settings).whenQueueEnds, .stop)
    }

    func testKeepPlayingTrueBecomesKeepGoing() throws {
        let settings = try decode(#"{"autopilot": {"continueWhenQueueEnds": true}}"#)
        XCTAssertEqual(AIDJSetup(settings: settings).whenQueueEnds, .keepGoing)
    }

    func testAMissingKeepPlayingKeyMeansKeepGoing() throws {
        XCTAssertEqual(AIDJSetup(settings: try decode(#"{"autopilot": {"style": "classic"}}"#)).whenQueueEnds, .keepGoing)
        XCTAssertEqual(AIDJSetup(settings: try decode("{}")).whenQueueEnds, .keepGoing)
        XCTAssertEqual(AIDJSetup(settings: try decode(#"{"autopilot": {"continueWhenQueueEnds": "maybe"}}"#)).whenQueueEnds,
                       .keepGoing, "a damaged value falls back to the default, not to stop")
    }

    func testTheSetupIsTheSourceOfTruthForTheReadableOldKey() {
        var settings = StudioSettings()
        var setup = AIDJSetup(settings: settings)
        XCTAssertEqual(setup.whenQueueEnds, .keepGoing, "owner decision: keep going by default")
        setup.whenQueueEnds = .stop
        settings = setup.applied(to: settings)
        XCTAssertFalse(settings.autopilot.continueWhenQueueEnds, "old code paths read the same switch")
        setup.whenQueueEnds = .keepGoing
        XCTAssertTrue(setup.applied(to: settings).autopilot.continueWhenQueueEnds)
    }

    // MARK: Autopilot settings carry over

    func testEveryAutopilotSettingSurvivesDecodeMigrateEncodeDecode() throws {
        let old = """
        {"autopilot": {"style": "variety", "arc": "peakThenCool", "preferredLengthBeats": 16, "smartOrderOnStart": true,
         "localSyncRange": 0.05, "prerollSeconds": 60, "targetLUFS": -12, "continueWhenQueueEnds": false,
         "skipSilence": false, "tempoMode": "holdNative"}}
        """
        let settings = try decode(old)
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        for candidate in [settings, back, AIDJSetupMigration.migrated(back)] {
            let a = candidate.autopilot
            XCTAssertEqual(a.style, .variety)
            XCTAssertEqual(a.arc, .peakThenCool)
            XCTAssertEqual(a.preferredLengthBeats, 16)
            XCTAssertTrue(a.smartOrderOnStart)
            XCTAssertEqual(a.localSyncRange, 0.05, accuracy: 1e-9)
            XCTAssertEqual(a.prerollSeconds, 60)
            XCTAssertEqual(a.targetLUFS, -12)
            XCTAssertFalse(a.continueWhenQueueEnds)
            XCTAssertFalse(a.skipSilence)
            XCTAssertEqual(a.tempoMode, .holdNative)
        }
        let setup = AIDJSetup(settings: settings)
        XCTAssertEqual(setup.mixing, AIDJMixingSetup(style: .variety, blendBeats: 16, tempoMode: .holdNative, arc: .peakThenCool))
    }

    func testTheAIDJBlockKeepsEverythingStored() throws {
        let old = """
        {"aiDJ": {"provider": {"kind": "anthropic", "baseURL": "https://api.anthropic.com/v1", "model": "m"},
         "lastRequest": {"genre": "rock", "mode": "coPilot", "vibe": "wedding", "lengthMinutes": 90, "eraBias": 0.5,
         "styleBias": -0.5, "allowExplicit": false},
         "sessionTokenCap": 5000, "coPilotTimeout": "playMyQueue", "keyLockDuringSets": false}}
        """
        let settings = try decode(old)
        XCTAssertEqual(settings.aiDJ.provider, AIProviderConfig(kind: .anthropic, baseURL: "https://api.anthropic.com/v1", model: "m"))
        XCTAssertEqual(settings.aiDJ.lastRequest.genre, .rock)
        XCTAssertEqual(settings.aiDJ.lastRequest.mode, .coPilot)
        XCTAssertEqual(settings.aiDJ.lastRequest.vibe, "wedding")
        XCTAssertEqual(settings.aiDJ.lastRequest.lengthMinutes, 90)
        XCTAssertFalse(settings.aiDJ.lastRequest.allowExplicit)
        XCTAssertEqual(settings.aiDJ.sessionTokenCap, 5000)
        XCTAssertEqual(settings.aiDJ.coPilotTimeout, .playMyQueue)
        XCTAssertFalse(settings.aiDJ.keyLockDuringSets)
        XCTAssertEqual(settings.aiDJ.source, .yourQueue, "old files played the queue: AUTO")
        XCTAssertEqual(AIDJSetup(settings: settings).request, settings.aiDJ.lastRequest)
    }

    func testOldFilesKeepEveryOtherSetting() throws {
        let old = """
        {"defaultStartOffsetSeconds": 12, "autoPlayOnLoad": true, "interfaceMode": "lite", "syncMode": "tempo",
         "tutorialVoice": "male", "platterShowsAlbumArt": true, "autopilot": {"continueWhenQueueEnds": false}}
        """
        let settings = try decode(old)
        XCTAssertEqual(settings.defaultStartOffsetSeconds, 12)
        XCTAssertTrue(settings.autoPlayOnLoad)
        XCTAssertEqual(settings.interfaceMode, .lite)
        XCTAssertEqual(settings.syncMode, .tempo)
        XCTAssertTrue(settings.platterShowsAlbumArt)
        XCTAssertFalse(settings.autopilot.continueWhenQueueEnds)
        XCTAssertEqual(settings.waveform, WaveformDisplaySettings())
    }

    func testADamagedAIDJBlockResetsOnlyItself() throws {
        let settings = try decode(#"{"aiDJ": "garbage", "autopilot": {"style": "cut"}, "autoPlayOnLoad": true}"#)
        XCTAssertEqual(settings.aiDJ, AIDJSettings())
        XCTAssertEqual(settings.autopilot.style, .cut)
        XCTAssertTrue(settings.autoPlayOnLoad)
        XCTAssertEqual(settings.aiDJ.setupVersion, AIDJSetupMigration.currentVersion)
    }

    // MARK: What to play

    func testWhatToPlayDefaultsToMyQueueAndIgnoresUnknownValues() throws {
        XCTAssertEqual(AIDJSetup(settings: StudioSettings()).source, .yourQueue)
        XCTAssertEqual(try decode(#"{"aiDJ": {"source": "pickForMe"}}"#).aiDJ.source, .pickForMe)
        XCTAssertEqual(try decode(#"{"aiDJ": {"source": "somethingNew"}}"#).aiDJ.source, .yourQueue)
        XCTAssertEqual(try decode(#"{"aiDJ": {"source": 7}}"#).aiDJ.source, .yourQueue)
    }

    func testTheSetupRoundTripsThroughTheSettings() {
        var settings = StudioSettings()
        settings.autopilot.skipSilence = false
        settings.autopilot.targetLUFS = -14
        let setup = AIDJSetup(source: .pickForMe,
                              request: AIDJSessionRequest(genre: .dance, mode: .coPilot, vibe: "peak", lengthMinutes: 45),
                              mixing: AIDJMixingSetup(style: .crossfade, blendBeats: 64, tempoMode: .sync, arc: .build),
                              whenQueueEnds: .stop)
        let stored = setup.applied(to: settings)
        XCTAssertEqual(AIDJSetup(settings: stored), setup)
        // Only the fields the setup owns changed.
        XCTAssertFalse(stored.autopilot.skipSilence)
        XCTAssertEqual(stored.autopilot.targetLUFS, -14)
        XCTAssertEqual(stored.aiDJ.provider, settings.aiDJ.provider)
        XCTAssertEqual(stored.aiDJ.setupVersion, settings.aiDJ.setupVersion)
        // And it survives a JSON round trip.
        let back = try? JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(stored))
        XCTAssertEqual(back.map(AIDJSetup.init(settings:)), setup)
    }

    func testBlendChoicesPickTheNearestPanelValueWithoutRewritingTheStoredOne() {
        XCTAssertEqual(AIDJMixingSetup.blendChoices, [8, 16, 32, 64])
        XCTAssertEqual(AIDJMixingSetup.nearestBlendChoice(to: 20), 16)
        XCTAssertEqual(AIDJMixingSetup.nearestBlendChoice(to: 33), 32)
        XCTAssertEqual(AIDJMixingSetup.nearestBlendChoice(to: 4000), 64)
        XCTAssertEqual(AIDJMixingSetup.nearestBlendChoice(to: .nan), 32)
        var settings = StudioSettings()
        settings.autopilot.preferredLengthBeats = 24
        XCTAssertEqual(AIDJSetup(settings: settings).mixing.blendBeats, 24, "the odd stored length is shown as stored")
        XCTAssertEqual(AIDJSetup(settings: settings).applied(to: settings).autopilot.preferredLengthBeats, 24)
    }

    // MARK: The store on disk

    func testAnOldSettingsFileOnDiskLoadsMigratedAndSavesWithTheNewKeys() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-e1-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"{"autoPlayOnLoad": true, "autopilot": {"style": "classic", "arc": "build", "continueWhenQueueEnds": false}}"#
        try Data(old.utf8).write(to: url)
        let store = StudioSettingsStore(storageURL: url)
        let loaded = store.load()
        XCTAssertEqual(loaded.aiDJ.setupVersion, AIDJSetupMigration.currentVersion)
        XCTAssertEqual(AIDJSetup(settings: loaded).whenQueueEnds, .stop)
        XCTAssertEqual(loaded.autopilot.style, .classic)
        store.save(loaded)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"setupVersion\""))
        XCTAssertTrue(text.contains("\"source\""))
        XCTAssertTrue(text.contains("\"continueWhenQueueEnds\""), "the old key stays readable for older builds")
        XCTAssertEqual(store.load(), loaded)
    }

    func testNoSecretsAreEverWrittenToTheSettings() throws {
        var settings = StudioSettings()
        settings.aiDJ.provider = AIProviderConfig(kind: .openAI, baseURL: "", model: "gpt")
        let text = String(data: try JSONEncoder().encode(settings), encoding: .utf8) ?? ""
        for forbidden in ["apiKey", "api_key", "secret", "token\":", "password"] {
            XCTAssertFalse(text.lowercased().contains(forbidden.lowercased()), forbidden)
        }
    }

    func testQueueEndBehaviorCodesAsItsName() throws {
        XCTAssertEqual(AIDJQueueEndBehavior.keepGoing.rawValue, "keepGoing")
        XCTAssertEqual(AIDJQueueEndBehavior.stop.rawValue, "stop")
        XCTAssertEqual(AIDJQueueEndBehavior.allCases.count, 2)
        XCTAssertEqual(AIDJSourceKind.allCases.map(\.rawValue), ["yourQueue", "pickForMe"])
    }
}
