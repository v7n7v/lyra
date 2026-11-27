# Learn Lyra: automated training tutorial (implementation plan)

Status: plan, 2026-11-27. Built by a Sonnet builder swarm (4 packages in isolated worktrees). An Opus critic reviews each package, with up to two fix rounds; then the orchestrator merges, integrates and checks.

## 1. Goal

Someone who has never DJed opens Lyra and can learn every feature without reading anything else. For each feature they get:

1. **Tell:** a short card next to the control, which is spotlighted on the real console.
2. **Show me:** Lyra performs the feature itself on the real console, with real audio from bundled sample songs and captions saying what is happening. Faders move, songs blend, BPMs change.
3. **Try it:** the learner does it, and the card notices and moves on.

**Watch the tour** plays every step's demo in order, hands-free. That is the automated showcase: a 5–10 minute guided demo of the whole app. A dev hook runs the same tour unattended and saves a snapshot of every step. From those, a script builds the written step-by-step guide (`docs/tutorial/README.md`, with pictures) and, if `ffmpeg` is installed, a video.

## 2. Sample songs

Five CC0 (public domain) tracks by Tricks & Traps from [Free Rhythm Game Music Pack 1](https://opengameart.org/content/free-rhythm-game-music-pack-1). Their BPMs are published, so the tutorial can show the BPM readout against a known answer.

| id | Title | BPM | Length | Lessons |
|---|---|---|---|---|
| starting-over | Starting Over | 122 | 4:49 | blends, sync (122 → 128) |
| lost-utopia | Lost Utopia | 127 | 3:07 | Autopilot, Mix now |
| flying-temple | Flying Temple | 128 | 2:17 | beat-matched blends, hot cues |
| ascend | Ascend | 130 | 3:47 | Autopilot, queue |
| glory-days | Glory Days | 184 | 3:38 | ×2 / ÷2 (184 ↔ 92), tempo jumps |

- **Storage:** AAC 192 kbps in `Assets/Samples/` (24 MB, committed). The bundle puts them in `Contents/Resources/Samples/`.
- **Reproducible:** `Scripts/fetch_samples.sh` re-creates them from the pinned source URLs and SHA-256 checksums.
- **Credits:** in `Assets/Samples/CREDITS.md` and in Settings.
- **Streaming lessons:** they explain the crate and sign-in but only demo with the samples. Lyra never signs in for the user.

## 3. Architecture

Frozen contracts (scaffold commit): `Sources/LyraCore/Tutorial/TutorialContracts.swift`, `Sources/LyraApp/Theme/TutorialAnchorModifier.swift`, `Sources/LyraApp/State/StudioViewModel+Tutorial.swift` (stub conformance), and `StudioViewModel.tutorial` (a `TutorialSession`, whose performer is the view model).

```
TutorialCatalog (lessons: steps with anchor, setup, demo actions, goal)
        │
TutorialSession  (LyraCore, @MainActor ObservableObject)
  state: idle | picker | running(lesson, step, demoPlaying, goalMet, tour) | finished
  caption / spotlight / completedLessons (UserDefaults)
  showMe(): runs step.demo through performer, sequentially, cancellable
  receive(signal): completes the step's goal
        │ perform(action) async                ▲ receive(TutorialSignal)
StudioViewModel: TutorialActionPerformer ─────────┘ (view-model actions report what the learner did)
        │ real console changes
Views tagged .tutorialAnchor(...)  ──► TutorialAnchorFramesKey ──► TutorialOverlayView
                                                           (spotlight cut-out + coach card)
```

**Rules:**
- **Same paths as the learner:** demos use the same view-model paths a click would. No fake animations: the faders move because the parameters move.
- **Smooth, cheap glides:** about 30 Hz parameter steps through the existing `update*ParamsLive` paths, with a final `isFinal: true`. No per-frame redraw beyond what a hand-moved fader already does.
- **Never trap the learner:** Esc, Exit and Stop always work. Stopping a demo leaves the console where it is, with no jumps.
- **Never touch the learner's own data:** lessons never touch their queue unless a step says so. They never delete hot cues or mix points on the learner's own tracks, only on samples. They never change settings without restoring them (bars, style and tempo mode are saved when a lesson starts and restored on exit).
- **Lite stays Lite:** `canPerform` refuses Lite-hidden actions while in Lite. Lite lessons never use them, and a test enforces that.
- **Missing controls:** if an anchor isn't on screen (crate collapsed, no headphone output, narrow window), the card centres itself without a cut-out and still works.

## 4. Lessons (T1 writes them; about 14 lessons, 3–8 steps each)

**Both consoles**
1. *Welcome to Lyra*: what Lyra is, the two consoles, the Learn button, Esc to leave.
2. *Your music*: crate tabs. Streaming panes and signing in (explained only). Local Files with the samples loaded. Loading a song with the Deck A / Deck B buttons or by dragging.

**Lite**

3. *Let Lyra DJ*: queue three samples, Keep playing, Start Autopilot. The demo seeks near the end of a song so a blend happens within about 20 s.
4. *Mix now and transition styles*: Mix now. Auto / Smooth / Crossfade / Cut, with a Crossfade demo and a Cut demo.
5. *Fix a wrong tempo*: Glory Days reads 184; ÷2 makes it 92 and back.
6. *The crossfader*: glide A → B by hand.

**Advanced**

7. *Tour of the Advanced console*: decks, mixer, waveform stage, crate (spotlight sweep).
8. *Decks*: play, platter, tempo slider, Sync (122 → 128), the BPM popover (nudge, whole number, tap tempo).
9. *Hot cues and mix points*: set and jump to a hot cue; set mix-in and mix-out and show how Autopilot honours them.
10. *The mixer*: channel faders, EQ (bass swap between decks), filter sweep, trim, crossfader curve.
11. *Effects*: FX rack, wet amount, XY pad, the three stunts.
12. *Autopilot, advanced*: blend length in bars, tempo mode, the Mix now readout ("Mixing 40%"), why Spotify → Spotify can only cut.
13. *Set list*: Smart Order and the energy arc, pin, Remove Played, History.
14. *Recording, outputs and headphones*: Record, routing, headphone CUE (only with a headphone output), MIDI (a mention), Settings.

**Writing rules** (enforced by catalog tests where they can be):
- Plain words; no jargon without a five-word explanation.
- Second person; at most 3 sentences or 240 characters per body.
- Captions at most 60 characters.
- Every demo ends with the console in a sensible state.
- Demos last 4–30 s, except the Autopilot blend demos (at most about 45 s).

## 5. Work packages

| # | Package | Owns |
|---|---|---|
| T1 | Session engine and lesson content (LyraCore) | `TutorialContracts.swift` (method bodies only), `TutorialCatalog*.swift`, `TutorialMarkdown.swift`, `Tests/LyraDSPTests/TutorialSessionTests.swift`, `TutorialCatalogTests.swift` |
| T2 | Console performer, learner signals, anchors in deck / mixer / crate | `StudioViewModel+Tutorial.swift`, `StudioViewModel.swift` (stored properties in the tutorial block, plus one-line `tutorial.receive` hooks in existing actions), other `StudioViewModel+*.swift` (one-line hooks only), `DeckView`, `MixerCenterView`, `WaveformStageView`, `LibraryDrawerView`, `CratePaneHeader`, `QueuePanelView`, `ServicesMenu`, `LyraCore/Tutorial/TutorialGlide.swift` (new, pure), `Tests/LyraDSPTests/TutorialGlideTests.swift` |
| T3 | Overlay, lesson picker, entry points | `Views/Tutorial/*` (new), `MainConsoleView`, `LiteConsoleView` (mount, top-bar Learn button, top-bar and Lite anchors), `LyraStudioApp.swift` (Help menu items only), `InterfaceModeChoiceView` (tour offer), `LyraCore/Tutorial/TutorialLayout.swift` (new, pure card-placement math), `Tests/LyraDSPTests/TutorialLayoutTests.swift` |
| T4 | Samples pipeline, showcase hook, docs | `Scripts/fetch_samples.sh`, `Scripts/bundle_app.sh`, `Scripts/package_release.sh`, `Scripts/tutorial_showcase.sh` (all new or edited), `Assets/Samples/CREDITS.md`, `StudioViewModel+TutorialShowcase.swift` (new), one call line in `StudioViewModel.swift`'s dev-hooks block, `StudioSettingsView` (credits row), `docs/tutorial/README.md`, root `README.md` (a link) |

The orchestrator integrates afterwards: merge, conflicts, a full build and test, a release build with no warnings, then the showcase run (it plays audio and opens windows, so only with the owner's OK).

## 6. Acceptance

- `swift test` passes, including the new tests:
  - session navigation, demo order, cancel and captions;
  - goals, tour auto-advance and progress persistence (T1);
  - catalog validation: unique IDs, known samples, Lite-only actions in Lite lessons, value ranges, text limits (T1);
  - glide math (T2);
  - card placement (T3).
- The release build adds no warnings.
- The fixed layouts still fit at 1320 pt; nothing glows except LEDs; no `glassEffect`.
- The showcase hook runs the whole Lite and Advanced tour unattended and writes one snapshot per step. `Scripts/tutorial_showcase.sh` turns them into `docs/tutorial/`.
