import Foundation

// Learn Lyra for the one console (the Mac app). The two-console lessons (`TutorialCatalog.lessons`) stay for the Windows
// app, which still has Lite and Advanced.
//
// The same writing rules as there; `OneConsoleLessonsTests` checks them. Two more:
//  - A lesson that teaches the same subject keeps the old lesson's id: finished lessons are stored by id.
//  - A sentence that is still true keeps its exact words: the recorded voice is found by the text
//    (`TutorialNarration`), so a changed sentence is silent until it is recorded again.

extension TutorialCatalog {
    /// Every lesson of the one console, in the order the list shows them.
    public static let oneConsole: [TutorialLesson] = [
        firstSong,
        findMusic,
        letLyraDJ,
        upNext,
        theDecks,
        theMixer,
        padsAndEffects,
        theWaveforms,
        outputs,
    ]

    /// What the hands-free tour plays: the three lessons a new user needs. The others are for when they are wanted.
    public static let oneConsoleTour: [TutorialLesson] = [firstSong, findMusic, letLyraDJ]
}

// MARK: - Where a control is on the one console

extension TutorialAnchor {
    /// The deck whose "Effects and sounds" drawer holds this control; nil for a control that is not in one.
    public var drawerDeck: DeckID? {
        switch self {
        case .deckHotCues(let deck), .deckFX(let deck), .deckEffectKey(let deck), .deckPitch(let deck), .mixerTrim(let deck):
            return deck
        case .performanceBar, .xyPad:
            return .a   // Deck A's drawer stands for both
        default:
            return nil
        }
    }

    /// Controls in the mixer's "Bass and treble" drawer.
    public var isInToneDrawer: Bool {
        switch self {
        case .mixerEQ, .mixerFilter: return true
        default: return false
        }
    }

    /// Controls of the Up next column, which can be folded away.
    public var isInUpNext: Bool {
        switch self {
        case .crateUpNext, .queueList, .smartOrder, .crateWhenQueueEnds, .keepPlaying: return true
        default: return false
        }
    }
}

// MARK: - Known states for the demos

extension TutorialCatalog {
    /// The list shows the sample songs, with the decks and the mixer on screen.
    private static let samplesOnScreen: [TutorialAction] =
        samplesInLocalFiles + [.setCrateOpen(false), .selectCrateTab(.localFiles)]

    /// Deck A alone with one song, every control at rest.
    private static func oneSong(_ sampleID: String) -> [TutorialAction] {
        deckAOnlyAdvanced + [.loadSample(sampleID: sampleID, deck: .a, autoPlay: false)]
    }

    /// Both decks can be heard, every control at rest.
    private static func twoSongs(_ a: String, _ b: String) -> [TutorialAction] {
        bothDecksAdvanced + [
            .loadSample(sampleID: a, deck: .a, autoPlay: false),
            .loadSample(sampleID: b, deck: .b, autoPlay: false),
        ]
    }

    /// Where Lost Utopia starts when the AI DJ is to mix out of it: its last good place to leave is 36 seconds before its
    /// end, so the mix is still a few seconds ahead when a caption points at it.
    private static let beforeTheMix: Double = 48

    /// Deck A plays a song that is nearly over, so the AI DJ takes it over and a mix is heard soon.
    private static let nearlyOver: [TutorialAction] = [.setAIDJ(false)] + deckAOnlyAdvanced + [
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
        nearEnd(lostUtopia, .a, before: beforeTheMix),
    ]
}

// MARK: - The three lessons of the tour

extension TutorialCatalog {
    static let firstSong = TutorialLesson(
        id: "welcome", title: "Your first song",
        summary: "What is where, playing a song, and letting Lyra DJ.",
        console: .both, minutes: 2, symbol: "hand.wave",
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
                id: "layout", title: "Everything on one screen",
                body: "The waveforms are at the top. Below them are Deck A, the mixer and Deck B, and your songs are always at the bottom.",
                anchor: .waveformLanes,
                setup: [.setCrateOpen(false)],
                demo: [
                    .spotlight(.waveformLanes),
                    .caption("Each song is drawn as a scrolling waveform"),
                    .wait(seconds: 3),
                    .spotlight(.deckCard(.a)),
                    .caption("Deck A plays one song"),
                    .wait(seconds: 2.5),
                    .spotlight(.deckCard(.b)),
                    .caption("Deck B plays another"),
                    .wait(seconds: 2.5),
                    .spotlight(.crossfader),
                    .caption("The crossfader blends between the decks"),
                    .wait(seconds: 2.5),
                    .spotlight(.crateSongTable),
                    .caption("Your songs are always here"),
                    .wait(seconds: 2.5),
                ]),
            TutorialStep(
                id: "play-a-song", title: "Play a song",
                body: "Every song in the list has an A key and a B key. Press A and the song plays on Deck A. That is all it takes.",
                anchor: .crateSongTable,
                setup: samplesOnScreen + deckAOnlyAdvanced,
                demo: [
                    .caption("Pressing A on Lost Utopia"),
                    .wait(seconds: 1.5),
                    .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
                    .spotlight(.deckCard(.a)),
                    .caption("It plays on Deck A at once"),
                    .wait(seconds: 6),
                    .spotlight(.masterVolume),
                    .caption("Volume sets how loud everything is"),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.loaded, deck: .a, instruction: "Press A on any song in the list")),
            TutorialStep(
                id: "ai-dj", title: "Or let Lyra DJ",
                body: "Add songs to Up next with their + key and press Start AI DJ at the top. Lyra plays them and mixes each into the next. Press the key again to stop; the songs on the decks keep playing.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("One press, and Lyra is the DJ"),
                    .wait(seconds: 3),
                    .spotlight(.headerStatusStrip),
                    .caption("This line says what it does next"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "learn-button", title: "Lyra explains itself",
                body: "Point at any button and the line at the top says what it does. Help, at the top right, has every lesson. Press Esc to leave the tutorial at any moment.",
                anchor: .learnButton,
                demo: [
                    .spotlight(.headerStatusStrip),
                    .caption("Point at a button, and this line explains it"),
                    .wait(seconds: 3),
                    .spotlight(.learnButton),
                    .caption("Help has every lesson"),
                    .wait(seconds: 2),
                    .caption("Esc leaves the tutorial and keeps the music going"),
                    .wait(seconds: 2),
                ]),
        ])

    static let findMusic = TutorialLesson(
        id: "your-music", title: "Find music",
        summary: "One search, your files and streaming sites, and what the lights say.",
        console: .both, minutes: 2, symbol: "square.stack",
        steps: [
            TutorialStep(
                id: "search", title: "Find a song with ⌘K",
                body: "Press ⌘K, or click the search field, and type. One search looks through all your songs and YouTube Music.",
                anchor: .crateSearch,
                setup: samplesInLocalFiles + [.setCrateOpen(false), .searchCrate("")],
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
                id: "next-song", title: "The next song waits",
                body: "The first song starts at once. While it plays, a song you put on the other deck waits there until you mix it in. You can also drag a song onto a deck.",
                anchor: .crateSongTable,
                setup: samplesOnScreen + deckAOnlyAdvanced,
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .caption("Playing Deck A"),
                    .wait(seconds: 3),
                    .caption("Pressing B on Ascend"),
                    .loadSample(sampleID: ascend, deck: .b, autoPlay: false),
                    .spotlight(.deckCard(.b)),
                    .wait(seconds: 3),
                    .spotlight(.mixNow),
                    .caption("Mix now blends into it when you are ready"),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.loaded, deck: .b, instruction: "Press B on any song in the list")),
            TutorialStep(
                id: "fit", title: "Will it mix well?",
                body: "Each row shows tempo and key. The small lights say how well a song mixes with the one playing: green fits, amber is close, gray does not fit. Tempo is green within 2 percent.",
                anchor: .crateSongTable,
                setup: samplesOnScreen + deckAOnlyAdvanced,
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .spotlight(.crateSongTable),
                    .caption("The lights compare each song with Deck A"),
                    .wait(seconds: 4),
                    .caption("Green fits, amber is close, gray does not fit"),
                    .wait(seconds: 4),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "sources", title: "Where songs come from",
                body: "The menu beside the search picks which songs you see: all of them, Up next, History, the files on this Mac, a streaming site or a playlist of your own.",
                anchor: .crateSources,
                setup: samplesOnScreen,
                demo: [
                    .spotlight(.crateSources),
                    .selectCrateTab(.history),
                    .caption("History: songs you already played"),
                    .wait(seconds: 3),
                    .selectCrateTab(.queue),
                    .caption("Up next: what plays next"),
                    .wait(seconds: 3),
                    .selectCrateTab(.localFiles),
                    .caption("Files on this Mac: your own music"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.crateTabChanged, instruction: "Pick something else in the menu")),
            TutorialStep(
                id: "local-files", title: "Add your own music",
                body: "Drop audio files or a folder onto the list, or press ⌘O to choose them. Lyra reads MP3, WAV, FLAC, M4A, AIFF and AAC.",
                anchor: .localFiles,
                setup: samplesOnScreen,
                demo: [
                    .spotlight(.localFiles),
                    .caption("Add files, or drop songs onto this list"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "streaming", title: "Streaming sites",
                body: "YouTube Music, Spotify and Apple Music are in the same menu. You sign in yourself, inside the page. The songs there have the same A, B and + keys as your list.",
                anchor: .crateSources,
                setup: [.setCrateOpen(false)],
                demo: [
                    .spotlight(.crateSources),
                    .caption("Each streaming site is a source of its own"),
                    .wait(seconds: 3),
                    .spotlight(.crateSearch),
                    .caption("The one search also finds YouTube Music songs"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "bigger-list", title: "A bigger list",
                body: "Press ⌘L to see more songs. The decks fold into one line, the waveforms stay on top and the music keeps playing. Press ⌘L again to go back.",
                anchor: .crateCollapsedStrip,
                setup: samplesOnScreen,
                demo: [
                    .spotlight(.crateCollapsedStrip),
                    .caption("Click Bigger list, or press ⌘L"),
                    .wait(seconds: 2.5),
                    .setCrateOpen(true),
                    .spotlight(.foldedDecks),
                    .caption("The decks are in this one line now"),
                    .wait(seconds: 4),
                    .setCrateOpen(false),
                    .spotlight(.deckCard(.a)),
                    .caption("⌘L again brings the decks back"),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.crateOpened, instruction: "Press ⌘L, or click Bigger list")),
        ])

    // The id keeps its old name ("adv-autopilot"): learners' finished lessons are stored by id.
    static let letLyraDJ = TutorialLesson(
        id: "adv-autopilot", title: "Let Lyra DJ",
        summary: "Watch the AI DJ mix two songs, set it up, and mix with one press yourself.",
        console: .both, minutes: 2, symbol: "wand.and.stars",
        steps: [
            TutorialStep(
                id: "watch", title: "Watch a real mix",
                body: "The song on Deck A is nearly over. Press Start AI DJ and Lyra mixes it into the next song, within about half a minute. Skip, beside the key, mixes sooner.",
                anchor: .aiDJHeaderKey,
                setup: nearlyOver,
                demo: [
                    .caption("Adding a song to follow, then turning on the AI DJ"),
                    .queueSamples([ascend]),
                    .setTransitionBars(4),
                    .setAIDJ(false),
                    nearEnd(lostUtopia, .a, before: beforeTheMix),
                    .play(.a),
                    .setAIDJ(true),
                    .wait(seconds: 8),
                    .spotlight(.headerStatusStrip),
                    .caption("This line counts down to the mix"),
                    .wait(seconds: 10),
                    .spotlight(.crossfader),
                    .caption("The mix has begun: Deck B takes over"),
                    .wait(seconds: 18),
                    .setAIDJ(false),
                    .setTransitionBars(8),
                    .spotlight(.aiDJHeaderKey),
                    .caption("The AI DJ is off; the music keeps playing"),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.autopilotStarted, instruction: "Press Start AI DJ at the top")),
            TutorialStep(
                id: "setup", title: "What it plays, how it mixes",
                body: "Options, beside the key, asks three questions: what to play, how long a mix lasts, and what to do when your songs run out. The rest is under More about mixing.",
                anchor: .aiDJSetup,
                demo: [
                    .spotlight(.aiDJSetup),
                    .caption("Click Options, beside the key"),
                    .wait(seconds: 3),
                    .caption("Three questions; you can leave them as they are"),
                    .wait(seconds: 4),
                ],
                goal: TutorialGoal(.barsChanged, instruction: "Open Options and pick how long a mix should last")),
            TutorialStep(
                id: "mix-now", title: "Mix now",
                body: "Mix now blends into the next song by itself. The button counts down to the right beat, then shows how far the mix is. Press it again to stop.",
                anchor: .mixNow,
                setup: mixNowSetup + [.resetMixer],
                demo: [
                    .caption("Pressing Mix now"),
                    .mixNow,
                    .wait(seconds: 6),
                    .spotlight(.mixNow),
                    .caption("The button shows the progress of the mix"),
                    .wait(seconds: 10),
                ],
                goal: TutorialGoal(.mixNowStarted, instruction: "Press Mix now")),
            TutorialStep(
                id: "streaming-cuts", title: "Why streaming songs cut",
                body: "Spotify and Apple Music let only one song play at a time per account. Two songs from the same one cannot overlap, so the AI DJ cuts between them. Local files and YouTube Music can blend.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("Two Spotify songs in a row: the AI DJ can only cut"),
                    .wait(seconds: 4),
                    .caption("A local song and a Spotify song can still blend"),
                    .wait(seconds: 4),
                ]),
        ])
}

// MARK: - Up next, the decks and the mixer

extension TutorialCatalog {
    static let upNext = TutorialLesson(
        id: "adv-set-list", title: "Up next",
        summary: "Line songs up, put them in a good order and keep one in its place.",
        console: .advanced, minutes: 1, symbol: "list.number",
        steps: [
            TutorialStep(
                id: "queue", title: "Line songs up",
                body: "Up next holds the songs that will play, in order. Press a song's + key, or Return, to add it. Drag to reorder, and press Delete to remove one.",
                anchor: .crateSongTable,
                setup: samplesOnScreen,
                demo: [
                    .caption("Adding three sample songs to Up next"),
                    .queueSamples([ascend, gloryDays, lostUtopia]),
                    .spotlight(.crateUpNext),
                    .caption("They will play in this order"),
                    .wait(seconds: 4),
                    .spotlight(.crateSongTable),
                    .caption("Your turn: add a song with its + key"),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.queued, instruction: "Press the + key on a song to add it to Up next")),
            TutorialStep(
                id: "good-order", title: "Put it in a good order",
                body: "Edit, above Up next, puts the songs in a good order by tempo, key and energy. The energy can stay steady, build up, or peak and then cool down.",
                anchor: .smartOrder,
                setup: [.setCrateOpen(true), .queueSamples([ascend, gloryDays, lostUtopia])],
                demo: [
                    .spotlight(.smartOrder),
                    .caption("Choosing Put in a Good Order"),
                    .smartOrder,
                    .wait(seconds: 3),
                    .spotlight(.crateUpNext),
                    .caption("The songs now flow into each other"),
                    .wait(seconds: 4),
                ],
                goal: TutorialGoal(.smartOrdered, instruction: "Open Edit and choose Put in a Good Order")),
            TutorialStep(
                id: "pin", title: "Keep a song in its place",
                body: "Point at a song in Up next and press its pin. A pinned song stays where it is when the list is put in order.",
                anchor: .crateUpNext,
                setup: [.setCrateOpen(true), .queueSamples([ascend, gloryDays, lostUtopia])],
                demo: [
                    .spotlight(.crateUpNext),
                    .caption("A pinned song keeps its place"),
                    .wait(seconds: 4),
                ]),
        ])

    static let theDecks = TutorialLesson(
        id: "adv-decks", title: "The decks",
        summary: "Play, jump inside a song, match two tempos and correct a tempo.",
        console: .advanced, minutes: 2, symbol: "opticaldisc",
        steps: [
            TutorialStep(
                id: "play", title: "Play and pause",
                body: "Press the play button to start a song and press it again to pause. The space bar does the same for Deck A, and Shift with the space bar for Deck B.",
                anchor: .deckPlay(.a),
                setup: oneSong(startingOver),
                demo: [
                    .seek(.a, seconds: 30),
                    .caption("Playing Deck A"),
                    .play(.a),
                    .wait(seconds: 5),
                    .caption("Pausing it again"),
                    .pause(.a),
                    .wait(seconds: 1),
                ],
                goal: TutorialGoal(.played, deck: .a, instruction: "Press play on Deck A")),
            TutorialStep(
                id: "jump", title: "Jump inside a song",
                body: "The small waveform on each deck is the whole song. Click it to jump to that spot, or drag the platter to move bit by bit. The last 30 seconds are marked in magenta.",
                anchor: .waveformOverview(.a),
                setup: oneSong(startingOver),
                demo: [
                    .spotlight(.waveformOverview(.a)),
                    .caption("The whole song, in the same colors"),
                    .wait(seconds: 3),
                    .caption("Click it to jump to that spot"),
                    .seek(.a, seconds: 150),
                    .wait(seconds: 3),
                    .caption("The last 30 seconds are marked in magenta"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "sync", title: "Match the speed",
                body: "Match speed makes this deck as fast as the other one, so the beats line up. DJs call it sync. Here Deck A plays the slower song, so press it on Deck A.",
                anchor: .deckSync(.a),
                setup: twoSongs(startingOver, flyingTemple),
                demo: [
                    .seek(.a, seconds: 30),
                    .seek(.b, seconds: 30),
                    .play(.b),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Deck A plays the slower song"),
                    .wait(seconds: 4),
                    .spotlight(.deckSync(.a)),
                    .caption("Pressing Match speed on Deck A"),
                    .sync(.a),
                    .wait(seconds: 3),
                    .spotlight(.deckBPM(.a)),
                    .caption("Now both play at one speed, and the beats match"),
                    .wait(seconds: 5),
                    .pause(.a),
                    .pause(.b),
                    .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
                ],
                goal: TutorialGoal(.synced, deck: .a, instruction: "Press Match speed on Deck A")),
            TutorialStep(
                id: "tempo", title: "The song's tempo",
                body: "BPM means beats per minute: how fast a song is. Click the number to change the song's speed, correct the reading, or tap the beat yourself.",
                anchor: .deckBPM(.a),
                setup: oneSong(startingOver),
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Nudge: a tiny change to the reading"),
                    .nudgeBPM(.a, by: 0.5),
                    .wait(seconds: 2),
                    .caption("Tap tempo: eight taps on the beat"),
                    .tapTempo(.a, taps: 8),
                    .wait(seconds: 2),
                    .caption("Undo changes puts the reading back"),
                    .resetBPM(.a),
                    .wait(seconds: 2),
                    .pause(.a),
                ],
                goal: TutorialGoal(.bpmNudged, deck: .a, instruction: "Click the BPM, then press +0.1 or −0.1")),
            TutorialStep(
                id: "tempo-fix", title: "Fix a half or double reading",
                body: "Sometimes Lyra reads a song at half or double its real speed. Hold the BPM number down and pick half or double time to fix it. Lyra remembers the fix for that song.",
                anchor: .deckTempoFix(.a),
                setup: oneSong(gloryDays) + [.setTempoMultiplier(.a, 1)],
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Lyra hears Glory Days at half speed: about 92 BPM"),
                    .wait(seconds: 3),
                    .caption("Double time: now it reads 184"),
                    .setTempoMultiplier(.a, 2),
                    .wait(seconds: 5),
                    .caption("Picking Detected tempo goes back to 92"),
                    .setTempoMultiplier(.a, 1),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.tempoFixChanged, deck: .a, instruction: "Hold Deck A's BPM and pick half or double time")),
        ])

    static let theMixer = TutorialLesson(
        id: "adv-mixer", title: "The mixer",
        summary: "The crossfader, the volume faders, bass and treble, and the filter.",
        console: .advanced, minutes: 2, symbol: "slider.vertical.3",
        steps: [
            TutorialStep(
                id: "crossfader", title: "The crossfader",
                body: "The crossfader blends the two decks. Far left is Deck A only, the middle is both, and far right is Deck B only.",
                anchor: .crossfader,
                setup: twoSongs(startingOver, flyingTemple),
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .glideCrossfader(to: -1, seconds: 0.3),
                    .play(.a),
                    .play(.b),
                    .caption("Left: only Deck A"),
                    .wait(seconds: 3),
                    .caption("Sliding to Deck B"),
                    .glideCrossfader(to: 1, seconds: 6),
                    .caption("Right: only Deck B"),
                    .wait(seconds: 2),
                    .glideCrossfader(to: 0, seconds: 2),
                    .pause(.a),
                    .pause(.b),
                ],
                goal: TutorialGoal(.crossfaderMoved, instruction: "Drag the crossfader")),
            TutorialStep(
                id: "faders", title: "Volume faders",
                body: "Each deck has its own volume fader. Slide it down to fade that deck out, and up to bring it back.",
                anchor: .channelFader(.a),
                setup: oneSong(startingOver),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Deck A at full volume"),
                    .wait(seconds: 3),
                    .caption("Sliding the fader down fades the deck out"),
                    .glideChannelFader(.a, to: 0, seconds: 3),
                    .wait(seconds: 1),
                    .caption("And up brings it back"),
                    .glideChannelFader(.a, to: 1, seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.channelFaderMoved, instruction: "Move a volume fader")),
            TutorialStep(
                id: "eq", title: "Bass, mid and treble",
                body: "The Bass and treble key opens three tone knobs for each deck. Turn one down to take that part of the sound away, or press Cut below it to do it at once.",
                anchor: .mixerEQ(.a),
                setup: oneSong(startingOver),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Bass down: the thump disappears"),
                    .glideEQ(.a, band: .low, to: 0, seconds: 1.5),
                    .wait(seconds: 3),
                    .glideEQ(.a, band: .low, to: 1, seconds: 1),
                    .caption("Mids down: vocals and melody step back"),
                    .glideEQ(.a, band: .mid, to: 0, seconds: 1.5),
                    .wait(seconds: 3),
                    .glideEQ(.a, band: .mid, to: 1, seconds: 1),
                    .caption("Treble down: the sound turns dull"),
                    .glideEQ(.a, band: .high, to: 0, seconds: 1.5),
                    .wait(seconds: 3),
                    .glideEQ(.a, band: .high, to: 1, seconds: 1),
                    .pause(.a),
                ],
                goal: TutorialGoal(.eqChanged, instruction: "Turn any tone knob")),
            TutorialStep(
                id: "bass-swap", title: "The bass swap",
                body: "Two songs with loud bass sound muddy together. DJs bring the new song in without bass, then swap the basses at the right moment.",
                anchor: .mixerEQ(.b),
                setup: twoSongs(startingOver, flyingTemple),
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .glideChannelFader(.b, to: 0, seconds: 0.3),
                    .glideEQ(.b, band: .low, to: 0, seconds: 0.5),
                    .sync(.b),
                    .play(.a),
                    .play(.b),
                    .caption("Deck B starts with its bass turned down"),
                    .glideChannelFader(.b, to: 1, seconds: 4),
                    .caption("Both songs play, only Deck A has bass"),
                    .wait(seconds: 3),
                    .caption("The swap: Deck A's bass out"),
                    .glideEQ(.a, band: .low, to: 0, seconds: 0.5),
                    .caption("Deck B's bass in"),
                    .glideEQ(.b, band: .low, to: 1, seconds: 0.5),
                    .wait(seconds: 3),
                    .caption("Now Deck A fades away"),
                    .glideChannelFader(.a, to: 0, seconds: 4),
                    .pause(.a),
                    .pause(.b),
                    .resetMixer,
                ],
                goal: TutorialGoal(.eqChanged, deck: .b, instruction: "Turn Deck B's Bass knob down")),
            TutorialStep(
                id: "filter", title: "The filter sweep",
                body: "The filter hides part of the sound. Turn it left to hide the highs, so the song sounds muffled, or right to hide the bass. The middle is off.",
                anchor: .mixerFilter(.a),
                setup: oneSong(startingOver),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Left: the highs fade and the song turns muffled"),
                    .glideFilter(.a, to: -1, seconds: 3),
                    .wait(seconds: 2),
                    .caption("Back to the middle: the filter is off"),
                    .glideFilter(.a, to: 0, seconds: 2),
                    .caption("Right: the bass fades and the song turns thin"),
                    .glideFilter(.a, to: 1, seconds: 3),
                    .wait(seconds: 2),
                    .glideFilter(.a, to: 0, seconds: 2),
                    .pause(.a),
                ],
                goal: TutorialGoal(.filterChanged, instruction: "Turn a filter knob")),
        ])
}

// MARK: - Pads and effects, the waveforms and the outputs

extension TutorialCatalog {
    static let padsAndEffects = TutorialLesson(
        id: "adv-effects", title: "Effects and sounds",
        summary: "The drawer in each deck: saved spots, one-press moves, effects and sounds.",
        console: .advanced, minutes: 2, symbol: "sparkles",
        steps: [
            TutorialStep(
                id: "drawer", title: "The drawer in each deck",
                body: "The Effects and sounds key in each deck opens a drawer with everything for playing with a song. Close it again and the console stays calm.",
                anchor: .deckFX(.a),
                demo: [
                    .spotlight(.deckHotCues(.a)),
                    .caption("Four pads: saved spots or sounds"),
                    .wait(seconds: 3),
                    .spotlight(.performanceBar),
                    .caption("Drop, Echo and Brake: one-press tricks"),
                    .wait(seconds: 3),
                    .spotlight(.deckFX(.a)),
                    .caption("The effect, and beside it Speed and Loudness"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "cue-points", title: "Saved spots",
                body: "Press an empty Spot pad while the song plays and it remembers that place. Press it again to jump back there. DJs call this a cue point.",
                anchor: .deckHotCues(.a),
                setup: oneSong(flyingTemple) + [.clearHotCue(.a, slot: 0), .clearHotCue(.a, slot: 1)],
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .caption("Playing Flying Temple"),
                    .wait(seconds: 3),
                    .caption("Pressing pad 1 saves this spot"),
                    .setHotCue(.a, slot: 0),
                    .wait(seconds: 3),
                    .seek(.a, seconds: 80),
                    .caption("We are far past that spot now"),
                    .wait(seconds: 3),
                    .caption("Pressing pad 1 jumps right back"),
                    .triggerHotCue(.a, slot: 0),
                    .wait(seconds: 4),
                    .pause(.a),
                ],
                goal: TutorialGoal(.hotCueSet, deck: .a, instruction: "Press an empty Spot pad on Deck A")),
            TutorialStep(
                id: "moves", title: "One-press moves",
                body: "Moves are one-press tricks that undo themselves. Drop cuts the bass and slams it back, Echo floats the sound on an echo, and Brake stops the song.",
                anchor: .performanceBar,
                setup: oneSong(lostUtopia),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Drop: the bass leaves, then slams back"),
                    .stunt(.a, .bassDrop),
                    .wait(seconds: 5),
                    .caption("Echo: the sound floats on an echo"),
                    .stunt(.a, .echoFreeze),
                    .wait(seconds: 4),
                    .caption("Brake: the song slows to a stop"),
                    .stunt(.a, .vinylBrake),
                    .wait(seconds: 3),
                    .pause(.a),
                    .resetMixer,
                ],
                goal: TutorialGoal(.stuntTriggered, instruction: "Press Drop, Echo or Brake")),
            TutorialStep(
                id: "effect", title: "The Effect key",
                body: "Click the Effect key to switch the deck's effect on or off; its light shows when it is on. Its arrow opens all 20 effects: click one to hear it, click it again to stop it.",
                anchor: .deckFX(.a),
                setup: oneSong(lostUtopia),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Choosing an effect, then switching it on"),
                    .selectFX(.a, slot: 0),
                    .glideFXWet(.a, to: 0.6, seconds: 1),
                    .wait(seconds: 5),
                    .caption("Turning the effect off again"),
                    .glideFXWet(.a, to: 0, seconds: 1),
                    .pause(.a),
                ],
                goal: TutorialGoal(.fxChanged, deck: .a, instruction: "Click the Effect key on Deck A")),
            TutorialStep(
                id: "xy-pad", title: "The touch pad",
                body: "Click the arrow on the Effect key and pick Touch pad. Drag left and right to sweep the filter, and up and down for more or less effect.",
                anchor: .xyPad,
                setup: oneSong(lostUtopia),
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("The arrow on the Effect key opens the touch pad"),
                    .showXYPad(.a, true),
                    .wait(seconds: 2),
                    .caption("Left and right sweep the filter"),
                    .glideFilter(.a, to: -0.6, seconds: 1.5),
                    .glideFilter(.a, to: 0, seconds: 1.5),
                    .caption("Up and down change the amount of effect"),
                    .glideFXWet(.a, to: 0.7, seconds: 1.5),
                    .glideFXWet(.a, to: 0, seconds: 1.5),
                    .showXYPad(.a, false),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "sounds", title: "Horns, sirens and risers",
                body: "Press Sounds above the pads and they play sounds instead of saved spots. The keys Z X C V play them for Deck A. Click an empty pad to choose its sound.",
                anchor: .deckHotCues(.a),
                demo: [
                    .spotlight(.deckHotCues(.a)),
                    .caption("Sounds is chosen now: each pad plays one"),
                    .wait(seconds: 3),
                    .caption("Saved spots brings your spots back"),
                    .wait(seconds: 3),
                ]),
        ])

    static let theWaveforms = TutorialLesson(
        id: "adv-waveforms", title: "Reading the waveforms",
        summary: "What the colors mean, beats and bars, and where the next mix happens.",
        console: .advanced, minutes: 3, symbol: "waveform",
        steps: [
            TutorialStep(
                id: "colors", title: "Color is the sound",
                body: "Color shows the sound: red is bass, green the middle, blue the highs, and white means everything at once. Height is loudness.",
                anchor: .waveformLanes,
                setup: twoSongs(startingOver, flyingTemple) + deckAOnly,
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.waveformLanes),
                    .caption("Red is bass, green the middle, blue the highs"),
                    .wait(seconds: 4),
                    .caption("White is everything at once, like a big hit"),
                    .wait(seconds: 4),
                    .caption("Taller means louder"),
                    .wait(seconds: 3),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "lanes", title: "Two lanes, one time scale",
                body: "Deck A is the top lane and Deck B the bottom one, on one shared time scale with the playhead fixed in the middle. When both songs play at one speed, their beats line up in a column.",
                anchor: .waveformLanes,
                setup: twoSongs(startingOver, flyingTemple),
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .play(.a),
                    .play(.b),
                    .spotlight(.waveformLanes),
                    .caption("Deck A on top, Deck B below"),
                    .wait(seconds: 3),
                    .caption("Pressing Match speed on Deck B"),
                    .sync(.b),
                    .wait(seconds: 3),
                    .caption("Now the beats line up across both lanes"),
                    .wait(seconds: 5),
                    .pause(.a),
                    .pause(.b),
                ]),
            TutorialStep(
                id: "bars", title: "Beats, bars and phrases",
                body: "Thin lines are beats and taller lines are bars, with bar numbers. A stronger line marks a phrase of 8 or 16 bars. Hover a lane to read the time and the bar under the pointer.",
                anchor: .waveformLanes,
                setup: twoSongs(startingOver, flyingTemple) + deckAOnly,
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.waveformLanes),
                    .caption("Thin lines are beats"),
                    .wait(seconds: 3),
                    .caption("Taller lines are bars, with their numbers"),
                    .wait(seconds: 3),
                    .caption("A stronger line marks a phrase"),
                    .wait(seconds: 3),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "zoom", title: "Zoom",
                body: "Scroll or pinch on the lanes to zoom through 2, 4, 8 or 16 bars; both lanes zoom together. Double-click a lane to go back to the default.",
                anchor: .waveformLanes,
                setup: twoSongs(startingOver, flyingTemple) + deckAOnly,
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.waveformLanes),
                    .caption("2 bars: a close-up"),
                    .setWaveformZoom(bars: 2),
                    .wait(seconds: 4),
                    .caption("16 bars: the big picture"),
                    .setWaveformZoom(bars: 16),
                    .wait(seconds: 4),
                    .caption("Back to 8 bars"),
                    .setWaveformZoom(bars: 8),
                    .wait(seconds: 2),
                    .pause(.a),
                ],
                goal: TutorialGoal(.waveformZoomed, instruction: "Scroll on a lane to zoom")),
            TutorialStep(
                id: "read-ahead", title: "Songs from YouTube Music",
                body: "Lyra plays a YouTube Music song silently ahead of you, so its whole waveform is there early. The lane says Reading ahead, with a percentage, until it is done.",
                anchor: .waveformLanes,
                demo: [
                    .spotlight(.waveformLanes),
                    .caption("Songs on the decks are read first, then Up next"),
                    .wait(seconds: 4),
                    .caption("It takes about a minute for most songs"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "mix-window", title: "Where the mix happens",
                body: "When the AI DJ plans a mix, a shaded window appears on both lanes. Drag its edge to move the mix, or right-click a deck's song strip to choose where mixes start and leave that song.",
                anchor: .waveformMixWindow,
                setup: nearlyOver,
                demo: [
                    .queueSamples([ascend]),
                    .setTransitionBars(4),
                    .setAIDJ(false),
                    nearEnd(lostUtopia, .a, before: beforeTheMix),
                    .play(.a),
                    .setAIDJ(true),
                    .wait(seconds: 6),
                    .spotlight(.waveformMixWindow),
                    .caption("The shaded window is where the mix will happen"),
                    .wait(seconds: 10),
                    .caption("The tag says how long the mix is"),
                    .wait(seconds: 8),
                    .setAIDJ(false),
                    .setTransitionBars(8),
                    .pause(.a),
                    .pause(.b),
                    .glideCrossfader(to: -1, seconds: 0.5),
                ]),
        ])

    static let outputs = TutorialLesson(
        id: "adv-outputs", title: "Recording and speakers",
        summary: "Record your mix, choose where it plays, and listen ahead in headphones.",
        console: .advanced, minutes: 1, symbol: "headphones",
        steps: [
            TutorialStep(
                id: "record", title: "Record your mix",
                body: "Choose Record the mix in the More menu, or press ⌘R. A red key at the top shows that it records; click it to stop and save. Spotify and Apple Music songs cannot be recorded.",
                anchor: .recordButton,
                demo: [
                    .spotlight(.recordButton),
                    .caption("Record the mix is in this menu"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "speakers", title: "Speakers and headphones",
                body: "Speakers and headphones, in the More menu, picks where the mix plays. Give your headphones an output of their own there and you can listen ahead. Cast sends the mix to a speaker or TV.",
                anchor: .routingButton,
                demo: [
                    .spotlight(.routingButton),
                    .caption("The same menu has Speakers and headphones"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "headphones", title: "Listen ahead",
                body: "When headphones have an output, each side of the mixer has a headphones key. Press it to hear that deck in your headphones before the room does.",
                anchor: .headphoneCue(.a),
                demo: [
                    .spotlight(.headphoneCue(.a)),
                    .caption("Only you hear that deck"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "midi", title: "DJ controllers",
                body: "Plug in a DJ controller and open Speakers and headphones. Click a control in the DJ controller list, then move the knob you want for it.",
                anchor: .routingButton,
                demo: [
                    .spotlight(.routingButton),
                    .caption("Choose what each knob does"),
                    .wait(seconds: 4),
                ]),
        ])
}
