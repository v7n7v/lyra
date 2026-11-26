# Autopilot DJ: implementation plan

Status: **Phase A merged** (swarm round 1, reviewed); Phase B next. Owner: orchestrator (Claude Opus 5.5).
Builders: Claude Sonnet 5.5 agents, one per work package, each in its own git worktree.

## 1. Goal

Lyra plays a queue unattended and **sounds like a skilled human DJ**. It orders tracks by
tempo, key and energy, beat-matches them, and mixes them with phrase-aligned, beat-synced
fades, EQ moves and effects. This works for local files and YouTube Music tracks.

## 2. Hyper-realism acceptance criteria

"Hyper-realistic" means a listener can't tell the mix was automated. Every transition
the autopilot performs must meet these. They are checked by tests where a machine can
check them, and by listening where it can't.

| # | Criterion | Target | How it's checked |
|---|---|---|---|
| R1 | Transitions start on a **phrase boundary** of the outgoing track | 100% when its grid confidence ≥ 0.6 | Unit test (MixPointFinder) |
| R2 | The incoming track **enters on its own phrase start**, downbeat on downbeat | 100% with a confident grid | Unit test |
| R3 | **Beat alignment** during the overlap | ≤ 10 ms local↔local, ≤ 20 ms with YouTube | Offline render test; live log |
| R4 | **Never two full basslines** for more than 1 beat | Low EQ of one deck ≤ 0.25 except on the swap beat | Recipe validator test |
| R5 | **Loudness matched** at the blend midpoint | Within ±1 LU | LoudnessMeter + trim test |
| R6 | **Key clashes** don't produce long melodic overlaps | Clashing pairs: overlap ≤ 8 beats or a non-blend kind | Selector test |
| R7 | **Tempo changes** stay musical | Sync within ±8% (±3% until key lock ships, for local decks); larger gaps use a ramp, cut or echo-out | Selector test |
| R8 | **No clicks or zipper noise** | Every gain change ramped ≥ 5 ms; FX toggles on-beat; max sample-to-sample jump below the click threshold | Offline render test |
| R9 | **Not robotic**: lengths and kinds vary with phrase structure | No identical kind+length 3× in a row in Variety mode | Selector test |
| R10 | **Fail musical, never silent**: on a missing grid, lost lock or a stalled stream, fall back to echo-out, cut or loop | Dead air ≤ 0 ms in fallback tests | Controller test |

## 3. Architecture

```
            LyraCore (pure, testable)                         LyraDSP (real-time)
 ┌──────────────────────────────────────────┐   ┌────────────────────────────────────────────┐
 │ Analysis/TrackAnalysis.swift  (contract)  │◀──│ Analysis/BeatGridAnalyzer + PhraseDetector │ WP1
 │                                           │◀──│ Analysis/KeyDetector, EnergyAnalyzer,      │ WP2
 │                                           │   │          LoudnessMeter                     │
 │ Autopilot/TransitionRecipe.swift(contract)│──▶│ Transitions/TransitionScheduler            │ WP3
 │ Autopilot/ planner: HarmonicRules,        │   │   (audio-clock automation in renderMaster) │
 │   TransitionScorer, SetPlanner,           │   │ Analysis/LiveBeatTracker + tap drift fix   │ WP4
 │   MixPointFinder, TransitionSelector,     │   │   + PhaseLockController                    │
 │   RecipeFactory                       WP5 │   └────────────────────────────────────────────┘
 └──────────────────────────────────────────┘
                     ▲                                             ▲
                     └──────── LyraApp: AutopilotController, Queue, UI, persistence ── Phase B
```

**Principles**
- **The real-time thread never decides.** Planning happens on the main or background threads; the render thread only executes precompiled timelines.
- **Render code is real-time safe.** No allocation, locks (beyond `try`), Swift runtime retain storms, I/O or logging inside render callbacks. Use preallocated buffers, atomics, and the existing swap-under-`stateLock.try()` pattern.
- **Pure logic lives in LyraCore and is unit-tested.** DSP is tested with synthetic signals and offline renders.
- **Contracts are frozen** (`Sources/LyraCore/Analysis/TrackAnalysis.swift`, `Sources/LyraCore/Autopilot/TransitionRecipe.swift`). If a work package needs a change, it reports it; the orchestrator decides.

## 4. Phase A work packages (swarm round 1, built in parallel)

Common rules for every work package:
- Swift 6 language mode, **zero warnings**, all existing tests still pass.
- Build: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build`. Test: `... swift test`.
- Touch only the files listed for the package. New tests go in `Tests/LyraDSPTests/` as new files, one per package (e.g. `BeatGridAnalyzerTests.swift`).
- Commit on branch `swarm/<wp-id>`. No pushing.
- Sample rate is 48 kHz throughout the engine; analyzers take the sample rate as a parameter.
- No third-party dependencies. Accelerate (vDSP) is allowed and encouraged.

### WP1: Beat grid and phrases (LyraDSP)

Files: `Sources/LyraDSP/Analysis/BeatGridAnalyzer.swift`, `Sources/LyraDSP/Analysis/PhraseDetector.swift`,
`Tests/LyraDSPTests/BeatGridAnalyzerTests.swift`.

API (exact):
```swift
public enum BeatGridAnalyzer {
    /// Mono float samples of the whole track.
    public static func analyze(mono: [Float], sampleRate: Double) -> BeatGrid?
}
public enum PhraseDetector {
    public static func detect(mono: [Float], sampleRate: Double, grid: BeatGrid) -> PhraseMap
}
```

Algorithm:
- **Onset envelope:** hop 256 samples (≈5.3 ms at 48 kHz), kick-weighted log-energy flux (low band below ~150 Hz plus a broadband term), the same idea as `LocalDeckPlayer.estimateTempo` at a finer hop.
- **Tempo:** autocorrelation → candidate BPM folded into 85–175. Refine with a comb filter over ±1 BPM in 0.01 BPM steps.
- **Phase:** choose the offset maximizing the summed onset strength at `offset + k·period`.
- **Drift tracking:** dynamic-programming beat tracking (Ellis 2007 style: onset strength minus a tempo-deviation penalty), producing `beatTimes`. Only populate `beatTimes` when it deviates from the constant grid by more than 15 ms anywhere.
- **Downbeat:** of the 4 phases, the one with the strongest low-band accent averaged over bars.
- **Confidence:** autocorrelation peak prominence × phase consistency (fraction of beats with an onset within ±30 ms), 0…1. Noise or ambient material must score < 0.4.
- **Phrases:** a novelty curve on per-bar features (RMS, low-band ratio, spectral flux). Phrase starts are downbeats where novelty peaks, snapped to the nearest 8-bar (32-beat) multiple from the first strong downbeat when within 2 bars. `introEndBeat` is the first sustained energy rise; `outroStartBeat` is the last sustained energy drop.

Tests (synthetic, generated in the test):
- Constant 124 BPM kick track with the first kick at 0.37 s: BPM within ±0.1, first beat within ±10 ms.
- 128 BPM with an accent on beat 1 of each bar: correct `downbeatPhase`.
- 120 → 122 BPM slow drift: `beatTimes` present, each beat within ±15 ms.
- White noise: nil or confidence < 0.4.
- Track whose arrangement changes every 32 beats (add hats, then bass): phrase starts at multiples of 32 within ±1 beat.
- Performance: a 6-minute track analyzes in < 1.5 s in release on Apple Silicon (measure and report; not a CI gate).

### WP2: Key, energy and loudness (LyraDSP)

Files: `Sources/LyraDSP/Analysis/KeyDetector.swift`, `Sources/LyraDSP/Analysis/EnergyAnalyzer.swift`,
`Sources/LyraDSP/Analysis/LoudnessMeter.swift`, `Tests/LyraDSPTests/KeyEnergyLoudnessTests.swift`.

API (exact):
```swift
public enum KeyDetector {
    public static func detect(mono: [Float], sampleRate: Double) -> MusicalKey?
}
public enum EnergyAnalyzer {
    public static func analyze(mono: [Float], sampleRate: Double, grid: BeatGrid?) -> EnergyProfile
}
public enum LoudnessMeter {
    public static func measure(interleaved: [Float], frameCount: Int, sampleRate: Double) -> LoudnessInfo
}
```

Algorithms:
- **Key:**
  - Chromagram from a 16384-point FFT (vDSP), hop 4096, on audio downsampled to ~11 kHz. Fold the 55 Hz–2 kHz bins into 12 pitch classes with log-frequency weighting.
  - Estimate tuning (±50 cents) from bin energy before folding.
  - Attenuate frames dominated by the low band (kicks) or by noise (high spectral flatness).
  - Correlate the mean chroma with 24 rotated key profiles (Temperley or EDM-tuned Krumhansl).
  - Confidence = the best-vs-second margin. Return nil if the input is too short (< 20 s) or near-silent.
- **Energy:** per bar when a grid is given (else per 2 s):
  - Curve = normalized loudness proxy × (1 + low-band ratio) × spectral flux (0…1).
  - `score` = 1 + 9 × a robust (75th-percentile) mapping of curve values, calibrated so quiet ambient ≈ 2–3, club tracks ≈ 6–8, peak-time ≈ 9.
  - **Vocal presence (heuristic; document it as such):** the share of 300 Hz–3.4 kHz energy that is harmonic (low spectral flatness, strong peaks), with sustained-tone smoothing.
- **Loudness:** ITU-R BS.1770-4.
  - K-weighting (the two standard biquads at 48 kHz; design coefficients for other rates).
  - 400 ms blocks with 75% overlap.
  - Absolute gate at −70 LUFS, relative gate at −10 LU.
  - Report the sample peak in dBFS.

Tests:
- 1 kHz sine at −20 dBFS, stereo, 10 s → −23.0 LUFS ± 0.2 (the reference: a 0 dBFS 1 kHz sine is −3.01 LUFS per channel pair).
- Silence plus a short tone: gating ignores the silence.
- Synthesized I–IV–V–I progressions with bass notes: C major → 8B, A minor → 8A, F♯ minor → 11A. Detected correctly, or a relative/neighbor key with a reported margin (log which).
- Energy: a sparse kick-only section scores lower than a dense kick+bass+hats section, and its curve rises across the change.

### WP3: Transition scheduler on the audio clock (LyraDSP)

Files: `Sources/LyraDSP/Transitions/TransitionScheduler.swift` (new), `Sources/LyraDSP/DualDeckAudioEngine.swift`
(**only** `renderMaster`, a new `// MARK: - Transitions (WP3)` section, and new stored properties),
`Tests/LyraDSPTests/TransitionSchedulerTests.swift`.

API (exact, on `DualDeckAudioEngine`):
```swift
/// Monotonic count of frames rendered by the master engine.
public var engineFrame: UInt64 { get }
/// Compiles `recipe` on the calling thread and arms it. Returns false if a transition is already running.
@discardableResult
public func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64,
                            framesPerBeat: Double) -> Bool
public func cancelTransition()
/// Polled by the app (main thread) ~30 Hz.
public func transitionStatus() -> TransitionStatus
public struct TransitionStatus: Sendable, Equatable {
    public var isActive: Bool
    public var beat: Double            // current transition beat, may be negative before start
    public var finished: Bool          // true once after completion until the next start
    public var requestedRates: (outgoing: Double?, incoming: Double?)  // for YouTube decks (app forwards)
    public var finalParams: (outgoing: DeckChannelParams, incoming: DeckChannelParams, crossfader: Float)?
}
```
(If `TransitionStatus` can't be `Equatable` because of the tuples, drop `Equatable`.)

Behavior:
- Compile the recipe into flat preallocated arrays (lanes → piecewise segments in frames; FX events → frame-indexed list). Hand them to the render thread with the existing `stateLock.try()` swap pattern. Never allocate in render.
- **Baseline:** at the start frame, capture the current deck and master params. Lanes override only their targets, measured from those baseline values.
- During an active transition, `renderMaster` processes in **sub-chunks of ≤ 128 frames**. EQ, filter and FX-wet values update per sub-chunk (the EQ already smooths over ~8 ms). Crossfader and channel-fader gains are **interpolated per sample**.
- FX events apply at the start of the sub-chunk containing their frame (≤ 2.7 ms early or late). If a better approach exists, split sub-chunks exactly at event frames.
- `crossfaderToIncoming` maps 0…1 onto −1…+1 depending on which deck is outgoing.
- `playbackRate` lanes: apply directly to `LocalDeckPlayer.playbackRate` for local decks. For tap (YouTube) decks, publish the requested rate in `TransitionStatus.requestedRates`.
- On completion, publish `finalParams` (so the app syncs its UI state) and set `finished`. Cancel freezes all automated parameters at their current values.
- Add an **internal offline render hook** for tests: `func renderOfflineForTesting(frames: Int) -> (left: [Float], right: [Float])`. It runs `renderMaster` into scratch buffers without an audio device (tests use `@testable import LyraDSP`).

Tests (offline render, both decks local, loaded from in-memory sine tracks via a test-only `LocalDeckPlayer` loader if needed):
- EQ-blend recipe: the crossfader reaches the midpoint within ±1 frame of the expected frame, and the low-EQ swap happens within one sub-chunk of its beat.
- Click check: the max |Δsample| during the transition stays below a threshold derived from the input sines (no steps).
- An FX event lands within 128 frames of its target frame.
- `cancelTransition()` mid-way holds values, with no jump.
- `finalParams` match the last lane values.

### WP4: Stable YouTube stream and live beat tracking (LyraDSP)

Files: `Sources/LyraDSP/Analysis/LiveBeatTracker.swift`, `Sources/LyraDSP/Analysis/PhaseLockController.swift`,
`Sources/LyraDSP/Analysis/DriftCompensatedReader.swift` (new); `Sources/LyraDSP/DualDeckAudioEngine.swift`
(**only** the tap-read block inside `fillDeck`, a new `// MARK: - Live analysis (WP4)` section, and new stored properties);
`Tests/LyraDSPTests/LiveBeatTrackingTests.swift`.

Behavior:
- **DriftCompensatedReader** (real-time safe) replaces "discard when > 2880 frames" with **adaptive resampling**:
  - target fill 960 frames (20 ms);
  - a PI controller sets the read ratio within ±0.5% (inaudible) using linear or cubic interpolation from the ring;
  - emergency resync only above 200 ms backlog or on underrun.
  - Result: steady latency, no skips.
- **LiveBeatTracker:** for each tap deck, the render thread pushes onset values (hop 512) into a lock-free ring.
  - A background `DispatchSourceTimer` (≈4 Hz) runs autocorrelation and phase estimation over the last 12 s.
  - It publishes `LiveBeatEstimate { bpm: Double, beatPhaseAtFrame: (frame: UInt64, beatIndexFraction: Double), confidence: Double }` atomically.
  - API on the engine: `public func liveBeatEstimate(for deck: DeckID) -> LiveBeatEstimate?`.
- **PhaseLockController** (pure struct):
  - inputs: outgoing beat phase, incoming beat phase (fractional beats) and both BPMs;
  - output: an incoming rate multiplier;
  - PI control, clamp ±0.6%, deadband 3 ms, anti-windup, and a separate "slew to tempo" term so tempo changes are smooth.

Tests:
- Synthetic beats at 126 BPM fed to the tracker: BPM within ±0.5 and phase error < 15 ms within 12 s of audio.
- The reader with a producer running 0.2% fast for 60 s: fill stays within 960 ± 240 frames, no discards, output continuous (no sample jumps at chunk boundaries).
- PhaseLockController: starting 40 ms off, it converges to < 5 ms within 8 beats in simulation without overshooting more than 5 ms.

### WP5: Autopilot planner (LyraCore)

Files: `Sources/LyraCore/Autopilot/HarmonicRules.swift`, `TransitionScorer.swift`, `SetPlanner.swift`,
`MixPointFinder.swift`, `TransitionSelector.swift`, `RecipeFactory.swift`, `RecipeValidator.swift`;
`Tests/LyraDSPTests/AutopilotPlannerTests.swift`.

Core types (defined in WP5's files):
```swift
public struct PlannerTrack: Sendable, Equatable, Identifiable {
    public var id: String; public var title: String; public var artist: String
    public var durationSeconds: Double; public var analysis: TrackAnalysis?
}
public enum EnergyArc: String, Codable, Sendable { case steady, build, peakThenCool }
public enum TransitionStyle: String, Codable, Sendable { case classic, variety, smart }
```

Components:
- **HarmonicRules:**
  - Camelot compatibility in 0…1: same key 1.0; ±1 on the wheel 0.9; relative major/minor 0.85; +2 (energy boost) 0.6; −2 0.5; others ≤ 0.2.
  - Key-shift suggestions of ±1 semitone when a shift raises compatibility to ≥ 0.85.
- **TransitionScorer:** pair score from:
  - tempo distance (half- and double-time aware);
  - harmonic compatibility;
  - energy step against the target arc;
  - vocal clash risk;
  - artist repeat (heavy penalty).
  - Each component is exposed for debugging and UI.
- **SetPlanner.smartOrder(tracks:pins:arc:start:) -> [PlannerTrack]:**
  - greedy nearest-neighbor from the start (or pinned opener), then 2-opt improvement under a time cap of 50 ms for 200 tracks;
  - pins stay at their indices;
  - also `nextTrack(after:candidates:history:arc:)` for rolling (YouTube) mode.
- **MixPointFinder:**
  - Outgoing mix-out beat = the phrase start at or after `outroStartBeat − lengthBeats`, so the blend ends near the track's end. If there's no phrase map, use the last downbeat ≥ 32 beats before the end.
  - Incoming entry beat = the first phrase start (usually 0 or the intro start).
  - Low confidence → returns `.nonBeatmatched` with a time in seconds.
- **TransitionSelector:**
  - Chooses kind and length from the pair features per the table in the design discussion:
    - compatible key + close BPM → eqBlend, 32 or 16 beats;
    - clash → echoOut, filterSweep, or a short blend with mids cut;
    - energy up → loopRoll or riserBuild;
    - energy down → reverbWash or filterSweep;
    - BPM gap 8–12% → tempoRampBlend; > 12% or a genre jump → quickCut or spinback;
    - low confidence → echoOut or quickCut.
  - Variety mode keeps a memory of the last kinds (R9). Classic mode is always eqBlend.
- **RecipeFactory:** builds the hyper-realistic `TransitionRecipe` for each kind. The **eqBlend** template (32 beats) is the reference:
  - incoming starts at beat −8 (inaudible pre-roll), crossfader at incoming = 0;
  - beats 0–8: incoming fader 0 → 1 (easeInOut) with incoming low EQ 0 and high EQ 0.6;
  - beat 8: incoming high EQ → 1 by beat 12;
  - beats 12–16: outgoing mid EQ dips to 0.6;
  - **beat 16: bass swap** (step): outgoing low 1 → 0, incoming low 0 → 1;
  - beats 16–28: outgoing fader 1 → 0 (equalPower), outgoing high EQ eases to 0.5;
  - beat 32: end, with the outgoing reset after it's silent.
  - Every other kind gets a similarly detailed beat timeline. `summary` text is human-readable.
- **RecipeValidator:** checks R4 (bassline overlap), R8 (no instant gain steps except `.step` on bass-swap or cut beats while the other side is silent), lane ranges, and monotonic points. The app refuses invalid recipes.

Tests:
- Camelot table cases (8A↔9A, 8A↔8B, 8A↔3B low, …).
- Smart order on 12 synthetic tracks yields a mean pair score ≥ 20% better than random order, with pins respected.
- Every kind's recipe passes the validator.
- R1, R2, R4, R6, R7 and R9 checks.

## 4a. Phase A results (orchestrator review, merged to `main`)

| WP | Result | Notes from review |
|---|---|---|
| WP1 beat grid and phrases | ✅ all targets met | BPM within ±0.001 on synthetic material; first beat within ~1 ms; drift tracked within 1.9 ms; a 6-minute track analyzes in 0.09 s (release). Known limits: downbeat is a heuristic on steady four-on-the-floor tracks with no arrangement change; 4/4 only; validated on synthetic audio and Apple Loops, not yet on full real tracks. |
| WP2 key, energy, loudness | ✅ all targets met | BS.1770-4 within 0.2 LU. Key: 24/24 exact on synthetic material; relative major/minor confusion on ambiguous pop progressions (12/24). Energy score depends on absolute level, so recalibrate on real tracks in Phase B. Vocal presence is a heuristic. |
| WP3 transition scheduler | ✅ all targets met | Automation is frame-exact (pieces split at breakpoints and events); zero allocations in render, measured with malloc counters; cancel holds values with no jump. Publish ordering is correct (finals written before the release store). |
| WP4 drift reader and live tracking | ✅ except one target that was infeasible as specified | Reader holds 20 ms ± 5 ms with zero discards; tracker within ±0.05 BPM, phase ≤ 2.2 ms (synthetic). The PhaseLock "< 5 ms within 8 beats" target is physically impossible at the ±0.6% clamp (minimum 5.8 s). **Decision:** allow ±1.5% while the incoming deck is inaudible (pre-roll), ±0.6% once audible. |
| WP5 planner | ✅ all in-scope targets met | All 9 kinds validate across 1,944 builds; R1, R2, R4, R6, R7, R8 and R9 enforced; smart order runs in 8 ms for 200 tracks (release). |

Merged result: 163 tests pass, 0 warnings (debug and release, clean build).
Audio-thread profile with two YouTube decks streaming: ~1% of samples in Lyra code (renderMaster plus analyzers).

**Contract decisions from the review (applied in Phase B):**
1. **Half- and double-time matching.** Add `TempoPlan.incomingBeatRatio` (1, 2 or 0.5) so these pairs can be beat-matched instead of falling back to an echo-out (WP5 request).
2. **Lane baseline semantics.** The controller **normalizes both decks before arming**: outgoing at unity (fader 1, EQ 1, filter 0, FX wet 0), incoming muted with neutral EQ. The scheduler's baseline capture then equals what the planner assumes.
3. **Beat axis.** It's the audio clock at the outgoing deck's start tempo (constant `framesPerBeat`). For `tempoRampBlend`, lanes follow the clock, and the next transition models the changed outgoing rate.
4. **Spinback.** Local decks need `LocalDeckPlayer` rates down to 0.1 during automation (the clamp is currently 0.5). Tap (YouTube) outgoing decks never get `.spinback`; the selector substitutes echo-out or a brake FX.
5. **Crossfader curve.** The controller sets `.sharpCut` for the duration of a transition (recipes centre at 0.5 and expect both decks at full level), then restores the user's curve.
6. **UI state sync.** On `finished`/`cancelled`, the app must adopt `finalParams` before its next `updateDeckParams` call, or stale UI params will undo the transition's end state.

## 5. Phase B: integration (after the Phase A review gate)

- **AnalysisService** (LyraApp):
  - Runs `TrackAnalyzer` (composition of WP1 + WP2, written by the orchestrator) on a background queue when a local file loads or is queued.
  - Caches `TrackAnalysis` in `CueStore` (a new optional `analysis` field on `TrackMemory`, versioned).
  - For YouTube decks, fills grid, energy and loudness from live analysis during pre-roll.
- **Queue** (LyraApp): a set-list model (local URLs and YouTube video IDs), drag-reorder, Smart Order, pins, a "Queue playlist" import from YouTube Music pages (scrape `ytmusic-responsive-list-item-renderer` rows in the injected library script), and a per-deck "next up" slot.
- **AutopilotController** (LyraApp), a state machine:
  `idle → playing → preparing (T−45 s: load next on idle deck, cue-muted, analyze/lock) → armed (recipe compiled, start frame on phrase) → transitioning → swap → playing`.
  - Fallbacks per R10.
  - Track-end detection for both deck types.
  - Forwards YouTube rate requests over IPC.
  - Loudness auto-trim.
- **UI:** a queue panel in the library drawer, Autopilot controls in the mixer (on/off, style Classic / Variety / Smart, length, energy arc), the now-transitioning recipe summary, and key/BPM/energy badges on decks and queue rows.
- **Tests:** controller state-machine tests with fake decks; an end-to-end offline render of a 3-track local autopilot set, scored against R1–R10.

## 6. Phase C: polish (after Phase B)

- **WP7 key lock:** a time-stretch for local decks (Signalsmith Stretch, MIT, via a C++ target) and a better resampler. Then raise the local sync range from ±3% to ±8% (R7).
- **WP8 AI DJ** (bring your own Anthropic key): a set brief, per-track re-planning and chat, using the Messages API (raw HTTPS, no Swift SDK), the key in the Keychain, and Smart DJ as the fallback.

## 7. Review gate (orchestrator) for every work package

1. The branch builds with zero warnings, and all tests pass (old and new).
2. The API matches this plan exactly; there are no edits outside the owned files.
3. Real-time safety audit of render-path code: no allocation, locks, retain-heavy captures, logging or Foundation calls.
4. Tests exercise the stated targets, not easier ones. Assertions are meaningful.
5. Algorithm sanity: numerics, edge cases (empty, short, silent, mono, clipping) and performance.
6. Merge into `main` in dependency order: WP2 → WP1 → WP5 → WP3 → WP4. Then a full build and test, then commit.

## 8. Risks (honest)

- **Key detection** tops out around 70–80% on real electronic music. Mitigation: confidence plus user edits; never key-shift on low confidence.
- **YouTube phase lock** is limited by WebKit rate-control latency and stream jitter. ±20 ms is realistic, ±10 ms is not guaranteed. Mitigation: lock during pre-roll, and choose non-beatmatched kinds when lock confidence is low.
- **No key lock on local decks until WP7.** Tempo-matching a local track by 3% raises its pitch by 0.5 semitone. That's acceptable but audible, so the range is capped at ±3% until WP7.
- **YouTube ads** (non-Premium) can stall the incoming track. Mitigation: pre-roll verification plus an R10 fallback (loop the outgoing).
- **Synthetic tests can't prove musicality.** Phase B ends with listening sessions on real tracks, tuned with the user.
