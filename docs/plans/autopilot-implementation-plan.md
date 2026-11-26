# Autopilot DJ: implementation plan

Status: **Phase A and Phase B merged** (reviewed, verified in the live app with local and YouTube tracks). Phase C next. Owner: orchestrator (Claude Opus 5.5).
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

## 5. Phase B: integration (swarm round 2)

Scaffold (orchestrator, committed before the swarm):
- `Sources/LyraCore/Autopilot/AutopilotContracts.swift`: `QueueSource`, `QueueItem`, `AutopilotSettings`, `AutopilotPhase`, `AutopilotTransitionSnapshot`, `AutopilotLiveBeat`, and the protocols **`AutopilotDeckHost`** (decks + engine) and **`AutopilotAnalysisProviding`** (track knowledge). Frozen.
- Stub classes with frozen public APIs: `QueueModel` (B2), `AutopilotController` (B3), `AnalysisService` (B1).
- `StudioViewModel` already owns `queue`, `analysisService` and `autopilot`; `LibraryTab.queue` exists, with a placeholder view.
- `TempoPlan.incomingBeatRatio` is added (review decision 1).

Same common rules as Phase A (section 4). Additionally:
- Only **B4** may launch the app. Others build and test only.
- Each package owns exactly the files listed.

### B1: Analysis pipeline and persistence
Files:
- `Sources/LyraDSP/Analysis/TrackAnalyzer.swift` (new);
- `Sources/LyraDSP/Analysis/AnalysisService.swift`;
- `Sources/LyraCore/Models.swift` (only `TrackMemory`: add `analysis: TrackAnalysis?`, decoding older JSON without it);
- `Sources/LyraCore/CueStore.swift` (add `analysis(for:)` and `setAnalysis(trackID:title:artist:analysis:)`);
- `Sources/LyraDSP/LocalDeckPlayer.swift` (only the playback-rate clamp: allow 0.1…1.5 for automation, decision 4);
- `Tests/LyraDSPTests/AnalysisServiceTests.swift`.

**`TrackAnalyzer.analyze(interleaved:frameCount:sampleRate:) -> TrackAnalysis`** (`.offline`):
- one mono mixdown;
- runs BeatGrid, then Phrase + Energy(with grid) + Key + Loudness concurrently (`DispatchQueue.concurrentPerform`);
- stamps `TrackAnalysis.currentVersion`.

**`AnalysisService`:**
- **`analyze`** for local items:
  - decode the file off the main actor at its native rate with AVAudioFile, chunked, as `LocalDeckPlayer.load` does;
  - analyze, cache in memory and CueStore keyed by `trackID`;
  - dedupe in-flight requests per trackID;
  - at most 1 concurrent analysis at `.utility` QoS, so playback never stutters;
  - skip work when a current-version result exists.
- **`liveAnalysis`** for streaming decks: build a `.live` `BeatGrid` from `engine.liveBeatEstimate(for:)`:
  - place it on the track timeline using `trackPositionProvider` and the live frame clock;
  - confidence comes from the estimate;
  - merge it with cached key/energy/loudness when present;
  - store improved grids once confidence ≥ 0.75.
- **`cachedAnalysis`**: memory, then CueStore, version-checked.

Tests:
- analysis of a synthetic WAV written to a temp file (grid, key, loudness present);
- caching and dedupe (two concurrent calls → one decode);
- version invalidation;
- `TrackMemory` decoding of old JSON without `analysis`;
- the live grid placed correctly from a fake estimate.

### B2: Queue and playlist import
Files:
- `Sources/LyraCore/Autopilot/QueueModel.swift`;
- `Sources/LyraApp/Views/QueuePanelView.swift` (new);
- `Sources/LyraApp/Views/LibraryDrawerView.swift` (Queue tab, import, add-to-queue actions);
- `Tests/LyraDSPTests/QueueModelTests.swift`.

**`QueueModel`:**
- full implementation of the frozen API;
- JSON persistence at `storageURL` (atomic write, debounced ~0.5 s, tolerant decode);
- `played` tracking;
- `nextItem(after:)`;
- `smartOrder(using:arc:)`: build `PlannerTrack`s from `cachedAnalysis`/`analyze` (local), run `SetPlanner.smartOrder` over **upcoming** items only, keep pins at their indices and keep played items where they are.

**`QueuePanelView`:**
- a row per item: art, title, artist, duration, key (Camelot) and BPM badges when analysis is cached, played items dimmed, pin toggle;
- drag to reorder, delete, clear;
- a "Smart Order" button with an energy-arc menu;
- the item playing now highlighted (match `trackID` against `viewModel.deckA/B.track?.id`);
- hardware styling via `hardwarePanel`, `hardwarePill`, `hardware3DKeycap`, `ledLegend` and `HardwareSegmented`;
- no glass.

**`LibraryDrawerView`:**
- show `QueuePanelView` for `.queue`, and add a Queue dock tab;
- local files: an "Add to Queue" action (context menu and button);
- YouTube Music: an injected-script action `queueItems` that scrapes playlist and album pages (`ytmusic-responsive-list-item-renderer` rows: video ID from the `watch?v=` link, title, artist, duration), plus a "Queue Playlist" button in the crate toolbar that asks the active pane's script to send them;
- validate in Swift: same-origin check (the existing bridge guard), `StudioViewModel.isValidYouTubeVideoID`, cap 500 items;
- per-item "Add to Queue" in the existing YouTube item context menu.

Tests: add, move, remove, pin, clear; persistence round-trip with corrupt-file tolerance; `nextItem` skipping played items; Smart Order respecting pins and played items, with a fake analysis provider.

### B3: AutopilotController
Files:
- `Sources/LyraCore/Autopilot/AutopilotController.swift`;
- move `Sources/LyraDSP/Analysis/PhaseLockController.swift` to `Sources/LyraCore/Autopilot/PhaseLockController.swift` (`git mv`; it is pure; the Core controller needs it), updating imports in its existing tests;
- `Tests/LyraDSPTests/AutopilotControllerTests.swift`.

Time base is the **host's audio clock** (`engineFrame / sampleRate`); never `Date()`. That makes it deterministic in tests.

Its own 10 Hz `Timer` while enabled calls `tick()`; tests call `tick()` directly.

State machine, per tick:
1. **Outgoing.** The playing deck; if both are playing (mid-transition), the transition owner. If nothing is playing and the queue has items: load the first upcoming item on deck A (local items are analyzed first), play it, mark it played → `.playing`.
2. **Plan.** When the outgoing analysis is known and a next item exists: build `PlannerTrack`s (offline analysis for local items, `liveAnalysis` for streams) and call `TransitionSelector.plan` with `settings.style`, the energy arc, `preferredLengthBeats` and `TransitionConstraints(maxSyncRange: localSyncRange when both decks are local, else 0.08)`. Keep the variety memory across transitions. Re-plan when inputs change (a live grid improves, settings change).
3. **Preroll.** At `secondsToMix ≤ prerollSeconds`: `host.load(next, on: idle, startAt: plan.incomingStartSeconds, autoPlay: false)` → `.preparing`.
   - **Local incoming:** positioned exactly; the scheduler starts it at `incomingStartBeat`.
   - **Streaming incoming:** start it playing muted (prepareForTransition keeps it silent) so live beat tracking runs. Set its rate to `tempo.incomingRate`, then phase-lock with `PhaseLockController`: ±1.5% clamp while inaudible, ±0.6% once audible (review decision). Use `liveBeat` for both decks.
   - **Loudness:** `setTrim` the incoming deck to `targetLUFS − integratedLUFS` (clamped ±12 dB) when loudness is known.
4. **Arm.** About 2 beats before `incomingStartBeat`: call `prepareForTransition(outgoing:)` and compute:
   - `framesPerBeat = sampleRate · 60 / (gridBPM · outgoingRate)`;
   - `startFrame = engineFrame + (outgoingStartSeconds − currentTrackSeconds) / outgoingRate · sampleRate`;
   - then `startTransition` → `.armed`. For a non-beatmatched plan, arm at its seconds-based start.
5. **Transition.** `.transitioning`: forward `requestedOutgoing/IncomingRate` to tap decks via `setRate`.
   - **On finished:** `adoptTransitionFinalState()`, `restoreAfterTransition()`, stop and park the old outgoing deck, mark the new item played; the incoming deck becomes the outgoing one.
6. **Fallbacks (R10).**
   - **Load failure:** skip the item (log the reason in `.recovering`) and try the following one.
   - **Outgoing within 20 s of its end with nothing armed:** emergency `quickCut`/`echoOut` to whatever is loaded, else let it end → `.waitingForTracks`.
   - **Stalled streaming incoming** (its position not advancing for 3 s while it should play): cancel, keep the outgoing playing, retry or skip.
   - **The user pauses the outgoing deck:** autopilot pauses (stays enabled, `.recovering("paused by user")`) until playback resumes.
7. **`stop()`** cancels any running transition (values held), stops the timer → `.off`. **`skipToNext()`** plans with the nearest upcoming phrase (or now, for non-beatmatched) and a 16-beat length.

Tests (fake host simulating two decks on an advancing audio clock, plus a fake analysis provider):
- a local→local transition armed at the planned phrase start (startFrame within ±1 frame);
- queue advance and `markPlayed`;
- load-failure skip;
- end-of-queue → `.waitingForTracks`;
- streaming incoming path: rate set, phase-lock commands issued;
- `stop()` cancels;
- `skipToNext`;
- user pause;
- stalled stream fallback;
- settings change re-plans.

Stretch goal: an engine-backed end-to-end test (`DualDeckAudioEngine.renderOfflineForTesting` + temp WAVs) checking R1/R3/R8 on a 3-track local set.

### B4: App glue and controls
Files:
- `Sources/LyraApp/State/StudioViewModel.swift` (any change needed; prefer a new file `Sources/LyraApp/State/StudioViewModel+Autopilot.swift` for the conformance, relaxing `private` to internal where needed);
- `Sources/LyraApp/Views/MixerCenterView.swift`;
- `Sources/LyraApp/Views/DeckView.swift`;
- `Sources/LyraCore/StudioSettings.swift` (persist `AutopilotSettings`, decoding old files without it);
- `Sources/LyraApp/LyraStudioApp.swift` (Autopilot menu items, ⌘⇧A toggle).

**Host conformance:** `StudioViewModel: AutopilotDeckHost` implementing every method on the real engine and decks.
- `load` uses the existing `loadLocalFile` / `loadYouTubeTrack`; YouTube waits for the agent to report the video (≤ 8 s) before returning.
- `prepareForTransition` applies decisions 2 and 5; `restoreAfterTransition` restores the curve.
- `adoptTransitionFinalState` copies `engine.transitionStatus().finalParams` into deck and master state (and `liveDeckParams`) without pushing stale values.
- `liveBeat` maps `engine.liveBeatEstimate` from the live frame clock to `engineFrame` (they advance together; offset = `engineFrame − liveFrameCounter`) and to track seconds.
- `setRate` goes through the existing rate path (IPC for YouTube).
- `setTrim` goes through `updateDeckParams`.
- At `start()`: set `autopilot.host = self` and `analysisService.trackPositionProvider`.
- Kick off `analysisService.analyze` in the background when a local file loads.

**Controls:**
- In the mixer: an Autopilot row in the existing fixed-height performance area (the card size must not change):
  - an AUTO keycap with a green LED when enabled;
  - style Classic / Variety / Smart (`HardwareSegmented`);
  - 16/32-beat length;
  - an energy-arc menu;
  - a Skip ⏭ keycap;
  - a one-line readout of `planSummary`, or the phase (countdown to the mix, "Preparing …", "Mixing 12/32").
  - Keep the existing manual Auto-Mix working when autopilot is off.
- On decks: Camelot key and analysis-BPM badges (from cached analysis), and a "NEXT" LED badge on the idle deck when autopilot has prepared it.
- Settings persist through `StudioSettings`.

**Verify in the app:** run `LYRA_DEV_HOOKS=1 ./Scripts/bundle_app.sh release` with `LYRA_SNAPSHOT_DIR`, `LYRA_AUTOLOAD_A/B` and the two demo tracks. Confirm the controls render at 1320×840 and 1720×1100, with no overlap and the card size constant. Always stop the app with `kill -TERM`.

### Merge order and gate
B1 → B2 → B3 → B4. Then the orchestrator wires anything left, runs the full build and tests, and runs an **in-app autopilot session** on local demo tracks (snapshots plus log of phases, start frames and recipe summaries) before reporting.


### 5a. Phase B results (orchestrator review, merged to `main`)

| Pkg | Result | Notes from review |
|---|---|---|
| B1 analysis | ✅ | Background analysis runs one at a time and is cached per track with a version. Live grids are placed on the track timeline (rate-aware). Live grids carry no downbeat (`downbeatPhase` is a placeholder). |
| B2 queue | ✅ | Queue model plus panel, Smart Order with pins, "Add to Queue", and **Queue Playlist** scraping for YouTube Music. The scraper is untested against the live site. |
| B3 controller | ✅ (+1 bug fixed by the orchestrator) | Engine-backed end-to-end test: beat alignment 0.46 ms (R3), no clicks (R8), never silent (R10). **Bug found in the live app:** `skipToNext` didn't pull non-beatmatched plans forward (the retime only ever moved plans later). Fixed: non-beatmatched plans snap to the next outgoing phrase, and gridless skips start at the earliest moment. Regression test added. |
| B4 app glue + controls | ✅ | Host conformance; AUTO/style/length/arc/skip controls and readout inside the fixed mixer height; key/BPM and NEXT badges; settings persisted; ⌘⇧A. |

Orchestrator wiring: `AnalysisService.trackRateProvider`, `queue.flush()` and `autopilot.stop()` at shutdown, and the dev hooks `LYRA_QUEUE`, `LYRA_AUTOPILOT_START`, `LYRA_AUTOPILOT_SKIP_EVERY`, `LYRA_AUTOPILOT_LOG`.

**Live verification** (optimized build, three local demo tracks, a skip every 25 s):
- load and plan;
- skip, then the incoming track loads and the transition arms on the next phrase;
- the 16-beat echo-out runs (incoming enters on beat 8);
- deck swap; the next mix is planned (3A → 8A); a second full transition follows.

Result: 238 tests pass; 0 warnings (debug and release).

**Open follow-ups (Phase C or polish):**
- ~~YouTube path not yet run live~~: done, see 5b.
- **Half/double-time:** the planner never emits `incomingBeatRatio ≠ 1`.
- **Spinback on stream decks:** add `TransitionConstraints.outgoingIsStreaming`, so the planner itself avoids spinback there (today the controller substitutes).
- **UI faders don't animate during a transition:** expose the engine's live automated values.
- **The deck's large BPM readout** uses the older overview estimate. Show the analysis BPM when it's available.
- **Energy and key calibration** on real tracks; listening sessions with the user.

### 5b. Live YouTube session (orchestrator, 2026-11-26)

**Setup:** optimized build with dev hooks; YouTube Music tracks from the user's history (Ping Pong Hardwell Remix ≈130 BPM, Better Off Alone ≈135, Self Control ≈107); `LYRA_QUEUE` now accepts `yt=<videoID>|Title`; the log line carries per-deck position, duration, rate, live BPM and confidence, plus `Δphase` (the beat offset between two audible decks).

**Bugs the live runs found, all fixed with regression tests:**
1. **Paused YouTube loads never reported a duration**, so every pre-roll load timed out and the track was skipped. YouTube Music leaves the `<video>` without media while cued. The agent now falls back to `movie_player.getDuration()`, and autopilot waits up to 15 s for a cold agent.
2. **Skips kept slipping a phrase**, by 75 s over four slips. A stream's live analysis wobbles (tenths of a BPM, confidence, phase) on every tick, which re-planned the skip each time. Inside the skip lead, each re-plan jumped to the next phrase. Now, inside 15 s of the mix, the plan is kept when only the analysis numbers changed.
3. **YouTube reset the deck rate to 1.0** on play, buffering and state syncs. The agent now remembers the requested rate and re-applies it (a `ratechange` hook plus a poll check).
4. **Rapid rate changes made the YouTube stream stutter** (5 s of track in 14 s). Rate commands to stream decks are throttled to at most every 0.5 s, and only for changes ≥ 0.1 %.
5. **Output stalled when the monitor woke.** The engine never restarted after a device reset, and output went silent. The engine now restarts on `AVAudioEngineConfigurationChange`, and a 1 s watchdog restarts it if the render clock stops. The autopilot cancels and re-plans anything armed on the paused clock. Verified live with `LYRA_SIMULATE_OUTPUT_STALL` (recovered in about 2 s).
6. **Live analyses stored without a duration** broke the planner's entry rule; the controller now fills in the deck's duration.

**What worked as designed:**
- the live tracker locked onto running tracks (130/135/107 BPM at 0.8–1.0 confidence);
- quick cuts were chosen for large tempo gaps (107 → 135) and echo outs for small ones;
- deck swaps happened on time;
- load failures fell back to skipping the track.

**Decision 7 (beat-matched blends into streams are off by default).** In four EQ-blend runs between YouTube decks, the incoming deck was −0.5…+0.5 beat out of phase when it became audible. Two causes:
- WebKit's start latency is unpredictable.
- The incoming live tracker can't lock during a beatless intro (it read 120–179 BPM on a 130 BPM deck at 0.2–0.7 confidence). Once real beats arrived, the lock pulled −0.40 → 0.00 within a second (run 7), but too late for the start of the blend.

A flammed blend sounds worse than a clean echo out, so `AutopilotController.beatMatchStreamingIncoming = false`. The planner sees a streaming incoming track's grid at zero confidence: its tempo, key and energy still choose among echo out, filter wash and cut on the one, and the stream plays at its own tempo.
- **Still beat-matched:** local incoming tracks, and streaming *outgoing* decks, whose tracker has been locked for minutes.
- **Kept behind the flag:** the opt-in path. It enters the stream at a phrase ≥ 12 s in, for a muted run-up; the muted phase trim is widened to ±3 %; and it uses live phase only after a ±3 % tempo-agreement check.
- **To turn it on by default:** a one-shot seek correction, measured over several seconds of confident beats before audibility, or a gate at the audible entry beat that switches to a filter wash when the lock isn't settled.

Result: 242 tests pass; 0 warnings.

**Apple Music research** (see `docs/research/apple-music-integration.md`):
- **Shippable now:** importing Music.app playlists through `iTunesLibrary` and playing the user's DRM-free local files on the local decks.
- **Not available:** streaming Apple Music into decks needs Apple's closed DJ-partner programme.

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
