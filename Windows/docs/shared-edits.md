# Shared-file edits on `windows/p1-audio`

Every change that branch makes outside `Windows/`, measured against `origin/main`, with a verdict for the split. For the Mac
session: this is the list of what the `Core/` pull request has to carry, what moves to `Windows/`, and what is dropped.

- Command: `git fetch origin && git diff -M --stat origin/main...windows/p1-audio -- . ':!Windows'`. The three-dot form is the branch's
  own work since the fork point (6abfd6e); it does not include what `main` changed since. 135 files, +14 024 / -58 lines (renames counted once).
- `origin/main` is now 3dbd02b (round 2: stream pre-scan, brighter stream waveforms, docked crate, AI DJ 15 s rule). The branch has not been
  rebased onto it. A file marked **round 2** below was changed on `main` after the fork, so the guard there must be re-applied (or checked) on the
  new code; section 5 has the full picture.
- Verdicts: **Core** = a shim, guard or helper the `Core/` split must carry; **Windows** = Windows-only implementation that leaves the shared tree for
  `Windows/`; **Drop** = prototype scaffolding that is not carried over. Entries are counted per verdict in section 6 (a file that is split gets one
  entry per half).
- "Guard" means the new `#if canImport(X)` / `#if os(Windows)` lines; Mac behaviour is unchanged in all of them (the Mac branch of each `#if` is the old code).

## 1. Root manifest

| File | Edit | Verdict |
|---|---|---|
| `Package.swift` (+107) | A `#if os(Windows)` section that declares `LyraCore`, `LyraDSP`, `LyraAgentAdapters` (path `Sources/LyraAgent`, excluding `main.swift`), `CLyraWinAudio`, `CLyraWinAudioTestSupport`, `LyraWinToneHelper`, `LyraWinMixCheck`, the tests, and the `LyraDSPTests` excludes (`IPCHardeningTests`, `StreamAdaptersTests`, `AIDJGenreHarnessTests`, `AIDJLiveStripTests`, `CrateCSSTests`). The plan already says it is closed, not merged. | **Drop** |
| `Package.swift` (the macOS branch) | New `LyraCoreTests` test target (`Tests/LyraCoreTests`, depends on `LyraCore`). The Mac plan already has this move. | **Core** (the target goes into `Core/Package.swift`) |
| `Package.swift` (`LyraAgentAdapters`, inside the Windows section) | The adapters library for the Windows helper. | **Drop** (becomes `Core/Sources/LyraStreamingAdapters`, plan section 5.5 of `core-dsp-split.md`) |

## 2. New Windows-only trees

| Path | Edit | Verdict |
|---|---|---|
| `Sources/CLyraWinAudio/` (10 files: `lyra_winaudio.c`, `lyra_decoder.c`, `lyra_gapless.c`, `lyra_aiff.c`, `lyra_loopback.c`, `lyra_mute.c`, `lyra_deckaudio_reader.c`, `lyra_internal.h`, `include/lyra_winaudio.h`, `include/lyra_deckaudio_shm.h`) | The C audio layer (WASAPI, Media Foundation, loopback, shm reader). `lyra_deckaudio_shm.h` is also included by `Windows/Sources/CLyraWinWebView` through `../Sources/CLyraWinAudio/include`. | **Windows** (`Windows/Sources/CLyraWinAudio`; fix the include path in `Windows/Package.swift`) |
| `Sources/CLyraWinAudioTestSupport/` (3 files) | Test-only MF encoder and tag writer. | **Windows** (`Windows/Sources/CLyraWinAudioTestSupport`) |
| `Sources/LyraWinToneHelper/` (`Tone.swift`, `main.swift`) | Test helper that plays a sine for the process-tap tests. | **Windows** |
| `Sources/LyraWinMixCheck/main.swift` | The P1 audio check program. | **Windows** |
| `Tests/LyraWinAudioTests/` (4 files) | C-layer tests (gapless, decode, loopback, deck-audio reader). | **Windows** (`Windows/Tests/LyraWinAudioTests`) |
| `Tests/LyraWinDSPTests/` (6 files) | Engine-side Windows tests. `VDSPCompatTests.swift` tests the Core stand-in. | **Windows** for the 5 engine files; **Core** for `VDSPCompatTests.swift` (follows `VDSPCompat` into `Core/Tests/LyraDSPCoreTests/Platform`) |

## 3. `Sources/LyraCore`

| File | Edit | Verdict |
|---|---|---|
| `Platform/CombineCompat.swift` (new, 248) | Combine stand-in (`ObservableObject`, `@Published`, subjects) under `#if !canImport(Combine)`. | **Core** |
| `Platform/FoundationCompat.swift` (new, 13) | `NSNumber.lyraIsBoolean` (replaces the `CFBooleanGetTypeID` check). Windows only. | **Core** |
| `Platform/PathCompat.swift` (new, 16) | `lyraIsAbsolutePath(_:)`: drive path, UNC, `/C:/`; elsewhere `hasPrefix("/")`. | **Core** |
| `ProcessTree.swift` (+217) | The process-tree and orphaned-helper code for Windows under `#if os(Windows)` (the Mac code is the `#else`). | **Core** |
| `UnixSocketIPC.swift` (+737) | Two `#if os(Windows)` sections: the Windows implementation of the AF_UNIX socket IPC (listener, connect, framing). Mac code unchanged in the `#else`. Tested by `WindowsIPCTests`. | **Core** |
| `AIDJ/Planning/AIDJPlannerSupport.swift` | `#if os(Windows)` variant of `number(_:)` using `lyraIsBoolean`. | **Core** |
| `AIDJ/Popularity/PopularityHTTP.swift` | `import FoundationNetworking` guard; `#if os(Windows)` variant of `integer(_:)` using `lyraIsBoolean`. | **Core** |
| `AIDJ/Popularity/LastFMClient.swift`, `PopularityService.swift`, `YouTubeDataAPIClient.swift` | `#if canImport(FoundationNetworking)` import guard (3 lines each). | **Core** (3 entries) |
| `AIDJ/Providers/AIHTTPTransport.swift` | `FoundationNetworking` guard; `#if os(Windows)` around the `waitsForConnectivity` assignment (get-only in swift-corelibs-foundation). | **Core** |
| `AIDJ/Providers/AIProviderFactory.swift`, `AIProviderSupport.swift`, `AnthropicProvider.swift`, `OpenAICompatibleProvider.swift` | `FoundationNetworking` import guard. | **Core** (4 entries) |
| `AIDJ/Session/AIDJSessionController.swift` | `#if canImport(Combine)` around `import Combine`. **Round 2:** `main` added 15 lines to this file; the guard is on line 2 and still applies, check the new code for Combine-only API. | **Core** |
| `Autopilot/AutopilotController.swift` | Same Combine guard. **Round 2:** `main` added about 294 lines (the 15 s end rule, transition deadline); re-apply the guard on the new file and rebuild on Windows. | **Core** |
| `Autopilot/QueueModel.swift` | Combine guard. | **Core** |
| `Crate/CrateStore.swift` | Combine guard; `path.hasPrefix("/")` replaced by `lyraIsAbsolutePath(path)`. | **Core** |
| `Crate/Shell/CrateSourceModel.swift` | Two `hasPrefix("/")` checks replaced by `lyraIsAbsolutePath`. | **Core** |
| `Crate/Table/SongTableRules.swift`, `Crate/TrackRecordBuilder.swift`, `Overhaul/CrateContracts.swift` | One `hasPrefix("/")` replaced by `lyraIsAbsolutePath` each. Any new absolute-path check on `main` needs the same replacement (round 2 added none that I could find by grep). | **Core** (3 entries) |
| `Overhaul/WaveformContracts.swift` | `import CoreGraphics` and the `CGImage`-returning `render` under `#if canImport(CoreGraphics)`; **new protocol requirement** `bitmap(for:data:) -> WaveformBitmap` (additive change to a frozen contract: needs the Mac session's agreement). | **Core** |
| `Tutorial/TutorialLayout.swift` | `import CoreGraphics` guard. | **Core** |
| `Waveform/Render/WaveformTileRasterizer.swift` | `CGImage` wrap (`cgImage`, `render`, `overviewImage`) under `#if canImport(CoreGraphics)`; new `overviewBitmap(...) -> WaveformBitmap?`. **Round 2:** `main` changed this file (62 lines): `render(_:data:display:)` and `overviewImage(...display:)` now return `CGImage?` through `bitmap(...)`. The `#if canImport(CoreGraphics)` guard has to be re-applied around those two and `overviewBitmap(..., display:)` added; the plain `bitmap(...)` path needs no change. | **Core** (re-apply on new code) |

## 4. `Sources/LyraDSP`

| File | Edit | Verdict |
|---|---|---|
| `Windows/VDSPCompat.swift` (new, 724) | vDSP and vForce subset under `#if !canImport(Accelerate)`. | **Core** (`LyraDSPCore/Platform`) |
| `Windows/CoreAudioCompat.swift` (new, 103) | `OSStatus`, `AudioDeviceID`, `AudioBufferList` stand-ins under `#if !canImport(CoreAudio)`. | **Core** (may shrink to nothing once Core names no `AudioDeviceID`) |
| `Windows/AVFoundationCompat.swift` (new, 750), part 1 | The `AVAudioFormat`/`AVAudioPCMBuffer`/`AVAudioFile` API, WAV/RF64 parsing and writing. `WaveformAnalyzer` and the Core tests use it. | **Core** (`LyraDSPCore/Platform`) |
| `Windows/AVFoundationCompat.swift`, part 2 | The Media Foundation read path (`lyra_decoder_*`) for non-WAV files; Core cannot see the C layer, so it becomes a hook that `LyraWinAudio` installs. | **Windows** |
| `Windows/AVAudioConverterCompat.swift` (new, 160), API | `AVAudioConverter` stand-in surface. | **Core** |
| `Windows/AVAudioConverterCompat.swift`, decoder calls | `lyra_decoder_open/read/close` usage (same hook as above). | **Windows** |
| `Windows/WindowsOutputEngine.swift` (new, 331) | WASAPI output stream (becomes `WASAPIOutputHost`, an `AudioOutputHost`). | **Windows** |
| `Windows/AudioDeviceManager+Windows.swift` (new, 137) | Device listing and process list. | **Windows** |
| `Windows/ProcessTapCapture+Windows.swift` (new, 564) | Per-process loopback tap. | **Windows** |
| `Windows/DeckAudioStream+Windows.swift` (new, 177) | In-page shm reader and endpoint loopback probe. | **Windows** |
| `Windows/WindowsPaths.swift` (new, 51) | `lyraWithWidePath`, `lyraWinAudioError`. | **Windows** |
| `Analysis/BeatGridAnalyzer.swift`, `EnergyAnalyzer.swift`, `KeyDetector.swift`, `PhraseDetector.swift`, `TrackAnalyzer.swift` | `#if canImport(Accelerate)` around `import Accelerate`. | **Core** (5 entries; the guard moves with the file into `LyraDSPCore`) |
| `Analysis/LiveBeatTracker.swift`, `Analysis/LiveKeyEnergyAnalyzer.swift` | Same Accelerate guard. **Round 2:** both changed on `main` (25 and 5 lines); line 1/2 guard still applies, re-check the new lines for new vDSP calls (VDSPCompat coverage). | **Core** (2 entries, re-check) |
| `Analysis/AnalysisService.swift` | `#if canImport(AVFoundation)` around the import. The split drops the import (decode goes through `AudioFileDecoding`). | **Core** (guard disappears in the split) |
| `LiveAnalyzer.swift`, `TimeStretch.swift` | Accelerate guard. | **Core** (2 entries) |
| `Waveform/LiveWaveformCapture.swift`, `Waveform/WaveformColumnEngine.swift` | Accelerate guard. **Round 2:** both changed on `main` (16 and 17 lines); re-check against VDSPCompat (the Double biquad items from `core-dsp-split.md` section 5.1 item 3). | **Core** (2 entries, re-check) |
| `Waveform/WaveformAnalyzer.swift` | AVFoundation and Accelerate guards (it reads files with `AVAudioFile`; Windows gets the Core stand-in). | **Core** |
| `MixRecorder.swift` | AVFoundation guard. The split drops `import AVFoundation` (the writer moves behind `RecordingFileWriter`). | **Core** (guard disappears in the split) |
| `MixerParameters.swift` | `#if canImport(CoreAudio)` around the import. The split drops it (`AudioDeviceInfo` stays in the Mac package). | **Core** (guard disappears in the split) |
| `Crate/LibraryImportAnalyzer.swift` | `hasPrefix("/")` replaced by `lyraIsAbsolutePath`. | **Core** |
| `Crate/LocalTrackTagReader.swift` (+30) | `#if canImport(AVFoundation)` ... `#else` Windows body: title and artist from `lyra_read_tags`, length from `AVAudioFile`, no genre yet. | **Windows** (part of `MFAudioFileDecoder.readTags`) |
| `LocalDeckPlayer.swift` (+86), decode bodies | `#if os(Windows)` bodies of `decodePCM(url:targetSampleRate:maxDuration:)` (Media Foundation decode into a `LocalDecodedBuffer`), the metadata read, and `import CLyraWinAudio`. | **Windows** (`MFAudioFileDecoder`) |
| `LocalDeckPlayer.swift`, imports | AVFoundation and AudioToolbox import guards. The split removes the Mac decode from this file, so the guards go. | **Drop** (replaced by the split) |
| `DualDeckAudioEngine.swift` (+88), Windows members | `#if os(Windows)`: `WindowsOutputEngine` instances, `OutputStats`, `outputStats`, `applyOutputDevice`, `installOutputEventHandlersIfNeeded`, `installMasterSourceIfNeeded`/`installCueSourceIfNeeded`, the start/recovery branches. **Round 2:** `main` changed this file by about 122 lines in eight hunks (telemetry and live-analysis additions); the Windows blocks sit beside code that moved, so re-apply by hand. In the split this file is cut up anyway (`AudioOutputHost`), and these blocks become `WASAPIOutputHost` plus `DualDeckAudioEngine+Windows.swift`. | **Windows** |
| `DualDeckAudioEngine.swift`, imports | AVFoundation, CoreAudio and AudioToolbox import guards. | **Drop** (the imports leave Core with the split) |

## 5. `Tests`

| File | Edit | Verdict |
|---|---|---|
| `LyraCoreTests/` (27 files moved from `LyraDSPTests` by `git mv`, plus edits in `AIDJDecisionLogTests`, `AIDJPlannerTests`, `AIProviderTests`, `CandidateRankerTests`, `PopularityTests`, `QueueModelTests`, `TutorialLayoutTests`, `TutorialNarrationTests`, `TutorialSessionTests`) | The LyraCore-only tests move to the LyraCoreTests target. Edits: `test0WindowsDiscoveryAnchor` extensions, `#if os(Windows)` async copies of sync throwing `@MainActor` tests. | **Core** |
| `LyraCoreTests/AIDJFakes.swift`, `AutopilotTestSupport.swift` (new) | Shared fakes and rig that the moved tests use (extracted, so Windows can build them). | **Core** |
| `LyraCoreTests/WindowsIPCTests.swift` (new, 409) | Windows IPC tests (the Darwin `IPCHardeningTests` do not build on Windows). Whole file under `#if os(Windows)`. | **Core** |
| `LyraCoreTests/WindowsTestCompat.swift` (new, 23) | `autoreleasepool` stand-in and the `test0WindowsDiscoveryAnchor` extensions for the 9 `@MainActor` classes. | **Core** |
| `LyraDSPTests/WindowsTestCompat.swift` (new, 118) | `usleep`, `sched_yield`, `pthread_self`, `pthread_main_np`, `malloc_zone_statistics`, working-set helper; the anchors for the DSP-side `@MainActor` classes. | **Core** (`Core/Tests/LyraDSPCoreTests/Platform`) |
| `LyraDSPTests/AnalysisServiceTests.swift`, `AutopilotControllerTests.swift`, `LiveAnalysisTests.swift`, `SongRangeAndTempoModeTests.swift`, `TempoFixTests.swift` | `#if canImport(AVFoundation)` import guard; `#if os(Windows)` async copies of sync throwing `@MainActor` tests (`#else` keeps the original). **Round 2:** `AutopilotControllerTests` changed on `main`; check the new `@MainActor` classes and sync `throws` tests there. | **Core** (5 entries) |
| `LyraDSPTests/KeyEnergyLoudnessTests.swift`, `KeyLockTests.swift`, `TransitionSchedulerTests.swift`, `LocalLoadingAuditTests.swift`, `LyraDSPTests.swift` | Import guards (Accelerate, AVFoundation, Darwin); `LyraDSPTests` excludes the Cast codec tests on Windows; `LocalLoadingAuditTests` guards its `AVAudioConverter` reference decode. Those guarded Mac-only parts stay in the Mac package at the split. | **Core** (5 entries) |
| `LyraDSPTests/DSPHygieneAuditTests.swift` | `canImport(JavaScriptCore)` and `canImport(LyraAgent)` guards around the two media-tracker tests, AVFoundation guard. | **Core** (the two guarded tests stay Mac) |
| `LyraDSPTests/CrateFitAndMiniWaveformTests.swift`, `WaveformRenderTestSupport.swift`, `WaveformTileRasterizerTests.swift`, `WaveformTileBenchmarkTests.swift` | CoreGraphics/ImageIO guards; `bitmap(for:)` / `overviewBitmap` instead of `CGImage` in the benchmark (valid on the Mac too). **Round 2:** `WaveformTileRasterizerTests` changed on `main`. | **Core** (4 entries; re-check `WaveformTileRasterizerTests`) |
| `LyraDSPTests/WaveformAnalyzerTests.swift`, `WaveformAnalysisBenchmarkTests.swift`, `LibraryImportAnalyzerTests.swift` | AVFoundation/Accelerate guards, Mach `task_info` replacement, async copy of one throwing test. | **Core** (3 entries) |
| `LyraDSPTests/CrateStoreTests.swift`, `TutorialOverhaulLessonsTests.swift`, `WaveformStreamLearningTests.swift`, `WaveformStreamLearningRulesTests.swift` | In-place `throws` to `async throws` for the sync throwing `@MainActor` tests (36 tests), `setUp/tearDown` to `async throws` in `CrateStoreTests`. One-word diffs, valid on the Mac. **Round 2:** `WaveformStreamLearningRulesTests` changed on `main`; apply the same rule to any new sync throwing test. | **Core** (4 entries, re-check one) |

## 6. Counts per verdict

Counted per file (135 files in the diff, renames counted once). A file that is split between two verdicts counts in both columns, so the
columns add up to more than 135. Computed from the path rules in the tables above.

| Verdict | Files | Which |
|---|---:|---|
| **Core** | 102 | 99 files that are Core only: `LyraCore/Platform` 3, other `LyraCore` sources 23, `LyraDSP` sources with a guard or `lyraIsAbsolutePath` 16, `VDSPCompat` and `CoreAudioCompat` 2, `LyraCoreTests` 31 (27 moved from `LyraDSPTests`, 4 new), `LyraDSPTests` 23 (22 edited plus `WindowsTestCompat`), `VDSPCompatTests` 1; plus 2 split files (`AVFoundationCompat`, `AVAudioConverterCompat`: the API part) and the root `Package.swift` (its `LyraCoreTests` target) |
| **Windows** | 35 | 31 files that are Windows only (`CLyraWinAudio` 10, `CLyraWinAudioTestSupport` 3, tone helper 2, mix check 1, 5 `LyraDSP/Windows` engine files, `LocalTrackTagReader`, 4 `LyraWinAudioTests` and 5 `LyraWinDSPTests` files); plus the 2 split files (MF read path and decoder calls) and 2 files with Windows blocks (`LocalDeckPlayer`, `DualDeckAudioEngine`) |
| **Drop** | 3 | root `Package.swift` (Windows section, `LyraAgentAdapters`), and the import guards in `LocalDeckPlayer` and `DualDeckAudioEngine` |

Files with two verdicts: 5 (`Package.swift` Drop+Core, `AVFoundationCompat` and `AVAudioConverterCompat` Core+Windows, `LocalDeckPlayer` and
`DualDeckAudioEngine` Windows+Drop). Files that need a re-apply on round-2 code: 11 (section 7).

## 7. What changed on `main` since the fork (round 2, 3dbd02b)

`git diff --name-only 6abfd6e origin/main` touches 52 files. Eleven of them are files this branch edits; those are the ones to re-guard:

| File | Branch edit that has to be re-applied or re-checked |
|---|---|
| `LyraCore/AIDJ/Session/AIDJSessionController.swift` | Combine guard (still on line 2) |
| `LyraCore/Autopilot/AutopilotController.swift` | Combine guard; 294 new lines to build on Windows |
| `LyraCore/Waveform/Render/WaveformTileRasterizer.swift` | CoreGraphics guard around the new `render(...display:)` / `overviewImage(...display:)`; add `overviewBitmap(..., display:)` |
| `LyraDSP/Analysis/LiveBeatTracker.swift`, `LiveKeyEnergyAnalyzer.swift` | Accelerate guard; check new vDSP use |
| `LyraDSP/Waveform/LiveWaveformCapture.swift`, `WaveformColumnEngine.swift` | Accelerate guard; check new vDSP use |
| `LyraDSP/DualDeckAudioEngine.swift` | the whole `#if os(Windows)` set (eight hunks changed around it) |
| `Tests/LyraDSPTests/AutopilotControllerTests.swift`, `WaveformStreamLearningRulesTests.swift`, `WaveformTileRasterizerTests.swift` | import guards, anchors and async copies |

New on `main` and not touched by this branch, to triage when the tests move: `PreScanTests` (LyraCore only; `PreScanRetapTests` reads `Sources/LyraApp/State/StudioViewModel.swift` as text through `#filePath`, so it has to stay in the Mac package), `TransitionDeadlineTests` (needs a `test0WindowsDiscoveryAnchor` for `AutopilotEndRuleTests`, which is `@MainActor`), `WaveformDisplayGainTests` (plain), `CrateDockLayoutTests` (`CrateDockViewSourceTests` reads `Sources/LyraApp` as text: Mac package). New LyraCore files from round 2 (`Streaming/PreScan.swift`, `Waveform/Render/WaveformDisplayGain.swift`, `WaveformDataDiff.swift`, `LearnedWaveformMigration.swift`, `Autopilot/TransitionDeadline.swift`, ...) contain none of the constructs this branch had to guard (no platform import, no `hasPrefix("/")`, by grep). That is a text scan, not a Windows build: build `main` on Windows once the split lands.
