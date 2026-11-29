import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

final class SecretStoreTests: XCTestCase {
    private var store: CredentialManagerSecretStore!
    private let testService = "Lyra.Test." + UUID().uuidString.lowercased().prefix(8)
    private let accounts: [AISecretAccount] = [.youtubeDataAPI, .lastFM, .aiProvider(.anthropic)]

    override func setUp() {
        store = CredentialManagerSecretStore(service: testService)
    }

    override func tearDown() {
        for account in accounts { try? store.setSecret(nil, for: account) }
    }

    func testWriteReadOverwriteAndDeleteRoundTrip() throws {
        let account = AISecretAccount.youtubeDataAPI
        XCTAssertNil(store.secret(for: account))
        XCTAssertFalse(store.hasSecret(for: account))

        try store.setSecret("  dummy-secret-value-123  ", for: account)
        XCTAssertEqual(store.secret(for: account), "dummy-secret-value-123", "stored trimmed")
        XCTAssertTrue(store.hasSecret(for: account))

        try store.setSecret("dummy-secret-value-456", for: account)
        XCTAssertEqual(store.secret(for: account), "dummy-secret-value-456", "overwrite")

        try store.setSecret("   ", for: account)   // blank removes, like the Keychain store
        XCTAssertNil(store.secret(for: account))
        XCTAssertFalse(store.hasSecret(for: account))
        XCTAssertNoThrow(try store.setSecret(nil, for: account), "deleting a missing credential is not an error")
    }

    func testAccountsAreSeparateAndUnicodeSurvives() throws {
        try store.setSecret("one", for: .lastFM)
        try store.setSecret("zwei-ሰላም-ключ", for: .aiProvider(.anthropic))
        XCTAssertEqual(store.secret(for: .lastFM), "one")
        XCTAssertEqual(store.secret(for: .aiProvider(.anthropic)), "zwei-ሰላም-ключ")
        XCTAssertNil(store.secret(for: .youtubeDataAPI))
    }

    func testTargetNamesFollowLyraService() {
        XCTAssertEqual(store.targetName(.lastFM), "Lyra/\(testService)/lastfm")
        XCTAssertEqual(CredentialManagerSecretStore.defaultService, "com.glassdeck.studio.ai")
    }

    func testOversizedValueIsRefusedWithoutLeakingIt() {
        let huge = String(repeating: "x", count: 3000)
        XCTAssertThrowsError(try store.setSecret(huge, for: .lastFM)) { error in
            XCTAssertFalse("\(error)".contains("xxxx"))
        }
    }

    func testInMemoryStoreMatchesTheContract() throws {
        let memory = InMemorySecretStore()
        try memory.setSecret(" k ", for: .lastFM)
        XCTAssertEqual(memory.secret(for: .lastFM), "k")
        XCTAssertTrue(memory.hasSecret(for: .lastFM))
        try memory.setSecret(nil, for: .lastFM)
        XCTAssertFalse(memory.hasSecret(for: .lastFM))
    }
}

final class PreferencesPersistenceTests: XCTestCase {
    /// UserDefaults (swift-corelibs, a plist in %LOCALAPPDATA%) must keep values across process exits: one
    /// process writes, another reads.
    func testUserDefaultsSurviveAProcessExit() throws {
        let exe = try fakeAgentURL()
        let suite = "lyra.persist.test." + UUID().uuidString.lowercased().prefix(8)
        defer {
            if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] {
                try? FileManager.default.removeItem(atPath: local + "\\" + suite + ".plist")
            }
        }
        func run(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = exe
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        XCTAssertEqual(try run(["--defaults-get", suite, "lyra.tutorial.lastVoice"]), "<nil>")
        _ = try run(["--defaults-set", suite, "lyra.tutorial.lastVoice", "male"])
        XCTAssertEqual(try run(["--defaults-get", suite, "lyra.tutorial.lastVoice"]), "male")
    }

    func testDefaultPreferencesUseTheLyraSuite() {
        let defaults = StudioEnvironment.defaultPreferences()
        let key = "lyra.test.\(UUID().uuidString.lowercased().prefix(8))"
        defaults.set("x", forKey: key)
        XCTAssertEqual(StudioEnvironment.defaultPreferences().string(forKey: key), "x")
        defaults.removeObject(forKey: key)
        XCTAssertNil(defaults.string(forKey: key))
    }

    func testWindowsPathsLiveUnderAppDataAndLocalAppData() {
        let env = ProcessInfo.processInfo.environment
        XCTAssertTrue(LyraWinPaths.settings.path.replacingOccurrences(of: "/", with: "\\")
            .hasPrefix((env["APPDATA"] ?? "").replacingOccurrences(of: "/", with: "\\")))
        XCTAssertTrue(LyraWinPaths.caches.path.replacingOccurrences(of: "/", with: "\\")
            .hasPrefix((env["LOCALAPPDATA"] ?? "").replacingOccurrences(of: "/", with: "\\")))
        XCTAssertEqual(LyraWinPaths.settings.lastPathComponent, "Lyra")
    }
}

final class ObservationTests: XCTestCase {
    func testPublishedFiresObjectWillChangeBeforeTheValueChangesAndSinkGetsTheNewValue() async {
        await MainActor.run {
        let model = TransitionVisualModel()
        var willChange = 0
        var seen: [Double] = []
        let c1 = model.objectWillChange.sink { willChange += 1 }
        let c2 = model.$state.sink { value in seen.append(value?.progress ?? -1) }
        XCTAssertEqual(seen, [-1], "subscribing delivers the current value")
        model.state = TransitionVisualState(crossfader: 0, faderA: 1, faderB: 0, progress: 0.5)
        XCTAssertEqual(willChange, 1)
        XCTAssertEqual(seen, [-1, 0.5])
        c1.cancel(); c2.cancel()
        model.state = nil
        XCTAssertEqual(willChange, 1, "cancelled subscribers hear nothing")
        }
    }

    func testMapAndRemoveDuplicatesOperators() async {
        await MainActor.run {
        let model = TransitionVisualModel()
        var values: [Bool] = []
        let token = model.$state.map { $0 != nil }.removeDuplicates().sink { values.append($0) }
        model.state = TransitionVisualState(crossfader: 0, faderA: 1, faderB: 0, progress: 0.1)
        model.state = TransitionVisualState(crossfader: 0, faderA: 1, faderB: 0, progress: 0.2)
        model.state = nil
        XCTAssertEqual(values, [false, true, false])
        token.cancel()
        }
    }

    func testViewModelPublishesChanges() async {
        let box = Sandbox(); defer { box.cleanUp() }
        await MainActor.run {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        var changes = 0
        let token = model.objectWillChange.sink { changes += 1 }
        model.statusMessage = "hello"
        model.isCompactMode = true
        XCTAssertEqual(changes, 2)
        token.cancel()
        }
    }
}

final class SmallPortedPiecesTests: XCTestCase {
    func testColorThemesKeepTheMacPalette() {
        XCTAssertEqual(StudioColorTheme.allCases.map(\.rawValue), ["Prism Neon", "Cyber Sunset", "Emerald Pulse"])
        XCTAssertEqual(StudioColorTheme.prismNeon.accent(for: .a), StudioRGB(red: 0.48, green: 0.72, blue: 0.98))
        XCTAssertEqual(StudioColorTheme.cyberSunset.secondary(for: .b), StudioRGB(red: 0.48, green: 0.46, blue: 0.66))
    }

    func testQueueIntakeFilenameParts() async {
        await MainActor.run {
        let a = QueueIntake.filenameParts(URL(fileURLWithPath: "C:/Music/Aster Aweke - Kuku Sebeta.mp3"))
        XCTAssertEqual(a.artist, "Aster Aweke")
        XCTAssertEqual(a.title, "Kuku Sebeta")
        let b = QueueIntake.filenameParts(URL(fileURLWithPath: "C:/Music/just a name.wav"))
        XCTAssertEqual(b.artist, "")
        XCTAssertEqual(b.title, "just a name")
        let c = QueueIntake.filenameParts(URL(fileURLWithPath: "C:/Music/A - B - C.mp3"))
        XCTAssertEqual(c.artist, "A")
        XCTAssertEqual(c.title, "B - C")
        XCTAssertEqual(QueueIntake.arcName(.peakThenCool), "peak then cool")
        }
    }

    func testMIDITargetsKeepTheirContract() {
        XCTAssertEqual(MIDIControlTarget.allCases.count, 20)
        XCTAssertTrue(MIDIControlTarget.deckAPlay.isTrigger)
        XCTAssertFalse(MIDIControlTarget.crossfader.isTrigger)
        XCTAssertEqual(MIDIControlTarget.deckAEQLow.consoleAction, .eqFilter)
        XCTAssertNil(MIDIControlTarget.crossfader.consoleAction)
    }

    func testNullMIDILearnModeBehavesLikeTheMac() async {
        await MainActor.run {
        let midi = NullMIDIController()
        midi.beginLearn(target: .crossfader)
        XCTAssertEqual(midi.learningTarget, .crossfader)
        XCTAssertEqual(midi.lastMIDIActivity, "Learning Crossfader — move a control…")
        midi.cancelLearn()
        XCTAssertNil(midi.learningTarget)
        }
    }

    func testCastStubIsInertButKeepsTheSurface() async {
        await MainActor.run {
        let cast = GoogleCastManager()
        let device = CastDevice(id: "1", name: "TV", model: "m", host: "h", port: 8009)
        cast.renameDevice(device, to: "  Lounge  ")
        XCTAssertEqual(cast.displayName(for: device), "Lounge")
        cast.renameDevice(device, to: "")
        XCTAssertEqual(cast.displayName(for: device), "TV")
        cast.startDiscovery(); cast.stopCasting()
        XCTAssertNil(cast.activeDevice)
        }
    }
}

/// `LYRA_DATA_DIR` moves the app's own data files; without it they stay in LyraCore's application-support folder.
final class DataLocationTests: XCTestCase {
    func testOverrideReplacesTheApplicationSupportFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-data-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let env = [LyraDataLocation.environmentVariable: folder.path]
        XCTAssertEqual(LyraDataLocation.override(environment: env)?.path, folder.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), "created on first use")
        XCTAssertEqual(LyraDataLocation.file("queue.json", environment: env).path, folder.appendingPathComponent("queue.json").path)
    }

    func testNoOverrideKeepsTheNormalLocation() {
        for env in [[:], [LyraDataLocation.environmentVariable: ""], [LyraDataLocation.environmentVariable: "   "]] as [[String: String]] {
            XCTAssertNil(LyraDataLocation.override(environment: env))
            XCTAssertEqual(LyraDataLocation.file("settings.json", environment: env).path,
                           LyraPaths.applicationSupport.appendingPathComponent("settings.json").path)
        }
    }
}
