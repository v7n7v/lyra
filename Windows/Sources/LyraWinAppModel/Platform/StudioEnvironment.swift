import Foundation
import LyraCore
import LyraWinAudio

/// Everything the view model reaches outside itself through, so tests (and the app host) can swap it.
///
/// The defaults are the real app: LyraCore's stores at their usual places, the Windows Credential Manager,
/// the real audio engine, no-op MIDI and Cast, and helper executables next to the app executable.
/// `StudioEnvironment.isolated(directory:)` is the sandbox the tests use.
@MainActor
public struct StudioEnvironment {
    public var engine: DualDeckAudioEngine
    public var cueStore: CueStore
    public var settingsStore: StudioSettingsStore
    public var queueStorageURL: URL
    public var secretStore: any SecretStore
    public var midi: any MIDIControlling
    public var cast: GoogleCastManager
    /// The Mac's `UserDefaults.standard` use: the last tutorial voice and the saved tutorial progress.
    public var defaults: UserDefaults
    /// The helper executable for a deck (`--deck A|B` is appended by the view model); nil when missing.
    public var agentExecutable: (DeckID) -> URL?
    /// Plays Learn Lyra narration; nil = the platform default (winmm on Windows).
    public var narrationPlayer: (any NarrationClipPlayer)?
    /// Folder of narration recordings (`<voice folder>/<id>.m4a`); nil = search next to the executable and upward.
    public var narrationRoot: URL?
    /// The Sounds library: bundled sounds plus the imports, with Media Foundation reading the length of an import.
    public var soundCatalog: SoundCatalog = StudioEnvironment.defaultSoundCatalog()
    /// False: `start()` leaves the audio output stopped (tests drive the engine themselves). Always true in the app.
    public var startsAudioOutput = true
    /// False: `start()` creates no IPC servers and spawns no deck helpers. Always true in the app.
    public var runsDeckHelpers = true
    /// False in the sandbox: no WebView2 runtime check before spawning helpers, no endpoint-mute crash recovery.
    /// Always true in the app.
    public var checksWebView2Runtime = true
    /// Test seams for the first-run problems: `LYRA_SIMULATE_NO_AUDIO_DEVICE=1` makes `start()` behave as if the audio
    /// output could not be opened; `LYRA_SIMULATE_NO_WEBVIEW2=1` as if the WebView2 runtime were not installed.
    public var simulatesNoAudioDevice = ProcessInfo.processInfo.environment["LYRA_SIMULATE_NO_AUDIO_DEVICE"] == "1"
    public var simulatesNoWebView2 = ProcessInfo.processInfo.environment["LYRA_SIMULATE_NO_WEBVIEW2"] == "1"

    public init(
        engine: DualDeckAudioEngine = .windows(),
        cueStore: CueStore = CueStore(storageURL: LyraDataLocation.file("library_memory.json")),
        settingsStore: StudioSettingsStore = StudioSettingsStore(storageURL: LyraDataLocation.file("settings.json")),
        queueStorageURL: URL = LyraDataLocation.file("queue.json"),
        secretStore: any SecretStore = StudioEnvironment.defaultSecretStore(),
        midi: any MIDIControlling = WinMMMIDIController(bindingsURL: LyraDataLocation.file("midi_bindings.json")),
        cast: GoogleCastManager = GoogleCastManager(),
        defaults: UserDefaults = StudioEnvironment.defaultPreferences(),
        agentExecutable: @escaping (DeckID) -> URL? = StudioEnvironment.defaultAgentExecutable,
        narrationPlayer: (any NarrationClipPlayer)? = nil,
        narrationRoot: URL? = nil
    ) {
        self.engine = engine
        self.cueStore = cueStore
        self.settingsStore = settingsStore
        self.queueStorageURL = queueStorageURL
        self.secretStore = secretStore
        self.midi = midi
        self.cast = cast
        self.defaults = defaults
        self.agentExecutable = agentExecutable
        self.narrationPlayer = narrationPlayer
        self.narrationRoot = narrationRoot
    }

    /// The app's preferences (the Mac's `UserDefaults.standard`): the suite "Lyra", which swift-corelibs-foundation
    /// keeps in `%LOCALAPPDATA%\Lyra.plist` (persisting across runs; verified by a test). A fixed suite keeps
    /// the file name independent of the executable's name, unlike `.standard`.
    /// With `LYRA_DATA_DIR` set the suite is named after that folder, so the user's real preferences are not shared.
    public nonisolated static func defaultPreferences() -> UserDefaults {
        if let folder = LyraDataLocation.override() {
            return UserDefaults(suiteName: "lyra.datadir." + folder.lastPathComponent) ?? .standard
        }
        return UserDefaults(suiteName: "Lyra") ?? .standard
    }

    /// The Windows Credential Manager store (the Mac's Keychain); in memory only with `LYRA_DATA_DIR` set.
    public nonisolated static func defaultSecretStore() -> any SecretStore {
        LyraDataLocation.override() != nil ? InMemorySecretStore() : KeychainStore()
    }

    /// The Sounds library: `<exe folder>\Sounds` (the installed app) or the repository's `Assets/Sounds` (unbundled),
    /// the imports in `Sounds` inside the data folder.
    public nonisolated static func defaultSoundCatalog() -> SoundCatalog {
        SoundCatalog.windows(resourcesDirectory: soundResourcesFolder(), importDirectory: LyraDataLocation.file("Sounds"))
    }

    /// The folder that holds `Sounds/catalog.json`: next to the executable, else `Assets` found by walking up from the
    /// executable and the current directory; nil when there is none (no bundled sounds).
    public nonisolated static func soundResourcesFolder() -> URL? {
        let fm = FileManager.default
        var roots: [URL] = []
        if let executable = Bundle.main.executableURL { roots.append(executable.deletingLastPathComponent()) }
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true))
        for root in roots where fm.fileExists(atPath: root.appendingPathComponent("Sounds/catalog.json").path) { return root }
        for root in roots {
            var directory = root.standardizedFileURL
            for _ in 0..<12 {
                let assets = directory.appendingPathComponent("Assets", isDirectory: true)
                if fm.fileExists(atPath: assets.appendingPathComponent("Sounds/catalog.json").path) { return assets }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }

    /// Dev and screenshots: reads the bundled sounds (`Assets/Sounds` of the repository) in a sandbox, which has none
    /// of its own. The imports stay where the sandbox put them.
    public mutating func usesBundledSounds() {
        soundCatalog = SoundCatalog.windows(resourcesDirectory: StudioEnvironment.soundResourcesFolder(),
                                            importDirectory: soundCatalog.importDirectory)
    }

    /// `LyraAgentA.exe` / `LyraAgentB.exe` in the folder of the running executable (the app's own folder).
    public nonisolated static func defaultAgentExecutable(_ deck: DeckID) -> URL? {
        let name = "LyraAgent\(deck.rawValue).exe"
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// A self-contained environment under `directory`: its own settings, cues, queue, preferences, in-memory
    /// secrets, no-op MIDI and Cast; no audio output and no deck helpers unless asked for (`runsDeckHelpers`
    /// with an `agentExecutable`). Nothing outside `directory` is read or written (apart from what LyraCore
    /// keeps in its own fixed locations).
    public static func isolated(
        directory: URL,
        engine: DualDeckAudioEngine = .windows(),
        secretStore: any SecretStore = InMemorySecretStore(),
        agentExecutable: @escaping (DeckID) -> URL? = { _ in nil },
        narrationPlayer: (any NarrationClipPlayer)? = nil,
        startsAudioOutput: Bool = false,
        runsDeckHelpers: Bool = false
    ) -> StudioEnvironment {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "lyra.isolated." + directory.lastPathComponent
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        var environment = StudioEnvironment(
            engine: engine,
            cueStore: CueStore(storageURL: directory.appendingPathComponent("library_memory.json")),
            settingsStore: StudioSettingsStore(storageURL: directory.appendingPathComponent("settings.json")),
            queueStorageURL: directory.appendingPathComponent("queue.json"),
            secretStore: secretStore,
            midi: NullMIDIController(),
            cast: GoogleCastManager(defaults: defaults, discovery: NullCastDiscovery()),
            defaults: defaults,
            agentExecutable: agentExecutable,
            narrationPlayer: narrationPlayer,
            narrationRoot: directory.appendingPathComponent("Narration", isDirectory: true)
        )
        environment.soundCatalog = SoundCatalog.windows(resourcesDirectory: nil,
                                                       importDirectory: directory.appendingPathComponent("Sounds", isDirectory: true))
        environment.startsAudioOutput = startsAudioOutput
        environment.runsDeckHelpers = runsDeckHelpers
        environment.checksWebView2Runtime = false
        return environment
    }
}
