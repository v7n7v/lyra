import Foundation

// Learn Lyra: the Lite console lessons. They use only Lite controls (liteDeck, liteTempoFix, liteCrossfader,
// liteAutopilot (the Lite AI DJ key), liteMixNow, liteStyle, liteUpNext) and the shared crate anchors, and only
// actions Lite allows.

extension TutorialCatalog {
    // MARK: Let Lyra DJ

    // The ids keep their old names ("lite-autopilot", "keep-playing"): learners' finished lessons are stored by id.
    static let liteAutopilot = TutorialLesson(
        id: "lite-autopilot", title: "Let Lyra DJ",
        summary: "Queue a few songs and let the AI DJ mix them for you.",
        console: .lite, minutes: 4, symbol: "wand.and.stars",
        steps: [
            TutorialStep(
                id: "meet", title: "Meet the AI DJ",
                body: "The AI DJ plays your queue and blends from one song into the next, like a DJ would. You only choose the songs.",
                anchor: .liteAutopilot,
                setup: [.setCrateOpen(false)],
                demo: [
                    .spotlight(.liteAutopilot),
                    .caption("The AI DJ plays and mixes your queue for you"),
                    .wait(seconds: 3),
                    .caption("Its key turns it on and off"),
                    .wait(seconds: 2),
                ]),
            TutorialStep(
                id: "queue", title: "Add songs to the queue",
                body: "The queue is your playlist, called Up next. Hover a song in the crate and press its + key, or select it and press Return, and the AI DJ plays the queue in order.",
                anchor: .crateSongTable,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .caption("Adding three sample songs to the queue"),
                    .queueSamples([lostUtopia, ascend, flyingTemple]),
                    .wait(seconds: 3),
                    .spotlight(.crateUpNext),
                    .caption("They will play in this order"),
                    .wait(seconds: 3),
                    .spotlight(.crateSongTable),
                    .caption("Your turn: add a song with its + key"),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.queued, instruction: "Press the + key on a song to add it to Up next")),
            TutorialStep(
                id: "keep-playing", title: "When the queue ends",
                body: "When the queue runs out, the AI DJ keeps going with songs like the ones you just heard, so the music never stops. Click the \"When it ends\" line under Up next to make it stop instead.",
                anchor: .crateWhenQueueEnds,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.crateWhenQueueEnds),
                    .caption("Keep going: the music never runs dry"),
                    .wait(seconds: 4),
                    .caption("One click switches it to stop at the end"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.keepPlayingChanged, instruction: "Click the When it ends line")),
            TutorialStep(
                id: "start", title: "Turn on the AI DJ",
                body: "The song on Deck A is near its end. Press the AI DJ key and it mixes into the next song in your queue.",
                anchor: .liteAutopilot,
                setup: [.setCrateOpen(false), .setAIDJ(false)] + deckAOnly + [
                    .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
                    nearEnd(lostUtopia, .a, before: 38),
                ],
                demo: [
                    .caption("Adding one more song to follow"),
                    .queueSamples([ascend]),
                    .setAIDJ(false),
                    nearEnd(lostUtopia, .a, before: 38),
                    .play(.a),
                    .caption("Turning on the AI DJ near the end of a song"),
                    .setAIDJ(true),
                    .wait(seconds: 8),
                    .spotlight(.liteAutopilot),
                    .caption("Lyra gets the next song ready"),
                    .wait(seconds: 10),
                    .spotlight(.liteCrossfader),
                    .caption("Now it blends: the crossfader slides by itself"),
                    .wait(seconds: 18),
                ],
                goal: TutorialGoal(.autopilotStarted, instruction: "Press the AI DJ key")),
            TutorialStep(
                id: "stop", title: "Stop any time",
                body: "Press the AI DJ key again to end the automatic mixing. The song playing now keeps playing, and you can turn it on again whenever you like.",
                anchor: .liteAutopilot,
                demo: [
                    .caption("Turning the AI DJ off"),
                    .setAIDJ(false),
                    .wait(seconds: 3),
                    .caption("The song keeps playing until you pause it"),
                    .pause(.a),
                    .pause(.b),
                    .glideCrossfader(to: -1, seconds: 0.5),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.autopilotStopped, instruction: "Press the AI DJ key again")),
        ])

    // MARK: Mix now and transition styles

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

    /// Glory Days: Lyra's BPM search tops out below 184, so it hears the song at half speed and reads about 92.
    private static let gloryDaysOnA: [TutorialAction] = deckAOnly + [
        .loadSample(sampleID: gloryDays, deck: .a, autoPlay: false),
        .setTempoMultiplier(.a, 1),
    ]

    static let liteTempoFix = TutorialLesson(
        id: "lite-tempo-fix", title: "Fix a wrong tempo",
        summary: "When a song's BPM reads half or double, set it right with one key.",
        console: .lite, minutes: 3, symbol: "metronome",
        steps: [
            TutorialStep(
                id: "reading", title: "Read the tempo",
                body: "BPM means beats per minute: the speed of the song. Lyra measures it for you, but it hears Glory Days at half speed. It reads about 92, and the song really runs at 184.",
                anchor: .liteTempoFix(.a),
                setup: gloryDaysOnA,
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.liteTempoFix(.a)),
                    .caption("Lyra reads Glory Days at about 92 BPM"),
                    .wait(seconds: 4),
                    .caption("The song really runs at 184, twice as fast"),
                    .wait(seconds: 3),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "double", title: "Double it with ×2",
                body: "When Lyra reads a song at half its real speed, press ×2. Glory Days goes from 92 to 184. Lyra remembers the fix for that song.",
                anchor: .liteTempoFix(.a),
                setup: gloryDaysOnA,
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .caption("Pressing ×2: 92 becomes 184 BPM"),
                    .setTempoMultiplier(.a, 2),
                    .wait(seconds: 5),
                    .caption("The music is the same, only the reading changed"),
                    .wait(seconds: 3),
                    .caption("Pressing the lit key again goes back to 92"),
                    .setTempoMultiplier(.a, 1),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.tempoFixChanged, deck: .a, instruction: "Press ×2 next to Deck A's BPM")),
            TutorialStep(
                id: "half", title: "Halve it with /2",
                body: "Some songs are read at double their real speed. Press /2 to halve the reading. Pressing a lit key again undoes it.",
                anchor: .liteTempoFix(.a),
                demo: [
                    .spotlight(.liteTempoFix(.a)),
                    .caption("/2 halves the reading, for songs read too fast"),
                    .wait(seconds: 4),
                    .caption("×2 doubles it, for songs read too slow"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "why", title: "Why it matters",
                body: "The AI DJ uses this number to line songs up. A right reading means cleaner blends.",
                anchor: .liteTempoFix(.a),
                demo: [
                    .spotlight(.liteTempoFix(.a)),
                    .caption("The AI DJ lines up songs using this number"),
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
                setup: [.glideCrossfader(to: -1, seconds: 0.3)],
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
                // Both decks playing (no seek: a song already playing keeps going), crossfader on Deck A, so the
                // slide is heard even if the learner started only one deck in the previous step.
                setup: [.glideCrossfader(to: -1, seconds: 0.3), .play(.a), .play(.b)],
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
                id: "ai-dj", title: "The AI DJ does it for you",
                body: "During a blend, the AI DJ moves the crossfader by itself. You can still grab it any time.",
                anchor: .liteCrossfader,
                setup: mixNowSetup,
                demo: [
                    .spotlight(.liteCrossfader),
                    .caption("Watch the crossfader during a blend"),
                    .mixNow,
                    .wait(seconds: 4),
                    .caption("It slides to Deck B by itself"),
                    .wait(seconds: 12),
                    .caption("Pausing the music to finish"),
                    .pause(.a),
                    .pause(.b),
                    .glideCrossfader(to: -1, seconds: 0.5),
                ]),
        ])
}
