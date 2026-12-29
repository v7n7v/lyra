import Combine
import CoreAudio
import Foundation
import QuartzCore
import LyraCore
import LyraDSP

// MARK: - Library tab

public enum LibraryTab: Hashable, Identifiable {
    case youtubeMusic
    case localFiles
    case history
    case queue
    /// A non-YouTube streaming service's Library browser (Phase D). Build one with
    /// `LibraryTab.streaming(_:)`, so YouTube Music always maps to `.youtubeMusic`.
    case service(StreamingService)

    /// The tab that browses `service` (YouTube Music keeps its original case).
    public static func streaming(_ service: StreamingService) -> LibraryTab {
        service == .youtubeMusic ? .youtubeMusic : .service(service)
    }

    /// The streaming service this tab browses; nil for Local Files, Mix History and Queue.
    public var streamingService: StreamingService? {
        switch self {
        case .youtubeMusic: return .youtubeMusic
        case .service(let service): return service
        case .localFiles, .history, .queue: return nil
        }
    }

    public var id: String {
        switch self {
        case .youtubeMusic: return "youtubeMusic"
        case .localFiles: return "localFiles"
        case .history: return "history"
        case .queue: return "queue"
        case .service(let service): return "service.\(service.rawValue)"
        }
    }
}

// MARK: - Per-deck UI state

public struct DeckUIState: Equatable {
    public let id: DeckID
    public var track: TrackMetadata?
    public var isPlaying: Bool = false
    public var currentTime: Double = 0
    public var duration: Double = 0
    public var playbackRate: Double = 1.0
    public var params: DeckChannelParams = DeckChannelParams()
    public var meter: DeckMeterSnapshot = DeckMeterSnapshot()
    public var waveformHistory: [WaveformSlice]
    public var localOverview: LocalTrackOverview? = nil
    public var learnedWaveform: [WaveformSlice]? = nil
    /// Full-resolution waveform (overhaul C7; E3 fills it, the stage reads it). nil until analysed or learned.
    public var waveform: WaveformData? = nil
    public var hotCues: [Int: HotCue] = [:]
    public var manualBPM: Double? = nil
    public var isAgentConnected: Bool = false
    public var isTapActive: Bool = false
    public var isShowingAgentWindow: Bool = false
    /// Half/double-time correction for the loaded track (M1): 0.5, 1 or 2. A tapped tempo is never scaled.
    public var tempoMultiplier: Double = 1
    /// The user's exact tempo for the loaded track (M7 BPM nudge / whole number); wins over the
    /// corrected analysis but not over a tapped tempo.
    public var bpmOverride: Double? = nil
    /// The user's mix-in / mix-out points for the loaded track (M7), nil when none.
    public var songRange: SongRange? = nil
    /// The beat tracker's raw tempo for the loaded track (stored or live grid), refreshed with the badges
    /// every 2 s. nil until a tempo is found.
    public var trackedBPM: Double? = nil

    /// The raw tempo the readout starts from. A file has a quick estimate at once; the beat tracker's reading, the one
    /// the song list shows, is more exact and takes over when it comes. Only when both mean the same tempo, though: the
    /// half and double corrections are relative to the estimate. A stream has the tracker's alone. nil when unknown.
    var rawBPM: Double? {
        let tracked = trackedBPM.flatMap { $0 > 0 ? $0 : nil }
        guard let estimate = track?.detectedBPM, estimate > 0 else { return tracked }
        if let tracked, abs(tracked / estimate - 1) < 0.03 { return tracked }
        return estimate
    }

    /// The tempo shown on the deck: a tap, else the user's exact tempo, else the corrected detection.
    /// 0 when nothing is known yet (the readout shows "—"; it used to show a made-up 124).
    public var displayBPM: Double {
        manualBPM ?? bpmOverride ?? ((rawBPM ?? 0) * tempoMultiplier)
    }
    /// The tempo you hear: the song's own, at the deck's speed. 0 while the song's own is unknown.
    public var heardBPM: Double { displayBPM * playbackRate }
    public var isLocalMode: Bool { if case .localFile = track?.source { return true }; return false }

    public init(id: DeckID) {
        self.id = id
        self.waveformHistory = Array(repeating: WaveformSlice(), count: 240)
    }

    // LocalTrackOverview is not Equatable, so equality compares identity of
    // the loaded overview by path/duration instead of the slices payload.
    public static func == (lhs: DeckUIState, rhs: DeckUIState) -> Bool {
        lhs.id == rhs.id
            && lhs.track == rhs.track
            && lhs.isPlaying == rhs.isPlaying
            && lhs.currentTime == rhs.currentTime
            && lhs.duration == rhs.duration
            && lhs.playbackRate == rhs.playbackRate
            && lhs.params == rhs.params
            && lhs.meter == rhs.meter
            && lhs.waveformHistory == rhs.waveformHistory
            && lhs.localOverview?.path == rhs.localOverview?.path
            && lhs.localOverview?.duration == rhs.localOverview?.duration
            && lhs.learnedWaveform == rhs.learnedWaveform
            && lhs.waveform == rhs.waveform
            && lhs.tempoMultiplier == rhs.tempoMultiplier
            && lhs.bpmOverride == rhs.bpmOverride
            && lhs.songRange == rhs.songRange
            && lhs.trackedBPM == rhs.trackedBPM
            && lhs.hotCues == rhs.hotCues
            && lhs.manualBPM == rhs.manualBPM
            && lhs.isAgentConnected == rhs.isAgentConnected
            && lhs.isTapActive == rhs.isTapActive
            && lhs.isShowingAgentWindow == rhs.isShowingAgentWindow
    }
}

// MARK: - View model

@MainActor
public final class StudioViewModel: ObservableObject {
    @Published public var deckA = DeckUIState(id: .a)
    @Published public var deckB = DeckUIState(id: .b)
    @Published public var masterParams = MasterMixerParams()
    @Published public var masterPeakLeft: Float = 0
    @Published public var masterPeakRight: Float = 0
    @Published public var outputDevices: [AudioDeviceInfo] = []
    @Published public var selectedMasterDeviceID: AudioDeviceID?
    @Published public var selectedCueDeviceID: AudioDeviceID?
    @Published public var isRecording: Bool = false
    @Published public var recordingDuration: Double = 0
    @Published public var lastRecordingURL: URL?
    /// The bigger song list: the decks fold into one line and the songs fill the window.
    @Published public var isListBig: Bool = false
    /// The service whose site the sign-in and the lessons last used (the song list follows a change).
    @Published public var selectedLibraryTab: LibraryTab = .youtubeMusic
    /// True while a one-shot "Mix now" (Autopilot off) is planning or running its transition.
    @Published public var isAutoTransitioning: Bool = false
    @Published public var history: [MixHistoryEntry] = []
    @Published public var localLibraryFiles: [URL] = []
    @Published public var statusMessage: String = "Press A or B on a song to play it"
    @Published public var colorTheme: StudioColorTheme = .prismNeon
    /// Decks whose "FX | XY Pad" switch a lesson has flipped to the pad (DeckView follows it; emptied when
    /// the lesson ends, which puts the rack back).
    @Published public var tutorialXYPadDecks: Set<DeckID> = []
    /// The lesson about the AI DJ's options shows them: open while its demo plays.
    @Published public var tutorialShowsAIDJOptions = false
    @Published public var activeStuntLabel: String? = nil
    @Published public var deckATapPID: Int32? = nil
    @Published public var deckBTapPID: Int32? = nil
    @Published public var isDraggingYouTubeTrack: Bool = false
    @Published public var draggedTrackTitle: String = ""
    @Published public var isYouTubeSignedIn: Bool = false
    /// Why a streaming site doesn't play a deck's song (nobody is signed in, its page changed).
    /// Cleared when a new track is loaded on the deck or the deck plays again.
    @Published public internal(set) var deckAdapterStatus: [DeckID: ConsoleWords.StreamProblem] = [:]
    /// Best-effort sign-in hint per non-YouTube service, from the Library's session cookies.
    @Published public internal(set) var serviceSignedIn: Set<StreamingService> = []
    @Published public var settings: StudioSettings
    /// Every sound in the Sounds library: the bundled ones, then the user's imports (StudioViewModel+SoundPads.swift).
    @Published public internal(set) var soundCatalogItems: [SoundItem] = []
    /// Sound pads bookkeeping (catalog, loads in flight, held pads); see StudioViewModel+SoundPads.swift.
    let soundPads = SoundPadRuntime()
    @Published public var showSettings: Bool = false
    /// The tab Settings opens on (`openSettings`).
    var settingsTab = SettingsTab.general

    public let telemetry = TelemetryStore()
    public let midiController = CoreMIDIController()
    public let castManager = GoogleCastManager()

    // Internal (not private) so the AutopilotDeckHost conformance in StudioViewModel+Autopilot.swift can drive them.
    let engine = DualDeckAudioEngine()
    let cueStore = CueStore()
    private let settingsStore = StudioSettingsStore()
    /// Dev hook only (LYRA_QA_INTERFACE_MODE): layout QA runs never write the user's settings file.
    private var settingsPersistenceDisabled = false

    // Autopilot (Phase B). `autopilot.host` is set by the AutopilotDeckHost conformance (B4).
    public let queue = QueueModel(storageURL: LyraPaths.applicationSupport.appendingPathComponent("queue.json"))
    public private(set) lazy var analysisService = AnalysisService(cueStore: cueStore, engine: engine)
    public private(set) lazy var autopilot: AutopilotController = {
        let controller = AutopilotController(queue: queue, settings: settings.autopilot)
        controller.analysis = analysisService
        return controller
    }()

    // AI DJ (M8). The session is built on first use (StudioViewModel+AIDJ.swift, B5); keys live in the Keychain (B1).
    let aiSecrets = KeychainStore()

    // MARK: Overhaul package stores (scaffold C0, FROZEN names)
    // One store per overhaul package, so builders never edit this file: each class lives in that package's own
    // StudioViewModel+<Package>.swift and only its owner adds members. See docs/plans/overhaul-ownership.md.

    /// E1: AI DJ merge bookkeeping (continuation state).
    public let aiDJMerge = AIDJMergeState()
    /// E2: the track index, crates and analysis on import.
    public let trackLibrary = TrackLibraryModel()
    /// E3: waveform analysis, cache and stream learning.
    public let waveforms = WaveformLibraryModel()
    /// Silent pre-scan of upcoming streams (StudioViewModel+PreScan.swift).
    public let preScan = PreScanCoordinator()
    /// The silent player that reads YouTube Music songs ahead (StudioViewModel+StreamScan.swift).
    let streamScan = StreamScanModel()
    /// How far the silent read-ahead is with each deck's song, in whole percent ("Reading ahead 43%"); nil when none runs.
    @Published public internal(set) var preScanProgress: [DeckID: Int] = [:]
    /// What is open on the console (StudioViewModel+Console.swift).
    public let console = ConsoleModel()
    /// U2: the header's transient status message.
    public let headerStatus = HeaderStatusModel()
    /// U4: lane zoom and hover readout.
    public let waveformStage = WaveformStageModel()
    /// U5: crate source, search text and filters.
    public let crateShell = CrateShellModel()
    public private(set) lazy var aiDJSession: AIDJSessionController = makeAIDJSession()
    /// AI DJ connection: a tiny test request runs when a key is saved, the provider changes, and at launch.
    @Published var aiDJConnection: AIDJConnectionStatus = .notConfigured
    /// Key lock on both decks (StudioViewModel+KeyLock.swift, B6).
    @Published public internal(set) var keyLockEnabled: Bool = false

    /// Mirror of `autopilot.isEnabled` (see `configureAutopilot`). Views observe this, never the
    /// controller's 10 Hz phase stream, so enabling/disabling is the only thing that redraws them.
    @Published public internal(set) var autopilotIsEnabled: Bool = false
    /// Track ID of the item autopilot will play next (drives the NEXT badge on the idle deck).
    @Published public internal(set) var autopilotNextTrackID: String? = nil
    /// Cached analysis of the track loaded on each deck (key/BPM badges). Updated rarely.
    @Published public internal(set) var deckAnalysis: [DeckID: TrackAnalysis] = [:]
    /// Development hook: forces the mixer's autopilot readout (LYRA_AUTOPILOT_PREVIEW). nil in normal use.
    @Published public internal(set) var autopilotReadoutPreview: AutopilotReadoutPreview? = nil

    // Autopilot host bookkeeping (used by StudioViewModel+Autopilot.swift).
    var autopilotOutgoingDeck: DeckID = .a
    var autopilotSavedCurve: CrossfaderCurve?
    /// What the on-screen crossfader and channel faders show while a transition runs (see +TransitionVisual).
    public let transitionVisual = TransitionVisualModel()
    /// Learn Lyra: lessons, "Show me" demos and progress. The view model performs its actions.
    public let tutorial = TutorialSession(lessons: TutorialCatalog.oneConsole)
    /// Reads Learn Lyra cards and captions with the recorded voice chosen in settings (the session holds it weakly).
    private(set) lazy var tutorialNarrator = TutorialVoiceNarrator(voice: { [weak self] in
        self?.settings.tutorialVoice ?? .off
    })
    /// What the tutorial performer remembers between actions (glide generation, settings snapshot, hooks).
    let tutorialRuntime = TutorialRuntime()
    var transitionVisualRecipe: (recipe: TransitionRecipe, outgoing: DeckID)?
    var transitionVisualTimer: Timer?
    var mixNowPressedAt: CFAbsoluteTime = 0
    var autopilotHostItems: [DeckID: QueueItem] = [:]
    var deckLoadGeneration: [DeckID: Int] = [.a: 0, .b: 0]
    /// Where the user put a song that waits, for the song of that `deckLoadGeneration` (`moveSong`, `chosenStart`).
    var waitingPlaces: [DeckID: (generation: Int, place: WaitingPlace)] = [:]
    /// Last agent playhead report per YouTube deck, to extrapolate between reports.
    var agentPlayheadStamp: [DeckID: (time: Double, rate: Double, at: CFTimeInterval)] = [:]
    /// Video ID the agent most recently reported per deck (load completion check).
    /// For a streaming deck this holds the service's own track ID (no key prefix).
    var agentReportedVideoID: [DeckID: String] = [:]
    /// Tells a report on the song before from the first ones of the song that was loaded just now.
    private var lateReport: [DeckID: LateReport] = [:]
    /// The newest session (cookies + web storage) the Library captured per service. Held in memory only,
    /// so a helper that connects after the capture (or restarts) can be brought up to date.
    private var sessionCache: [StreamingService: (cookies: [SerializableCookie], storage: [String: [String: String]])] = [:]
    /// The streaming track the Library page was last dragging, for drops whose payload carries no usable ID.
    private var lastStreamDrag: (service: StreamingService, trackID: String, title: String, at: Date)?
    var autopilotCancellables = Set<AnyCancellable>()
    var analysisRefreshTask: Task<Void, Never>?

    private var serverA: DeckIPCServer?
    private var serverB: DeckIPCServer?
    var agentProcessA: Process?
    var agentProcessB: Process?
    var agentPIDs: [DeckID: Int32] = [:]
    /// Crash recovery for the deck helpers (see StudioViewModel+AgentRecovery.swift).
    let agentRecovery = AgentRecoveryState()

    private var telemetryTask: Task<Void, Never>?
    private var stuntTask: Task<Void, Never>?
    private var stuntRestoreAction: (() -> Void)?
    private var handshakeTask: Task<Void, Never>?
    private var handshakeQueue: [DeckID] = []
    private var lastHandshakeAttempt: [DeckID: Date] = [:]
    var transportGraceUntil: [DeckID: Date] = [:]
    var lastPublishedPlayheadAt: [DeckID: Date] = [:]
    var basePlaybackRate: [DeckID: Double] = [.a: 1.0, .b: 1.0]
    var activePitchBend: [DeckID: Double] = [.a: 0.0, .b: 0.0]
    var liveDeckParams: [DeckID: DeckChannelParams] = [.a: DeckChannelParams(), .b: DeckChannelParams()]
    var liveMasterParams = MasterMixerParams()
    private var lastRateIPCSentAt: [DeckID: CFTimeInterval] = [:]
    private var lastRateUIPublishedAt: [DeckID: CFTimeInterval] = [:]
    private var tapTimes: [DeckID: [Date]] = [.a: [], .b: []]
    private var isStarted = false

    public init() {
        self.settings = settingsStore.load()
        console.openDrawers = Set(settings.openDeckDrawers)
        console.isToneOpen = settings.isToneDrawerOpen
        #if DEBUG || LYRA_DEV_HOOKS
        // LYRA_QA_FRESH=1 starts like a new install, LYRA_QA_FRESH=0 like one that has seen everything, in memory only:
        // settings are never saved during such a run.
        if let qa = ProcessInfo.processInfo.environment["LYRA_QA_FRESH"] {
            settingsPersistenceDisabled = true
            settings = StudioSettings()
            settings.interfaceModeChosen = qa == "0"
        }
        #endif
        tutorial.performer = self
        // The unattended showcase records pictures on a timer: it runs silent.
        if ProcessInfo.processInfo.environment["LYRA_TUTORIAL_SHOWCASE"] == nil {
            tutorial.narrator = tutorialNarrator
        }
        installTutorialObservers()
        midiController.onControlChange = { [weak self] target, value in
            Task { @MainActor [weak self] in
                self?.handleMIDIControl(target, value: value)
            }
        }
        midiController.onTrigger = { [weak self] target in
            Task { @MainActor [weak self] in
                self?.handleMIDITrigger(target)
            }
        }
    }

    deinit {
        telemetryTask?.cancel()
        stuntTask?.cancel()
        handshakeTask?.cancel()
    }

    // MARK: Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        do {
            try engine.start()
        } catch {
            statusMessage = "Lyra can't play sound: \(error.localizedDescription)"
        }
        liveDeckParams[.a] = deckA.params
        liveDeckParams[.b] = deckB.params
        liveMasterParams = masterParams
        engine.updateDeckParams(.a, deckA.params)
        engine.updateDeckParams(.b, deckB.params)
        engine.updateMasterParams(masterParams)

        // Stop deck helpers orphaned by a previous crash so they can't keep playing.
        for pid in ProcessTree.orphanedDeckHelpers() {
            kill(pid, SIGTERM)
        }

        startIPCServer(for: .a)
        startIPCServer(for: .b)
        spawnAgent(for: .a)
        spawnAgent(for: .b)

        refreshAudioDevices()
        purgeSampleSongsFromHistory()
        history = cueStore.recentHistory(limit: 100)
        startTelemetryLoop()

        castManager.attachEngine(engine)
        castManager.startDiscovery()
        configureAutopilot()
        startSoundPads()

        #if DEBUG || LYRA_DEV_HOOKS
        // Debug-only test hooks (compiled out of release builds):
        //   LYRA_AUTOLOAD_A / LYRA_AUTOLOAD_B=<audio file>  load + play a local file
        //   LYRA_QA_LOAD_PAUSED=1                                the autoloads load paused (silent screenshots
        //                                                        of loaded decks); LYRA_AUTOPLAY still presses play
        //   LYRA_AUTOPLAY=1                                      press play on loaded decks
        let env = ProcessInfo.processInfo.environment
        let autoloads = [(DeckID.a, "LYRA_AUTOLOAD_A"), (DeckID.b, "LYRA_AUTOLOAD_B")]
            .compactMap { deck, key in env[key].map { (deck, $0) } }
            .filter { FileManager.default.fileExists(atPath: $0.1) }
        //   LYRA_QUEUE=<entry>:<entry>:…    replace the queue; an entry is a local file path[|Title[|Artist]]
        //                                    or yt=<videoID>[|Title] for a YouTube track,
        //                                    am=<id>[|Title] for Apple Music, sp=<id>[|Title] for Spotify
        //   LYRA_AUTOPILOT_START=1           start autopilot once the queue is set
        //   LYRA_AUTOPILOT_SKIP_EVERY=<s>    call skipToNext() every s seconds (fast transition testing)
        //   LYRA_AUTOPILOT_LOG=1             log autopilot phase / plan changes to stderr
        if let list = env["LYRA_QUEUE"] {
            let items: [QueueItem] = list.split(separator: ":").map(String.init).compactMap { entry in
                if entry.hasPrefix("yt=") {
                    let parts = entry.dropFirst(3).split(separator: "|", maxSplits: 1).map(String.init)
                    guard let id = parts.first, Self.isValidYouTubeVideoID(id) else { return nil }
                    return QueueItem(source: .youtube(videoID: id), title: parts.count > 1 ? parts[1] : id,
                                     artist: "YouTube Music")
                }
                // am=<id>|Title (Apple Music) and sp=<id>|Title (Spotify): streaming tracks on other services.
                for (prefix, service) in [("am=", StreamingService.appleMusic), ("sp=", StreamingService.spotify)]
                where entry.hasPrefix(prefix) {
                    let parts = entry.dropFirst(prefix.count).split(separator: "|", maxSplits: 1).map(String.init)
                    guard let id = parts.first, service.isValidTrackID(id) else { return nil }
                    return QueueItem(source: .stream(service: service, trackID: id),
                                     title: parts.count > 1 ? parts[1] : id,
                                     artist: service.displayName)
                }
                let parts = entry.split(separator: "|").map(String.init)
                guard let path = parts.first, FileManager.default.fileExists(atPath: path) else { return nil }
                return QueueItem(source: .local(path: path),
                                 title: parts.count > 1 ? parts[1] : URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                                 artist: parts.count > 2 ? parts[2] : "Lyra Demo")
            }
            let startAutopilot = env["LYRA_AUTOPILOT_START"] != nil
            let skipEvery = env["LYRA_AUTOPILOT_SKIP_EVERY"].flatMap(Double.init)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self else { return }
                self.queue.clear()
                self.queue.append(items)
                if startAutopilot { self.autopilot.start() }
                if let every = skipEvery, every > 0 {
                    while true {
                        try? await Task.sleep(for: .seconds(every))
                        if self.autopilot.isEnabled { self.autopilot.skipToNext() }
                    }
                }
            }
        }
        //   LYRA_QA_STREAM_A / LYRA_QA_STREAM_B=<videoID>[|Title]   load a YouTube Music song on a deck, paused
        //   LYRA_QA_STREAM_PLAY=<s>          with it: master volume 0, and s seconds later press play (once the deck's
        //                                    player is tapped, so nothing is heard)
        //   LYRA_QA_STREAM_RATE=<rate>       with it: at this tempo
        for (deck, key) in [(DeckID.a, "LYRA_QA_STREAM_A"), (DeckID.b, "LYRA_QA_STREAM_B")] {
            guard let parts = env[key]?.split(separator: "|", maxSplits: 1).map(String.init), let id = parts.first,
                  Self.isValidYouTubeVideoID(id) else { continue }
            let playAfter = env["LYRA_QA_STREAM_PLAY"].flatMap(Double.init)
            if playAfter != nil { updateMasterParams { $0.masterVolume = 0; $0.cueVolume = 0 } }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                self?.loadYouTubeTrack(deck: deck, videoID: id, title: parts.count > 1 ? parts[1] : id, artist: "YouTube Music",
                                       artworkURL: nil, autoPlay: false)
                guard let playAfter else { return }
                try? await Task.sleep(for: .seconds(playAfter))
                guard let self, self.engine.isTapActive(for: deck), !self.isPlaying(deck) else { return }
                if let rate = env["LYRA_QA_STREAM_RATE"].flatMap(Double.init) { self.setPlaybackRateLive(deck, rate: rate, isFinal: true) }
                self.togglePlayPause(deck)
            }
        }
        //   LYRA_QA_STREAM_STEPS="9 A seek 60; 10 A play; 12 B load <videoID, am=<id>, sp=<id> or path>"   so many seconds
        //                                    after the start, and twice a second what both decks say
        if let steps = env["LYRA_QA_STREAM_STEPS"] {
            func log(_ line: String) { FileHandle.standardError.write(Data((String(format: "[steps] %.2f ", CACurrentMediaTime()) + line + "\n").utf8)) }
            for step in steps.split(separator: ";").map({ $0.split(separator: " ").map(String.init) }) {
                guard step.count >= 3, let after = Double(step[0]), let deck = DeckID(rawValue: step[1]) else { continue }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(after))
                    guard let self else { return }
                    log("-> " + step.dropFirst().joined(separator: " "))
                    switch step[2] {
                    case "play" where !self.isPlaying(deck), "pause" where self.isPlaying(deck): self.togglePlayPause(deck)
                    case "seek": self.seek(deck, to: Double(step.last ?? "") ?? 0)
                    case "load" where step.last?.hasPrefix("/") == true:
                        self.loadLocalFile(deck: deck, url: URL(fileURLWithPath: step.last ?? ""), autoPlay: false)
                    case "load" where step.last?.dropFirst(2).first == "=":
                        let id = String(step.last?.dropFirst(3) ?? "")
                        self.loadStreamTrack(deck: deck, service: step.last?.hasPrefix("sp") == true ? .spotify : .appleMusic, trackID: id,
                                             title: id, artist: "", artworkURL: nil, autoPlay: false)
                    case "load": self.loadYouTubeTrack(deck: deck, videoID: step.last ?? "", title: step.last ?? "", artist: "YouTube Music",
                                                       artworkURL: nil, autoPlay: false)
                    default: break
                    }
                }
            }
            Task { @MainActor [weak self] in
                while let self {
                    for deck in DeckID.allCases where self.deckState(deck).track != nil {
                        let head = self.telemetry.playhead(for: deck), meter = self.telemetry.meter(for: deck)
                        log(String(format: "%@ %@ %@ %.2f of %.1f level %.3f %@", deck.rawValue, self.deckState(deck).track?.id ?? "-",
                                   self.isPlaying(deck) ? "plays" : "waits", head.currentTime, head.duration, max(meter.peakLeft, meter.peakRight),
                                   self.deckAdapterStatus[deck]?.short ?? ""))
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        //   LYRA_QA_TAP_LOG=1                twice a second, for each playing stream deck: host time, the page's last
        //                                    report and its age, frames mixed, the tap reader's counters, and its level
        if env["LYRA_QA_TAP_LOG"] != nil {
            Task { @MainActor [weak self] in
                while let self {
                    for deck in DeckID.allCases where self.isPlaying(deck) && !self.deckState(deck).isLocalMode {
                        guard let stamp = self.agentPlayheadStamp[deck] else { continue }
                        let tap = self.engine.tapStreamStats(for: deck), now = CACurrentMediaTime()
                        let meter = self.telemetry.meter(for: deck)
                        let line = String(format: "[tap] %@ host %.4f page %.4f age %.4f frames %llu fill %ld ratio %.5f resyncs %ld underruns %ld dropped %ld level %.3f\n",
                                          deck.rawValue, now, stamp.time, now - stamp.at, self.engine.liveFrameCounter(for: deck),
                                          tap.fillFrames, tap.ratio, tap.resyncCount, tap.underrunCount, tap.discardedFrames,
                                          max(meter.peakLeft, meter.peakRight))
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        //   LYRA_SIMULATE_OUTPUT_STALL=<s>   silently stop the master output after s seconds (watchdog test)
        if let after = env["LYRA_SIMULATE_OUTPUT_STALL"].flatMap(Double.init) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(after))
                FileHandle.standardError.write(Data("[dev] simulating a silent output stall\n".utf8))
                self?.engine.simulateSilentOutputStallForTesting()
            }
        }
        if env["LYRA_AUTOPILOT_LOG"] != nil {
            Task { @MainActor [weak self] in
                var last = ""
                while true {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self else { return }
                    let ap = self.autopilot
                    @MainActor func deckLine(_ d: DeckID) -> String {
                        let st = self.deckState(d)
                        var line = "\(d.rawValue):\(st.track?.title.prefix(24) ?? "-")\(st.isPlaying ? "▶" : "⏸")"
                        line += String(format: "{%.0f/%.0fs r%.3f}", st.currentTime, st.duration, self.playbackRate(d))
                        if let status = self.deckAdapterStatus[d] { line += "[\(status.text)]" }
                        if let beat = self.liveBeat(d) {
                            line += String(format: "[live %.0fbpm c%.1f]", beat.bpm, beat.confidence)
                        }
                        return line
                    }
                    var line = "phase=\(ap.phase) plan=\(ap.planSummary ?? "-") next=\(ap.nextItem?.title ?? "-") \(deckLine(.a)) \(deckLine(.b))"
                    // Both decks audible with live beats: their beat offset (fraction of a beat, ±0.5).
                    if self.deckState(.a).isPlaying, self.deckState(.b).isPlaying,
                       let ba = self.liveBeat(.a), let bb = self.liveBeat(.b), ba.bpm > 0 {
                        let framesPerBeat = 60 / ba.bpm * self.sampleRate
                        var offset = (Double(bb.beatEngineFrame) - Double(ba.beatEngineFrame)) / framesPerBeat
                        offset -= offset.rounded()
                        line += String(format: " Δphase=%+.2f", offset)
                    }
                    if line != last {
                        last = line
                        let stamp = String(format: "%.2f", Double(self.engine.engineFrame) / 48_000)
                        FileHandle.standardError.write(Data("[autopilot t=\(stamp)s] \(line)\n".utf8))
                    }
                }
            }
        }
        //   LYRA_DEMO=1   stage a screenshot scene: hot cues, an effect
        if env["LYRA_DEMO"] != nil {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard let self else { return }
                for (deck, marks) in [(DeckID.a, [16.0, 47.0, 78.0]), (DeckID.b, [31.0, 62.0])] {
                    for (slot, seconds) in marks.enumerated() where self.deckState(deck).hotCues[slot] == nil {
                        self.seek(deck, to: seconds)
                        self.triggerHotCue(deck, slot: slot)
                    }
                }
                self.seek(.a, to: 94)
                self.seek(.b, to: 121)
                self.updateDeckParams(.b) { $0.fxEnabled = true; $0.fxWet = 0.35 }
                self.updateDeckParams(.a) { $0.cueEnabled = true }
                self.updateMasterParams { $0.crossfader = -0.2 }
            }
        }
        //   LYRA_QA_LIBRARY=<service rawValue>|big   open that service's site, or only the bigger list (layout QA)
        if let qaTab = env["LYRA_QA_LIBRARY"] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(7))
                guard let self else { return }
                if let service = StreamingService(rawValue: qaTab) { self.selectCrateSource(.streaming(service)) }
                self.isListBig = true
            }
        }
        //   LYRA_QA_MIX_NOW=1   after the autoloads play: pause deck B, crossfader on A, then press Mix now
        if env["LYRA_QA_MIX_NOW"] != nil {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                if self.deckB.isPlaying { self.togglePlayPause(.b) }
                self.updateMasterParams { $0.crossfader = -1 }
                try? await Task.sleep(for: .seconds(1.5))
                self.mixNow()
            }
        }
        installTutorialShowcaseIfRequested(environment: env)   // LYRA_TUTORIAL_* (see +TutorialShowcase)
        if env["LYRA_AUTOPLAY"] != nil {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(7))
                guard let self else { return }
                for deck in DeckID.allCases where !self.deckState(deck).isPlaying && self.deckState(deck).track != nil {
                    self.togglePlayPause(deck)
                }
            }
        }
        if !autoloads.isEmpty {
            let autoloadPlays = env["LYRA_QA_LOAD_PAUSED"] == nil
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                for (deck, path) in autoloads {
                    self?.loadLocalFile(deck: deck, url: URL(fileURLWithPath: path), autoPlay: autoloadPlays)
                }
            }
        }
        #endif
        crateCoreDidStart()   // crate core (E2): seed the track index, open the crates file (+CrateCore)
    }

    public func shutdown() {
        // First: helpers about to be terminated below must never be respawned.
        stopAgentRecovery()
        streamScanShutdown()
        preScanShutdown()
        autopilot.stop()
        // Quitting clears the queue: each launch starts with an empty set list (the owner's choice).
        queue.clear()
        queue.flush()
        persistLearnedWaveformIfNeeded(for: .a)
        persistLearnedWaveformIfNeeded(for: .b)
        crateCoreWillShutdown()   // crate core (E2): flush the crates file, stop import analysis (+CrateCore)
        castManager.stopCasting()
        castManager.stopDiscovery()
        isAutoTransitioning = false
        stuntTask?.cancel()
        stuntTask = nil
        stuntRestoreAction = nil
        activeStuntLabel = nil
        handshakeTask?.cancel()
        handshakeTask = nil
        handshakeQueue.removeAll()
        lastHandshakeAttempt.removeAll()
        deckATapPID = nil
        deckBTapPID = nil
        telemetryTask?.cancel()
        telemetryTask = nil
        if autopilotIsEnabled { autopilot.stop() }
        analysisRefreshTask?.cancel()
        analysisRefreshTask = nil
        autopilotCancellables.removeAll()

        if isRecording {
            lastRecordingURL = engine.stopRecording() ?? lastRecordingURL
            isRecording = false
            recordingDuration = 0
        }

        serverA?.send(.shutdown)
        serverB?.send(.shutdown)
        agentProcessA?.terminate()
        agentProcessB?.terminate()
        agentProcessA = nil
        agentProcessB = nil
        agentPIDs.removeAll()

        serverA?.stop()
        serverB?.stop()
        serverA = nil
        serverB = nil

        engine.stop()
        isStarted = false
        deckA.isAgentConnected = false
        deckB.isAgentConnected = false
        deckA.isTapActive = false
        deckB.isTapActive = false
    }

    // MARK: IPC servers & agent processes

    func server(for deck: DeckID) -> DeckIPCServer? {
        deck == .a ? serverA : serverB
    }

    private func startIPCServer(for deck: DeckID) {
        guard server(for: deck) == nil else { return }
        // A (re)started studio may respawn helpers again.
        agentRecovery.isShuttingDown = false
        let server = DeckIPCServer(socketPath: deck.socketPath, onEvent: { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleAgentEvent(event)
            }
        }, onDisconnect: { [weak self] pid in
            Task { @MainActor [weak self] in
                self?.handleAgentDisconnect(deck: deck, pid: pid)
            }
        })
        do {
            try server.start()
        } catch {
            statusMessage = "Lyra can't reach deck \(deck.rawValue)'s player: \(error.localizedDescription)"
        }
        if deck == .a { serverA = server } else { serverB = server }
    }

    func spawnAgent(for deck: DeckID) {
        guard !agentRecovery.isShuttingDown else { return }
        let existing = deck == .a ? agentProcessA : agentProcessB
        // The replaced helper's exit is ignored by the recovery code (its PID is no longer current).
        if deck == .a { agentProcessA = nil } else { agentProcessB = nil }
        if let existing, existing.isRunning {
            existing.terminate()
        }
        // Nobody may connect until the new helper's PID is known.
        server(for: deck)?.expectPeer(pid: nil)
        guard let executable = agentExecutableURL(for: deck) else {
            statusMessage = "Deck \(deck.rawValue)'s player is missing. Install Lyra again"
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--deck", deck.rawValue]
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        // Called on a background thread; recovery runs on the main actor.
        process.terminationHandler = { [weak self] exited in
            let pid = exited.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleAgentTermination(deck: deck, pid: pid)
            }
        }
        do {
            try process.run()
            server(for: deck)?.expectPeer(pid: process.processIdentifier)
            if deck == .a { agentProcessA = process } else { agentProcessB = process }
            agentRecovery.spawnedAt[deck] = Date()
        } catch {
            statusMessage = "Deck \(deck.rawValue)'s player did not start: \(error.localizedDescription)"
            scheduleAgentRespawn(deck, afterUptime: 0)
        }
    }

    /// Locates the bundled helper app, falling back to a sibling
    /// `LyraAgent` binary for unbundled development runs.
    private func agentExecutableURL(for deck: DeckID) -> URL? {
        let fileManager = FileManager.default
        let name = "LyraAgent\(deck.rawValue)"
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/\(name).app/Contents/MacOS/\(name)")
        if fileManager.isExecutableFile(atPath: bundled.path) { return bundled }

        if let executableURL = Bundle.main.executableURL {
            let sibling = executableURL.deletingLastPathComponent()
                .appendingPathComponent("LyraAgent")
            if fileManager.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        return nil
    }

    private func handleAgentEvent(_ event: AgentEvent) {
        switch event {
        case .ready(let deck, let pid):
            preScanHelperRestarted(deck)   // a new helper has no media: a scan that was running is over
            agentPIDs[deck] = pid
            modifyDeck(deck) { state in
                state.isAgentConnected = true
            }
            if !deckState(deck).isLocalMode {
                engine.setDeckMode(deck, isLocal: false)
                // Schedule sequential A -> B silent WebAudio handshake once DOM + WebAudio settle.
                enqueueHandshake(decks: [deck], delaySeconds: 1.8, bypassCooldown: true)
            }
            // A helper that connects after the Library captured a session (startup, restart) still needs it.
            for (service, session) in sessionCache {
                server(for: deck)?.send(.syncSession(service: service, cookies: session.cookies, storage: session.storage))
            }
            // A fresh helper knows nothing about key lock (does nothing until key lock has been set).
            reapplyKeyLockToDecks()
            // A respawned helper starts empty: tell the user a loaded streaming track needs loading again.
            noteAgentReady(deck)

        case .playbackState(let deck, let isPlaying, let currentTime, let duration,
                            let playbackRate, let pageTitle, let byline, let artworkURL, let videoID, let reportedService):
            let currentState = deckState(deck)
            guard !currentState.isLocalMode, lateReport[deck]?.matches(videoID, now: CACurrentMediaTime()) != true else { return }
            // The site writes "Artist • Album • Year" in one line.
            let page = StreamNames(title: pageTitle, artist: StreamByline.artist(byline))
            let pageID = videoID.map { (reportedService ?? .youtubeMusic).keyPrefix + $0 }
            let names = currentState.track.map { track in
                StreamNames(title: track.title, artist: track.artist).updated(from: page, id: track.id, pageID: pageID)
            } ?? page
            let title = names.title, artist = names.artist
            // A report from another service than the one loaded here is a stale page (a service switch is
            // still navigating); it must not touch the deck. Older helpers send no service: accepted.
            if let reportedService, let loadedService = currentState.track?.source.streamingService,
               reportedService != loadedService { return }
            // A silent pre-scan owns the deck: its reports feed the scan, never the deck's transport or playhead.
            if preScanHandlesReport(deck: deck, isPlaying: isPlaying, currentTime: currentTime, duration: duration,
                                    playbackRate: playbackRate, title: title, videoID: videoID) { return }
            if deckAdapterStatus[deck]?.isOver(isPlaying: isPlaying, hasLength: duration > 0) == true { deckAdapterStatus[deck] = nil }

            let effectiveDuration = duration > 0 ? duration : currentState.duration
            telemetry.updatePlayhead(deck: deck, currentTime: currentTime, duration: effectiveDuration)
            agentPlayheadStamp[deck] = (currentTime, playbackRate > 0 ? playbackRate : 1, CACurrentMediaTime())
            if let videoID, !videoID.isEmpty { agentReportedVideoID[deck] = videoID }
            streamScanDeck(deck, reports: duration, videoID: videoID)
            if (activePitchBend[deck] ?? 0) == 0 {
                telemetry.updatePlaybackRate(deck: deck, rate: playbackRate)
            }

            let now = Date()
            let inGrace = now < (transportGraceUntil[deck] ?? .distantPast)
            let effectiveIsPlaying = inGrace ? currentState.isPlaying : isPlaying
            let playChanged = effectiveIsPlaying != currentState.isPlaying
            let rateChanged = abs(currentState.playbackRate - playbackRate) > 0.0005
            let durationChanged = duration > 0 && abs(currentState.duration - duration) > 0.5
            let titleChanged = !title.isEmpty && currentState.track?.title != title
            let artistChanged = !title.isEmpty && !artist.isEmpty && currentState.track?.artist != artist
            let artworkChanged = !title.isEmpty && artworkURL != nil && currentState.track?.artworkURL != artworkURL
            let trackWasNil = !title.isEmpty && currentState.track == nil
            let timePublishDue = !effectiveIsPlaying
                ? abs(currentState.currentTime - currentTime) > 0.08
                : (now.timeIntervalSince(lastPublishedPlayheadAt[deck] ?? .distantPast) >= 2.0
                    && abs(currentState.currentTime - currentTime) > 0.25)

            let needsDeckMutation = playChanged
                || rateChanged
                || durationChanged
                || titleChanged
                || artistChanged
                || artworkChanged
                || trackWasNil
                || timePublishDue

            guard needsDeckMutation else { return }

            let wasPlaying = currentState.isPlaying
            var metadataChanged = false
            modifyDeck(deck) { state in
                if !inGrace {
                    state.isPlaying = isPlaying
                }
                if timePublishDue || playChanged {
                    state.currentTime = currentTime
                    lastPublishedPlayheadAt[deck] = now
                }
                if duration > 0 { state.duration = duration }
                if rateChanged {
                    state.playbackRate = playbackRate
                }
                guard !title.isEmpty else { return }
                if var track = state.track {
                    if track.title != title || (!artist.isEmpty && track.artist != artist) {
                        metadataChanged = true
                    }
                    track.title = title
                    if !artist.isEmpty { track.artist = artist }
                    if let artworkURL { track.artworkURL = artworkURL }
                    if duration > 0 { track.duration = duration }
                    state.track = track
                } else {
                    metadataChanged = true
                    let service = reportedService ?? .youtubeMusic
                    let source: DeckSource
                    let trackKey: String
                    if service == .youtubeMusic {
                        trackKey = videoID ?? title
                        source = .youtubeMusic(
                            videoID: videoID ?? "",
                            url: videoID.map { "https://music.youtube.com/watch?v=\($0)" } ?? ""
                        )
                    } else {
                        trackKey = videoID.map { service.keyPrefix + $0 } ?? title
                        source = .stream(
                            service: service,
                            trackID: videoID ?? "",
                            url: (videoID.flatMap { service.trackURL(id: $0) } ?? service.homeURL).absoluteString
                        )
                    }
                    state.track = TrackMetadata(
                        id: trackKey,
                        title: title,
                        artist: artist,
                        artworkURL: artworkURL,
                        duration: duration,
                        source: source
                    )
                }
            }
            if wasPlaying && !deckState(deck).isPlaying {
                persistLearnedWaveformIfNeeded(for: deck)
            }
            if metadataChanged, let track = deckState(deck).track {
                // Not a song somebody picked on the deck's own page: the deck still stands for the one before it.
                if pageID == track.id, cueStore.rename(track.id, title: track.title, artist: track.artist) {
                    history = cueStore.recentHistory(limit: 100)
                }
                if deckState(deck).isPlaying { updateCastMetadataIfActive(for: deck) }
            }

        case .audioProcessesChanged(let deck, _):
            guard agentPIDs[deck] != nil, !deckState(deck).isLocalMode else { return }
            let tappedIDs = engine.tappedObjectIDs(for: deck)
            let tapAlive = engine.isTapActive(for: deck)
                && !tappedIDs.isEmpty
                && tappedIDs.allSatisfy(AudioDeviceManager.isProcessObjectAlive)
            if !tapAlive {
                enqueueHandshake(decks: [deck], delaySeconds: 0.25, bypassCooldown: false)
            }

        case .error(let deck, let message):
            // The page of a song that a file has replaced: what it says is not about the file.
            guard !deckState(deck).isLocalMode else { return }
            // Adapter problems (a streaming page changed, signed out, …) get a clear per-deck line built
            // from the stable code only; the page-derived detail is never shown.
            if let problem = ConsoleWords.streamProblem(service: deckState(deck).track?.source.streamingService, message: message) {
                deckAdapterStatus[deck] = problem
                if !problem.staysWhilePlaying { modifyDeck(deck) { $0.isPlaying = false } }   // the helper says when it does play
                statusMessage = "Deck \(deck.rawValue): \(problem.text)"
            } else {
                statusMessage = "Deck \(deck.rawValue): \(message)"
            }
        }
    }

    // MARK: Deck state helpers

    /// The deck gets another song: what its helper said so far was about the one before.
    private func forgetReports(of deck: DeckID) {
        lateReport[deck] = LateReport(after: agentReportedVideoID[deck], now: CACurrentMediaTime())
        agentReportedVideoID[deck] = nil
        agentPlayheadStamp[deck] = nil
    }

    public func deckState(_ deck: DeckID) -> DeckUIState {
        deck == .a ? deckA : deckB
    }

    func modifyDeck(_ deck: DeckID, _ mutate: (inout DeckUIState) -> Void) {
        if deck == .a { mutate(&deckA) } else { mutate(&deckB) }
    }

    private func applyStoredMemory(for deck: DeckID, trackID: String) {
        // Runs on every load: resets the tempo correction to this track's stored one (1 when none).
        applyTempoMultiplierMemory(deck: deck, trackID: trackID)
        let override = cueStore.bpmOverride(for: trackID)
        modifyDeck(deck) { $0.bpmOverride = override }   // M7: reset or restore on every load
        let range = cueStore.songRange(for: trackID)
        modifyDeck(deck) { $0.songRange = range }        // M7 mix points: the same
        guard let memory = cueStore.memory(for: trackID) else { return }
        modifyDeck(deck) { state in
            state.hotCues = memory.hotCues
            // A user-set tempo always wins; otherwise prefer the fresh detector
            // estimate over legacy auto-saved values.
            let userSet = memory.bpmIsUserSet == true
            state.manualBPM = (userSet || state.track?.detectedBPM == nil) ? memory.savedBPM : nil
            state.learnedWaveform = memory.learnedWaveform
            if memory.trimDB != 0 {
                state.params.trimDB = memory.trimDB
            }
        }
        restoreLearnedWaveformBuffer(for: deck, saved: memory.learnedWaveform)
        liveDeckParams[deck] = deckState(deck).params
    }

    // MARK: Mixer parameters

    public func liveDeckChannelParams(_ deck: DeckID) -> DeckChannelParams {
        liveDeckParams[deck] ?? deckState(deck).params
    }

    public func liveMasterMixerParams() -> MasterMixerParams {
        liveMasterParams
    }

    public func updateDeckParams(_ deck: DeckID, _ mutate: (inout DeckChannelParams) -> Void) {
        updateDeckParamsLive(deck, isFinal: true, mutate)
    }

    public func updateDeckParamsLive(_ deck: DeckID, isFinal: Bool, _ mutate: (inout DeckChannelParams) -> Void) {
        let old = liveDeckParams[deck] ?? deckState(deck).params
        var updated = old
        mutate(&updated)
        liveDeckParams[deck] = updated
        engine.updateDeckParams(deck, updated)
        tutorialNoteDeckParams(deck, from: old, to: updated, isFinal: isFinal)
        if old.channelFader != updated.channelFader || old.cueEnabled != updated.cueEnabled { preScanMixerChanged() }

        let discreteChanged = old.killHigh != updated.killHigh
            || old.killMid != updated.killMid
            || old.killLow != updated.killLow
            || old.cueEnabled != updated.cueEnabled
            || old.fxEnabled != updated.fxEnabled
            || old.fxMode != updated.fxMode
            || old.fxBeatFraction != updated.fxBeatFraction
            || (old.channelFader > 0.05) != (updated.channelFader > 0.05)

        if isFinal || discreteChanged {
            modifyDeck(deck) { $0.params = updated }
        }
    }

    public func updateMasterParams(_ mutate: (inout MasterMixerParams) -> Void) {
        updateMasterParamsLive(isFinal: true, mutate)
    }

    public func updateMasterParamsLive(isFinal: Bool, _ mutate: (inout MasterMixerParams) -> Void) {
        let old = liveMasterParams
        var updated = old
        mutate(&updated)
        liveMasterParams = updated
        engine.updateMasterParams(updated)
        tutorialNoteMasterParams(from: old, to: updated, isFinal: isFinal)
        if old.crossfader != updated.crossfader || old.crossfaderCurve != updated.crossfaderCurve { preScanMixerChanged() }

        let oldOnAirA = old.crossfader < 0.95
        let newOnAirA = updated.crossfader < 0.95
        let oldOnAirB = old.crossfader > -0.95
        let newOnAirB = updated.crossfader > -0.95

        if isFinal || old.crossfaderCurve != updated.crossfaderCurve || oldOnAirA != newOnAirA || oldOnAirB != newOnAirB {
            masterParams = updated
        }
    }

    public func nudgeCrossfader(delta: Float) {
        updateMasterParams { params in
            params.crossfader = min(1, max(-1, params.crossfader + delta))
        }
    }

    // MARK: Transport

    public func togglePlayPause(_ deck: DeckID) {
        let state = deckState(deck)
        guard state.isPlaying || (state.track?.source ?? .empty) != .empty else {   // the space bar, a menu, a controller
            statusMessage = ConsoleWords.deckIsEmpty(deck)
            return
        }
        if !state.isPlaying { goBackIfOver(deck) }
        if state.isLocalMode {
            let player = engine.localPlayer(for: deck)
            player.isPlaying = !player.isPlaying
            modifyDeck(deck) { $0.isPlaying = player.isPlaying }
            if player.isPlaying {
                updateCastMetadataIfActive(for: deck)
            }
        } else {
            let shouldPlay = !state.isPlaying
            // A silent pre-scan stops first and puts the deck back on its cue point, paused: it sends play itself
            // once the helper is there and the gate is off, so the first note is heard.
            let scanOwnsDeck = preScanInterrupt(deck, .play, playing: shouldPlay)
            modifyDeck(deck) { $0.isPlaying = shouldPlay }
            transportGraceUntil[deck] = Date().addingTimeInterval(0.45)
            if !(scanOwnsDeck && shouldPlay) { server(for: deck)?.send(shouldPlay ? .play : .pause) }
            if shouldPlay {
                updateCastMetadataIfActive(for: deck)
            } else {
                persistLearnedWaveformIfNeeded(for: deck)
            }
        }
        noteWaitingPlace(deck, at: position(deck).current)
        reportTutorial(deckState(deck).isPlaying ? .played : .paused, deck: deck)
    }

    /// Play on a song that is over plays it again, from where a loaded song starts.
    private func goBackIfOver(_ deck: DeckID) {
        let place = position(deck)
        guard SongEnd.isReached(at: place.current, of: place.duration) else { return }
        seek(deck, to: min(settings.defaultStartOffsetSeconds, max(0, place.duration - 1)))
    }

    public func seek(_ deck: DeckID, to seconds: Double) {
        let clamped = max(0, seconds)
        preScanInterrupt(deck, .seek, time: clamped)
        telemetry.updatePlayhead(deck: deck, currentTime: clamped, duration: deckState(deck).duration)
        lastPublishedPlayheadAt[deck] = Date()
        agentPlayheadStamp[deck] = nil
        modifyDeck(deck) { $0.currentTime = clamped }
        if deckState(deck).isLocalMode {
            engine.localPlayer(for: deck).seek(to: clamped)
        } else {
            server(for: deck)?.send(.seek(seconds: clamped))
        }
    }

    public func setPlaybackRate(_ deck: DeckID, rate: Double) {
        setPlaybackRateLive(deck, rate: rate, isFinal: true)
    }

    public func setPlaybackRateLive(_ deck: DeckID, rate: Double, isFinal: Bool) {
        let clamped = min(1.5, max(0.5, rate))
        preScanInterrupt(deck, .tempo, rate: clamped)
        if (activePitchBend[deck] ?? 0) == 0 {
            basePlaybackRate[deck] = clamped
        }
        telemetry.updatePlaybackRate(deck: deck, rate: clamped)

        let now = CACurrentMediaTime()
        if deckState(deck).isLocalMode {
            engine.localPlayer(for: deck).playbackRate = clamped
        } else if isFinal || (now - (lastRateIPCSentAt[deck] ?? 0)) >= 0.045 {
            lastRateIPCSentAt[deck] = now
            server(for: deck)?.send(.setPlaybackRate(clamped))
        }

        if isFinal || (now - (lastRateUIPublishedAt[deck] ?? 0)) >= 0.065 {
            lastRateUIPublishedAt[deck] = now
            modifyDeck(deck) { $0.playbackRate = clamped }
        }
    }

    /// Both decks hold a song and play at one speed: Match speed is on.
    var speedsMatch: Bool { ConsoleWords.isSameTempo(deckA.heardBPM, deckB.heardBPM) }

    /// 1-click tempo sync matching `deck` effective BPM to the opposite deck. With the Tempo + beat sync mode
    /// (or Auto on two local files) it also moves the deck so its beats land on the other deck's (M7).
    public func syncTempo(_ deck: DeckID) {
        let otherDeck: DeckID = deck == .a ? .b : .a
        guard deckState(otherDeck).displayBPM > 0, deckState(deck).displayBPM > 0 else {
            let unknown = deckState(otherDeck).displayBPM > 0 ? deck : otherDeck
            statusMessage = "Lyra doesn't know Deck \(unknown.rawValue)'s speed yet. Let it play a few seconds, then try again"
            return
        }
        let targetEffectiveBPM = deckState(otherDeck).displayBPM * telemetry.playbackRate(for: otherDeck)
        let ownBaseBPM = max(40.0, deckState(deck).displayBPM)
        let newRate = min(1.25, max(0.75, targetEffectiveBPM / ownBaseBPM))
        activePitchBend[deck] = 0
        basePlaybackRate[deck] = newRate
        setPlaybackRate(deck, rate: newRate)
        statusMessage = ConsoleWords.matched(deck, bpm: targetEffectiveBPM) + alignBeatsAfterTempoSync(deck)
        reportTutorial(.synced, deck: deck)
    }

    /// Momentary pitch-bend nudge (`±deltaRate` while held, `0` on release).
    public func setPitchBend(_ deck: DeckID, deltaRate: Double) {
        if abs(deltaRate) > 0.0001 {
            preScanInterrupt(deck, .tempo, rate: min(1.5, max(0.5, (basePlaybackRate[deck] ?? 1) + deltaRate)))
            if (activePitchBend[deck] ?? 0) == 0 {
                basePlaybackRate[deck] = telemetry.playbackRate(for: deck)
            }
            activePitchBend[deck] = deltaRate
            let base = basePlaybackRate[deck] ?? telemetry.playbackRate(for: deck)
            let bent = min(1.5, max(0.5, base + deltaRate))
            telemetry.updatePlaybackRate(deck: deck, rate: bent)
            modifyDeck(deck) { $0.playbackRate = bent }
            if deckState(deck).isLocalMode {
                engine.localPlayer(for: deck).playbackRate = bent
            } else {
                server(for: deck)?.send(.setPlaybackRate(bent))
            }
        } else {
            guard (activePitchBend[deck] ?? 0) != 0 else { return }
            activePitchBend[deck] = 0
            let restored = basePlaybackRate[deck] ?? 1.0
            setPlaybackRate(deck, rate: restored)
        }
    }

    public func cueReturn(_ deck: DeckID) {
        moveSong(deck, to: deckState(deck).hotCues[0]?.positionSeconds ?? 0)
    }

    public func triggerHotCue(_ deck: DeckID, slot: Int) {
        let state = deckState(deck)
        let scanOwnsDeck: Bool
        if let cue = state.hotCues[slot] {
            scanOwnsDeck = preScanInterrupt(deck, .cue, time: cue.positionSeconds, playing: true)
        } else {
            scanOwnsDeck = preScanInterrupt(deck, .cue)
        }
        if let cue = state.hotCues[slot] {
            waitingPlaces[deck] = nil   // it plays from here on
            seek(deck, to: cue.positionSeconds)
            if state.isLocalMode {
                engine.localPlayer(for: deck).isPlaying = true
                modifyDeck(deck) { $0.isPlaying = true }
            } else if !scanOwnsDeck {
                server(for: deck)?.send(.play)   // (a scan that still owns the deck sends play once its gate is off)
            }
            reportTutorial(.hotCueTriggered, deck: deck)
        } else {
            guard let track = state.track else { return }
            let liveTime = telemetry.playhead(for: deck).currentTime
            let cuePosition = liveTime > 0 ? liveTime : state.currentTime
            let cue = HotCue(slot: slot, positionSeconds: cuePosition)
            modifyDeck(deck) { $0.hotCues[slot] = cue }
            cueStore.setHotCue(trackID: track.id, title: track.title, artist: track.artist, cue: cue)
            reportTutorial(.hotCueSet, deck: deck)
        }
    }

    public func clearHotCue(_ deck: DeckID, slot: Int) {
        modifyDeck(deck) { $0.hotCues.removeValue(forKey: slot) }
        if let trackID = deckState(deck).track?.id {
            cueStore.clearHotCue(trackID: trackID, slot: slot)
        }
    }

    public func tapBPM(_ deck: DeckID) {
        reportTutorial(.tapped, deck: deck)
        let now = Date()
        var taps = tapTimes[deck] ?? []
        if let last = taps.last, now.timeIntervalSince(last) > 2.0 {
            taps.removeAll()
        }
        taps.append(now)
        taps = Array(taps.suffix(6))
        tapTimes[deck] = taps

        guard taps.count >= 2 else { return }
        let intervals = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
        let recent = Array(intervals.suffix(4))
        guard !recent.isEmpty else { return }
        let bpm = 60.0 / (recent.reduce(0, +) / Double(recent.count))
        guard bpm >= 40, bpm <= 240 else { return }
        modifyDeck(deck) { $0.manualBPM = bpm }
        if let trackID = deckState(deck).track?.id {
            cueStore.setSavedBPM(trackID: trackID, bpm: bpm)
        }
    }

    // MARK: Settings & 20-FX Slot Bank

    public func updateSettings(_ mutate: (inout StudioSettings) -> Void) {
        mutate(&settings)
        if settings.favoriteFXSlots.count != 4 {
            var normalized = Array(settings.favoriteFXSlots.prefix(4))
            for fallback in DeckFXMode.defaultFavoriteSlots where normalized.count < 4 {
                normalized.append(fallback)
            }
            settings.favoriteFXSlots = normalized
        }
        if !settingsPersistenceDisabled { settingsStore.save(settings) }
    }

    public func selectFXSlot(deck: DeckID, slotIndex: Int) {
        let slots = settings.favoriteFXSlots
        guard slotIndex >= 0, slotIndex < slots.count else { return }
        let mode = slots[slotIndex]
        updateDeckParams(deck) { params in
            if params.fxMode == mode && !params.fxEnabled {
                params.fxEnabled = true
            } else {
                params.fxMode = mode
            }
        }
    }

    // MARK: Loading tracks

    /// Phase D entry point: loads a track of any streaming service on `deck`. YouTube goes through
    /// `loadYouTubeTrack` unchanged; other services mirror its deck handling with `DeckSource.stream`,
    /// `.loadTrack` to the helper and memory keyed `service.keyPrefix + trackID`.
    public func loadStreamTrack(deck: DeckID, service: StreamingService, trackID: String, title: String,
                                artist: String, artworkURL: String?, autoPlay: Bool? = nil, startAt: Double? = nil) {
        guard service.isValidTrackID(trackID) else {
            statusMessage = "That link is not a song Lyra can play"
            return
        }
        preScanInterrupt(deck, .load, load: true)
        if service == .youtubeMusic {
            loadYouTubeTrack(deck: deck, videoID: trackID, title: title, artist: artist, artworkURL: artworkURL,
                             autoPlay: autoPlay, startAt: startAt)
            return
        }
        // Crate core (E2): brackets the hand-off to the deck helper (+CrateCore).
        crateCoreDeckLoadWillBegin(deck)
        defer { crateCoreDeckLoadDidFinish(deck) }

        // Protected streams are never recorded: close a running recording before this track's audio arrives.
        if isRecording, !service.allowsMixRecording {
            toggleRecording()
            statusMessage = "Recording stopped: \(service.displayName) songs can't be recorded"
        }
        persistLearnedWaveformIfNeeded(for: deck)
        resetWaveformLearning(for: deck)
        activePitchBend[deck] = 0
        basePlaybackRate[deck] = 1.0
        deckAdapterStatus[deck] = nil

        let shouldAutoPlay = autoPlay ?? startsWhenLoaded(on: deck)
        let startOffset = max(0, startAt ?? settings.defaultStartOffsetSeconds)
        let url = (service.trackURL(id: trackID) ?? service.homeURL).absoluteString
        let displayTitle = title.isEmpty ? "\(service.displayName) Track" : title
        let track = TrackMetadata(
            id: service.keyPrefix + trackID,
            title: displayTitle,
            artist: artist,
            artworkURL: artworkURL,
            source: .stream(service: service, trackID: trackID, url: url)
        )
        engine.localPlayer(for: deck).unload()
        engine.setDeckMode(deck, isLocal: false)
        engine.resetLiveAnalysis(for: deck)
        // The helper's reports carry the service's own ID (no prefix); autopilot waits on this value.
        forgetReports(of: deck)
        deckLoadGeneration[deck, default: 0] += 1
        if autopilotReadoutPreview == nil { deckAnalysis[deck] = nil }
        modifyDeck(deck) { $0.trackedBPM = nil }   // the previous track's tempo
        if shouldAutoPlay {
            transportGraceUntil[deck] = Date().addingTimeInterval(0.6)
        }
        telemetry.updatePlayhead(deck: deck, currentTime: startOffset, duration: 0)
        telemetry.updatePlaybackRate(deck: deck, rate: 1.0)
        lastPublishedPlayheadAt[deck] = Date()
        modifyDeck(deck) { state in
            state.track = track
            state.currentTime = startOffset
            state.duration = 0
            state.playbackRate = 1.0
            state.isPlaying = shouldAutoPlay
            state.localOverview = nil
            state.learnedWaveform = nil
            state.hotCues = [:]
            state.manualBPM = nil
        }
        applyStoredMemory(for: deck, trackID: track.id)
        engine.updateDeckParams(deck, deckState(deck).params)
        refreshDeckAnalysis(deck)
        server(for: deck)?.send(.loadTrack(service: service, trackID: trackID, autoPlay: shouldAutoPlay, startSeconds: startOffset))
        let tappedIDs = engine.tappedObjectIDs(for: deck)
        let tapAlive = engine.isTapActive(for: deck)
            && !tappedIDs.isEmpty
            && tappedIDs.allSatisfy(AudioDeviceManager.isProcessObjectAlive)
        if !tapAlive {
            enqueueHandshake(decks: [deck], delaySeconds: 0.25, bypassCooldown: true)
        }
        cueStore.recordHistory(deck: deck, track: track)
        history = cueStore.recentHistory(limit: 100)
        statusMessage = shouldAutoPlay
            ? "Deck \(deck.rawValue): \(displayTitle)"
            : "Waiting on Deck \(deck.rawValue): \(displayTitle)"
        if shouldAutoPlay {
            updateCastMetadataIfActive(for: deck)
        }
        reportTutorial(.loaded, deck: deck)
    }

    public func loadYouTubeTrack(deck: DeckID, videoID: String, title: String, artist: String, artworkURL: String?, autoPlay: Bool? = nil, startAt: Double? = nil) {
        guard Self.isValidYouTubeVideoID(videoID) else {
            statusMessage = "That link is not a song Lyra can play"
            return
        }
        preScanInterrupt(deck, .load, load: true)
        // Crate core (E2): brackets the hand-off to the deck helper (+CrateCore).
        crateCoreDeckLoadWillBegin(deck)
        defer { crateCoreDeckLoadDidFinish(deck) }
        deckAdapterStatus[deck] = nil
        persistLearnedWaveformIfNeeded(for: deck)
        resetWaveformLearning(for: deck)
        activePitchBend[deck] = 0
        basePlaybackRate[deck] = 1.0

        let shouldAutoPlay = autoPlay ?? startsWhenLoaded(on: deck)
        let startOffset = max(0, startAt ?? settings.defaultStartOffsetSeconds)
        let url = "https://music.youtube.com/watch?v=\(videoID)"
        let track = TrackMetadata(
            id: videoID.isEmpty ? url : videoID,
            title: title,
            artist: artist,
            artworkURL: artworkURL,
            source: .youtubeMusic(videoID: videoID, url: url)
        )
        engine.localPlayer(for: deck).unload()
        engine.setDeckMode(deck, isLocal: false)
        engine.resetLiveAnalysis(for: deck)
        forgetReports(of: deck)
        deckLoadGeneration[deck, default: 0] += 1
        if autopilotReadoutPreview == nil { deckAnalysis[deck] = nil }
        modifyDeck(deck) { $0.trackedBPM = nil }   // the previous track's tempo
        if shouldAutoPlay {
            transportGraceUntil[deck] = Date().addingTimeInterval(0.6)
        }
        telemetry.updatePlayhead(deck: deck, currentTime: startOffset, duration: 0)
        telemetry.updatePlaybackRate(deck: deck, rate: 1.0)
        lastPublishedPlayheadAt[deck] = Date()
        modifyDeck(deck) { state in
            state.track = track
            state.currentTime = startOffset
            state.duration = 0
            state.playbackRate = 1.0
            state.isPlaying = shouldAutoPlay
            state.localOverview = nil
            state.learnedWaveform = nil
            state.hotCues = [:]
            state.manualBPM = nil
        }
        applyStoredMemory(for: deck, trackID: track.id)
        engine.updateDeckParams(deck, deckState(deck).params)
        refreshDeckAnalysis(deck)
        server(for: deck)?.send(.loadYouTube(videoID: videoID, url: url, autoPlay: shouldAutoPlay, startSeconds: startOffset))
        let tappedIDs = engine.tappedObjectIDs(for: deck)
        let tapAlive = engine.isTapActive(for: deck)
            && !tappedIDs.isEmpty
            && tappedIDs.allSatisfy(AudioDeviceManager.isProcessObjectAlive)
        if !tapAlive {
            enqueueHandshake(decks: [deck], delaySeconds: 0.25, bypassCooldown: true)
        }
        cueStore.recordHistory(deck: deck, track: track)
        history = cueStore.recentHistory(limit: 100)
        statusMessage = shouldAutoPlay
            ? "Deck \(deck.rawValue): \(title)"
            : "Waiting on Deck \(deck.rawValue): \(title)"
        if shouldAutoPlay {
            updateCastMetadataIfActive(for: deck)
        }
        reportTutorial(.loaded, deck: deck)
    }

    /// Parses dropped `lyra://load?...` payloads or YouTube / YouTube Music URLs and loads them onto `deck`.
    @discardableResult
    public func handleDroppedURLOrText(deck: DeckID, text: String) -> Bool {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        for candidate in lines {
            // Phase D: a Spotify / Apple Music track link (or a lyra://load link naming a service).
            if let dropped = LibraryBridge.droppedTrack(from: candidate) {
                let dragTitle = recentStreamDragTitle(service: dropped.service, trackID: dropped.trackID)
                loadStreamTrack(
                    deck: deck, service: dropped.service, trackID: dropped.trackID,
                    title: dragTitle ?? "", artist: "", artworkURL: nil, autoPlay: nil
                )
                endStreamDrag()
                return true
            }
            // A YouTube `lyra://load?v=…` link. Validated in LyraCore: an unsafe `art` (not https) is dropped
            // and the track still loads with YouTube's own thumbnail.
            if let link = LibraryBridge.droppedYouTubeLink(from: candidate) {
                loadYouTubeTrack(
                    deck: deck,
                    videoID: link.videoID,
                    title: link.title,
                    artist: link.artist,
                    artworkURL: link.artworkURL,
                    autoPlay: nil
                )
                isDraggingYouTubeTrack = false
                draggedTrackTitle = ""
                return true
            }

            if let videoID = Self.extractYouTubeVideoID(from: candidate) {
                loadYouTubeTrack(
                    deck: deck,
                    videoID: videoID,
                    title: "YouTube Track",
                    artist: "",
                    artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
                    autoPlay: nil
                )
                isDraggingYouTubeTrack = false
                draggedTrackTitle = ""
                return true
            }
        }
        // Nothing parseable: a drop right after a Library page started dragging a streaming track
        // (its payload carried no usable link) loads that track.
        if !lines.isEmpty, let drag = lastStreamDrag, Date().timeIntervalSince(drag.at) < 4 {
            loadStreamTrack(deck: deck, service: drag.service, trackID: drag.trackID,
                            title: drag.title, artist: "", artworkURL: nil, autoPlay: nil)
            endStreamDrag()
            return true
        }
        return false
    }

    // MARK: Streaming drag state (Library page -> deck drop)

    /// A Library page started dragging a track. `trackID` (optional) lets a drop load it exactly.
    func beginStreamDrag(service: StreamingService, title: String, trackID: String?) {
        draggedTrackTitle = title
        isDraggingYouTubeTrack = true
        if let trackID {
            lastStreamDrag = (service, trackID, title, Date())
        } else {
            lastStreamDrag = nil
        }
    }

    /// The drag ended (dropped or cancelled). The remembered track survives a few seconds, because the
    /// drop's pasteboard is read asynchronously, possibly after the page's `dragend`.
    func finishStreamDragUI() {
        isDraggingYouTubeTrack = false
        draggedTrackTitle = ""
    }

    private func recentStreamDragTitle(service: StreamingService, trackID: String) -> String? {
        guard let drag = lastStreamDrag, drag.service == service, drag.trackID == trackID,
              Date().timeIntervalSince(drag.at) < 4 else { return nil }
        return drag.title
    }

    private func endStreamDrag() {
        lastStreamDrag = nil
        isDraggingYouTubeTrack = false
        draggedTrackTitle = ""
    }

    /// YouTube video IDs are exactly 11 URL-safe base64 characters. Anything else
    /// is rejected before it reaches a URL or the agent.
    public static func isValidYouTubeVideoID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    public static func extractYouTubeVideoID(from text: String) -> String? {
        extractYouTubeVideoIDCandidate(from: text).flatMap { isValidYouTubeVideoID($0) ? $0 : nil }
    }

    private static func extractYouTubeVideoIDCandidate(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil {
            return trimmed
        }
        if let components = URLComponents(string: trimmed) {
            if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, v.count == 11 {
                return v
            }
            let parts = components.path.split(separator: "/").map(String.init)
            if components.host?.contains("youtu.be") == true, let first = parts.first, first.count == 11 {
                return first
            }
            if let idx = parts.firstIndex(of: "shorts") ?? parts.firstIndex(of: "embed"),
               idx + 1 < parts.count, parts[idx + 1].count == 11 {
                return parts[idx + 1]
            }
        }
        return nil
    }

    /// Loads a local file on `deck`. Returns at once: the decode runs off the main actor and the deck is
    /// published when it is done (`finishLocalLoad`). Until then the deck shows the file as its track with no
    /// duration, stopped (like a stream that is still loading); a newer load on the deck supersedes this one.
    public func loadLocalFile(deck: DeckID, url: URL, autoPlay: Bool? = nil, startAt: Double? = nil) {
        // Decided now: the deck's old song stops with the reset, and the decode takes a moment.
        let startsPlaying = autoPlay ?? startsWhenLoaded(on: deck)
        resetDeckForLocalLoad(deck)
        showPendingLocalLoad(deck, url: url)
        let generation = deckLoadGeneration[deck] ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.decodeAndPublishLocal(deck: deck, url: url, generation: generation,
                                                           autoPlay: startsPlaying, startAt: startAt)
            guard case .failed(let error) = outcome else { return }
            self.clearPendingLocalLoad(deck, url: url)
            self.statusMessage = "Could not load \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    enum LocalLoadOutcome {
        case loaded
        /// A newer load on the deck started while this one decoded; nothing was installed.
        case superseded
        case failed(any Error)
    }

    /// The local load shared by the manual and autopilot paths (audits #2/#4): decodes `url` in a detached task,
    /// then, unless a newer load on `deck` started meanwhile (`deckLoadGeneration` moved past `generation`),
    /// installs it on the engine and publishes the deck. A stale decode is dropped without touching the engine.
    func decodeAndPublishLocal(deck: DeckID, url: URL, generation: Int,
                               autoPlay: Bool, startAt: Double?) async -> LocalLoadOutcome {
        // Crate core (E2): ends the load `resetDeckForLocalLoad` began, on every outcome (+CrateCore).
        defer { crateCoreDeckLoadDidFinish(deck) }
        let engine = self.engine
        let decoded: Result<PreparedLocalTrack, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try await engine.decodeLocalTrack(url: url))
            } catch {
                return .failure(error)
            }
        }.value
        guard deckLoadGeneration[deck] == generation else { return .superseded }
        switch decoded {
        case .success(let prepared):
            let overview = engine.installLocalTrack(prepared, deck: deck)
            finishLocalLoad(deck: deck, url: url, overview: overview, autoPlay: autoPlay, startAt: startAt)
            return .loaded
        case .failure(let error):
            return .failed(error)
        }
    }

    /// Manual loads only: shows `url` on the deck while it decodes, stopped and with no duration (callers such
    /// as the tutorial wait for the track id plus a duration). The previous local track is unloaded so the
    /// telemetry tick cannot publish its time and duration under the new title.
    private func showPendingLocalLoad(_ deck: DeckID, url: URL) {
        let player = engine.localPlayer(for: deck)
        if player.isLoaded { player.unload() }
        let pending = TrackMetadata(
            id: url.path,
            title: url.deletingPathExtension().lastPathComponent,
            artist: "",
            duration: 0,
            source: .localFile(path: url.path)
        )
        telemetry.updatePlayhead(deck: deck, currentTime: 0, duration: 0)
        lastPublishedPlayheadAt[deck] = Date()
        if autopilotReadoutPreview == nil { deckAnalysis[deck] = nil }
        modifyDeck(deck) { state in
            state.track = pending
            state.localOverview = nil
            state.learnedWaveform = nil
            state.duration = 0
            state.currentTime = 0
            state.isPlaying = false
            state.isTapActive = false
            state.hotCues = [:]
            state.manualBPM = nil
            state.trackedBPM = nil
        }
    }

    /// A failed manual load leaves an empty deck, not the pending placeholder (only if no newer load took over).
    private func clearPendingLocalLoad(_ deck: DeckID, url: URL) {
        guard deckState(deck).track?.id == url.path, deckState(deck).duration == 0 else { return }
        modifyDeck(deck) { state in
            state.track = nil
            state.localOverview = nil
            state.duration = 0
            state.currentTime = 0
            state.isPlaying = false
        }
    }

    /// State reset shared by every local load (manual and autopilot) before the file is decoded.
    func resetDeckForLocalLoad(_ deck: DeckID) {
        preScanInterrupt(deck, .load, load: true)
        // Crate core (E2): a local load begins; `decodeAndPublishLocal` (which always follows) ends it (+CrateCore).
        crateCoreDeckLoadWillBegin(deck)
        // Audit #1: a stream left on this deck must not keep playing unseen behind the local track (for Apple
        // Music / Spotify the hidden helper would also keep holding the account's single stream).
        let previous = deckState(deck)
        if !previous.isLocalMode, previous.track != nil {
            transportGraceUntil[deck] = Date().addingTimeInterval(0.45)
            server(for: deck)?.send(.pause)
            modifyDeck(deck) { $0.isPlaying = false }
        }
        if deckAdapterStatus[deck] != nil { deckAdapterStatus[deck] = nil }
        persistLearnedWaveformIfNeeded(for: deck)
        resetWaveformLearning(for: deck)
        activePitchBend[deck] = 0
        basePlaybackRate[deck] = 1.0
        deckLoadGeneration[deck, default: 0] += 1
    }

    /// Publishes a successfully decoded local track on `deck`. Main actor; the decode itself
    /// (`engine.loadLocalTrack`) may have happened off the main thread.
    func finishLocalLoad(deck: DeckID, url: URL, overview: LocalTrackOverview, autoPlay shouldAutoPlay: Bool, startAt: Double?) {
        let startOffset: Double
        if let startAt {
            startOffset = min(max(0, startAt), max(0, overview.duration))
        } else {
            startOffset = min(max(0, settings.defaultStartOffsetSeconds), max(0, overview.duration - 1.0))
        }
        let player = engine.localPlayer(for: deck)
        player.seek(to: startOffset)
        player.isPlaying = shouldAutoPlay

        let track = TrackMetadata(
            id: url.path,
            title: overview.title,
            artist: overview.artist,
            duration: overview.duration,
            source: .localFile(path: url.path),
            detectedBPM: overview.estimatedBPM > 0 ? overview.estimatedBPM : nil
        )
        telemetry.updatePlayhead(deck: deck, currentTime: startOffset, duration: overview.duration)
        telemetry.updatePlaybackRate(deck: deck, rate: 1.0)
        lastPublishedPlayheadAt[deck] = Date()
        modifyDeck(deck) { state in
            state.track = track
            state.localOverview = overview
            state.learnedWaveform = nil
            state.duration = overview.duration
            state.currentTime = startOffset
            state.playbackRate = 1.0
            state.isPlaying = shouldAutoPlay
            state.isTapActive = false
            state.hotCues = [:]
            state.manualBPM = nil
        }
        applyStoredMemory(for: deck, trackID: track.id)
        waveformDidLoadLocalTrack(deck: deck, url: url, overview: overview)
        engine.updateDeckParams(deck, deckState(deck).params)
        cueStore.recordHistory(deck: deck, track: track)
        history = cueStore.recentHistory(limit: 100)
        statusMessage = shouldAutoPlay
            ? "Deck \(deck.rawValue): \(overview.title)"
            : "Waiting on Deck \(deck.rawValue): \(overview.title)"
        if shouldAutoPlay {
            updateCastMetadataIfActive(for: deck)
        }
        // Autopilot needs the beat grid, key and loudness: analyze in the background (cached per track).
        if autopilotReadoutPreview == nil { deckAnalysis[deck] = nil }
        modifyDeck(deck) { $0.trackedBPM = nil }   // the previous track's tempo
        refreshDeckAnalysis(deck)
        startBackgroundAnalysis(deck: deck, track: track)
        reportTutorial(.loaded, deck: deck)
    }

    public func addLocalFiles(_ urls: [URL]) {
        let supportedExts: Set<String> = ["mp3", "wav", "flac", "m4a", "aiff", "aif", "aac", "caf"]
        let fm = FileManager.default
        var discovered: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        if supportedExts.contains(fileURL.pathExtension.lowercased()) {
                            discovered.append(fileURL)
                        }
                    }
                }
            } else if supportedExts.contains(url.pathExtension.lowercased()) {
                discovered.append(url)
            }
        }

        var added: [URL] = []
        for url in discovered where !localLibraryFiles.contains(url) {
            localLibraryFiles.append(url)
            added.append(url)
        }
        localLibraryFiles.sort { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        // Crate core (E2): index and analyse the new files (+CrateCore).
        if !added.isEmpty { crateCoreDidAddLocalFiles(added) }
    }

    // MARK: Agents

    /// Only YouTube/Google session cookies are shared with the deck agents.
    public func syncCookiesToAgents(_ cookies: [SerializableCookie]) {
        let scoped = cookies.filter { Self.isYouTubeSessionDomain($0.domain) }
        serverA?.send(.syncCookies(scoped))
        serverB?.send(.syncCookies(scoped))
        streamScanSessionChanged(scoped)
    }

    /// Phase D: copies a streaming service's session (cookies + web storage captured from the Library)
    /// to both deck helpers. Only the service's session domains and player origins are kept. Values are
    /// never logged. The newest capture is cached in memory for helpers that connect later.
    public func syncSessionToAgents(service: StreamingService, cookies: [SerializableCookie], storage: [String: [String: String]]) {
        let scopedCookies = LibraryBridge.sessionCookies(cookies, for: service)
        let scopedStorage = storage.filter { service.isPlayerOrigin(host: $0.key) }
        if let cached = sessionCache[service], cached.cookies == scopedCookies, cached.storage == scopedStorage { return }
        sessionCache[service] = (scopedCookies, scopedStorage)
        let command = AgentCommand.syncSession(service: service, cookies: scopedCookies, storage: scopedStorage)
        serverA?.send(command)
        serverB?.send(command)
        updateServiceSignInHint(service: service, cookies: scopedCookies)
    }

    /// Updates the "signed in" hint for a non-YouTube service from its session cookies.
    func updateServiceSignInHint(service: StreamingService, cookies: [SerializableCookie]) {
        guard service != .youtubeMusic else { return }
        let signedIn = LibraryBridge.looksSignedIn(service: service, cookies: cookies)
        if signedIn != serviceSignedIn.contains(service) {
            if signedIn { serviceSignedIn.insert(service) } else { serviceSignedIn.remove(service) }
        }
    }

    /// Fallback when a session can't be synced: both helpers show their window on the service's sign-in page.
    public func signInOnDecks(_ service: StreamingService) {
        server(for: .a)?.send(.signIn(service: service))
        server(for: .b)?.send(.signIn(service: service))
        statusMessage = "Sign in to \(service.displayName) in the two windows that opened, one for each deck"
    }

    public static func isYouTubeSessionDomain(_ domain: String) -> Bool {
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return ["youtube.com", "google.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public func updateYouTubeSignInStatus(from cookies: [SerializableCookie], domSignedIn: Bool? = nil) {
        let authCookieNames: Set<String> = [
            "SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "LOGIN_INFO"
        ]
        let hasAuthCookie = cookies.contains { cookie in
            authCookieNames.contains(cookie.name)
                && (cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com"))
        }
        let signedIn = (domSignedIn == true) || hasAuthCookie
        if isYouTubeSignedIn != signedIn {
            isYouTubeSignedIn = signedIn
        }
    }

    func updateCastMetadataIfActive(for deck: DeckID) {
        guard castManager.activeDevice != nil,
              let track = deckState(deck).track,
              !track.title.isEmpty else { return }
        castManager.updateNowPlayingMetadata(title: track.title, artist: track.artist)
    }

    public func toggleAgentWindow(_ deck: DeckID) {
        let newValue = !deckState(deck).isShowingAgentWindow
        modifyDeck(deck) { $0.isShowingAgentWindow = newValue }
        server(for: deck)?.send(.showWindow(newValue))
    }

    // MARK: Audio devices

    public func refreshAudioDevices() {
        outputDevices = AudioDeviceManager.outputDevices()
        if selectedMasterDeviceID == nil {
            selectedMasterDeviceID = AudioDeviceManager.defaultOutputDeviceID()
        }
        if let selectedMasterDeviceID,
           !outputDevices.contains(where: { $0.id == selectedMasterDeviceID }) {
            self.selectedMasterDeviceID = AudioDeviceManager.defaultOutputDeviceID()
        }
        if let selectedCueDeviceID,
           !outputDevices.contains(where: { $0.id == selectedCueDeviceID }) {
            self.selectedCueDeviceID = nil
        }
    }

    public func selectMasterDevice(_ id: AudioDeviceID) {
        selectedMasterDeviceID = id
        do {
            try engine.setMasterOutputDevice(id)
        } catch {
            statusMessage = "That output does not work: \(error.localizedDescription)"
        }
    }

    public func selectCueDevice(_ id: AudioDeviceID?) {
        selectedCueDeviceID = id
        do {
            try engine.setCueOutputDevice(id)
        } catch {
            statusMessage = "Those headphones do not work: \(error.localizedDescription)"
        }
    }

    // MARK: Recording

    /// The first service on a deck whose audio must not be recorded, if any.
    var recordingBlockingService: StreamingService? {
        DeckID.allCases.lazy
            .compactMap { self.deckState($0).track?.source.streamingService }
            .first { !$0.allowsMixRecording }
    }

    public func toggleRecording() {
        if isRecording {
            lastRecordingURL = engine.stopRecording() ?? lastRecordingURL
            isRecording = false
            recordingDuration = 0
            if let url = lastRecordingURL {
                statusMessage = "Recording saved: \(url.lastPathComponent)"
            }
        } else {
            if let service = recordingBlockingService {
                statusMessage = "\(service.displayName) songs can't be recorded. Take them off the decks first"
                return
            }
            do {
                _ = try engine.startRecording()
                isRecording = true
            } catch {
                statusMessage = "Recording did not start: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Club Performance Stunts & Themes

    public func cycleColorTheme() {
        let all = StudioColorTheme.allCases
        guard let idx = all.firstIndex(of: colorTheme) else {
            colorTheme = .prismNeon
            return
        }
        colorTheme = all[(idx + 1) % all.count]
    }

    public func triggerBassDrop(_ deck: DeckID) {
        prepareNewStunt()
        reportTutorial(.stuntTriggered, deck: deck)
        let original = liveDeckChannelParams(deck)
        let buildDuration = stuntDuration(.bassDrop, deck: deck)
        let startDelay = stuntStartDelay(deck)

        activeStuntLabel = "DROP • DECK \(deck.rawValue)"
        statusMessage = startDelay > 0
            ? "Drop on Deck \(deck.rawValue) starts on the next beat"
            : "Drop on Deck \(deck.rawValue)"

        stuntRestoreAction = { [weak self] in
            self?.updateDeckParamsLive(deck, isFinal: true) { params in
                params.filter = original.filter
                params.eqLow = original.eqLow
                params.killLow = original.killLow
            }
        }

        stuntTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await Self.waitForStuntStart(startDelay) else { return }
            let start = Date()
            var tick = 0

            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                if elapsed >= buildDuration { break }
                let syncUI = (tick % 4 == 0)
                tick &+= 1

                let raw = min(1.0, elapsed / buildDuration)
                let eased = Float(raw * raw)
                self.updateDeckParamsLive(deck, isFinal: syncUI) { params in
                    params.filter = original.filter + (0.90 - original.filter) * eased
                    params.eqLow = original.eqLow * (1.0 - eased * 0.85)
                    params.killLow = raw > 0.72
                }

                do {
                    try await Task.sleep(nanoseconds: 16_666_667)
                } catch {
                    return
                }
            }

            guard !Task.isCancelled else { return }
            self.updateDeckParamsLive(deck, isFinal: true) { params in
                params.filter = 0.0
                params.killLow = false
                params.eqLow = max(original.eqLow, 1.0)
            }
            self.stuntRestoreAction = nil
            self.activeStuntLabel = "DROP • DECK \(deck.rawValue)"
            self.statusMessage = "Drop done on Deck \(deck.rawValue)"

            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self.activeStuntLabel = nil
            self.stuntTask = nil
        }
    }

    public func triggerEchoFreeze(_ deck: DeckID) {
        prepareNewStunt()
        reportTutorial(.stuntTriggered, deck: deck)
        let original = liveDeckChannelParams(deck)
        let phases = StuntTiming.echoPhases(total: stuntDuration(.echoFreeze, deck: deck))
        let fadeOutDuration = phases.fadeOut
        let floatDuration = phases.float
        let restoreDuration = phases.restore
        let startDelay = stuntStartDelay(deck)

        activeStuntLabel = "ECHO • DECK \(deck.rawValue)"
        statusMessage = startDelay > 0
            ? "Echo on Deck \(deck.rawValue) starts on the next beat"
            : "Echo on Deck \(deck.rawValue)"

        stuntRestoreAction = { [weak self] in
            self?.updateDeckParamsLive(deck, isFinal: true) { params in
                params.channelFader = original.channelFader
                params.fxMode = original.fxMode
                params.fxWet = original.fxWet
                params.fxEnabled = original.fxEnabled
            }
        }

        stuntTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await Self.waitForStuntStart(startDelay) else { return }

            self.updateDeckParamsLive(deck, isFinal: true) { params in
                params.fxMode = .echoOut
                params.fxEnabled = true
                params.fxWet = 0.72
            }

            let start = Date()
            var tick = 0

            // Drop channel fader smoothly so the echo tail floats over the room.
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                if elapsed >= fadeOutDuration { break }
                let syncUI = (tick % 4 == 0)
                tick &+= 1
                let raw = Float(min(1.0, elapsed / fadeOutDuration))
                let eased = raw * raw * (3 - 2 * raw)
                self.updateDeckParamsLive(deck, isFinal: syncUI) { params in
                    params.channelFader = original.channelFader * (1.0 - eased)
                }
                do {
                    try await Task.sleep(nanoseconds: 16_666_667)
                } catch {
                    return
                }
            }

            guard !Task.isCancelled else { return }
            self.updateDeckParamsLive(deck, isFinal: true) { $0.channelFader = 0.0 }

            do {
                try await Task.sleep(nanoseconds: UInt64(floatDuration * 1_000_000_000))
            } catch {
                return
            }

            // Smoothly restore fader & original FX state.
            let restoreStart = Date()
            tick = 0
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(restoreStart)
                if elapsed >= restoreDuration { break }
                let syncUI = (tick % 4 == 0)
                tick &+= 1
                let raw = Float(min(1.0, elapsed / restoreDuration))
                let eased = raw * raw * (3 - 2 * raw)
                self.updateDeckParamsLive(deck, isFinal: syncUI) { params in
                    params.channelFader = original.channelFader * eased
                    params.fxWet = 0.72 * (1.0 - eased) + original.fxWet * eased
                }
                do {
                    try await Task.sleep(nanoseconds: 16_666_667)
                } catch {
                    return
                }
            }

            guard !Task.isCancelled else { return }
            self.updateDeckParamsLive(deck, isFinal: true) { params in
                params.channelFader = original.channelFader
                params.fxMode = original.fxMode
                params.fxWet = original.fxWet
                params.fxEnabled = original.fxEnabled
            }
            self.stuntRestoreAction = nil
            self.activeStuntLabel = nil
            self.stuntTask = nil
            self.statusMessage = "Echo done on Deck \(deck.rawValue)"
        }
    }

    public func triggerVinylBrake(_ deck: DeckID) {
        prepareNewStunt()
        reportTutorial(.stuntTriggered, deck: deck)
        let brakeDuration = stuntDuration(.vinylBrake, deck: deck)
        let startDelay = stuntStartDelay(deck)

        activeStuntLabel = "BRAKE • DECK \(deck.rawValue)"
        statusMessage = startDelay > 0
            ? "Brake on Deck \(deck.rawValue) starts on the next beat"
            : "Brake on Deck \(deck.rawValue)"

        stuntTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard await Self.waitForStuntStart(startDelay) else { return }
            // Read the rate when the brake actually starts, and only then register the restore (a brake
            // cancelled while it waits for the beat has changed nothing).
            let startRate = self.telemetry.playbackRate(for: deck)
            self.stuntRestoreAction = { [weak self] in
                self?.setPlaybackRateLive(deck, rate: 1.0, isFinal: true)
            }
            let start = Date()
            var tick = 0

            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                if elapsed >= brakeDuration { break }
                let syncUI = (tick % 4 == 0)
                tick &+= 1
                let raw = min(1.0, elapsed / brakeDuration)
                let eased = raw * (2.0 - raw)
                let rate = startRate + (0.5 - startRate) * eased
                self.setPlaybackRateLive(deck, rate: rate, isFinal: syncUI)

                do {
                    try await Task.sleep(nanoseconds: 16_666_667)
                } catch {
                    return
                }
            }

            guard !Task.isCancelled else { return }
            if self.deckState(deck).isLocalMode {
                self.engine.localPlayer(for: deck).isPlaying = false
                self.modifyDeck(deck) { $0.isPlaying = false }
            } else {
                self.transportGraceUntil[deck] = Date().addingTimeInterval(0.6)
                self.server(for: deck)?.send(.pause)
                self.modifyDeck(deck) { $0.isPlaying = false }
            }

            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            self.setPlaybackRateLive(deck, rate: 1.0, isFinal: true)
            self.stuntRestoreAction = nil
            self.activeStuntLabel = nil
            self.stuntTask = nil
            self.statusMessage = "Brake done on Deck \(deck.rawValue)"
        }
    }

    /// Length of a one-tap move in seconds: its beat count at the deck's effective tempo (BPM x playback rate),
    /// the old fixed length when the tempo is unknown.
    private func stuntDuration(_ move: StuntMove, deck: DeckID) -> Double {
        StuntTiming.duration(for: move, bpm: effectiveBPM(deck), rate: playbackRate(deck))
    }

    /// Seconds to wait so a one-tap move starts on the deck's next beat (never more than one beat). Zero when
    /// the deck is stopped or has no confident beat position: a local file uses its beat grid and playhead, a
    /// stream its live beat tracker (only while its tempo agrees with the deck's readout within 3 %).
    func stuntStartDelay(_ deck: DeckID) -> Double { stuntBeatDelay(deck) ?? 0 }

    /// `stuntStartDelay`, but nil (not 0) when the deck is stopped or has no confident beat position, so a caller
    /// can tell "on the beat" from "no grid".
    func stuntBeatDelay(_ deck: DeckID) -> Double? {
        guard isPlaying(deck) else { return nil }
        let rate = playbackRate(deck)
        if isLocal(deck) {
            let grid = deckAnalysis[deck]?.grid
            guard StuntTiming.isUsable(grid: grid) else { return nil }
            return StuntTiming.startDelay(grid: grid, positionSeconds: position(deck).current, rate: rate)
        }
        guard let live = liveBeat(deck), live.bpm > 0,
              live.confidence >= BeatGrid.minimumConfidenceForBeatmatch else { return nil }
        if let bpm = effectiveBPM(deck) {
            guard abs(live.bpm / (bpm * max(0.1, rate)) - 1) <= 0.03 else { return nil }
        }
        let framesPerBeat = max(1, sampleRate) * 60.0 / live.bpm
        let phase = (Double(engineFrame) - Double(live.beatEngineFrame)) / framesPerBeat
        return StuntTiming.delayToNextBeat(phase: phase, beatSeconds: 60.0 / live.bpm)
    }

    /// Sleeps until a move's start beat. False when the move was cancelled meanwhile.
    private static func waitForStuntStart(_ seconds: Double) async -> Bool {
        if seconds > 0 {
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return false }
        }
        return !Task.isCancelled
    }

    private func prepareNewStunt() {
        stuntTask?.cancel()
        stuntTask = nil
        stuntRestoreAction?()
        stuntRestoreAction = nil
    }

    /// Stops any running performance stunt (restoring the values it changed), so the autopilot scheduler
    /// (also used by Mix now) starts from the state the planner assumes.
    func cancelManualPerformances() {
        prepareNewStunt()
        activeStuntLabel = nil
    }

    // MARK: Telemetry & Deterministic WebKit GPU Handshake

    private var tapRetryCounter: Int = 0

    public func relockAudioTaps() {
        lastHandshakeAttempt.removeAll()
        enqueueHandshake(decks: [.a, .b], delaySeconds: 0.05, bypassCooldown: true)
        statusMessage = "Connecting the decks' sound again…"
    }

    private func enqueueHandshake(decks: [DeckID], delaySeconds: Double = 0, bypassCooldown: Bool = false) {
        let now = Date()
        for deck in decks {
            guard !deckState(deck).isLocalMode else { continue }
            if !bypassCooldown, let last = lastHandshakeAttempt[deck], now.timeIntervalSince(last) < 6.0 {
                continue
            }
            if !handshakeQueue.contains(deck) {
                handshakeQueue.append(deck)
            }
        }
        guard handshakeTask == nil, !handshakeQueue.isEmpty else { return }
        handshakeTask = Task { @MainActor [weak self] in
            await self?.runHandshakeLoop(initialDelay: delaySeconds)
        }
    }

    private func runHandshakeLoop(initialDelay: Double) async {
        if initialDelay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(initialDelay * 1_000_000_000))
        }

        while !Task.isCancelled && !handshakeQueue.isEmpty {
            let deck = handshakeQueue.removeFirst()
            guard !deckState(deck).isLocalMode, agentPIDs[deck] != nil else { continue }

            lastHandshakeAttempt[deck] = Date()
            await performSingleDeckHandshake(deck)

            if !handshakeQueue.isEmpty && !Task.isCancelled {
                // Allow this deck's WebAudio pulse to return kAudioProcessPropertyIsRunningOutput to 0 before the next deck pulses.
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }

        handshakeTask = nil
    }

    /// The WebKit audio processes a deck's player can be. The silent read-ahead player's process is nobody's deck (it is
    /// told apart by its PID).
    private func webKitPlayers() -> [AudioProcessInfo] {
        AudioDeviceManager.runningWebKitGPUProcesses().filter { $0.pid != streamScan.audioProcess }
    }

    private func performSingleDeckHandshake(_ deck: DeckID) async {
        // Every re-tap comes through here (relock, the 1.5 s tap watchdog, a changed audio process). Re-attaching stops
        // the old tap before the new one starts, and in that gap the helper is heard on the speakers: a silent
        // pre-scan on the deck is stopped first and the helper paused before anything is touched.
        await preScanQuietBeforeRetap(deck)
        guard !Task.isCancelled, !deckState(deck).isLocalMode, agentPIDs[deck] != nil else { return }
        let otherDeck: DeckID = deck == .a ? .b : .a
        let otherClaimed = Set(engine.tappedObjectIDs(for: otherDeck))
        let ownExisting = Set(engine.tappedObjectIDs(for: deck))
        let baselineRunning = Set(webKitPlayers().map(\.objectID))

        let pulseDurationMs = 700
        let pulseStart = Date()
        server(for: deck)?.send(.pulseAudioHandshake(durationMs: pulseDurationMs))

        var candidate: AudioProcessInfo?
        for _ in 0..<24 {
            if Task.isCancelled { return }
            let running = webKitPlayers()
            if let fresh = running.first(where: { !otherClaimed.contains($0.objectID) && !baselineRunning.contains($0.objectID) }) {
                candidate = fresh
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if candidate == nil {
            let running = webKitPlayers()
            if let existing = running.first(where: { ownExisting.contains($0.objectID) && !otherClaimed.contains($0.objectID) }) {
                candidate = existing
            } else if deckState(deck).isPlaying,
                      let fallback = running.first(where: { !otherClaimed.contains($0.objectID) }) {
                candidate = fallback
            }
        }

        if let candidate {
            let attached = engine.attachProcessTap(deck: deck, processObjectIDs: [candidate.objectID], pids: [candidate.pid])
            if deck == .a {
                deckATapPID = attached ? candidate.pid : nil
            } else {
                deckBTapPID = attached ? candidate.pid : nil
            }
            modifyDeck(deck) { $0.isTapActive = attached }
            if !attached {
                statusMessage = "Lyra can't hear streaming songs yet. Allow it in More \u{25B8} Speakers and headphones\u{2026}"
            }
        } else {
            if deck == .a { deckATapPID = nil } else { deckBTapPID = nil }
            modifyDeck(deck) { $0.isTapActive = false }
        }

        let elapsed = Date().timeIntervalSince(pulseStart)
        let remaining = Double(pulseDurationMs) / 1000.0 + 0.05 - elapsed
        if remaining > 0 {
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        }
    }

    private func startTelemetryLoop() {
        telemetryTask?.cancel()
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshTelemetry()
                self.tapRetryCounter += 1
                // Every ~1.5s, ensure CoreAudio Process Taps remain attached and alive.
                if self.tapRetryCounter >= 90 {
                    self.tapRetryCounter = 0
                    for deck in DeckID.allCases {
                        guard self.agentPIDs[deck] != nil, !self.deckState(deck).isLocalMode else { continue }
                        let tappedIDs = self.engine.tappedObjectIDs(for: deck)
                        let tapAlive = self.engine.isTapActive(for: deck)
                            && !tappedIDs.isEmpty
                            && tappedIDs.allSatisfy(AudioDeviceManager.isProcessObjectAlive)
                        let activePID = tapAlive ? self.engine.tappedPIDs(for: deck).first : nil
                        if deck == .a {
                            if self.deckATapPID != activePID { self.deckATapPID = activePID }
                        } else {
                            if self.deckBTapPID != activePID { self.deckBTapPID = activePID }
                        }
                        if self.deckState(deck).isTapActive != tapAlive {
                            self.modifyDeck(deck) { $0.isTapActive = tapAlive }
                        }
                        if !tapAlive {
                            self.enqueueHandshake(decks: [deck], delaySeconds: 0, bypassCooldown: false)
                        }
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 16_666_667)
                } catch {
                    return
                }
            }
        }
    }

    private func refreshTelemetry() {
        let snapshot = engine.telemetrySnapshot()
        telemetry.update(from: snapshot, isPlayingA: deckA.isPlaying, isPlayingB: deckB.isPlaying)
        handleRecordingFailureIfNeeded()
        if isRecording != snapshot.isRecording {
            isRecording = snapshot.isRecording
        }

        applyTelemetry(snapshot.deckA, slice: snapshot.latestSliceA, deck: .a)
        applyTelemetry(snapshot.deckB, slice: snapshot.latestSliceB, deck: .b)
        streamScanTick()
        preScanTick()
    }

    private func applyTelemetry(_ meter: DeckMeterSnapshot, slice: WaveformSlice, deck: DeckID) {
        let currentState = deckState(deck)
        let isLocal = currentState.isLocalMode
        let expectedTapActive = isLocal ? false : meter.isTapActive
        let now = Date()

        if let player = isLocal ? engine.localPlayer(for: deck) : nil {
            let playerPlaying = player.isPlaying
            let playerTime = player.currentTime
            let playerDuration = player.duration
            let effectiveDuration = playerDuration > 0 ? playerDuration : currentState.duration
            let playerRate = player.playbackRate

            telemetry.updatePlayhead(deck: deck, currentTime: playerTime, duration: effectiveDuration)
            if (activePitchBend[deck] ?? 0) == 0 {
                telemetry.updatePlaybackRate(deck: deck, rate: playerRate)
            }

            let timePublishDue = !playerPlaying
                ? abs(currentState.currentTime - playerTime) > 0.08
                : (now.timeIntervalSince(lastPublishedPlayheadAt[deck] ?? .distantPast) >= 2.0
                    && abs(currentState.currentTime - playerTime) > 0.25)

            let needsUpdate =
                currentState.isTapActive != expectedTapActive
                || currentState.isPlaying != playerPlaying
                || (playerDuration > 0 && abs(currentState.duration - playerDuration) > 0.5)
                || abs(currentState.playbackRate - playerRate) > 0.0005
                || timePublishDue

            if needsUpdate {
                modifyDeck(deck) { state in
                    state.isTapActive = expectedTapActive
                    state.isPlaying = playerPlaying
                    if timePublishDue || state.isPlaying != currentState.isPlaying {
                        state.currentTime = playerTime
                        lastPublishedPlayheadAt[deck] = now
                    }
                    if playerDuration > 0 { state.duration = playerDuration }
                    state.playbackRate = playerRate
                }
            }
        } else {
            if currentState.isTapActive != expectedTapActive {
                modifyDeck(deck) { state in
                    state.isTapActive = expectedTapActive
                }
            }
            if currentState.isPlaying || preScanOwnsDeck(deck) {
                recordLearnedWaveformSlice(for: deck, slice: slice, now: now)
            }
        }
    }

    // MARK: MIDI mapping

    private func handleMIDIControl(_ target: MIDIControlTarget, value: Float) {
        let clamped = min(1, max(0, value))
        switch target {
        case .crossfader:
            updateMasterParams { $0.crossfader = clamped * 2 - 1 }
        case .masterVolume:
            updateMasterParams { $0.masterVolume = clamped * 1.25 }
        case .cueVolume:
            updateMasterParams { $0.cueVolume = clamped * 1.25 }
        case .cueMasterMix:
            updateMasterParams { $0.cueMasterMix = clamped }
        case .deckAFader:
            updateDeckParams(.a) { $0.channelFader = clamped }
        case .deckBFader:
            updateDeckParams(.b) { $0.channelFader = clamped }
        case .deckAEQLow:
            updateDeckParams(.a) { $0.eqLow = clamped * 2 }
        case .deckAEQMid:
            updateDeckParams(.a) { $0.eqMid = clamped * 2 }
        case .deckAEQHigh:
            updateDeckParams(.a) { $0.eqHigh = clamped * 2 }
        case .deckAFilter:
            updateDeckParams(.a) { $0.filter = clamped * 2 - 1 }
        case .deckAFXWet:
            updateDeckParams(.a) { params in
                params.fxWet = clamped
                params.fxEnabled = clamped > 0.01
            }
        case .deckBEQLow:
            updateDeckParams(.b) { $0.eqLow = clamped * 2 }
        case .deckBEQMid:
            updateDeckParams(.b) { $0.eqMid = clamped * 2 }
        case .deckBEQHigh:
            updateDeckParams(.b) { $0.eqHigh = clamped * 2 }
        case .deckBFilter:
            updateDeckParams(.b) { $0.filter = clamped * 2 - 1 }
        case .deckBFXWet:
            updateDeckParams(.b) { params in
                params.fxWet = clamped
                params.fxEnabled = clamped > 0.01
            }
        case .deckAPlay, .deckACue, .deckBPlay, .deckBCue:
            break // Trigger targets are handled via onTrigger.
        }
    }

    private func handleMIDITrigger(_ target: MIDIControlTarget) {
        switch target {
        case .deckAPlay: togglePlayPause(.a)
        case .deckBPlay: togglePlayPause(.b)
        case .deckACue: cueReturn(.a)
        case .deckBCue: cueReturn(.b)
        default: break
        }
    }
}
