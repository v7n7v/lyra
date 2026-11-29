# Core: the code both apps share

Lyra is one repository with three Swift packages (owner decision, `docs/plans/windows-port-plan.md` §4):

```
lyra/
├── Core/Package.swift      "Core": this package, shared by the Mac and the Windows app
├── Package.swift           "Lyra": the Mac app only; depends on .package(path: "Core")
└── Windows/Package.swift   the Windows app only; depends on .package(path: "../Core")
```

Neither app's code is referenced from here, and the root manifest has no Windows code, so Windows work cannot break
the Mac build and the other way round. A change to `Core/` goes through its own pull request and must pass Core's
tests on both systems before it merges.

## What lives where

| Product (target) | Path | What it is |
|---|---|---|
| `LyraCore` | `Sources/LyraCore` | The engine: AI DJ, Autopilot, queue, crate, waveform data and tiles, tutorial, settings, IPC. |
| `LyraDSPCore` | `Sources/LyraDSPCore` | The portable audio code: `DualDeckAudioEngine` (master mix, `fillDeck`, transitions, telemetry, recorder and cast feeds, live analysis), mixer parameters, isolator EQ, DJ filter, deck FX, time-stretch and key lock, `SPSCRingBuffer`, `LiveAnalyzer`, `SoundPadPlayer`, `LocalDeckPlayer` (render, hazard pointers, varispeed), `MixRecorder` (ring, writer queue, failure handling), `TransitionScheduler`, `Analysis/*`, `Waveform/*`, `LibraryImportAnalyzer`, and the seams below. |
| `LyraStyle` | `Sources/LyraStyle` | The console's look as plain numbers (no SwiftUI/AppKit/CoreGraphics): palette, LED colours, the three colour themes, surfaces, keycap / LED / panel / segmented / slot-tick / flat-control recipes. Fader-cap and knob-ring geometry is in LyraCore's `HardwareFeelGeometry.swift`. |
| `LyraStreamingAdapters` | `Sources/LyraStreamingAdapters` | The streaming helper's service adapters (`ServiceAdapter`, YouTube, Spotify, Apple Music): Swift strings, JavaScript and logic, no WebKit. |
| tests | `Tests/LyraCoreTests`, `Tests/LyraDSPCoreTests` | Everything that needs no Mac host. `LyraDSPCoreTests/Support` has the pure-Swift WAV fixture writer, a WAV `RecordingFileWriter`, a silent `AudioOutputHost` and the test-side defaults. |

The Mac package keeps: `LyraDSP` (Mac-only audio: `AVAudioEngineOutputHost`, `AVFoundationAudioFileDecoder`,
`AVAudioFileRecordingWriter`, `DualDeckAudioEngine.init()` and the process-tap API, `ProcessTapCapture`,
`AudioDeviceManager` and `AudioDeviceInfo`, `LocalTrackTagReader`, Google Cast; it does `@_exported import LyraDSPCore`,
so `import LyraDSP` still gives the app the whole engine), `LyraAgent` (the helper's AppKit/WebKit `main.swift`),
`LyraApp`, and the tests that need AVFoundation, JavaScriptCore, the Mac sources or `Assets/`.

## The seams (`Sources/LyraDSPCore/Seams`)

Every platform piece is injected through an initializer; there is no global hook.

```swift
public typealias AudioRenderCallback = @Sendable (_ frames: Int, _ left: UnsafeMutablePointer<Float>,
                                                  _ right: UnsafeMutablePointer<Float>) -> Void

public protocol AudioOutputHost: AnyObject {
    func install(render: @escaping AudioRenderCallback)   // once per host
    var isRunning: Bool { get }
    func start() throws                                    // prepare + start
    func stop()                                            // only when running
    func setDevice(_ id: UInt32?) throws                   // AudioDeviceID on the Mac
    var onInterrupted: (@Sendable () -> Void)? { get set } // called on the main queue
}

public protocol DeckTapSource: AnyObject, Sendable {       // capture of other apps' audio into the tap rings
    func isCapturing(_ deck: DeckID) -> Bool
    func stopAll()
}

public protocol AudioFileDecoding: Sendable {
    func decodeInterleavedStereo(url: URL, sampleRate: Double, maxDuration: Double) throws -> DecodedInterleavedAudio
    func openStream(url: URL, chunkFrames: Int) throws -> any AudioFileStream   // chunked, native rate
    func readTitleAndArtist(url: URL) async -> LocalDeckPlayer.MetadataTags
    func readTitleAndArtistSync(url: URL) -> LocalDeckPlayer.MetadataTags
    func readTrackTags(url: URL) async -> LocalTrackTags                         // title, artist, genre, length
}
public protocol AudioFileStream: AnyObject {
    var sampleRate: Double { get }; var channelCount: Int { get }
    var lengthFrames: Int64 { get }; var framePosition: Int64 { get }
    func read(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int
}

public protocol RecordingFileWriter: Sendable {
    func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile
}
public protocol RecordingFile: AnyObject {
    func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws
    func close()
}
```

Where they plug in:

- `DualDeckAudioEngine.init(master:cue:decoder:recordingWriter:tapSource:)`; `decoder` and `recordingWriter` are
  required (an app with no recorder passes `UnavailableRecordingFileWriter()`, which makes recording throw), `tapSource`
  is an optional factory `(ringA, ringB) -> any DeckTapSource`. `public func tapRing(for: DeckID) -> SPSCRingBuffer` exposes the rings.
  The engine's `renderMaster` / `renderCue` take `left`/`right` pointers.
- `LocalDeckPlayer.init(targetSampleRate:decoder:)`, `LocalDeckPlayer.decode(url:targetSampleRate:maxDuration:decoder:)`.
- `AnalysisService.init(cueStore:sampleRate:decoder:liveEstimate:liveFrame:)`; `init(cueStore:engine:)` uses the
  engine's `fileDecoder`. `LibraryImportAnalyzer`'s default tag reader is `analysis.decoder.readTrackTags`.
- `WaveformAnalyzer.init(parallelism:decoder:)` (it still streams through `openStream`, 64k frames per read).
- `MixRecorder.init(sampleRate:fileWriter:)`.
- `WAVAudioFileDecoder`: pure Swift, PCM 16/24/32-bit and 32/64-bit float WAV (plain or extensible), windowed-sinc
  resampling, `LIST/INFO` tags. Core's tests read their fixtures with it.

The Mac supplies its pieces in `Sources/LyraDSP`: `DualDeckAudioEngine.init()` (two `AVAudioEngineOutputHost`s,
`AVFoundationAudioFileDecoder`, `AVAudioFileRecordingWriter`, a `ProcessTapPair` of `ProcessTapCapture`s) and
`MacDefaults.swift` (`LocalDeckPlayer(targetSampleRate:)`, `LocalDeckPlayer.decode(url:targetSampleRate:maxDuration:)`,
`AnalysisService(cueStore:sampleRate:liveEstimate:liveFrame:)`, `WaveformAnalyzer(parallelism:)`,
`MixRecorder(sampleRate:)`), so the app's call sites are unchanged. The AVFoundation code is today's code, moved.

## Core files that import an Apple-only module

Nothing in Core is guarded yet (no Windows shims: those come with the Windows session's Core PR, verified on
Windows). This is what that PR has to guard or replace.

**Sources**

| Module | Files |
|---|---|
| `Accelerate` | `LyraDSPCore/TimeStretch.swift`, `LyraDSPCore/LiveAnalyzer.swift`, `LyraDSPCore/Analysis/BeatGridAnalyzer.swift`, `EnergyAnalyzer.swift`, `KeyDetector.swift`, `LiveBeatTracker.swift`, `LiveKeyEnergyAnalyzer.swift`, `PhraseDetector.swift`, `TrackAnalyzer.swift`, `LyraDSPCore/Waveform/LiveWaveformCapture.swift`, `WaveformAnalyzer.swift`, `WaveformColumnEngine.swift` |
| `AVFoundation` | `LyraCore/SoundPads/SoundCatalog.swift` (only `SoundCatalog.audioDuration(of:)`, the default duration reader for imports: needs a Windows reader or injection) |
| `Combine` | `LyraCore/AIDJ/Session/AIDJSessionController.swift`, `LyraCore/Autopilot/AutopilotController.swift`, `LyraCore/Autopilot/QueueModel.swift`, `LyraCore/Crate/CrateStore.swift` |
| `CoreGraphics` | `LyraCore/Overhaul/WaveformContracts.swift`, `LyraCore/Tutorial/TutorialLayout.swift`, `LyraCore/Waveform/Render/WaveformTileRasterizer.swift` |
| `Darwin` | `LyraCore/ProcessTree.swift`, `LyraCore/UnixSocketIPC.swift` |

Also not Apple modules but worth a look on Windows: `URLSession` in LyraCore's AI and popularity code
(`FoundationNetworking`), and `hasPrefix("/")` absolute-path checks (core-dsp-split §5.2). `LyraDSPCore/Seams`,
`LyraStyle` and `LyraStreamingAdapters` import only Foundation and LyraCore (LyraStyle imports nothing).

**Tests**

| Module or call | Files |
|---|---|
| `Accelerate` | `LyraDSPCoreTests/KeyEnergyLoudnessTests.swift`, `KeyLockTests.swift`, `WaveformAnalyzerTests.swift` |
| `Combine` | `LyraCoreTests/TutorialSessionTests.swift` |
| `CoreGraphics` | `LyraCoreTests/TutorialLayoutTests.swift`, `WaveformRenderTestSupport.swift`, `WaveformTileRasterizerTests.swift` |
| `ImageIO`, `UniformTypeIdentifiers` | `LyraCoreTests/WaveformRenderTestSupport.swift` (the PNG dump) |
| `Darwin` | `LyraCoreTests/IPCHardeningTests.swift`, `LyraDSPCoreTests/LocalLoadingAuditTests.swift`, `TransitionSchedulerTests.swift` |
| `pthread_main_np` | `LyraCoreTests/CrateListJobTests.swift` |
| `autoreleasepool` | `LyraCoreTests/AIDJSessionTests.swift` |
| `pthread_mach_thread_np`, `pthread_self`, `usleep` | `LyraDSPCoreTests/LocalLoadingAuditTests.swift` |
| `malloc_zone_statistics` | `LyraDSPCoreTests/TransitionSchedulerTests.swift` |
| `mach_task_basic_info` / `task_info` | `LyraDSPCoreTests/WaveformAnalysisBenchmarkTests.swift` |
| `usleep`, `sched_yield` | `LyraDSPCoreTests/DSPHygieneAuditTests.swift`, `LiveAnalysisTests.swift`, `LiveWaveformCaptureTests.swift` |

No Core test uses AVFoundation, JavaScriptCore or a path outside `Core/`: fixtures are written and read with the
pure-Swift WAV code, and the engine runs on `SilentOutputHost` (see `Support/PortableTestDefaults.swift`).

## Running the tests

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test --package-path Core      # Core: LyraCoreTests + LyraDSPCoreTests
swift test                          # the Mac package's own tests
./Scripts/test_all.sh               # both, plus the release-warning check (0 warnings in each package)
```

`swift test` at the root builds Core but runs only the Mac package's tests, so the two runs never overlap. At the
split: Core 1928 tests (LyraCoreTests 1459, LyraDSPCoreTests 469), Mac 182 (1 skipped), 2110 in all. The review round
then added `WAVAudioFileDecoderTests` and a throwing-writer test in Core (+12) and `MacAudioImplementationTests` in the
Mac package (+11: `DualDeckAudioEngine()`'s wiring, the AVAudioFile writer, the AVFoundation stream, refusals, tags):
Core 1940 (1459 + 481), Mac 193 (1 skipped).
