import Foundation

// Learn Lyra: the Advanced console lessons. Every demo ends with the console tidy: songs paused, EQ flat,
// filter and effects off, crossfader centred or on the deck that is playing.

extension TutorialCatalog {
    // MARK: Tour

    static let advancedTour = TutorialLesson(
        id: "adv-tour", title: "Tour of the Advanced console",
        summary: "A quick look at the decks, the mixer, the waveforms, the AI DJ and the crate.",
        console: .advanced, minutes: 3, symbol: "rectangle.3.group",
        steps: [
            TutorialStep(
                id: "decks", title: "Two decks",
                body: "Each deck plays one song. It has a platter, a tempo slider, hot cue pads and a BPM readout. Deck A is on the left, Deck B on the right.",
                anchor: .deckCard(.a),
                demo: [
                    .spotlight(.deckCard(.a)),
                    .caption("Deck A plays one song"),
                    .wait(seconds: 3),
                    .spotlight(.deckCard(.b)),
                    .caption("Deck B plays another"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "stage", title: "The waveform stage",
                body: "The waveforms show each song as a coloured picture of its sound: colour is the frequency and height is the loudness. They scroll as the songs play, so you can see what is coming.",
                anchor: .waveformStage,
                demo: [
                    .spotlight(.waveformStage),
                    .caption("Each song is drawn as a scrolling waveform"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "mixer", title: "The mixer",
                body: "The mixer sits between the decks. It has tone controls, faders and a crossfader, which decide what you hear.",
                anchor: .mixerEQ(.a),
                demo: [
                    .spotlight(.mixerEQ(.a)),
                    .caption("Tone controls shape each deck's sound"),
                    .wait(seconds: 3),
                    .spotlight(.crossfader),
                    .caption("The crossfader blends between the decks"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "ai-dj", title: "The AI DJ and Mix now",
                body: "This key is the AI DJ. Turn it on and it mixes your queue by itself, and Skip starts the next mix. Mix now blends into the next song when you press it.",
                anchor: .aiDJKey,
                demo: [
                    .spotlight(.aiDJKey),
                    .caption("The AI DJ mixes the queue for you"),
                    .wait(seconds: 3),
                    .spotlight(.mixNow),
                    .caption("Mix now blends into the next song"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "crate", title: "The crate",
                body: "The crate holds your music and your queue, in one line at the bottom. Open it and the decks fold into one line while the waveforms stay on top.",
                anchor: .crateCollapsedStrip,
                setup: [.setCrateOpen(false)],
                demo: [
                    .spotlight(.crateCollapsedStrip),
                    .caption("Your music and your queue live in the crate"),
                    .wait(seconds: 3),
                    .setCrateOpen(true),
                    .spotlight(.foldedDecks),
                    .caption("Open it and the decks fold into one line"),
                    .wait(seconds: 4),
                    .setCrateOpen(false),
                ]),
        ])

    // MARK: Decks

    /// Starting Over on A, Flying Temple on B.
    private static let twoSongsLoads: [TutorialAction] = [
        .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
        .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
    ]
    /// Deck A audible alone (the play demo).
    private static let twoSongs: [TutorialAction] = deckAOnlyAdvanced + twoSongsLoads
    /// Both decks audible with the crossfader in the middle (the Sync demo plays both).
    private static let twoSongsBoth: [TutorialAction] = bothDecksAdvanced + twoSongsLoads

    static let advancedDecks = TutorialLesson(
        id: "adv-decks", title: "Decks",
        summary: "Play, tempo, Sync, tempo fixes and tap tempo.",
        console: .advanced, minutes: 6, symbol: "opticaldisc",
        steps: [
            TutorialStep(
                id: "play", title: "Play and pause",
                body: "Press the play button to start a song and press it again to pause. The four numbered pads next to it are hot cues, which you meet in a later lesson.",
                anchor: .deckPlay(.a),
                setup: twoSongs,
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
                id: "platter", title: "The platter",
                body: "The platter turns while the song plays. Drag it to scrub through the song, or give it a small push to nudge the beat. Right-click it for the platter style.",
                anchor: .deckPlatter(.a),
                setup: deckAOnlyAdvanced + [.loadSample(sampleID: startingOver, deck: .a, autoPlay: false)],
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .caption("The platter turns with the music"),
                    .wait(seconds: 5),
                    .pause(.a),
                ]),
            TutorialStep(
                id: "slider", title: "The tempo slider",
                body: "The slider speeds a song up or slows it down. Double-click it to go back to normal speed.",
                anchor: .deckPitch(.a),
                demo: [
                    .spotlight(.deckPitch(.a)),
                    .caption("Up speeds the song up, down slows it down"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "bpm", title: "Read the BPM",
                body: "BPM means beats per minute: how fast a song is. Starting Over reads 122 and Flying Temple reads 128.",
                anchor: .deckBPM(.a),
                demo: [
                    .spotlight(.deckBPM(.a)),
                    .caption("Deck A: Starting Over, about 122 BPM"),
                    .wait(seconds: 3),
                    .spotlight(.deckBPM(.b)),
                    .caption("Deck B: Flying Temple, about 128 BPM"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "sync", title: "Sync two songs",
                body: "SYNC makes this deck match the other deck's speed, so the beats line up. Deck A is at 122 and Deck B at 128, so press SYNC on Deck A.",
                anchor: .deckSync(.a),
                setup: twoSongsBoth,
                demo: [
                    .seek(.a, seconds: 30),
                    .seek(.b, seconds: 30),
                    .play(.b),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Deck A runs at 122 and Deck B at 128"),
                    .wait(seconds: 4),
                    .spotlight(.deckSync(.a)),
                    .caption("Pressing SYNC on Deck A"),
                    .sync(.a),
                    .wait(seconds: 3),
                    .spotlight(.deckBPM(.a)),
                    .caption("Deck A now runs at 128 and the beats match"),
                    .wait(seconds: 5),
                    .pause(.a),
                    .pause(.b),
                    .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
                ],
                goal: TutorialGoal(.synced, deck: .a, instruction: "Press SYNC on Deck A")),
            TutorialStep(
                id: "tempo-fix", title: "Fix a half or double reading",
                body: "Sometimes Lyra reads a song at half or double its real speed. Long-press the BPM and pick ÷2 or ×2 to fix the reading. Lyra remembers the fix for that song.",
                anchor: .deckTempoFix(.a),
                setup: deckAOnlyAdvanced + [
                    .loadSample(sampleID: gloryDays, deck: .a, autoPlay: false),
                    .setTempoMultiplier(.a, 1),
                ],
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Lyra hears Glory Days at half speed: about 92 BPM"),
                    .wait(seconds: 3),
                    .spotlight(.deckTempoFix(.a)),
                    .caption("Long-press the BPM, then pick ×2: it reads 184"),
                    .setTempoMultiplier(.a, 2),
                    .wait(seconds: 5),
                    .caption("Picking Detected tempo goes back to 92"),
                    .setTempoMultiplier(.a, 1),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.tempoFixChanged, deck: .a, instruction: "Long-press Deck A's BPM and pick ÷2 or ×2")),
            TutorialStep(
                id: "nudge-tap", title: "Nudge, round and tap",
                body: "Click the BPM readout to nudge it a little, round it to a whole number, or tap the beat yourself. Tap tempo means you tap along and Lyra measures your taps.",
                anchor: .deckBPM(.a),
                setup: deckAOnlyAdvanced + [.loadSample(sampleID: startingOver, deck: .a, autoPlay: false)],
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .spotlight(.deckBPM(.a)),
                    .caption("Nudge: a tiny change to the reading"),
                    .nudgeBPM(.a, by: 0.5),
                    .wait(seconds: 2),
                    .caption("Round: a whole number"),
                    .roundBPM(.a),
                    .wait(seconds: 2),
                    .caption("Tap tempo: eight taps on the beat"),
                    .tapTempo(.a, taps: 8),
                    .wait(seconds: 2),
                    .caption("Reset puts the reading back"),
                    .resetBPM(.a),
                    .wait(seconds: 2),
                    .pause(.a),
                ],
                goal: TutorialGoal(.bpmNudged, deck: .a, instruction: "Click the BPM and nudge it")),
        ])

    // MARK: Waveforms

    /// Lost Utopia on A and Flying Temple on B, paused, the mixer flat and the crossfader in the middle.
    private static let waveformSongs: [TutorialAction] = bothDecksAdvanced + [
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false),
        .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
    ]

    static let advancedWaveforms = TutorialLesson(
        id: "adv-waveforms", title: "Reading the waveforms",
        summary: "What the colours mean, the lanes, bars, zoom and the AI DJ's mix window.",
        console: .advanced, minutes: 5, symbol: "waveform",
        steps: [
            TutorialStep(
                id: "colours", title: "Colour is frequency",
                body: "Colour shows the sound: red is bass, green the middle, blue the highs, and white means everything at once. Height is loudness. The waveforms show when the window is tall enough.",
                anchor: .waveformLanes,
                setup: waveformSongs,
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
                body: "Deck A is the top lane and Deck B the bottom one, on one shared time scale with the playhead fixed in the middle. When the decks are synced, their beats line up in a column.",
                anchor: .waveformLanes,
                setup: waveformSongs,
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .play(.a),
                    .play(.b),
                    .spotlight(.waveformLanes),
                    .caption("Deck A on top, Deck B below"),
                    .wait(seconds: 3),
                    .caption("Pressing SYNC on Deck B"),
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
                setup: waveformSongs,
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
                setup: waveformSongs,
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
                id: "mix-window", title: "The AI DJ mix window",
                body: "When the AI DJ plans a mix, a shaded window appears on both lanes with a tag like MIX 16 BARS. Drag the window's edges to move the mix points yourself.",
                anchor: .waveformMixWindow,
                setup: blendSetup,
                demo: [
                    .queueSamples([ascend]),
                    .setTransitionBars(4),
                    .setAIDJ(false),
                    nearEnd(lostUtopia, .a, before: 38),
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
            TutorialStep(
                id: "overview", title: "Overviews and the end of a song",
                body: "Under the lanes, each overview shows the whole song. Click or drag it to jump. A magenta strip marks the last 30 seconds, and the playhead blinks in the last 15.",
                anchor: .waveformOverview(.a),
                setup: waveformSongs,
                demo: [
                    .spotlight(.waveformOverview(.a)),
                    .caption("The whole song, in the same colours"),
                    .wait(seconds: 3),
                    .caption("Click it to jump to that spot"),
                    .wait(seconds: 3),
                    .caption("The last 30 seconds are marked in magenta"),
                    .wait(seconds: 3),
                ]),
        ])

    // MARK: Hot cues and mix points

    private static let cueSong: [TutorialAction] = deckAOnlyAdvanced + [
        .loadSample(sampleID: flyingTemple, deck: .a, autoPlay: false),
    ]

    static let advancedCues = TutorialLesson(
        id: "adv-cues", title: "Hot cues and mix points",
        summary: "Bookmark spots in a song and tell the AI DJ where to mix.",
        console: .advanced, minutes: 5, symbol: "bookmark",
        steps: [
            TutorialStep(
                id: "set-cue", title: "Set a hot cue",
                body: "A hot cue is a bookmark in a song. While the song plays, press an empty numbered pad to save that spot.",
                anchor: .deckHotCues(.a),
                setup: cueSong + [.clearHotCue(.a, slot: 0), .clearHotCue(.a, slot: 1)],
                demo: [
                    .seek(.a, seconds: 30),
                    .play(.a),
                    .caption("Playing Flying Temple"),
                    .wait(seconds: 3),
                    .caption("Pressing pad 1 saves this spot"),
                    .setHotCue(.a, slot: 0),
                    .wait(seconds: 3),
                    .pause(.a),
                ],
                goal: TutorialGoal(.hotCueSet, deck: .a, instruction: "Press an empty pad on Deck A")),
            TutorialStep(
                id: "jump-cue", title: "Jump to a hot cue",
                body: "Press a lit pad and the song jumps straight back to that spot. It works while the song plays, too.",
                anchor: .deckHotCues(.a),
                setup: cueSong,
                demo: [
                    .seek(.a, seconds: 30),
                    .setHotCue(.a, slot: 0),
                    .play(.a),
                    .caption("Pad 1 remembers 0:30"),
                    .wait(seconds: 3),
                    .seek(.a, seconds: 80),
                    .caption("We are far past the cue now"),
                    .wait(seconds: 3),
                    .caption("Pressing pad 1 jumps right back"),
                    .triggerHotCue(.a, slot: 0),
                    .wait(seconds: 4),
                    .pause(.a),
                ],
                goal: TutorialGoal(.hotCueTriggered, deck: .a, instruction: "Press a lit pad on Deck A")),
            TutorialStep(
                id: "mix-points", title: "Mix points",
                body: "A mix-in point is where a song should start to come in. A mix-out point is where it should start to leave. The AI DJ follows both.",
                anchor: .deckMixPoints(.a),
                setup: cueSong + [.clearMixPoints(.a)],
                demo: [
                    .seek(.a, seconds: 12),
                    .caption("Setting the mix-in here, at 0:12"),
                    .setMixPointHere(.a, .mixIn),
                    .wait(seconds: 3),
                    nearEnd(flyingTemple, .a, before: 36),
                    .caption("Setting the mix-out near the end"),
                    .setMixPointHere(.a, .mixOut),
                    .wait(seconds: 3),
                    .spotlight(.deckMixPoints(.a)),
                    .caption("Both points are saved with the song"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.mixPointSet, deck: .a, instruction: "Open the mix point menu and set a mix-in")),
            TutorialStep(
                id: "autopilot-obeys", title: "The AI DJ follows them",
                body: "With a mix-out set, the AI DJ starts blending at that spot. Watch it take over close to the mix-out point.",
                anchor: .aiDJKey,
                setup: cueSong,
                demo: [
                    .queueSamples([lostUtopia]),
                    .clearMixPoints(.a),
                    .seek(.a, seconds: 40),
                    .setMixPointHere(.a, .mixOut),
                    .seek(.a, seconds: 26),
                    .caption("Mix-out is set at 0:40; the AI DJ is starting"),
                    .play(.a),
                    .setAIDJ(true),
                    .wait(seconds: 8),
                    .spotlight(.aiDJKey),
                    .caption("The AI DJ is getting the next song ready"),
                    .wait(seconds: 8),
                    .spotlight(.crossfader),
                    .caption("It blends in around the mix-out point"),
                    .wait(seconds: 14),
                    .setAIDJ(false),
                    .pause(.a),
                    .pause(.b),
                    .glideCrossfader(to: -1, seconds: 0.5),
                    .clearMixPoints(.a),
                ],
                goal: TutorialGoal(.autopilotStarted, instruction: "Press the AI DJ key on the mixer")),
        ])

    // MARK: Mixer

    /// Lost Utopia on A, Flying Temple on B, mixer flat; the crossfader on Deck A (or in the middle for two decks).
    private static let mixerSongs: [TutorialAction] = deckAOnlyAdvanced + mixerLoads
    private static let mixerSongsBoth: [TutorialAction] = bothDecksAdvanced + mixerLoads
    private static let mixerLoads: [TutorialAction] = [
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false),
        .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
    ]

    static let advancedMixer = TutorialLesson(
        id: "adv-mixer", title: "The mixer",
        summary: "Faders, tone controls, the bass swap, the filter and the crossfader.",
        console: .advanced, minutes: 8, symbol: "slider.vertical.3",
        steps: [
            TutorialStep(
                id: "faders", title: "Channel faders",
                body: "Each deck has its own volume fader. Slide it down to fade that deck out, and up to bring it back.",
                anchor: .channelFader(.a),
                setup: mixerSongs,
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
                goal: TutorialGoal(.channelFaderMoved, instruction: "Move a channel fader")),
            TutorialStep(
                id: "trim", title: "Trim",
                body: "Trim sets how loud a song enters the mixer. Use it to match a quiet song to a loud one before you touch the faders.",
                anchor: .mixerTrim(.a),
                demo: [
                    .spotlight(.mixerTrim(.a)),
                    .caption("Trim evens out quiet and loud songs"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "eq", title: "Tone controls (EQ)",
                body: "EQ means three tone knobs: LOW (bass), MID and HI (treble). Turning one down removes that part of the sound; the middle position is flat.",
                anchor: .mixerEQ(.a),
                setup: mixerSongs,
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
                setup: mixerSongsBoth,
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
                goal: TutorialGoal(.eqChanged, deck: .b, instruction: "Turn Deck B's LOW knob down")),
            TutorialStep(
                id: "filter", title: "The filter sweep",
                body: "The filter hides part of the sound. Turn it left to hide the highs, so the song sounds muffled, or right to hide the bass. The middle is off.",
                anchor: .mixerFilter(.a),
                setup: mixerSongs,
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
            TutorialStep(
                id: "crossfader", title: "The crossfader",
                body: "The crossfader blends the two decks. Far left is Deck A only, the middle is both, and far right is Deck B only.",
                anchor: .crossfader,
                setup: mixerSongsBoth,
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
                id: "curve", title: "The crossfader curve",
                body: "The curve sets how the crossfader mixes. Right-click the crossfader to pick it. Blend is smooth, Power keeps the loudness even, and Cut jumps from one deck to the other.",
                anchor: .crossfaderCurve,
                setup: mixerSongsBoth,
                demo: [
                    .seek(.a, seconds: 40),
                    .seek(.b, seconds: 40),
                    .glideCrossfader(to: -1, seconds: 0.3),
                    .play(.a),
                    .play(.b),
                    .spotlight(.crossfaderCurve),
                    .caption("Right-click the crossfader for the curve menu"),
                    .wait(seconds: 3),
                    .caption("Sliding to Deck B with the curve you have now"),
                    .glideCrossfader(to: 1, seconds: 4),
                    .caption("Blend is smooth, Power is even, Cut jumps"),
                    .wait(seconds: 3),
                    .glideCrossfader(to: -1, seconds: 3),
                    .pause(.a),
                    .pause(.b),
                ],
                goal: TutorialGoal(.curveChanged, instruction: "Right-click the crossfader and pick a curve")),
        ])

    // MARK: Effects

    static let advancedEffects = TutorialLesson(
        id: "adv-effects", title: "Effects",
        summary: "The effect key, how much effect you hear, the XY pad and one-tap moves.",
        console: .advanced, minutes: 5, symbol: "sparkles",
        steps: [
            TutorialStep(
                id: "rack", title: "The effect key",
                body: "Each deck has one effect key. Click it to switch the effect on or off; its light shows when it is on. Click its arrow to pick a beat length, one of your 4 slots or any of the 20 effects.",
                anchor: .deckEffectKey(.a),
                setup: deckAOnlyAdvanced + [.loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false)],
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
                goal: TutorialGoal(.fxChanged, deck: .a, instruction: "Click the effect key on Deck A to switch its effect on")),
            TutorialStep(
                id: "wet", title: "How much effect",
                body: "The WET knob sets how much effect you hear. At zero you hear only the song; turn it up for more.",
                anchor: .deckFX(.a),
                setup: deckAOnlyAdvanced + [.loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false)],
                demo: [
                    .seek(.a, seconds: 40),
                    .play(.a),
                    .selectFX(.a, slot: 1),
                    .caption("A little effect"),
                    .glideFXWet(.a, to: 0.3, seconds: 1.5),
                    .wait(seconds: 3),
                    .caption("A lot of effect"),
                    .glideFXWet(.a, to: 0.9, seconds: 1.5),
                    .wait(seconds: 3),
                    .caption("And none"),
                    .glideFXWet(.a, to: 0, seconds: 1.5),
                    .pause(.a),
                ],
                goal: TutorialGoal(.fxChanged, deck: .a, instruction: "Turn the WET knob on Deck A")),
            TutorialStep(
                id: "xy-pad", title: "The XY pad",
                body: "Open the effect key's menu and pick XY Pad. Drag left and right to sweep the filter, and up and down for more or less effect.",
                anchor: .deckEffectKey(.a),
                demo: [
                    .spotlight(.deckEffectKey(.a)),
                    .caption("The effect key's menu has the XY Pad"),
                    .showXYPad(.a, true),
                    .wait(seconds: 2),
                    .caption("Left and right sweep the filter"),
                    .glideFilter(.a, to: -0.6, seconds: 1.5),
                    .glideFilter(.a, to: 0, seconds: 1.5),
                    .caption("Up and down change the amount of effect"),
                    .glideFXWet(.a, to: 0.7, seconds: 1.5),
                    .glideFXWet(.a, to: 0, seconds: 1.5),
                ]),
            TutorialStep(
                id: "stunts", title: "One-tap moves",
                body: "Moves are one-tap tricks that undo themselves. Drop cuts the bass and slams it back, Echo floats the sound on an echo, and Brake stops the song. The letter shows the deck; click it to flip.",
                anchor: .performanceBar,
                setup: deckAOnlyAdvanced + [.loadSample(sampleID: lostUtopia, deck: .a, autoPlay: false)],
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
        ])

    // MARK: AI DJ, advanced

    /// Deck A playing a song with about 38 s left, so the AI DJ adopts it and a blend is heard soon.
    private static let blendSetup: [TutorialAction] = [.setAIDJ(false)] + deckAOnlyAdvanced + [
        .loadSample(sampleID: lostUtopia, deck: .a, autoPlay: true),
        nearEnd(lostUtopia, .a, before: 38),
    ]

    // The id keeps its old name ("adv-autopilot"): learners' finished lessons are stored by id.
    static let advancedAutopilot = TutorialLesson(
        id: "adv-autopilot", title: "AI DJ, advanced",
        summary: "The setup, blend length, tempo mode, style, Mix now, and why streaming songs cut.",
        console: .advanced, minutes: 8, symbol: "wand.and.stars",
        steps: [
            TutorialStep(
                id: "strip", title: "The AI DJ key",
                body: "Press the AI DJ key and it plays your queue, mixing from song to song. The line under its name says what it will do next, and Skip starts the next mix at the next phrase.",
                anchor: .aiDJKey,
                demo: [
                    .spotlight(.aiDJKey),
                    .caption("The AI DJ key turns it on and off"),
                    .wait(seconds: 3),
                    .caption("The line under it counts down to the next mix"),
                    .wait(seconds: 3),
                    .spotlight(.aiDJSkip),
                    .caption("Skip: start the next mix at the next phrase"),
                    .wait(seconds: 3),
                ]),
            TutorialStep(
                id: "setup", title: "The AI DJ setup",
                body: "Click the AI DJ key at the top to open the setup. What to play is your queue or Pick for me, Mixing sets style, blend length and tempo, and When the queue ends keeps going or stops.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("This key opens the AI DJ setup"),
                    .wait(seconds: 3),
                    .caption("What to play, Mixing, and When the queue ends"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "bars", title: "Blend length in bars",
                body: "A bar is four beats. In the setup, a blend of 2 bars is quick and 16 bars is long and slow. Lyra may shorten a blend if the songs do not suit it.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("In the setup, under Mixing, pick the blend length"),
                    .wait(seconds: 3),
                    .caption("2 bars is quick, 8 is the usual choice"),
                    .wait(seconds: 3),
                    .caption("16 bars is long and slow"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.barsChanged, instruction: "Open the setup and pick a blend length")),
            TutorialStep(
                id: "tempo-mode", title: "Tempo mode",
                body: "Songs often differ in speed. Hold never changes it, Sync matches the new song and stays there, and Glide matches it, then eases back to the song's own speed. Pick it under Mixing.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("Hold: never change a song's speed"),
                    .wait(seconds: 3),
                    .caption("Sync: match the new song and stay there"),
                    .wait(seconds: 3),
                    .caption("Glide: match, then ease back"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.tempoModeChanged, instruction: "Open the setup and pick a tempo mode")),
            TutorialStep(
                id: "style", title: "Transition style",
                body: "Under Mixing, the style picks the kind of blend. Smart chooses for each pair, Classic is a smooth EQ blend, Crossfade is a plain fade and Cut is a hard cut.",
                anchor: .aiDJHeaderKey,
                demo: [
                    .spotlight(.aiDJHeaderKey),
                    .caption("Smart: Lyra picks by key, tempo and energy"),
                    .wait(seconds: 3),
                    .caption("Classic: a smooth blend over many beats"),
                    .wait(seconds: 3),
                    .caption("Crossfade is a plain fade, Cut a hard cut"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.styleChanged, instruction: "Open the setup and choose a style")),
            TutorialStep(
                id: "watch", title: "Watch a real blend",
                body: "The song on Deck A is near its end. Press the AI DJ key and it mixes into the next song in your queue, within about half a minute.",
                anchor: .aiDJKey,
                setup: blendSetup,
                demo: [
                    .caption("Adding a song to follow, then turning on the AI DJ"),
                    .queueSamples([ascend]),
                    .setTransitionBars(4),
                    .setAIDJ(false),
                    nearEnd(lostUtopia, .a, before: 38),
                    .play(.a),
                    .setAIDJ(true),
                    .wait(seconds: 8),
                    .spotlight(.aiDJKey),
                    .caption("The key counts down to the mix"),
                    .wait(seconds: 10),
                    .spotlight(.crossfader),
                    .caption("The mix has begun: Deck B takes over"),
                    .wait(seconds: 18),
                    .setAIDJ(false),
                    .setTransitionBars(8),
                    .spotlight(.aiDJKey),
                    .caption("The AI DJ is off; the music keeps playing"),
                    .wait(seconds: 2),
                ],
                goal: TutorialGoal(.autopilotStarted, instruction: "Press the AI DJ key on the mixer")),
            TutorialStep(
                id: "mix-now", title: "Mix now",
                body: "Mix now blends into the next song immediately. While it works, the button counts the mix, for example Mixing 40%.",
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
                anchor: .aiDJKey,
                demo: [
                    .spotlight(.aiDJKey),
                    .caption("Two Spotify songs in a row: the AI DJ can only cut"),
                    .wait(seconds: 4),
                    .caption("A local song and a Spotify song can still blend"),
                    .wait(seconds: 4),
                ]),
        ])

    // MARK: Browse while you mix

    static let advancedBrowse = TutorialLesson(
        id: "adv-browse", title: "Browse while you mix",
        summary: "The decks fold into one line while the crate is open, and the waveforms stay on top.",
        console: .advanced, minutes: 3, symbol: "rectangle.stack",
        steps: [
            TutorialStep(
                id: "fold", title: "The decks fold away",
                body: "Open the crate and the decks fold into one line, so the waveforms stay on top while you browse. The line keeps play, the time, the tempo, SYNC and a small crossfader. Esc closes the crate.",
                anchor: .crateCollapsedStrip,
                setup: bothDecksAdvanced + [
                    .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
                    .loadSample(sampleID: flyingTemple, deck: .b, autoPlay: false),
                    .setCrateOpen(false),
                ],
                demo: [
                    .caption("Opening the crate"),
                    .setCrateOpen(true),
                    .spotlight(.foldedDecks),
                    .caption("The two decks fold into one line"),
                    .wait(seconds: 4),
                    .spotlight(.waveformLanes),
                    .caption("The waveforms stay on top"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.crateOpened, instruction: "Open the crate with ⌘L")),
            TutorialStep(
                id: "drag", title: "Drag a song onto a deck",
                body: "Drag a song from the list onto a waveform lane or a folded deck and it loads there. Drop it on Up next to queue it. The A and B keys on a row do the same.",
                anchor: .crateSongTable,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
                demo: [
                    .spotlight(.crateSongTable),
                    .caption("Drag a song onto a lane, or press its A or B key"),
                    .wait(seconds: 3),
                    .spotlight(.waveformLanes),
                    .caption("Dropping Starting Over onto Deck A's lane"),
                    .loadSample(sampleID: startingOver, deck: .a, autoPlay: false),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.loaded, instruction: "Drag a song onto a lane, or press A or B")),
            TutorialStep(
                id: "full", title: "More rows with Full",
                body: "For more rows, press the expand button in the crate's top right corner. The waveforms shrink to overviews. A short window uses Full by itself; press the button again to go back.",
                anchor: .crate,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.crate),
                    .caption("The expand button gives the list more rows"),
                    .wait(seconds: 4),
                    .caption("Esc collapses the crate to one line again"),
                    .wait(seconds: 3),
                ]),
        ])

    // MARK: Set list

    // The id keeps its old name ("adv-set-list"): learners' finished lessons are stored by id.
    static let advancedSetList = TutorialLesson(
        id: "adv-set-list", title: "Up next and the queue",
        summary: "Build your queue, order it with Smart Order, pin songs and choose what happens when it ends.",
        console: .advanced, minutes: 5, symbol: "list.number",
        steps: [
            TutorialStep(
                id: "queue", title: "Your Up next list",
                body: "Up next is the queue: the songs that will play, in order. Press a song's + key, or Return, to add it. Drag to reorder, and press Delete to remove one.",
                anchor: .crateSongTable,
                setup: samplesInLocalFiles + [.setCrateOpen(true), .selectCrateTab(.localFiles)],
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
                id: "smart-order", title: "Smart Order",
                body: "Smart Order reorders the songs that have not played yet, by tempo, key and energy, so they flow together. Pinned songs keep their place.",
                anchor: .smartOrder,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.smartOrder),
                    .caption("Pressing Smart Order"),
                    .smartOrder,
                    .wait(seconds: 3),
                    .spotlight(.queueList),
                    .caption("The unplayed songs are now in a smoother order"),
                    .wait(seconds: 4),
                ],
                goal: TutorialGoal(.smartOrdered, instruction: "Press Smart Order")),
            TutorialStep(
                id: "energy-arc", title: "The energy arc",
                body: "The arc is the shape of your set's energy. Steady stays level, Build rises, and Peak then cool climbs and winds down. Pick it in the ⋯ menu above the queue; Smart Order aims for it.",
                anchor: .smartOrder,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.smartOrder),
                    .caption("Steady, Build, or Peak then cool"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "pin", title: "Pin a song",
                body: "Press the pin on a song to hold its slot. Smart Order moves the other songs around it and never moves a pinned one.",
                anchor: .queueList,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.queueList),
                    .caption("A pinned song keeps its place"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "when-it-ends", title: "When the queue ends",
                body: "The line under the queue says what happens when it runs out. Keep going adds songs like the ones that played; click it to stop instead. The AI DJ setup holds the same choice.",
                anchor: .crateWhenQueueEnds,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.crateWhenQueueEnds),
                    .caption("Keep going: more songs in the same style"),
                    .wait(seconds: 4),
                    .caption("Click it to stop at the end instead"),
                    .wait(seconds: 3),
                ],
                goal: TutorialGoal(.keepPlayingChanged, instruction: "Click the When it ends line")),
            TutorialStep(
                id: "tidy-history", title: "Remove Played and History",
                body: "The ⋯ menu above the queue has Remove Played, which clears songs that already played. They stay in History, one click away in the sources list.",
                anchor: .smartOrder,
                setup: [.setCrateOpen(true)],
                demo: [
                    .spotlight(.smartOrder),
                    .caption("Remove Played tidies the queue"),
                    .wait(seconds: 3),
                    .selectCrateTab(.history),
                    .spotlight(.historyList),
                    .caption("Played songs are remembered in History"),
                    .wait(seconds: 4),
                    .selectCrateTab(.queue),
                    .spotlight(.queueList),
                    .caption("Back to the queue"),
                    .wait(seconds: 1.5),
                ]),
        ])

    // MARK: Recording, outputs, headphones

    static let advancedOutputs = TutorialLesson(
        id: "adv-outputs", title: "Recording, outputs and headphones",
        summary: "Record your mix, choose where the sound goes and preview with headphones.",
        console: .advanced, minutes: 4, symbol: "headphones",
        steps: [
            TutorialStep(
                id: "record", title: "Record your mix",
                body: "Record saves everything you hear to a file. Press it again to stop. Spotify and Apple Music songs cannot be recorded.",
                anchor: .recordButton,
                demo: [
                    .spotlight(.recordButton),
                    .caption("Record saves your mix; press again to stop"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "routing", title: "Outputs and routing",
                body: "Routing, in the ⋯ menu, picks where sound goes. The main output is for the speakers in the room. A second output can go to your headphones.",
                anchor: .routingButton,
                demo: [
                    .spotlight(.routingButton),
                    .caption("Routing: main speakers and headphones"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "headphones", title: "Headphone cue",
                body: "CUE sends one deck to your headphones, so you can preview a song before the room hears it. It appears only when a headphone output is chosen.",
                anchor: .headphoneCue(.a),
                demo: [
                    .spotlight(.headphoneCue(.a)),
                    .caption("CUE previews a deck in your headphones"),
                    .wait(seconds: 4),
                ]),
            TutorialStep(
                id: "midi", title: "MIDI controllers",
                body: "A MIDI controller is a hardware box of knobs and buttons. Open Audio routing from the ⋯ menu, click a control in the MIDI list, then move the knob on your controller to link them.",
                anchor: .routingButton,
                demo: [
                    .spotlight(.routingButton),
                    .caption("Audio routing: link a controller's knobs and buttons"),
                    .wait(seconds: 4),
                ]),
        ])
}
