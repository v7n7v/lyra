import Foundation

// Learn Lyra: the Lite console lessons. They use only Lite controls (liteDeck, liteTempoFix, liteCrossfader,
// liteAutopilot, liteMixNow, liteStyle, liteUpNext) and the shared crate, and only actions Lite allows.

extension TutorialCatalog {
    // MARK: Let Lyra DJ

    static let liteAutopilot = TutorialLesson(
        id: "lite-autopilot", title: "Let Lyra DJ",
        summary: "Queue a few songs and let Autopilot mix them for you.",
        console: .lite, minutes: 4, symbol: "wand.and.stars",
        steps: [
            TutorialStep(
                id: "meet", title: "Meet Autopilot",
                body: "Autopilot plays your queue and blends from one song into the next, like a DJ would. You only choose the songs.",
                anchor: .liteAutopilot,
                demo: [
                    .spotlight(.liteAutopilot),
                    .caption("Autopilot plays and mixes your queue for you"),
                    .wait(seconds: 3),
                    .caption("Start and Stop live on this panel"),
                    .wait(seconds: 2),
                ]),
            TutorialStep(
                id: "queue", title: "Add songs to the queue",
                body: "The queue is your playlist. Press Queue on a song in Local Files to add it, and Autopilot plays the queue in order.",
                anchor: .localFiles,
                setup: [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .caption("Adding three sample songs to the queue"),
                    .queueSamples([lostUtopia, ascend, flyingTemple]),
                    .selectCrateTab(.queue),
                    .wait(seconds: 3),
                    .spotlight(.queueList),
                    .caption("They will play in this order"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.queued, instruction: "Press Queue on any song")),
            TutorialStep(
                id: "keep-playing", title: "Keep playing",
                body: "When the queue runs out, Keep playing picks more songs like yours, so the music never stops. Switch it off if you want silence at the end.",
                anchor: .keepPlaying,
                setup: [.setCrateOpen(true), .selectCrateTab(.queue)],
                demo: [
                    .spotlight(.keepPlaying),
                    .caption("Keep playing is on: the music never runs dry"),
                    .setKeepPlaying(true),
                    .wait(seconds: 4),
                ],
                goal: TutorialGoal(.keepPlayingChanged, instruction: "Click Keep playing")),
            TutorialStep(
                id: "start", title: "Press Start",
                body: "Press Start and Lyra plays the first song, then mixes into the next one near the end. For this lesson, the song starts close to its end.",
                anchor: .liteAutopilot,
                setup: [
                    .setAutopilot(false),
                    .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false),
                    nearEnd(lostUtopia, .a, before: 38),
                ],
                demo: [
                    .caption("Adding one more song to follow"),
                    .queueSamples([ascend]),
                    .caption("Starting Autopilot near the end of a song"),
                    .setAutopilot(true),
                    .play(.a),
                    .wait(seconds: 8),
                    .spotlight(.liteAutopilot),
                    .caption("Lyra gets the next song ready"),
                    .wait(seconds: 10),
                    .spotlight(.liteCrossfader),
                    .caption("Now it blends: the crossfader slides by itself"),
                    .wait(seconds: 18),
                ],
                goal: TutorialGoal(.autopilotStarted, instruction: "Press Start on the Autopilot panel")),
            TutorialStep(
                id: "stop", title: "Stop any time",
                body: "Stop ends the automatic mixing, but the song playing now keeps playing. Press Start again whenever you like.",
                anchor: .liteAutopilot,
                demo: [
                    .caption("Stopping Autopilot"),
                    .setAutopilot(false),
                    .wait(seconds: 3),
                    .caption("The song keeps playing; I will pause it now"),
                    .pause(.a),
                    .pause(.b),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.autopilotStopped, instruction: "Press Stop on the Autopilot panel")),
        ])

    // MARK: Mix now and transition styles

    /// Deck A playing mid-song, Deck B loaded and waiting: what Mix now needs.
    private static let mixNowSetup: [TutorialAction] = [
        .setAutopilot(false),
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
        .seek(.a, seconds: 60),
        .loadSample(sampleID: ascend, deck: .b, autoPlay: false),
    ]

    static let liteMixNow = TutorialLesson(
        id: "lite-mix-now", title: "Mix now and transition styles",
        summary: "Blend into the next song on demand, and choose how it sounds.",
        console: .lite, minutes: 5, symbol: "forward.end.fill",
        steps: [
            TutorialStep(
                id: "mix-now", title: "Mix now",
                body: "Mix now blends into the song waiting on the other deck right away. Play one deck, load the other, then press it.",
                anchor: .liteMixNow,
                setup: mixNowSetup,
                demo: [
                    .caption("Deck A is playing, Deck B is loaded"),
                    .wait(seconds: 3),
                    .caption("Pressing Mix now"),
                    .mixNow,
                    .wait(seconds: 6),
                    .caption("The button shows how far the mix has gone"),
                    .wait(seconds: 8),
                ],
                goal: TutorialGoal(.mixNowStarted, instruction: "Press Mix now")),
            TutorialStep(
                id: "styles", title: "Transition styles",
                body: "The style decides how songs blend. Auto lets Lyra choose, Smooth blends over many beats, Crossfade is a plain fade, and Cut jumps on the beat.",
                anchor: .liteStyle,
                demo: [
                    .caption("Auto: Lyra picks the best blend"),
                    .setLiteStyle(.auto),
                    .wait(seconds: 2),
                    .caption("Smooth: a long blend that matches the beats"),
                    .setLiteStyle(.smooth),
                    .wait(seconds: 3),
                    .caption("Crossfade: a plain fade"),
                    .setLiteStyle(.crossfade),
                    .wait(seconds: 2),
                    .caption("Cut: a quick jump on the beat"),
                    .setLiteStyle(.cut),
                    .wait(seconds: 2),
                    .setLiteStyle(.auto),
                ],
                goal: TutorialGoal(.styleChanged, instruction: "Click a different style")),
            TutorialStep(
                id: "crossfade", title: "Hear a Crossfade",
                body: "Crossfade turns one song down while the other turns up. It does not match the beats, so it suits any two songs.",
                anchor: .liteStyle,
                setup: mixNowSetup,
                demo: [
                    .setLiteStyle(.crossfade),
                    .caption("Style: Crossfade. Mixing now"),
                    .mixNow,
                    .wait(seconds: 5),
                    .spotlight(.liteCrossfader),
                    .caption("One song fades out as the other fades in"),
                    .wait(seconds: 12),
                    .setLiteStyle(.auto),
                ]),
            TutorialStep(
                id: "cut", title: "Hear a Cut",
                body: "Cut is the quickest: the new song takes over on a beat, with no fade at all. It is great for a sudden change.",
                anchor: .liteStyle,
                setup: mixNowSetup,
                demo: [
                    .setLiteStyle(.cut),
                    .caption("Style: Cut. Mixing now"),
                    .mixNow,
                    .wait(seconds: 6),
                    .caption("The new song took over in one jump"),
                    .wait(seconds: 4),
                    .setLiteStyle(.auto),
                ]),
            TutorialStep(
                id: "streaming-cuts", title: "Why streaming songs cut",
                body: "Spotify and Apple Music let only one song play at a time per account. Two songs from the same one cannot overlap, so Lyra cuts between them. Local files and YouTube Music can blend.",
                anchor: .liteStyle,
                demo: [
                    .spotlight(.liteStyle),
                    .caption("Two Spotify songs in a row: Lyra can only cut"),
                    .wait(seconds: 4),
                    .caption("Local songs can always blend"),
                    .wait(seconds: 3),
                ]),
        ])

    // MARK: Fix a wrong tempo

    static let liteTempoFix = TutorialLesson(
        id: "lite-tempo-fix", title: "Fix a wrong tempo",
        summary: "When a song's BPM reads half or double, set it right with one key.",
        console: .lite, minutes: 3, symbol: "metronome",
        steps: [
            TutorialStep(
                id: "reading", title: "Read the tempo",
                body: "BPM means beats per minute: the speed of the song. Lyra measures it for you, and Glory Days reads about 184.",
                anchor: .liteTempoFix(.a),
                setup: [
                    .loadSample(sampleID: gloryDays, deck: .a, autoPlay: false),
                    .setTempoMultiplier(.a, 1),
                ],
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.liteTempoFix(.a)),
                    .caption("Glory Days reads about 184 BPM"),
                    .wait(seconds: 5),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "half", title: "Halve it with /2",
                body: "Some songs feel half as fast as Lyra reads them. Press /2 and the reading becomes 92. Lyra remembers it for that song.",
                anchor: .liteTempoFix(.a),
                setup: [.loadSample(sampleID: gloryDays, deck: .a, autoPlay: false)],
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Pressing /2: 184 becomes 92 BPM"),
                    .setTempoMultiplier(.a, 0.5),
                    .wait(seconds: 5),
                    .caption("The music is the same, only the reading changed"),
                    .wait(seconds: 3),
                    .caption("Pressing the lit key again goes back to 184"),
                    .setTempoMultiplier(.a, 1),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.tempoFixChanged, deck: .a, instruction: "Press /2 next to Deck A's BPM")),
            TutorialStep(
                id: "double", title: "Double it with ×2",
                body: "If a song reads half its real speed, press ×2 instead. Pressing a lit key again undoes it.",
                anchor: .liteTempoFix(.a),
                goal: TutorialGoal(.tempoFixChanged, deck: .a, instruction: "Press the lit key again to go back")),
            TutorialStep(
                id: "why", title: "Why it matters",
                body: "Autopilot and Sync use this number to line songs up. A right reading means cleaner blends.",
                anchor: .liteTempoFix(.a),
                demo: [
                    .spotlight(.liteTempoFix(.a)),
                    .caption("Autopilot lines up songs using this number"),
                    .wait(seconds: 3),
                    .caption("A right reading means a smoother blend"),
                    .wait(seconds: 3),
                ]),
        ])

    // MARK: The crossfader

    static let liteCrossfader = TutorialLesson(
        id: "lite-crossfader", title: "The crossfader",
        summary: "Slide between two songs by hand.",
        console: .lite, minutes: 3, symbol: "slider.horizontal.below.rectangle",
        steps: [
            TutorialStep(
                id: "what", title: "What it does",
                body: "The crossfader sets how much of each deck you hear. Far left is Deck A only, the middle is both, and far right is Deck B only.",
                anchor: .liteCrossfader,
                setup: [
                    .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false),
                    .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
                    .glideCrossfader(to: -1, seconds: 0.2),
                ],
                demo: [
                    .spotlight(.liteCrossfader),
                    .caption("Left: only Deck A. Middle: both. Right: only Deck B"),
                    .wait(seconds: 5),
                ]),
            TutorialStep(
                id: "play-both", title: "Start both songs",
                body: "Both decks can play at once. With the crossfader on the left you only hear Deck A.",
                anchor: .liteDeck(.a),
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .play(.a),
                    .play(.b),
                    .caption("Both songs play, but you hear only Deck A"),
                    .wait(seconds: 5),
                ],
                goal: TutorialGoal(.played, instruction: "Press play on a deck")),
            TutorialStep(
                id: "slide", title: "Slide from A to B",
                body: "Drag the crossfader slowly to the right. Deck A fades out while Deck B fades in.",
                anchor: .liteCrossfader,
                demo: [
                    .spotlight(.liteCrossfader),
                    .caption("Sliding right: Deck B comes in"),
                    .glideCrossfader(to: 1, seconds: 8),
                    .caption("Only Deck B now"),
                    .wait(seconds: 2),
                    .caption("And back to Deck A"),
                    .glideCrossfader(to: -1, seconds: 6),
                ],
                goal: TutorialGoal(.crossfaderMoved, instruction: "Drag the crossfader to the right")),
            TutorialStep(
                id: "autopilot", title: "Autopilot does it for you",
                body: "During a blend, Autopilot moves the crossfader by itself. You can still grab it any time.",
                anchor: .liteCrossfader,
                demo: [
                    .caption("Pausing both songs"),
                    .pause(.a),
                    .pause(.b),
                    .wait(seconds: 4),
                ]),
        ])
}
