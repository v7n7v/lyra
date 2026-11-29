import Foundation

// Learn Lyra lessons. Order = the order the picker and the tour show.
//
// Writing rules (the catalog tests enforce the ones a machine can check):
//  - Plain words; a term gets a few-word explanation the first time it matters.
//  - Second person; a body is at most three sentences and 240 characters; a title at most 40.
//  - Captions (the subtitle a demo shows) are at most 60 characters; a demo with actions has one.
//  - A demo lasts 4-30 s (AI DJ blends up to 45 s) and leaves the console in a sensible state.
//  - Lessons never clear the learner's queue and only touch hot cues / mix points on the sample songs.
//  - Streaming (sign-in, service panes, YouTube search) is explained, never automated.
public enum TutorialCatalog {
    public static let lessons: [TutorialLesson] = [
        welcome,
        yourMusic,
        liteAutopilot,
        liteMixNow,
        liteTempoFix,
        liteCrossfader,
        advancedTour,
        advancedDecks,
        advancedWaveforms,
        advancedCues,
        advancedMixer,
        advancedEffects,
        advancedAutopilot,
        advancedBrowse,
        advancedSetList,
        advancedOutputs,
    ]

    public static func lesson(id: String) -> TutorialLesson? { lessons.first { $0.id == id } }
}

// MARK: - Sample shorthand used by the lesson files

extension TutorialCatalog {
    static let startingOver = "starting-over"   // 122 BPM
    static let lostUtopia = "lost-utopia"       // 127 BPM
    static let flyingTemple = "flying-temple"   // 128 BPM
    static let ascend = "ascend"                // 130 BPM
    static let gloryDays = "glory-days"         // 184 BPM

    /// A seek to `seconds` before the end of a sample (so a blend is heard soon).
    static func nearEnd(_ sampleID: String, _ deck: DeckID, before seconds: Double) -> TutorialAction {
        let length = TutorialSampleLibrary.sample(id: sampleID)?.durationSeconds ?? 120
        return .seek(deck, seconds: max(0, (length - seconds).rounded()))
    }
}

// MARK: - Known, audible console states for demos

extension TutorialCatalog {
    /// Before a demo that plays Deck A: Deck B paused and the crossfader on Deck A, so the demo is heard even
    /// after a blend left the mixer on the other side. Safe on both consoles.
    static let deckAOnly: [TutorialAction] = [.pause(.b), .glideCrossfader(to: -1, seconds: 0.3)]
    /// Before a demo that plays both decks: both paused and the crossfader in the middle.
    static let bothDecks: [TutorialAction] = [.pause(.a), .pause(.b), .glideCrossfader(to: 0, seconds: 0.3)]
    /// `deckAOnly` plus EQ flat, filter off, FX off and faders up (Advanced only).
    static let deckAOnlyAdvanced: [TutorialAction] = deckAOnly + [.resetMixer]
    /// `bothDecks` plus EQ flat, filter off, FX off and faders up (Advanced only).
    static let bothDecksAdvanced: [TutorialAction] = bothDecks + [.resetMixer]

    /// Puts all five samples in Local Files (loading a sample adds it to the library), leaving Starting Over on
    /// Deck A and Flying Temple on Deck B, paused. For steps whose "Try it" needs songs in the list: on a fresh
    /// install Local Files is empty.
    static let samplesInLocalFiles: [TutorialAction] = [.pause(.a), .pause(.b)] + [gloryDays, ascend, lostUtopia, startingOver]
        .map { TutorialAction.loadSample(sampleID: $0, deck: .a, autoPlay: false) }
        + [.loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false)]

    /// Deck A playing mid-song, Deck B loaded and waiting: what Mix now needs (heard from the start).
    static let mixNowSetup: [TutorialAction] = [.setAIDJ(false)] + deckAOnly + [
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
        .seek(.a, seconds: 60),
        .loadSample(sampleID: ascend, deck: .b, autoPlay: false),
    ]
}

// MARK: - Both consoles

extension TutorialCatalog {
    static let welcome = TutorialLesson(
        id: "welcome", title: "Welcome to Lyra",
        summary: "What Lyra is, the two consoles, the AI DJ and where to find help.",
        console: .both, minutes: 3, symbol: "hand.wave",
        steps: [
            TutorialStep(
                id: "hello", title: "Welcome to Lyra",
                body: "Lyra plays songs and mixes them like a DJ. You can mix by hand, or let Lyra do it for you. This tutorial uses free sample songs, so you don't need any music of your own.",
                demo: [
                    .caption("Lyra is a DJ app: it plays and mixes songs"),
                    .wait(seconds: 3),
                    .caption("The lessons use free sample songs, not your music"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "two-consoles", title: "Two consoles, one switch",
                body: "Lite is the simple console: two songs, a crossfader and the AI DJ. Advanced is the full DJ console. Switch in the ⋯ menu, under View, any time; the music keeps playing.",
                anchor: .modeSwitch,
                demo: [
                    .spotlight(.modeSwitch),
                    .caption("Lite is simple and calm"),
                    .wait(seconds: 3),
                    .caption("Advanced has every DJ control"),
                    .wait(seconds: 3),
                    .caption("Switch in the ⋯ menu, under View"),
                    .wait(seconds: 2),
                ]),
            TutorialStep(
                id: "ai-dj", title: "Meet the AI DJ",
                body: "The AI DJ plays your songs and mixes them for you. Click its key at the top to open the setup: what to play, how to mix, and what happens when the queue ends. Its light shows when it is on.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("The AI DJ key opens the AI DJ setup"),
                    .wait(seconds: 3),
                    .spotlight(.headerStatusStrip),
                    .caption("This strip shows what plays now, then what is next"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "learn-button", title: "Learn is always here",
                body: "Open the ⋯ menu and choose Learn Lyra to pick a lesson, repeat one, or watch the whole tour. Press Esc to leave the tutorial at any moment.",
                anchor: .learnButton,
                demo: [
                    .spotlight(.learnButton),
                    .caption("The ⋯ menu opens Learn Lyra any time"),
                    .wait(seconds: 3),
                    .caption("Esc leaves the tutorial and keeps the music going"),
                    .wait(seconds: 2),
                ]),
            TutorialStep(
                id: "volume", title: "Master volume",
                body: "This slider sets how loud everything is. Turn it down now if the samples sound too loud. Double-click it to go back to the default.",
                anchor: .masterVolume,
                demo: [
                    .spotlight(.masterVolume),
                    .caption("Master volume controls the loudness of the whole mix"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "settings", title: "Settings",
                body: "Settings, in the ⋯ menu, holds your preferences: how songs load, Deck SYNC, the waveform colours, the AI DJ connection and the effect bank. Open it any time to change them.",
                anchor: .settingsButton,
                demo: [
                    .spotlight(.settingsButton),
                    .caption("Settings: loading, SYNC, waveforms, AI DJ and effects"),
                    .wait(seconds: 4),
                ]),
        ])

    static let yourMusic = TutorialLesson(
        id: "your-music", title: "Find music",
        summary: "The crate: sources, one search, the fit lights, and loading a song onto a deck.",
        console: .both, minutes: 5, symbol: "square.stack",
        steps: [
            TutorialStep(
                id: "crate", title: "The crate",
                body: "The crate holds all your music. Closed, it is one line at the bottom with a search field and what plays next. Click its arrow, or press ⌘L, to open it.",
                anchor: .crateCollapsedStrip,
                setup: [.setCrateOpen(false)],
                demo: [
                    .spotlight(.crateCollapsedStrip),
                    .caption("Closed: one line with search and Up next"),
                    .wait(seconds: 3),
                    .setCrateOpen(true),
                    .spotlight(.crate),
                    .caption("Open: the songs, and Up next on the right"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.crateOpened, instruction: "Click the arrow to open the crate")),
            TutorialStep(
                id: "sources", title: "Where songs come from",
                body: "A source decides which songs the list shows: Search everything, Up next, History, your Library, your crates and your streaming sites. Pick one on the left, or in the menu at the top in Lite.",
                anchor: .crateSources,
                setup: [.setCrateOpen(true)],
                demo: [
                    .selectCrateTab(.history),
                    .caption("History: songs you already played"),
                    .wait(seconds: 3),
                    .selectCrateTab(.queue),
                    .caption("Up next: what plays next"),
                    .wait(seconds: 3),
                    .selectCrateTab(.streaming),
                    .caption("Streaming: your music sites"),
                    .wait(seconds: 3),
                    .selectCrateTab(.localFiles),
                    .caption("Library: the songs on your Mac"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.crateTabChanged, instruction: "Pick a different source")),
            TutorialStep(
                id: "search", title: "Find a song with ⌘K",
                body: "Press ⌘K, or click the search field, and type. One search looks through your Library, History, crates and YouTube Music. Esc clears it.",
                anchor: .crateSearch,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .spotlight(.crateSearch),
                    .caption("Typing a few letters finds the song"),
                    .searchCrate("temple"),
                    .wait(seconds: 3),
                    .spotlight(.crateSongTable),
                    .caption("Flying Temple is in the results"),
                    .wait(seconds: 3),
                    .spotlight(.crateSearch),
                    .caption("Clear the field to see every song again"),
                    .searchCrate(""),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.searched, instruction: "Press ⌘K and type a song name")),
            TutorialStep(
                id: "fit", title: "Will it mix well?",
                body: "Each row shows tempo and key. The small lights say how well a song mixes with the one playing: green fits, amber is close, grey does not fit. Tempo is green within 2 percent.",
                anchor: .crateSongTable,
                setup: samplesInLocalFiles + deckAOnly + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .spotlight(.crateSongTable),
                    .caption("The lights compare each song with Deck A"),
                    .wait(seconds: 4),
                    .caption("Green fits, amber is close, grey does not fit"),
                    .wait(seconds: 4),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "load", title: "Load a song onto a deck",
                body: "Hover a song and press its A or B key to load it on that deck. Return adds it to Up next. You can also drag a song onto a deck.",
                anchor: .crateSongTable,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .caption("Loading Starting Over onto Deck A"),
                    .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
                    .wait(seconds: 2),
                    .caption("And Flying Temple onto Deck B"),
                    .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.loaded, instruction: "Press A or B on any song in the list")),
            TutorialStep(
                id: "local-files", title: "Your Library",
                body: "Your Library lists the songs on your Mac; the five sample songs are already here. Add files or a folder from the + menu, or drop audio onto the list. Lyra reads MP3, WAV, FLAC, M4A, AIFF and AAC.",
                anchor: .localFiles,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .spotlight(.localFiles),
                    .caption("Add files, or drop songs onto this list"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "streaming", title: "Streaming and signing in",
                body: "Streaming sites like YouTube Music, Spotify and Apple Music sit in the sources list. You sign in yourself, inside the page; Lyra never signs in for you.",
                anchor: .crateSources,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.crateSources),
                    .caption("Each streaming site is a source of its own"),
                    .wait(seconds: 3),
                    .spotlight(.crateSearch),
                    .caption("The one search also finds YouTube Music songs"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "history", title: "History",
                body: "History lists songs you played, newest first. Each row has the same A and B keys, so you can load any of them again.",
                anchor: .historyList,
                setup: [.setCrateOpen(true), .selectCrateTab(.history)],
                demo: [
                    .spotlight(.historyList),
                    .caption("Everything you played is listed here"),
                    .wait(seconds: 3),
                    .caption("A or B on a row plays it again"),
                    .wait(seconds: 2.5),
                ]),
        ])
}

// MARK: - Facts about anchors and actions (used by the catalog validation tests)

extension TutorialAnchor {
    /// Which console shows this control: `.both` for the top bar and the crate, `.lite` for the Lite-only
    /// controls, `.advanced` for everything else. A lesson may only use anchors its console shows.
    var console: TutorialConsole {
        switch self {
        case .modeSwitch, .learnButton, .settingsButton, .masterVolume,
             .crate, .crateTabs, .crateServiceMenu, .crateSearch, .cratePaneToggle, .localFiles,
             .historyList, .queueList, .keepPlaying, .smartOrder,
             .aiDJHeaderKey, .aiDJSetup, .headerMenu, .headerStatusStrip,
             .crateCollapsedStrip, .crateSources, .crateSongTable, .crateUpNext, .crateWhenQueueEnds:
            return .both
        case .liteDeck, .liteTempoFix, .liteCrossfader, .liteAutopilot, .liteMixNow, .liteStyle, .liteUpNext:
            return .lite
        case .recordButton, .routingButton,
             .deckCard, .deckPlay, .deckPlatter, .deckBPM, .deckTempoFix, .deckSync, .deckPitch, .deckHotCues,
             .deckMixPoints, .deckFX,
             .mixerEQ, .mixerFilter, .mixerTrim, .channelFader, .headphoneCue, .crossfader, .crossfaderCurve,
             .mixNow, .autopilotRow, .transitionBars, .tempoMode, .performanceBar, .xyPad, .waveformStage,
             .aiDJKey, .aiDJSkip, .deckEffectKey, .waveformLanes, .waveformOverview, .waveformMixWindow, .foldedDecks:
            return .advanced
        }
    }
}

extension TutorialAction {
    /// The keyboard / menu action this implies, for the actions Lite hides (`InterfaceModePresentation`).
    var impliedConsoleAction: ConsoleAction? {
        switch self {
        case .setHotCue, .triggerHotCue, .clearHotCue: return .hotCue
        case .selectFX, .glideFXWet, .showXYPad: return .effects
        case .stunt: return .stunt
        case .tapTempo: return .tapBPM
        case .glideEQ, .glideFilter, .resetMixer: return .eqFilter
        case .mixNow: return .mixNow
        case .setAutopilot, .setAIDJ: return .autopilot
        case .play, .pause: return .playPause
        case .setCrateOpen, .selectCrateTab, .searchCrate: return .library
        default: return nil
        }
    }

    /// Controls that exist only on the Advanced console (Lite has no control for them), beyond the actions
    /// `InterfaceModePresentation.hiddenInLite` already names.
    var isAdvancedOnly: Bool {
        switch self {
        case .glideChannelFader, .setCrossfaderCurve, .nudgeBPM, .roundBPM, .resetBPM, .sync,
             .setMixPointHere, .clearMixPoints, .setTransitionBars, .setTempoMode, .smartOrder, .setWaveformZoom:
            return true
        default:
            return impliedConsoleAction.map { InterfaceModePresentation.hiddenInLite.contains($0) } ?? false
        }
    }

    /// How long this action takes by itself (waits and glides); other actions count as instant.
    var scriptedSeconds: Double {
        switch self {
        case .wait(let s): return s
        case .glideCrossfader(_, let s), .glideChannelFader(_, _, let s), .glideEQ(_, _, _, let s),
             .glideFilter(_, _, let s), .glideFXWet(_, _, let s):
            return s
        default: return 0
        }
    }
}
