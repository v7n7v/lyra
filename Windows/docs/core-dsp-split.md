# LyraDSPCore: what moves from LyraDSP into Core

Status: proposal, 2026-11-28, from the Windows session. It covers the split of the portable audio code into `Core/` (owner decision, plan §4 "Repository layout"). It is based on `main` at 741e2f2 and the Windows P1 prototype (local branch `windows/p1-audio`). That prototype compiles today's `Sources/LyraDSP` on Windows: 0 underruns at a 10 ms WASAPI period, and 399 of the Mac's LyraDSPTests pass there.

**Not yet covered:** the overhaul's new LyraDSP files (`overhaul/int3`, d8dd7fc) are not pushed. §5 says how to classify them; the per-file entries get added once that branch lands.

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

**Signature change.** `renderMaster(frameCount:output:)` and `renderCue` take `left`/`right` pointers instead of an AudioBufferList. The body is unchanged. `renderOfflineForTesting` calls it with the two arrays directly. Everything else in the file stays: `fillDeck`, `softLimit`, transitions, telemetry, the recorder and cast taps, and the live analysis.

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
| `IsolatorEQ.swift` | 113 | whole | none | pure Double biquads |
| `DJFilter.swift` | 106 | whole | none | |
| `DeckFXUnit.swift` | 914 | whole | none | uses `DeckFXMode` from LyraCore |
| `SPSCRingBuffer.swift` | 128 | whole | none | `Synchronization.Atomic` works on Windows |
| `TimeStretch.swift` | 277 | whole | Accelerate guard | 5 vDSP calls, served by VDSPCompat on Windows |
| `LiveAnalyzer.swift` | 201 | whole | Accelerate guard | real FFT (`vDSP_fft_zrip`) via VDSPCompat |
| `MixerParameters.swift` | 188 | split | drop `import CoreAudio` | `DeckChannelParams`, `MasterMixerParams`, `CrossfaderMath`, `EngineTelemetrySnapshot` and `LocalTrackOverview` move. `AudioDeviceInfo` (uses `AudioDeviceID`) stays in the Mac package; Windows has its own. |
| `LocalDeckPlayer.swift` | 882 | split | none after the split | Moves: `LocalDecodedBuffer`, `PreparedLocalTrack`, render, hazard pointers and retire list, varispeed, key-lock handover, `install`, `seek`, `makePrepared` overview, `estimateTempo`, `LoadError`, `TagGate`. Stays (Mac decoder): `decodePCM` (AVAudioFile + AVAudioConverter), `loadCommonTags` (AVURLAsset), `readMetadataSync` (AudioToolbox). `load(url:)` and `decode(url:targetSampleRate:)` call the injected `AudioFileDecoding`. |
| `DualDeckAudioEngine.swift` | 987 | split | drop AVFoundation, CoreAudio, AudioToolbox imports | See §1. Moves: everything except the AVAudioEngine/AVAudioSourceNode members, `applyOutputDevice`, `installInterruptionRecovery`'s notification observer (the watchdog timer stays in Core), the `stereoFormat`/`silence` AudioBufferList helpers, and the `ProcessTapCapture`-owning tap API. |
| `MixRecorder.swift` | 279 | split | drop `import AVFoundation` | Core: ring, writer queue, timer, failure, `framesWritten`. Mac: the AVAudioFile writer (lines 128-148, 240-245 today). |
| `AudioDeviceManager.swift` | 267 | stays (Mac) | | Core Audio HAL |
| `ProcessTapCapture.swift` | 286 | stays (Mac) | | CATapDescription, aggregate device |
| `GoogleCastManager.swift` | 1248 | stays (Mac) | | Network, Security, Combine, Darwin. `CastV2Codec` is pure and could move later (P4). |
| `Analysis/AnalysisService.swift` | 326 | whole, minus its decode loop | drop `import AVFoundation` | `decodeAndAnalyze(url:)` calls `decodeNativeStereo`; the AVAudioFile loop (lines 287-307 today) moves into the Mac decoder |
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
| `AIDJFakes`, `AIDJGenreHarnessTests`, `AIDJLiveStripTests`, `AIDJSessionTests`, `CrateCSSTests` | LyraCoreTests | — | already the pending Mac-side move |

**On Windows the test target also needs:**
- **AVFoundation subset:** a Windows-only stand-in for the WAV fixture writer the tests use (`AVAudioFormat`, `AVAudioPCMBuffer`, `AVAudioFile` read/write).
- **POSIX names:** `usleep`, `sched_yield`, `pthread_self` and `malloc_zone_statistics`, used by the allocation and RT-hygiene tests.
- **XCTest workaround:** a `test0WindowsDiscoveryAnchor` per `@MainActor` class, plus `async` copies of 18 sync throwing `@MainActor` tests. These are the same swift-corelibs-xctest workarounds as P0.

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

## 5. The overhaul's new LyraDSP code (to classify when `overhaul/int3` lands)

Rule of thumb, the same as above:
- **LR4 waveform analysis:** pure maths plus vDSP. Move it whole with the Accelerate guard; add any vDSP calls it needs to VDSPCompat.
- **`WaveformData` and its cache:**
  - Data types and encoding move.
  - Cache file I/O moves if it uses only Foundation (`FileManager`, `Data`).
  - The cache directory must come from a path provider that each app supplies: `~/Library/Caches/...` on the Mac, `%LOCALAPPDATA%\Lyra\...` on Windows. It must not be a hard-coded Mac path.
- **`LiveWaveformCapture`** is on the render path, using vDSP and a lock-free ring. Move it whole with the Accelerate guard if its ring uses `Synchronization.Atomic` or `SPSCRingBuffer`. Check it doesn't use `os_unfair_lock` or `OSAtomic`; if it does, those need a portable replacement.

I'll fill in the per-file rows (and any new vDSP functions) as soon as the branch is on GitHub.
