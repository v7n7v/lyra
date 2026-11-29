# LyraDSPCore: what moves from LyraDSP into Core

Status: proposal, 2026-11-29, from the Windows session. It covers the split of the portable audio code into `Core/` (owner decision, plan §4 "Repository layout"). It is based on `origin/main` at 6abfd6e (which contains the console overhaul, merge a643f41) and the Windows P1 prototype (local branch `windows/p1-audio`). That prototype compiles `Sources/LyraDSP` on Windows: 0 underruns at a 10 ms WASAPI period. With the overhaul merged in and the §5 changes applied on a scratch branch, `swift build` is clean and the Mac's LyraDSPTests pass on Windows (1228 tests, 0 failures, 1 skipped; LyraCoreTests 651, 0 failures, 1 skipped).

**What the overhaul changed in this doc:** §5 is now filled in from a real build and test run. The §2 line counts are refreshed for the four changed files, and the five new LyraDSP files have rows. Two statements in §1/§3 were wrong after the overhaul and are corrected there (the engine owns two `LiveWaveformCapture`s; the new tests need `AIDJSessionTests`/`AIDJFakes`, so those cannot all move to LyraCoreTests blindly).

## 1. The shape

```
Core/
├── Sources/LyraCore/          (unchanged)
├── Sources/LyraDSPCore/       the portable audio code; depends on LyraCore
│   └── Platform/              stand-ins that compile only where the Apple module is missing:
│                              VDSPCompat (#if !canImport(Accelerate)), CoreAudioCompat (#if !canImport(CoreAudio))
├── Tests/LyraCoreTests/
└── Tests/LyraDSPCoreTests/    the DSP tests that need no Mac host
    └── Platform/              Windows-only test stand-ins (AVFoundation WAV subset, POSIX names); compile only on Windows
```

**One engine.** `DualDeckAudioEngine` moves into Core and keeps its name and public API, so LyraApp and the tests keep compiling. The only Mac-specific parts it has today are the output (AVAudioEngine and AVAudioSourceNode), device routing (AudioUnitSetProperty) and the config-change notification. Those go behind a small protocol that each app implements:

```swift
public protocol AudioOutputHost: AnyObject {
    /// Installs the real-time render callback: fill `frames` frames into the two planar buffers.
    func install(render: @escaping (_ frames: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) -> Void)
    var isRunning: Bool { get }
    func start() throws
    func stop()
    func setDevice(_ id: UInt32?) throws          // AudioDeviceID on the Mac
    var onInterrupted: (@Sendable () -> Void)? { get set }   // config change / device lost / default changed
}
```

- **Mac:** `AVAudioEngineOutputHost` in the Mac package wraps today's AVAudioEngine/AVAudioSourceNode code, unchanged. It turns the AudioBufferList into the two pointers.
- **Windows:** `WASAPIOutputHost` in `Windows/`, already working in the prototype as `WindowsOutputEngine`.
- `DualDeckAudioEngine.init(master: AudioOutputHost, cue: AudioOutputHost)`. The Mac package adds a convenience `init()` that passes two AVAudioEngine hosts, so `StudioViewModel`'s `DualDeckAudioEngine()` doesn't change.

**Signature change.** `renderMaster(frameCount:output:)` and `renderCue` take `left`/`right` pointers instead of an AudioBufferList. The body is unchanged. `renderOfflineForTesting` calls it with the two arrays directly. Everything else in the file stays: `fillDeck`, `softLimit`, transitions, telemetry, the recorder and cast taps, the live analysis, and (new with the overhaul) the two `LiveWaveformCapture` instances that `fillDeck` feeds from each tap deck, with `drainLiveWaveform(for:limit:)` and `resetLiveWaveform(for:)`. `LiveWaveformCapture` therefore has to be in Core with the engine.

**Process taps** stay per platform. The engine exposes each deck's tap ring, `public func tapRing(for: DeckID) -> SPSCRingBuffer`. The Mac package's `ProcessTapCapture` (CoreAudio) and the Windows loopback capture (P2) write into it.
- `attachProcessTap`, `detachProcessTap`, `tappedObjectIDs`, `tappedPIDs` and `isTapActive` move into a Mac-package extension that owns the two `ProcessTapCapture`s.
- On Windows the same names come from a Windows-package extension.
- Inside the engine, `fillDeck` only reads the ring and needs no `ProcessTapCapture`. The `DeckChain` field moves out.

**File decoding** is injected the same way:
```swift
public protocol AudioFileDecoding: Sendable {
    /// Whole file as interleaved stereo Float32 at `sampleRate`; throws LocalDeckPlayer.LoadError.tooLong over the limit.
    func decodeInterleavedStereo(url: URL, sampleRate: Double, maxDuration: TimeInterval) throws -> (samples: UnsafeMutableBufferPointer<Float>, frames: Int)
    func readTags(url: URL) -> (title: String?, artist: String?)
    /// Native-rate stereo for offline analysis (AnalysisService).
    func decodeNativeStereo(url: URL) throws -> (interleaved: [Float], sampleRate: Double)
}
```
- **Mac:** the implementation is today's `decodePCM`, `loadCommonTags`/`readMetadataSync` and AnalysisService's AVAudioFile loop, moved verbatim into the Mac package.
- **Windows:** the implementation is the Media Foundation C layer.
- The engine and `AnalysisService` take a decoder. Each app supplies a default, so call sites don't change.

**The recorder's file writer** is also injected: `MixRecorder(sampleRate:, fileWriter: RecordingFileWriter)`.
- **Mac:** AVAudioFile, exactly today's settings.
- **Windows:** the prototype's WAV writer, which also handles RF64 above 4 GB.

The ring, the writer queue, failure handling and `ChunkWriter`-style test seams stay in Core.

## 2. File by file (today's `Sources/LyraDSP`)

Guard means `#if canImport(Accelerate)` around `import Accelerate`. In Core, the code otherwise compiles unchanged on both systems.

| File | Lines | Move | Guards / changes | Notes |
|---|---|---|---|---|
| `IsolatorEQ.swift` | 152 | whole | none | pure Double biquads. The overhaul added `LR4Section` and `IsolatorCrossover` here; the waveform analysis reads its crossover coefficients from them, so this file must be in Core with `WaveformColumnEngine` |
| `DJFilter.swift` | 106 | whole | none | |
| `DeckFXUnit.swift` | 914 | whole | none | uses `DeckFXMode` from LyraCore |
| `SPSCRingBuffer.swift` | 128 | whole | none | `Synchronization.Atomic` works on Windows |
| `TimeStretch.swift` | 277 | whole | Accelerate guard | 5 vDSP calls, served by VDSPCompat on Windows |
| `LiveAnalyzer.swift` | 201 | whole | Accelerate guard | real FFT (`vDSP_fft_zrip`) via VDSPCompat |
| `MixerParameters.swift` | 188 | split | drop `import CoreAudio` | `DeckChannelParams`, `MasterMixerParams`, `CrossfaderMath`, `EngineTelemetrySnapshot` and `LocalTrackOverview` move. `AudioDeviceInfo` (uses `AudioDeviceID`) stays in the Mac package; Windows has its own. |
| `LocalDeckPlayer.swift` | 883 | split | none after the split | Moves: `LocalDecodedBuffer`, `PreparedLocalTrack`, render, hazard pointers and retire list, varispeed, key-lock handover, `install`, `seek`, `makePrepared` overview, `estimateTempo`, `LoadError`, `TagGate`. Stays (Mac decoder): `decodePCM` (AVAudioFile + AVAudioConverter), `loadCommonTags` (AVURLAsset), `readMetadataSync` (AudioToolbox). `load(url:)` and `decode(url:targetSampleRate:)` call the injected `AudioFileDecoding`. |
| `DualDeckAudioEngine.swift` | 1009 | split | drop AVFoundation, CoreAudio, AudioToolbox imports | See §1. Moves: everything except the AVAudioEngine/AVAudioSourceNode members, `applyOutputDevice`, `installInterruptionRecovery`'s notification observer (the watchdog timer stays in Core), the `stereoFormat`/`silence` AudioBufferList helpers, and the `ProcessTapCapture`-owning tap API. |
| `MixRecorder.swift` | 279 | split | drop `import AVFoundation` | Core: ring, writer queue, timer, failure, `framesWritten`. Mac: the AVAudioFile writer (lines 128-148, 240-245 today). |
| `AudioDeviceManager.swift` | 267 | stays (Mac) | | Core Audio HAL |
| `ProcessTapCapture.swift` | 286 | stays (Mac) | | CATapDescription, aggregate device |
| `GoogleCastManager.swift` | 1248 | stays (Mac) | | Network, Security, Combine, Darwin. `CastV2Codec` is pure and could move later (P4). |
| `Analysis/AnalysisService.swift` | 335 | whole, minus its decode loop | drop `import AVFoundation` | `decodeAndAnalyze(url:)` calls `decodeNativeStereo`; the AVAudioFile loop (lines ~296-316 today) moves into the Mac decoder. The overhaul added `analyzeAgain(_:)` (a `force` flag on `analyzeRaw`): pure logic, moves with the file |
| `Analysis/BeatGridAnalyzer.swift` | 739 | whole | Accelerate guard | |
| `Analysis/DriftCompensatedReader.swift` | 338 | whole | none | |
| `Analysis/EnergyAnalyzer.swift` | 287 | whole | Accelerate guard | vForce `vvlog1pf`/`vvsqrtf` are in VDSPCompat |
| `Analysis/KeyDetector.swift` | 363 | whole | Accelerate guard | |
| `Analysis/LiveBeatTracker.swift` | 631 | whole | Accelerate guard | |
| `Analysis/LiveKeyEnergyAnalyzer.swift` | 271 | whole | Accelerate guard | |
| `Analysis/LiveLoudnessMeter.swift` | 260 | whole | none | |
| `Analysis/LoudnessMeter.swift` | 268 | whole | none | |
| `Analysis/PhraseDetector.swift` | 248 | whole | Accelerate guard | |
| `Analysis/TrackAnalyzer.swift` | 95 | whole | Accelerate guard | |
| `Transitions/TransitionScheduler.swift` | 980 | whole | none | needs the Core half of `LocalDeckPlayer` |
| `Waveform/WaveformColumnEngine.swift` | 200 | whole | Accelerate guard | new. LR4 band split and column measuring in Double; needs 7 new VDSPCompat items (§5) |
| `Waveform/WaveformAnalyzer.swift` | 261 | whole | AVFoundation guard, Accelerate guard | new. Full-resolution file analysis; reads the file with `AVAudioFile` in parallel segments (see §5, decision 1) |
| `Waveform/LiveWaveformCapture.swift` | 269 | whole | Accelerate guard | new. Render-thread tap capture with a lock-free ring (`Synchronization.Atomic`); no `os_unfair_lock`/`OSAtomic` |
| `Crate/LibraryImportAnalyzer.swift` | 308 | whole | absolute-path helper (§5) | new. Import analysis queue (`@MainActor`); only `AnalysisService`, `WaveformAnalyzing` and `WaveformCaching` |
| `Crate/LocalTrackTagReader.swift` | 46 | split | real replacement | new. The AVURLAsset body stays Mac; Core gets the `AudioFileDecoding.readTags` seam extended with genre and length (§5) |

**New in Core** (from the prototype, `Sources/LyraDSP/Windows/` on `windows/p1-audio`):
- `Platform/VDSPCompat.swift` (`#if !canImport(Accelerate)`): the vDSP and vForce subset above, including an in-place real FFT that matches `vDSP_fft_zrip` packing and scaling. It has numeric tests against a naive DFT.
- `Platform/CoreAudioCompat.swift` (`#if !canImport(CoreAudio)`): only needed if anything in Core still names `AudioDeviceID`/`AudioObjectID`. After the split above it should be unnecessary; `UInt32` is enough.

Both compile to nothing on the Mac, the same pattern as `CombineCompat` in P0.

## 3. Tests: what moves to `Core/Tests/LyraDSPCoreTests`

Today's `Tests/LyraDSPTests`, file by file. "Runs on Windows" means it ran there in the prototype.

| File | Move | Runs on Windows | Notes |
|---|---|---|---|
| `BeatGridAnalyzerTests` | Core | yes | |
| `CrossfadeAndMixNowTests` | Core | yes | |
| `KeyEnergyLoudnessTests` | Core | yes | guard `import Accelerate`; uses the `vDSP.ramp`/`vDSP.multiply`/`vForce.sin` overlay (in VDSPCompat) |
| `KeyLockTests` | Core | yes | guard `import Accelerate`, `import AVFoundation` (WAV fixture writer) |
| `LiveAnalysisTests` | Core | yes | uses `DualDeckAudioEngine` offline: needs the engine in Core (with a no-op output host for tests) |
| `LiveBeatTrackingTests` | Core | yes | same |
| `LiveLoudnessTests` | Core | yes | |
| `SilenceTrimTests` | Core | yes | |
| `SongRangeAndTempoModeTests` | Core | yes | |
| `TempoFixTests` | Core | yes | |
| `TransitionSchedulerTests` | Core | yes | guard `AVFoundation`, `Darwin` |
| `AnalysisServiceTests` | Core | yes | guard `AVFoundation` (fixture writer); decoding goes through the injected decoder |
| `AutopilotControllerTests` | Core | yes | guard `AVFoundation` |
| `LocalLoadingAuditTests` | split | yes | Its `AVAudioConverter` reference-decode test is a Mac decoder test (on Windows it can only compare MF with MF): keep that one in the Mac package and move the engine-side tests to Core. |
| `LyraDSPTests` | Core, except 2 | yes | `testCastV2CodecRoundtrip` and `testCastStreamingWAVHeader` stay with the Cast code (Mac) |
| `DSPHygieneAuditTests` | Core, except 2 | yes (6 of 8) | the 2 media-tracker tests need JavaScriptCore + LyraAgent: Mac package |
| `IPCHardeningTests` | LyraCoreTests (Mac-only `#if canImport(Darwin)`) | covered by Windows IPC tests | it tests LyraCore's `UnixSocketIPC` |
| `StreamAdaptersTests` | stays (Mac) | no | JavaScriptCore + LyraAgent |
| `AIDJFakes`, `AIDJGenreHarnessTests`, `AIDJLiveStripTests`, `AIDJSessionTests`, `CrateCSSTests` | LyraCoreTests | `AIDJFakes` and `AIDJSessionTests` yes (after the overhaul) | already the pending Mac-side move. The overhaul's new AIDJ tests use `SessionRig`, `FakeRanker` and `FakeAdvisor` from `AIDJSessionTests` and the fakes in `AIDJFakes`, so the Windows manifest now builds both in LyraDSPTests (3 more `@MainActor` classes, 0 sync throwing tests); the Mac-side move to LyraCoreTests must take them together with the 7 new AIDJ test files. `AIDJGenreHarnessTests`, `AIDJLiveStripTests` and `CrateCSSTests` are still excluded on Windows |
| the overhaul's 39 new test files | see §5 | yes (762 test functions) | all of them are LyraCore logic or LyraDSP waveform analysis; classified in §5 |

**On Windows the test target also needs:**
- **AVFoundation subset:** a Windows-only stand-in for the WAV fixture writer the tests use (`AVAudioFormat`, `AVAudioPCMBuffer`, `AVAudioFile` read/write).
- **POSIX names:** `usleep`, `sched_yield`, `pthread_self` and `malloc_zone_statistics`, used by the allocation and RT-hygiene tests; with the overhaul also `pthread_main_np`, `autoreleasepool` and a resident-memory helper for the Mach `task_info` call.
- **XCTest workaround:** a `test0WindowsDiscoveryAnchor` per `@MainActor` class, plus `async` copies of 18 sync throwing `@MainActor` tests (before the overhaul; 36 more with it, §5). These are the same swift-corelibs-xctest workarounds as P0.

All of it goes in Windows-only files.

## 4. Order of work

1. **Mac session:** after the overhaul lands, create `Core/` with LyraCore and LyraCoreTests, as planned.
2. **Same PR or the next:** move the "whole" files above into `Core/Sources/LyraDSPCore`, and add the protocols in §1. Split `DualDeckAudioEngine`, `LocalDeckPlayer`, `MixRecorder`, `AnalysisService` and `MixerParameters` along the lines above. The Mac package keeps the AVAudioEngine host, the decoder, the AVAudioFile writer, device and tap code, and Cast. Mac build and tests are verified on the Mac.
3. **Windows session:** Core PR with VDSPCompat (and the P0 shims) under Core's `Platform/`, plus the Windows-only test stand-ins. It runs LyraCoreTests and LyraDSPCoreTests on Windows.
4. **Windows session:** `Windows/Package.swift`, with:
   - the C layer (WASAPI, Media Foundation);
   - `WASAPIOutputHost`;
   - the MF `AudioFileDecoding`;
   - the WAV `RecordingFileWriter`;
   - device listing;
   - the mix-check program.

## 5. The console overhaul's new code, measured on Windows

Method: scratch branch = `windows/p1-audio` + `git merge origin/main` (6abfd6e). The merge itself is conflict-free. The build then failed in a few places; every fix below was made on that scratch branch (never pushed) until `swift build --build-system native` was clean and the tests passed. So the guards listed here are proven, not guessed. The overhaul touched 70 files in `Sources/LyraCore` (52 new, 18 changed), 9 in `Sources/LyraDSP` (5 new) and added 39 test files (762 test functions).

### 5.1 LyraDSP: the table (same format as §2)

The rows are in §2 (`IsolatorEQ`, `DualDeckAudioEngine`, `LocalDeckPlayer`, `AnalysisService` refreshed; five new rows). Summary of the 9 files:

| Category | Count | Files |
|---|---|---|
| (a) moves whole, nothing needed | 1 | `IsolatorEQ` |
| (b) moves whole with import guards or shims | 4 | `WaveformColumnEngine` (Accelerate), `WaveformAnalyzer` (AVFoundation, Accelerate), `LiveWaveformCapture` (Accelerate), `LibraryImportAnalyzer` (absolute-path helper) |
| splits | 4 | `DualDeckAudioEngine`, `LocalDeckPlayer`, `AnalysisService` (decode loop, as §2), `LocalTrackTagReader` (c: real Windows replacement) |
| (d) stays Mac | 0 | |

Decisions and facts behind it:
1. **`WaveformAnalyzer` decodes with `AVAudioFile` directly** (parallel segments, each opening the file). On Windows that runs on the stand-in in `Sources/LyraDSP/Windows/AVFoundationCompat.swift`, and it passes all its tests there (including the benchmark). §3 had that stand-in as test-only; it is now needed by Core code. Two options: (i) move `AVFoundationCompat` into `LyraDSPCore/Platform/` (`#if !canImport(AVFoundation)`, no change to the analyzer; recommended: smaller, already tested); or (ii) add a chunked reader to `AudioFileDecoding` and have the analyzer use it. (i) keeps the Mac code verbatim.
2. **`LocalTrackTagReader`** (`AVURLAsset` metadata: title, artist, genre, length) has no Windows equivalent today. The scratch branch has a Windows body: title and artist from `lyra_read_tags`, length from `AVAudioFile`, genre `nil`. A real replacement needs one new C entry point (`PKEY_Music_Genre` through `IPropertyStore`, next to `lyra_read_tags`) or extending `AudioFileDecoding.readTags` to return `LocalTrackTags`. No test is affected (the analyzer tests inject the tag reader), but Windows crates would show no genres from tags until this is done.
3. **New vDSP/vForce items the overhaul uses that VDSPCompat lacked** (all from `WaveformColumnEngine`, all Double): `vDSP_biquad_SetupD`, `vDSP_biquad_CreateSetupD`, `vDSP_biquad_DestroySetupD`, `vDSP_biquadD`, `vDSP_vspdp`, `vDSP_svesqD`, `vDSP_maxmgvD`. They are added in the scratch branch (direct-form-I cascade with Apple's `2M+2` delay layout) and the waveform tests pass with them. Move them into Core's `VDSPCompat`. The Double biquad should get a numeric test against a plain reference filter; the existing waveform tests only prove it indirectly.
4. **Lock primitives: nothing to replace.** `LiveWaveformCapture`, the new LyraCore code and the rest use only `NSLock`, `Synchronization.Atomic` and `Mutex`, all of which work on Windows. There is no `os_unfair_lock` or `OSAtomic` anywhere in `Sources/LyraCore` or `Sources/LyraDSP`.
5. **`LiveWaveformCapture`** is on the render thread: lock-free ring (`Atomic`), `NSLock` only on the main-actor side (`columnsLock`, `timerLock`). It needs no change besides the Accelerate guard.
6. **Waveform cache directory: already portable, keep the shape.** `WaveformDiskCache(directory:)` and `LearnedWaveformStore(directory:)` take their folder from the caller; the defaults go through `LyraPaths.applicationSupport` (Foundation's `.applicationSupportDirectory`), not a hard-coded `~/Library`. The cache is in Application Support (not Caches) by the overhaul's contract. For the split: keep `LyraPaths.applicationSupport` in LyraCore as the one provider, and have each app pass the directory explicitly (`StudioViewModel+WaveformData` does for the Mac). The `~/Library` strings that remain in LyraCore are comments, except that on Windows `LyraPaths` should resolve to `%LOCALAPPDATA%\Lyra`; I did not verify what Foundation's `.applicationSupportDirectory` returns on Windows, so check that when Windows wires the cache.

### 5.2 LyraCore: files that needed a guard or shim

63 of the 70 files compile and behave unchanged. The other 7:

| File | Kind | What |
|---|---|---|
| `Crate/CrateStore.swift` | (b) | `import Combine` unguarded; `#if canImport(Combine)` (CombineCompat covers what it uses). Also the absolute-path check below |
| `Overhaul/WaveformContracts.swift` | (b)/(c) | `import CoreGraphics` guarded. `WaveformTileRendering.render(_:data:) -> CGImage?` is Mac-only. The scratch branch keeps it under `#if canImport(CoreGraphics)` and adds `bitmap(for:data:) -> WaveformBitmap` to the protocol, which Windows hands to Direct2D (premultiplied RGBA bytes). This is an additive change to a frozen contract: the Mac session needs to agree |
| `Waveform/Render/WaveformTileRasterizer.swift` | (b)/(c) | `CGImage` wrap (`WaveformBitmap.cgImage`, `render`, `overviewImage`) under `#if canImport(CoreGraphics)`; added `overviewBitmap(...)` returning `WaveformBitmap?`. Everything else is plain byte math |
| `Crate/Shell/CrateSourceModel.swift` (2 places), `Crate/Table/SongTableRules.swift`, `Crate/TrackRecordBuilder.swift`, `Overhaul/CrateContracts.swift`, `Crate/CrateStore.swift` | (c) | "is this an absolute path" was `path.hasPrefix("/")`, which rejects every Windows path (`C:\...`). New `Platform/PathCompat.swift`: `lyraIsAbsolutePath(_:)` (Windows: drive path, UNC, or `/C:/` URL form; elsewhere `hasPrefix("/")`). Same pattern in `LyraDSP/Crate/LibraryImportAnalyzer.swift` |

Mac-only API in LyraCore after the overhaul: only CoreGraphics (`CGImage`, `CGColorSpace`, `CGDataProvider`), nothing else. No new Darwin, AppKit, Security or CryptoKit use. The overhaul's new `Tutorial*` and `Crate*` files need nothing.

**New LyraCore code the Windows UI will call:** `WaveformTileRasterizer.bitmap(for:)`, `CrateListJob`, `TrackIndex`, `HeaderModel`, `MixWindow` and the stage maths are pure and ran green on Windows. The Windows UI can use the Mac session's view models' logic unchanged.

### 5.3 Tests

Windows result on the scratch branch (filters split because one big regex makes SwiftPM fail with "file name is invalid"; LyraDSPTests needed five slices, not two): LyraCoreTests `[A-L]` 312 and `[M-Z]` 339 (1 skipped), LyraDSPTests `A` 322, `[B-C]` 182 (1 skipped), `[D-L]` 259, `[M-R]` 67, `[S-Z]` 398. Total 1228 + 651 tests, 0 failures.

What needed changing for the new tests to build and pass:
- **Import guards (5 files):** `LibraryImportAnalyzerTests`, `WaveformAnalysisBenchmarkTests`, `WaveformAnalyzerTests` (AVFoundation, Accelerate), `WaveformRenderTestSupport` (CoreGraphics, ImageIO, UniformTypeIdentifiers: the PNG dump is Mac-only), `WaveformTileRasterizerTests` (CoreGraphics; two `CGImage` tests are Mac-only, plus the dump test now uses `overviewBitmap`).
- **`CGImage` in tests:** `WaveformTileBenchmarkTests` now calls `bitmap(for:)` / `overviewBitmap` (also valid on the Mac); `CrateFitAndMiniWaveformTests` guards one `cgImage` assertion.
- **Mac-only calls:** `pthread_main_np` (CrateListJobTests), `mach_task_basic_info`/`task_info` (WaveformAnalysisBenchmarkTests), `autoreleasepool` (AIDJSessionTests). Windows stand-ins in `Tests/LyraDSPTests/WindowsTestCompat.swift` (`pthread_main_np`, `autoreleasepool`, a `GetProcessMemoryInfo` working-set helper).
- **Windows manifest:** `AIDJFakes.swift` and `AIDJSessionTests.swift` come out of the LyraDSPTests excludes, because the new AIDJ tests use `SessionRig`, `FakeRanker`, `FakeAdvisor` and the fakes.
- **`@MainActor` XCTest workaround:** 9 new `@MainActor` classes need `test0WindowsDiscoveryAnchor` (`AIDJContinuationTests`, `AIDJGenreInferenceTests`, `AIDJSessionEndPolicyTests`, `AIDJSourceModeTests`, `CrateStoreTests`, `LibraryImportAnalyzerTests`, `TutorialOverhaulLessonsTests`, `StreamLearningRulesTests`, `WaveformStreamLearningTests`), and the 3 `@MainActor` classes in `AIDJSessionTests` that are now built on Windows get one too (12 anchors). 36 sync throwing `@MainActor` tests in 5 classes need the `async` form (`CrateStoreTests` 9, `LibraryImportAnalyzerTests` 1, `TutorialOverhaulLessonsTests` 2, `StreamLearningRulesTests` 13, `WaveformStreamLearningTests` 11). On the scratch branch I changed them in place (`throws` to `async throws`) instead of the P0 style of `#if os(Windows)` copies; both work, and in-place is a one-word diff per test and also valid on the Mac. `CrateStoreTests.setUp/tearDown` also had to become `async throws` (a nonisolated override touching a main-actor property does not compile on Windows; `AIDJDecisionLogTests` already does this).
- **New tests that failed before the fixes, and why:** `LibraryImportAnalyzerTests` (61 failures, two of them 20 s waits) and `CrateFitAndMiniWaveformTests.testTheMiniWaveformResolvesForAnAnalysedLocalHistoryEntry` (1). All one cause: the `hasPrefix("/")` absolute-path check rejected Windows paths, so nothing was queued and no record was built. Fixed by `lyraIsAbsolutePath`; 0 failures after. No new test fails on Windows for any other reason.

Where the new tests go in the split: 34 of the 39 new files import only LyraCore, so they belong in `Core/Tests/LyraCoreTests`. The 5 that import LyraDSP go to `LyraDSPCoreTests`: `LibraryImportAnalyzerTests`, `LiveWaveformCaptureTests`, `WaveformAnalysisBenchmarkTests`, `WaveformAnalyzerTests`, `WaveformStreamLearningTests`. `WaveformRenderTestSupport` is shared by both groups, so it goes where the tests that use it go (put it in LyraCoreTests and import it with `@testable`, or duplicate it); its PNG dump stays Mac-only either way.

### 5.4 Blockers and decisions for the split

No hard blocker. Decisions the Mac session has to make:
1. Accept the additive `bitmap(for:data:)` requirement on the frozen `WaveformTileRendering` (or tell me another shape for a raster result that is not a `CGImage`).
2. Adopt `lyraIsAbsolutePath` for every `hasPrefix("/")` path check (6 sites plus `LibraryImportAnalyzer`). Any new code should use it.
3. `AVAudioFile` in `WaveformAnalyzer`: option (i) or (ii) in 5.1 (Core gets the AVFoundation stand-in, or the decoder seam grows).
4. Move the 7 new AIDJ test files together with `AIDJFakes` and `AIDJSessionTests`.
5. `IsolatorCrossover`/`LR4Section` stay with `IsolatorEQ` in Core (the waveform analysis depends on them).

### 5.5 The streaming helper's adapters: share them through Core

`Sources/LyraAgent/ServiceAdapter.swift`, `YouTubeAdapter.swift`, `SpotifyAdapter.swift` and `AppleMusicAdapter.swift` are pure Foundation plus LyraCore. They already compile unchanged on Windows: the Windows manifest builds them today as the `LyraAgentAdapters` target (`path: "Sources/LyraAgent"`, excluding `main.swift`), and the Windows helper in `Windows/` links it. Recommendation: move the four files into Core so both helpers share them, either as `Core/Sources/LyraStreamingAdapters` (a small library depending on LyraCore; clearer ownership, adapters can be tested without LyraCore growing) or into LyraCore itself (fewer targets; fine because they only add Foundation code). I prefer the separate library. `main.swift` stays in the Mac package (AppKit and WebKit, the Mac helper's process); the Windows helper is the WebView2 port in `Windows/`. `StreamAdaptersTests` stays Mac (JavaScriptCore) until the adapters have a Core test home.
