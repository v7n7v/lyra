# Windows side of the `Core/` split: exact moves and code changes

**Status: done (2026-11-29, branch `windows/app`).** The Windows tree was rebuilt in the three-package layout from `windows/p1-audio`, against the real `Core/`. What the split actually built differs from the plan below:

- No `AVAudioFile` stand-in and no hook (step 6): Core's `WaveformAnalyzer` and `AnalysisService` read through `AudioFileDecoding.openStream`, so `LyraWinAudio` has `MFAudioFileDecoder` (whole-file decode at the engine rate, chunked `openStream` at the native rate with the estimated-length correction, tags, `durationSeconds`) and nothing named after Apple. The app code that used `AVAudioFile` (queue durations, narration decoding, `LyraWinMixCheck`) uses the decoder or `WAVRecordingFileWriter`.
- `WASAPIOutputHost` implements `AudioOutputHost`; its `onInterrupted` (device lost, or the default changed for the master) is delivered on the main queue. The engine keeps its hosts private, so the master host reaches `outputStats` through `WindowsDeckTapSource`.
- `DualDeckAudioEngine.windows()` (and `DualDeckAudioEngine()`) builds the engine; `WindowsDefaults.swift` mirrors the Mac's `MacDefaults.swift`; `SoundCatalog.windows()` injects the Media Foundation length reader.
- `Windows/Package.swift` is the prototype manifest with the new dependency names (the draft had gone stale): `.package(path: "../Core")` only. `LyraWinConsole` does not import `LyraStyle` yet (TODO in `ConsoleStyle.swift`).
- `ci.ps1`: Core runs as one unfiltered `swift test --package-path Core`; each Windows target is one slice.
- Core's `CrateSource.sounds` (sound pads, added on main after the prototype) is handled with an empty state; the Windows sound-pad pane is not ported.
- `DeckTapSource.captureStatus` and `upstreamLatencySeconds` (main 3f418da) are implemented in `WindowsDeckTapSource` (31 ms at 1x to 34 ms at 2x for in-page, `prescan-windows.md` section 11; loopback 0 until measured).

The steps below are kept as the record of the plan.

Do the steps in order. Each ends with a command that must pass before the next one starts.

## 0. Preconditions (Mac session's part)

- `origin/main` has `Core/Package.swift` named `Core`, with library products `LyraCore`, `LyraDSPCore`, `LyraStyle` (the shared style data; the plan does not
  name it, so this document does) and `LyraStreamingAdapters` (the four adapter files from `Sources/LyraAgent`, `core-dsp-split.md` section 5.5).
- `LyraDSPCore` has the seams from `core-dsp-split.md` section 1: `AudioOutputHost`, `AudioFileDecoding`, `RecordingFileWriter`,
  `DualDeckAudioEngine.init(master:cue:)`, `tapRing(for:)`, and the file-reading hook for the `AVAudioFile` stand-in (step 6).
- The Core carries everything `shared-edits.md` marks **Core**: `Platform/CombineCompat`, `FoundationCompat`, `PathCompat`, the `FoundationNetworking` and
  Combine guards, the Windows `ProcessTree` and `UnixSocketIPC` code, `VDSPCompat`, `CoreAudioCompat`, the AVFoundation stand-in API, the Windows test
  stand-ins, and `LyraCoreTests` and `LyraDSPCoreTests` pass on Windows (`swift test --package-path Core`, sliced as in `ci.ps1`).
- Pull request #1 (the root-manifest Windows section) is closed, not merged.

Check: `swift build --build-system native --package-path Core --build-tests` is clean on this machine.

## 1. New branch from `main`

```powershell
git fetch origin
git switch -c windows/post-split origin/main
# The Windows trees of the prototype, at their old paths (staged as new files):
git checkout windows/split-prep -- Windows Sources/CLyraWinAudio Sources/CLyraWinAudioTestSupport Sources/LyraWinMixCheck Sources/LyraWinToneHelper Tests/LyraWinAudioTests Tests/LyraWinDSPTests
git checkout windows/split-prep -- Sources/LyraDSP/Windows      # the files to split in step 4; deleted again at the end of step 4
```

Nothing under `Sources/LyraCore`, `Sources/LyraDSP` (other than the temporary `Windows/` folder), `Tests/LyraCoreTests`, `Tests/LyraDSPTests` or the root `Package.swift`
is taken from the prototype: the Core pull request carries those edits (`shared-edits.md`). If the Mac layout puts any of them elsewhere, do not copy them.

## 2. The `git mv` moves (root tree into `Windows/`)

```powershell
git mv Sources/CLyraWinAudio            Windows/Sources/CLyraWinAudio
git mv Sources/CLyraWinAudioTestSupport Windows/Sources/CLyraWinAudioTestSupport
git mv Sources/LyraWinToneHelper        Windows/Sources/LyraWinToneHelper
git mv Sources/LyraWinMixCheck          Windows/Sources/LyraWinMixCheck
git mv Tests/LyraWinAudioTests          Windows/Tests/LyraWinAudioTests
git mv Tests/LyraWinDSPTests            Windows/Tests/LyraWinDSPTests
```

`Windows/Sources/CLyraWinWebView` includes `lyra_deckaudio_shm.h` from the C audio layer. Fix its path (step 7) and the two comments that name
`Sources/CLyraWinAudio/include/...` (`CLyraWinWebView/include/lyra_deckaudio.h`, `CLyraWinWebView/lyra_deckaudio.cpp`) to `Windows/Sources/CLyraWinAudio/include/...`.

Check: `git status` shows only renames and the `Windows/` files; `Sources/` at the root holds nothing of ours.

## 3. `Windows/Package.swift`

```powershell
git mv -f Windows/Package.split.swift.draft Windows/Package.swift
```

Then confirm against the real `Core/Package.swift`: the package name (`let core = "Core"`), the four product names, no `platforms:` that excludes Windows.
The draft already contains the new targets (`CLyraWinAudio`, `CLyraWinAudioTestSupport`, `LyraWinAudio`, `LyraWinToneHelper`, `LyraWinMixCheck`,
`LyraWinAudioTests`, `LyraWinDSPTests`) and the new dependency names. It will not build until steps 4 to 6 are done.

## 4. Split `Sources/LyraDSP/Windows/` into the `LyraWinAudio` target

Create `Windows/Sources/LyraWinAudio/` and move each file of the temporary `Sources/LyraDSP/Windows/` as follows. After the last row, `git rm -r Sources/LyraDSP`.

| Prototype file | Destination | What changes |
|---|---|---|
| `WindowsOutputEngine.swift` | `Windows/Sources/LyraWinAudio/WASAPIOutputHost.swift` | Class renamed `WASAPIOutputHost`, conforms to `AudioOutputHost`. `renderHandler(frameCount, AudioBufferList*)` becomes `install(render:)` with `(frames, left, right)` (the host owns the two planar scratch buffers and the interleave step to the C layer's float stereo). `setDevice(AudioDeviceID?)` takes `UInt32?`. `onDeviceLost` and `onDefaultDeviceChanged` merge into `onInterrupted`; the cue host keeps ignoring default-device changes (a flag on the initialiser). `underrunCount`, `periodFrames`, `bufferFrames`, `renderedFrames` stay (the Windows `outputStats` reads them). |
| `AudioDeviceManager+Windows.swift` | `.../AudioDeviceManager.swift` | Imports `LyraDSPCore` instead of being inside the module. `AudioDeviceInfo` is Mac-only after the split, so this file declares the Windows one (same fields). |
| `ProcessTapCapture+Windows.swift` | `.../ProcessTapCapture.swift` | Writes into `engine.tapRing(for: deck)`. Owns the two per-deck captures; supplies `attachProcessTap`, `detachProcessTap`, `tappedObjectIDs`, `tappedPIDs`, `isTapActive` as an extension of `DualDeckAudioEngine` (the Mac package does the same with its CoreAudio version). |
| `DeckAudioStream+Windows.swift` | `.../DeckAudioStream.swift` | Imports only. |
| `WindowsPaths.swift` | `.../WindowsPaths.swift` | Imports only (`lyraWithWidePath`, `lyraWinAudioError`, internal to the module). |
| `AVFoundationCompat.swift` | split, step 6 | The API, WAV parsing and WAV/RF64 writing stay in Core; the Media Foundation read path leaves. |
| `AVAudioConverterCompat.swift` | split, step 6 | The converter stand-in stays in Core; its `lyra_decoder_*` calls go through the same hook. |
| `VDSPCompat.swift`, `CoreAudioCompat.swift` | not copied | Already in Core. |

New files in `Windows/Sources/LyraWinAudio/`:

- `MFAudioFileDecoder.swift`: `struct MFAudioFileDecoder: AudioFileDecoding`. `decodeInterleavedStereo` is the body of the prototype's `#if os(Windows)` branch of
  `LocalDeckPlayer.decodePCM` (`lyra_decoder_open` at the target rate, growth by a quarter, the `tooLong` checks); `readTags` merges
  `LocalDeckPlayer.readMetadataSync` and the Windows `LocalTrackTagReader` (title and artist from `lyra_read_tags`, length from the file; genre `nil` until a
  `PKEY_Music_Genre` entry point exists); `decodeNativeStereo` uses `lyra_decoder_open_native_rate`.
- `WAVRecordingFileWriter.swift`: `final class WAVRecordingFileWriter: RecordingFileWriter`, a thin adapter over Core's WAV `AVAudioFile` writer (same RIFF/RF64 code the
  recorder uses today, so nothing is copied).
- `DualDeckAudioEngine+Windows.swift`: `public convenience init()` (two `WASAPIOutputHost`s, `MFAudioFileDecoder`, `WAVRecordingFileWriter`: this keeps `DualDeckAudioEngine()`
  working in `StudioEnvironment` and the check programs), `OutputStats` and `outputStats`.
- `Exports.swift`: `@_exported import LyraDSPCore`. This is what lets step 8 be a one-word change in every file.

Check: `swift build --build-system native --package-path Windows --target LyraWinAudio`.

## 5. `AnalysisService`, `LocalDeckPlayer` and the recorder get their Windows pieces by injection

No code in `Windows/` is needed beyond step 4, but verify the defaults: `AnalysisService`, `LocalDeckPlayer.load` and `MixRecorder` take the decoder and writer from the
`DualDeckAudioEngine`/environment the Windows app constructs. Wherever the Windows app (or `LyraWinAppModel`'s `StudioEnvironment`) builds one directly, pass
`MFAudioFileDecoder()` and `WAVRecordingFileWriter()`; the Mac package does the same with its AVFoundation versions.

## 6. The `AVAudioFile` stand-in: one decision for the Mac session

`WaveformAnalyzer` (Core) and the Core tests name `AVAudioFile`, so the stand-in has to compile in `LyraDSPCore`, but its non-WAV read path calls the C layer. Proposed
(and assumed by the draft manifest): Core keeps the stand-in API and the pure-Swift WAV code and exposes one hook,

```swift
// LyraDSPCore/Platform (Windows only)
public protocol AVAudioFileFrameSourceFactory: Sendable {
    func makeSource(url: URL, nativeRate: Bool) throws -> AVAudioFileFrameSource?   // nil = not mine, WAV is handled in Core
}
public enum AVAudioFileBackend { nonisolated(unsafe) public static var factory: (any AVAudioFileFrameSourceFactory)? }
```

and `LyraWinAudio` installs a Media Foundation factory (`MFFrameSourceFactory.swift`, the second half of the prototype's `AVFoundationCompat` reading code and the converter's decoder calls)
from `WASAPIOutputHost.init` and from a `LyraWinAudio.install()` that the Windows tests call in `setUp`. Alternative (option ii of `core-dsp-split.md` 5.1): a chunked reader on
`AudioFileDecoding` and a `WaveformAnalyzer` that uses it. Either way the C layer stays out of Core.

## 7. Imports, dependencies and paths in the existing `Windows/` code

```powershell
# 43 files: the module that used to be LyraDSP is now LyraWinAudio (which re-exports LyraDSPCore).
Get-ChildItem Windows -Recurse -Include *.swift | ForEach-Object {
  (Get-Content $_ -Raw) -replace '(?m)^(\s*(?:@testable )?)import LyraDSP\s*$', '${1}import LyraWinAudio' |
    Set-Content -NoNewline $_
}
# 3 files in LyraWinAgentCore:
Get-ChildItem Windows/Sources/LyraWinAgentCore -Include *.swift -Recurse | ForEach-Object {
  (Get-Content $_ -Raw) -replace '(?m)^import LyraAgentAdapters\s*$', 'import LyraStreamingAdapters' | Set-Content -NoNewline $_
}
```

(Keep LF line endings: use `[IO.File]::WriteAllText` with `-replace '\r\n','\n'` if the tool turns them into CRLF, and check `git diff --stat` shows only the import lines.)

- The 11 test files with `@testable import LyraDSP` (all in `LyraWinAppModelTests`) become `@testable import LyraWinAudio`; add `@testable import LyraDSPCore` to the ones that reach Core internals
  (`@testable` on a re-exporting module does not open the re-exported module's internals). `LyraWinDSPTests` and `LyraWinAudioTests` need the same.
- `Package.swift` (from the draft): `sharedAudioHeaders` is `Context.packageDirectory + "/Sources/CLyraWinAudio/include"` (done in the draft).
- `LyraWinConsole` depends on `LyraStyle`; swap any keycap, fader and LED recipe numbers hard-coded in `Windows/Sources/LyraWinConsole` (and `LyraWinUI`) for the Core style data once it exists (a separate commit; the screenshots must not change).
- `Windows/Scripts/*.ps1`, `Packaging/` and `docs/release.md` mention no root path except `Scripts/bundle_app.sh` (the version source, unchanged), so nothing there moves.

Check: `swift build --build-system native --package-path Windows --build-tests` is clean.

## 8. `Windows/Scripts/ci.ps1`

Edit the slice table:

- `Pkg = 'root'` becomes `Pkg = 'core'`, run with `--package-path Core`, and the `LyraDSPTests` slices become `LyraDSPCoreTests` (`LyraDSPCoreTests\.A`, `\.[B-C]`, `\.[D-L]`, `\.[M-R]`, `\.[S-Z]`; the slice ids stay `DSP.*`).
  The `LyraCoreTests` slices stay.
- `WinDSP` and `WinAudio` become `Pkg = 'windows'`.
- The first build is `--package-path Core`, no longer the root package. (The root package is the Mac app and is not built on Windows.)
- Slice sizes change: the Core DSP slices lose the tests that stay in the Mac package (the Cast codec and media-tracker tests) and the AIDJ tests move to LyraCoreTests, so the per-slice counts move; the letter ranges still cover everything.

Check: `Windows\Scripts\ci.ps1` passes with the same totals as before the split, minus the Mac-only tests that did not move (report the difference, do not hide it).

## 9. Remove what the split made obsolete

- `git rm Windows/Package.split.swift.draft` (already renamed in step 3) and `Sources/LyraDSP/Windows` (step 4).
- Nothing else is removed from the shared tree by the Windows side: the root manifest's Windows section never reaches `main`.
- Update `docs/plans/windows-port-plan.md` (the status line of section 4 and the P0/P1 rows) and `core-dsp-split.md` (status: done) in the same pull request.

## 10. Final checks before the pull request

1. `Windows\Scripts\ci.ps1` is green (full, on a machine with an audio device).
2. `LyraWin.exe --seconds 10` plays and reports 0 underruns at the 10 ms period (the P1 criterion), and `LyraWinMixCheck` runs.
3. `Windows\Scripts\build-release.ps1` stages and verifies (the clean-PATH check).
4. `git diff --stat origin/main -- . ':!Windows'` is empty: the Windows pull request touches only `Windows/`.
5. The GitHub Actions Windows job runs `Core` tests and `Windows\Scripts\ci.ps1 -NoDevice` (`release.md` section 6).
