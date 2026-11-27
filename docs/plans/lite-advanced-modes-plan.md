# Lite and Advanced modes, and what to add or remove (plan)

Status: M1–M6 built 2026-11-26 (Sonnet swarm, each package approved by an Opus critic; merged with 461 tests passing). M7 (sync mode, BPM nudge, song range, tempo mode, 2–16 bar transitions) and free crates (any service in either crate pane) built the same way, 547 tests. Live checks with real music still to do. M8–M9 not started. Originally a proposal, 2026-11-26. Inputs: four web research passes (djay Pro and consumer auto-mix; VirtualDJ, rekordbox, Serato; Traktor, Mixxx, Engine DJ and real-time beat tracking; AI-DJ apps and user needs), Lyra's live sessions, and the current code. Research items the passes could not verify are marked *(unverified)*.

## 1. The short answers

**Is beat matching important?** Yes. It decides whether an automatic transition sounds like a DJ or like a playlist crossfade. Every serious auto-mix (djay Automix, Apple Music AutoMix, VirtualDJ Automix) beat-matches. The most common complaints across all of them are wrong tempo (half/double) and transitions that clash. Lyra's weak point was the live tempo on streaming decks. Commit 7b0b46b fixes the worst of it: the tracker now claims a tempo only when it is stable. A beatless intro or a passing syncopation can no longer drive the mix.

**Is the CUE important for a virtual DJ?** Not for someone who lets Autopilot mix. Apple Music and Spotify hide cues completely, and no source shows casual or auto-mix users relying on them. Of the three cue features:
- **Headphone CUE (pre-listen)** needs a second audio output, which most people using Lyra at home don't have.
- **The CUE transport button** matters only when you start tracks by hand.
- **Hot cues** are jump points for manual performance. Guides recommend 4–6. They help Autopilot only as hints ("mix in here").

So: hide all three in **Lite**, and keep them in **Advanced**. Behind the scenes, keep cue *memory*: when a user has set a hot cue, Autopilot should prefer it as a mix-in point.

## 2. What the market shows (condensed)

| Finding | Evidence |
|---|---|
| Auto-mix users want "no dead air, smooth transitions" and an easy opt-out to a plain crossfade | Apple AutoMix is on/off only, with Crossfade 1–12 s as the alternative. It switches itself off for incompatible genres or tempos and for albums played in order. Users criticise its formulaic transitions and silent gaps where tracks have long silent ends ([heise](https://www.heise.de/-11139247), [iGeeksBlog](https://www.igeeksblog.com/apple-music-automix-in-ios-26/), [9to5Mac](https://9to5mac.com/2026/07/16/ios-27-makes-one-of-my-favorite-apple-music-features-even-better/)) |
| Automix controls that work | djay: transition style (Auto picks at random), tempo mode (Automatic / Sync / Sync + Tempo Blend), song range (start/end points), blend length in bars, "Mix Now" ([djay manual](https://help.algoriddim.com/user-manual/djay-pro-mac/mixing-basics/using-automix)). VirtualDJ: Smart mix points from the outro and intro, and a per-pair Automix Editor ([VirtualDJ manual](https://www.virtualdj.com/manuals/virtualdj/interface/browser/sideview/automix.html)) |
| Intro/outro markers drive good auto transitions | Mixxx AutoDJ: intro and outro sections, auto-detected with a −60 dBFS threshold. Fade modes: Full Intro+Outro, Fade At Outro Start, Skip Silence ([Mixxx](https://mixxx.org/news/2020-07-09-intro-outro-sections)) |
| Streaming tracks are never recorded, and stems are unavailable for Spotify and Apple Music | djay disables recording for streams and has no Neural Mix on Spotify or Apple Music ([djay streaming](https://help.algoriddim.com/user-manual/djay-pro-mac/music-library/streaming-services)). rekordbox and Serato block recording of streams too ([rekordbox FAQ](https://rekordbox.com/en/support/faq/streaming-6/), [Serato Lite](https://serato.com/dj/lite)). Lyra now does the same (daffed5) |
| Lite tiers hide rather than remove | Serato Lite has 4 hot cues, 6 FX, no recording and no Quantize; Pro adds the rest ([Serato](https://serato.com/dj/lite)). VirtualDJ ships Starter, Essentials and Pro layouts ([VirtualDJ](https://www.virtualdj.com/manuals/virtualdj/settings/interface/index.html)) |
| Half/double BPM errors are the classic failure, fixed with ×2 / ÷2 | [VirtualDJ wiki](https://virtualdj.com/wiki/Incorrect%20BPM.html), [djay community](https://community.algoriddim.com/t/inconsistent-handling-of-half-double-bpm-mixing-in-djay/35234) |
| Sync has two modes | Traktor: Beat Sync (tempo + phase) vs Tempo Sync ([Traktor manual](https://docs.native-instruments.com/online-guides/traktor-pro-manual/en/global-concepts)). Serato: Simple (transient) vs Smart (beatgrid) Sync *(snippet)* |
| AI DJ: what people dislike | Spotify DJ repeats recent top plays, and its voice grates (voices are now adjustable) ([Android Central](https://androidcentral.com/apps-software/spotify/spotifys-ai-dj-is-getting-9-new-personas-to-make-the-experience-better-but-it-wont-fix-the-features-biggest-issue)). Set builders like DJ.Studio work best as preparation, not live ([Sound On Sound](https://www.soundonsound.com/reviews/dj-studio?amp)) |
| Party features people use | Guest song requests by QR code or link, and guest voting on the queue (Rekwest, Party DJ, Tell the DJ on the App Store) |
| Beat tracking practice | Score tempo candidates T, T/2, 2T and 3:2 relatives. Use a broad tempo prior, not a hard 120. Switch tempo only after several windows agree. Hold the last tempo through beatless parts ([2026 DBN study](https://arxiv.org/html/2605.12287), [BTrack](https://github.com/adamstark/BTrack)) |

## 3. Keep, add, remove

Lyra already has some of what the research recommends:
- loudness matching in Autopilot (`targetLUFS`), for local files;
- key detection and key badges;
- skip / Mix now;
- three transition kinds;
- the streaming recording block.

**Add**
| Feature | Mode | Why |
|---|---|---|
| ×2 / ÷2 tempo fix on each deck's BPM readout (remembered per track) | Both | The classic failure; one tap fixes it |
| Never-dry queue: when the queue runs out, continue from the source playlist or the user's library, shuffled by tempo and energy | Lite | No dead air, the top casual need |
| Transition style: Auto / Smooth blend / Crossfade / Cut, with Crossfade as the fallback when tempos are far apart or a track has no confident beat | Both (Lite shows the four words) | Apple users split on formulaic style; an honest fallback beats a train wreck |
| Silence trim: skip silent track ends and starts (−60 dBFS) when choosing mix points | Both | Apple's silent-gap complaint; Mixxx's "Skip Silence" |
| Live loudness for streams: measure loudness while a stream plays and feed it to the existing trim | Both | Loudness jumps between services; today matching only works for local files |
| Tempo mode for Autopilot: Hold native tempo / Sync / Sync + glide back | Advanced | djay's three modes; Lyra already glides back internally |
| Song range: per-track mix-in and mix-out markers, set from hot cues or the waveform | Advanced | Mixxx intro/outro; VirtualDJ per-pair editor |
| Sync mode switch: Tempo only / Tempo + beat | Advanced | Traktor and Serato split; streams should default to tempo-only |
| BPM nudge and "set to whole number" | Advanced | Mixxx and Engine users rely on it when the tracker is a fraction off |
| Key lock (Phase C WP7) and harmonic ordering in the AI DJ | Advanced | Already planned; key clashes are the second complaint |
| Guest requests by QR code (on the same Wi-Fi, through Lyra's existing local HTTP server) | Later, Lite | Real demand, but it needs its own security review |

**Merge or remove**
| Feature | Change | Why |
|---|---|---|
| Smart Auto-Mix (manual one-shot) | Becomes Autopilot's **Mix now** | Two automatic-mix buttons that behave differently confuse people; Autopilot is the better engine |
| One-tap stunts (Bass Drop, Echo Freeze, Vinyl Brake), XY pad, 20 FX, TAP, platter scratching, headphone routing, hot cues, CUE | Hidden in Lite, unchanged in Advanced | Performance tools; Lite users don't need them |
| Stems for streams | Don't promise | djay can't offer them on Spotify or Apple Music either |
| AI DJ voice-over | Off by default (if ever) | Spotify's backlash |

## 4. Lite and Advanced modes

**Principle:** one engine and one Autopilot. Modes change only what is on screen and the defaults. Switching mode never stops the music or changes the mix.

### Lite: "put on music and let Lyra DJ"
- **Layout:**
  - Two simple deck cards: artwork, title and artist, time left, a BPM badge with ×2/÷2, and play/pause.
  - One crossfader and the master volume.
  - A large Autopilot panel: Start / Stop, Mix now, transition style (4 words), and Up next with the queue.
  - The Library drawer (all services, split panes) stays.
- **Hidden:** platters, EQ, filter, trim, FX, XY pad, stunts, hot cues and CUE, the headphone device, MIDI, waveform stage. Recording sits behind the menu.
- **Defaults:** Autopilot transition style Auto with crossfade fallback, never-dry queue on, loudness matching on, silence trim on.
- **First launch:** a two-card choice, "Let Lyra DJ (Lite)" or "I'll DJ (Advanced)". It can be changed any time from the top bar (a Lite | Advanced switch) and in Settings.

### Advanced: today's full console, plus
- Sync mode, the Autopilot tempo mode, song range markers, BPM nudge and whole-number BPM, transition length in bars, and later key lock.
- Everything that exists today stays where it is. The existing compact toggle remains for small screens.

### Implementation sketch
- `StudioSettings.interfaceMode: .lite | .advanced` (persisted; a missing value defaults to `.advanced` so existing users see no change, and new installs show the first-launch choice).
- `LiteConsoleView` is a new view built from existing parts (deck readouts, crossfader, Autopilot panel, queue, Library drawer). `MainConsoleView` is unchanged. `LyraStudioApp` picks the view by mode.
- Keyboard shortcuts keep working in both modes. Actions with no visible control in Lite (FX, stunts) are disabled there, so a stray key can't trigger something invisible.

## 5. Work packages (proposed order)

| # | Package | Size | Depends on |
|---|---|---|---|
| M1 | ×2 / ÷2 tempo fix (deck badge, per-track memory, fed to Autopilot and the live gate) | S | – |
| M2 | Interface mode setting, first-launch choice, top-bar switch, `LiteConsoleView` | M | – |
| M3 | Smart Auto-Mix merged into Autopilot "Mix now" | S | – |
| M4 | Transition style picker and crossfade fallback rules | M | – |
| M5 | Never-dry queue (continue from source playlist or library) | M | – |
| M6 | Silence trim and live loudness for streams | M | – |
| M7 | Advanced controls: sync mode, tempo mode, song range, BPM nudge | M | M1 |
| M8 | Phase C: key lock (WP7), then AI DJ set builder (WP8, no voice). Expanded into docs/plans/ai-dj-plan.md | L | M4, M5 |
| M9 | Guest requests by QR code, with a security review | M | M5 |

M1–M6 touch separate files and suit one Sonnet swarm round, with me reviewing as before. M7–M9 follow.

## 6. Open questions for the user
1. Should Lite be the default for new installs, or should the first-launch choice always ask?
2. Remove Smart Auto-Mix entirely (it becomes Mix now), or keep it in Advanced?
3. Is guest requests by QR code worth building now, or later?
4. YouTube songs can still be recorded (v1.0 behaviour); Apple Music and Spotify can't. Keep that, or block YouTube recording too?
