# Lyra on Windows: handoff and port plan

Status: plan, 2026-11-28. Written on the Mac for the Claude session that continues the work on Windows. **Read this first**: that session has none of the Mac conversation, so everything it needs is here or linked.

## 1. Where things stand

- **Lyra** is a macOS DJ app in Swift 6 (SwiftPM). There are two decks (local files and streaming decks that play YouTube Music through a hidden helper app), a mixer, effects, Autopilot (automatic beat-matched transitions), the **AI DJ** (picks and mixes songs with any AI provider key), casting, recording, Learn Lyra (a guided tour with recorded narration) and Lite/Advanced modes.
- **Owner:** the repository owner (GitHub `v7n7v`), a data-science student who is bullish on AI. They test by ear and eye and decide the product direction. The AI DJ and Autopilot matter most to them.
- **The Mac console overhaul landed on `main` on 2026-11-28** (merge a643f41), with a polish round. It covers:
  - the AI DJ / Autopilot merge;
  - a clean mixer, deck and header;
  - the hardware feel;
  - new waveforms;
  - a new crate.

  The plans are the spec for the Windows UI too:
  - [ai-dj-merge-clean-console-plan.md](ai-dj-merge-clean-console-plan.md)
  - [waveforms-plan.md](waveforms-plan.md)
  - [crate-plan.md](crate-plan.md)
  - the concept images in [../mockups](../mockups/)
- **Build the Windows UI straight to the new design.** Do not copy today's Mac UI.

### Owner's design rules (apply on Windows too)

- **Hardware keycaps on the deck and mixer:**
  - visible key walls;
  - a top-left chamfer;
  - latched keys sit lower;
  - embossed legends;
  - Mixxx-style fader caps with slot ticks.
- **Flat, simple controls everywhere else.**
- **Light comes only from LEDs and stays inside them:** no glow, no bloom, no halo, no lit key faces.
- **Waveforms:** RGB frequency colours by default (bass red, mids green, highs blue, white for full-range hits). Simple deck colours and 3-band are options in Settings.
- **While browsing the crate,** the decks fold into one line and the waveforms stay on top.
- **Performance:** smooth at the display's refresh rate, with no per-frame CPU redraw (GPU composition, cached bitmaps).

## 2. Getting the project onto Windows (byte for byte)

1. Install Git for Windows. Then:
   ```bash
   git clone https://github.com/v7n7v/lyra.git
   ```
2. The repository has a `.gitattributes` with `* -text`, so Git never converts line endings. Every file is checked out exactly as on the Mac.
3. **Check it:**
   - `git status` must be clean;
   - `git rev-parse HEAD` must match the Mac (`git log -1` on both);
   - a clean status at the same commit means every tracked file is byte-identical.
4. **Not in Git, on purpose:**
   - **The AI key:** it is in the Mac Keychain; the owner enters it again in the Windows app (store it in Windows Credential Manager).
   - **SSH to the owner's VPS:** the narration voices run in a Supertonic TTS container there, used by `Scripts/generate_narration.sh`. Make a new key on Windows (`ssh-keygen -t ed25519`) and ask the owner to add it; never copy the Mac's private key. The ssh host alias the script expects is `hostinger`. Ask the owner for the host details; they are not in the repository.
   - **A few local documents** (an external audit and roadmap notes) were deliberately not committed, because the repository is public.
   - **Build output** (`.build/`, `Lyra.app`).
5. **Pull often:** the Mac side keeps landing the overhaul on `main`.

## 3. What can be shared, what must be rebuilt

Lines are approximate, at `6ac0b03`.

| Module | Size | Mac-only dependencies | On Windows |
|---|---|---|---|
| **LyraCore** (AI DJ, Autopilot brain, queue, harmonic rules, genres, ranking, tutorial engine, models, cue store, IPC) | 18k | Almost none: `Combine` in 3 files (`AutopilotController`, `QueueModel`, `AIDJSessionController`), `Darwin` in 2 (`ProcessTree`, `UnixSocketIPC`), `CoreGraphics` in 1 (`TutorialLayout`) | **Share it.** Compile with Swift for Windows after small shims: replace the Combine publishers with a tiny observer type (or `Observation`), put `ProcessTree`/`UnixSocketIPC` behind `#if os(macOS)` with Windows versions (`CreateToolhelp32Snapshot`; named pipes or AF_UNIX), and use plain structs instead of CGRect in `TutorialLayout`. The Mac must behave identically after each change. |
| **LyraDSP** (audio engine, decks, isolator EQ, effects, analysis, beat tracking, loudness, recording, Google Cast) | 11k | `AVFoundation`, `AudioToolbox`, `CoreAudio`, `Accelerate` (vDSP), `Network`, `Security` | **Split it:** the DSP maths (biquads, isolator, effects, beat and key analysis, loudness) is portable once vDSP calls go through a small vector-maths shim. The engine and IO are rewritten: **WASAPI** for output (low-latency shared mode, exclusive optional), **Media Foundation** for decoding (MP3, AAC/M4A, FLAC, WAV, AIFF), the render thread under MMCSS "Pro Audio". The Google Cast client is portable over Foundation sockets. |
| **LyraAgent** (the hidden YouTube Music player per streaming deck; its audio is captured and fed into the deck) | 2k | `AppKit`, `WebKit` | **Rewrite:** a small helper process per deck hosting **WebView2**, the same page scripts (`Sources/LyraCore/Streaming/ServicePageScripts.swift` and the YouTube script in the library drawer), and **per-process loopback capture** (`ActivateAudioInterfaceAsync` with `AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS`, Windows 10 2004+) to tap that helper's audio into the deck. Keep the same IPC messages. |
| **LyraApp** (the whole UI and the view model) | 22k | `SwiftUI`, `AppKit`, `QuartzCore`, `WebKit`, `CoreMIDI` | **Rebuild** the UI natively, to the new design. The view model logic (`StudioViewModel` and its extensions) is the behaviour reference; the parts that are pure logic should move into LyraCore (on the Mac side too) so both apps share them. |

The tests (`Tests/LyraDSPTests`, 1,132 tests) import LyraCore, LyraDSP and LyraAgent. Split out a **LyraCoreTests** target that runs on both systems (it lives in `Core/` after the split in §4): it is the guarantee that the AI DJ and Autopilot decide identically on Mac and Windows.

## 4. The stack (decided 2026-11-28: shared Swift core)

**Chosen: a shared Swift core with a native Windows shell.**
- LyraCore stays one codebase for both apps (same decisions, same tests).
- The Windows app is Swift too, with WASAPI and Media Foundation for audio and WebView2 for the helper.
- **UI (changed 2026-11-28, owner): a native Win32 window drawn entirely by Lyra**, with:
  - DirectComposition for the visual tree, the Windows counterpart of the Mac's CALayers: keys, faders and waveform tiles are drawn once into bitmaps, and only their positions move on the compositor;
  - Direct2D for drawing (gradients, path geometry, cached shadow bitmaps);
  - DirectWrite for text;
  - native edit boxes only where text is typed.

  WinUI 3 through swift-winrt was dropped: The Browser Company archived its Swift WinUI bindings (swift-winui, swift-windowsappsdk) in October 2025, so WinUI would mean generating and maintaining our own bindings and shipping the Windows App SDK runtime, while the console is custom-drawn anyway.
- **Same look on both apps:** the keycap, fader and LED recipe numbers (chamfer colours, wall height, shadow strengths, LED lens sizes) move into `Core/` as plain style data at the split, so both apps draw from the same values. Windows screens are checked side by side against Mac screenshots.
- **Risk:** Swift on Windows tooling (debugging, profiling) is younger than C#, and every control is hand-drawn.

### Repository layout (decided 2026-11-28: one repository, three packages, strictly separate builds)

The owner wants the Windows and macOS builds **strictly separate**. They stay in this one repository as three Swift packages:

```
lyra/
├── Core/Package.swift      LyraCore (the engine: AI DJ, Autopilot brain, queue, rules) and LyraDSPCore (the portable audio code),
│                           with their tests; builds on both systems
├── Package.swift           the Mac app (LyraDSP's Mac engine and IO, LyraAgent, LyraApp); depends on .package(path: "Core"); macOS only
└── Windows/Package.swift   the Windows app (LyraWin*); depends on .package(path: "../Core"); Windows only
```

- **The audio code is shared too** (owner, 2026-11-28). The platform-free part of LyraDSP moves into `Core/` as a `LyraDSPCore` target, so both apps mix, apply effects and analyse identically. That part is:
  - the mixer parameters and the engine's master mix (`renderMaster` / `fillDeck`);
  - the isolator EQ, DJ filter, deck FX, time-stretch and key lock;
  - the SPSC ring buffer, the live analyzer, `TransitionScheduler`, the render half of `LocalDeckPlayer`, and `Analysis/*` (BPM, key, energy, loudness, the new waveform analysis).

  Only the Mac's sound output, file reading and networking stay in the Mac package (AVAudioEngine, AVAudioFile, CoreAudio, Network, the Google Cast transport). The Windows session's P1 prototype already runs this code on Windows: 0 underruns at a 10 ms WASAPI period, and 399 LyraDSPTests pass there. It prepares the file-by-file list for the split.
- **The root `Package.swift` has no Windows code** (no `#if os(Windows)` section), and `Windows/Package.swift` has no Mac code. Each system builds only its own package, plus `Core`.
- **Folder ownership:**
  - the Windows session works only in `Windows/`;
  - the Mac session works only in the Mac files (the root `Package.swift`, `Sources/LyraDSP`, `Sources/LyraAgent`, `Sources/LyraApp`, `Tests/LyraDSPTests`, `Scripts`, `Assets`);
  - neither edits the other's.
- **`Core/` is the only shared folder.** A change there goes through a pull request and must pass LyraCoreTests on **both** machines before it merges: the Mac session runs them on the Mac, the Windows session on Windows. The Mac session keeps track of every such change.
- **Timing:** the split happens **after the Mac console overhaul lands on `main`**, because the overhaul still rewrites large parts of LyraCore.
  1. The Mac session moves LyraCore and its tests into `Core/`, points the Mac package at it, and checks that the Mac build and every test still pass.
  2. The Windows session then rebuilds its P0 work as `Windows/Package.swift` on top of that. Pull request #1 (the `#if os(Windows)` section in the root manifest) is closed, not merged; its shims (`CombineCompat`, `FoundationCompat`, the Windows `ProcessTree` and `UnixSocketIPC` code) move into `Core/` in a new pull request.

**Done (2026-11-29, branch `split/core`): step 1 of the timing above.** Final layout:

```
Core/Package.swift                "Core"; products LyraCore, LyraDSPCore, LyraStyle, LyraStreamingAdapters
  Sources/LyraCore                unchanged engine
  Sources/LyraDSPCore             portable audio code; Seams/ (AudioOutputHost, DeckTapSource, AudioFileDecoding,
                                  RecordingFileWriter, WAVAudioFileDecoder)
  Sources/LyraStyle               the look as plain numbers (palette, LEDs, themes, keycap/LED/panel recipes)
  Sources/LyraStreamingAdapters   the helper's service adapters
  Tests/LyraCoreTests             1459 tests
  Tests/LyraDSPCoreTests          481 tests (WAV fixtures, silent outputs: no AVFoundation)
Package.swift                     the Mac app: LyraDSP (AVAudioEngine host, AVFoundation decoder, AVAudioFile writer,
                                  process taps, devices, Cast; re-exports LyraDSPCore), LyraAgent, LyraApp,
                                  Tests/LyraDSPTests (193 Mac-only tests, including the AVFoundation implementations)
```

What is where, the seams and the list of Core files that still import an Apple-only module (for the Windows Core PR)
are in `Core/README.md`. `Scripts/test_all.sh` runs both packages and the release-warning check.

**Not chosen: a C# / WinUI 3 app.**
- It has the most mature Windows tooling (NAudio or WASAPI directly, WebView2, Win2D), and Claude is strong in C#.
- The cost is that LyraCore is ported to C# and the two apps drift apart over time. Behaviour parity then needs shared JSON test fixtures that both test suites run.


## 5. Phases

| Phase | Work | Done when |
|---|---|---|
| **P0 Toolchain and core** | Install the Swift for Windows toolchain and Visual Studio Build Tools. Make LyraCore compile on Windows with the shims above. After the overhaul lands, the engine moves into `Core/` with LyraCoreTests (see the repository layout in §4) and the Windows app gets its own `Windows/Package.swift`; the root manifest stays Mac-only. | LyraCore builds and LyraCoreTests pass on Windows from `Core/`; `Windows/Package.swift` builds; the Mac build and all tests still pass |
| **P1 Audio engine** | WASAPI output; Media Foundation decoding to 48 kHz stereo float; two decks; the mixer and isolator EQ; effects; tempo/key lock; meters; recording to WAV. Port the DSP maths with a vector shim. | Two local files mix with a crossfade, EQ and effects, glitch-free at a 10 ms buffer |
| **P2 Streaming helper** | A WebView2 helper per deck; the page scripts; loopback capture of the helper process into the deck; the same IPC and recovery rules as LyraAgent. | A YouTube Music song plays on a deck and transitions via Autopilot |
| **P3 UI to the new design** | The console from the overhaul plans and concept images: header, decks, mixer, hardware keycaps and faders, waveforms (RGB, tiles composited on the GPU), crate (one search, fit lights, mini waveforms, Up next, decks fold while browsing), AI DJ setup and live strip, Lite and Advanced. | It matches the concept images; smooth at the display rate |
| **P4 Platform services** | Secrets in Credential Manager; settings and caches in `%APPDATA%\Lyra`; MIDI with Windows MIDI Services; Google Cast; drag and drop of files; Learn Lyra (reuses the narration files in `Assets/Narration`). | Feature parity with the Mac list in §1 |
| **P5 Packaging** | An MSIX package or installer, code signing, an auto-update plan, a release zip alongside the Mac one. | An installable build on GitHub Releases |

### Agreed order of work (owner, 2026-11-28)

1. **The overhaul is on `main`** (done 2026-11-28).
2. **A listening session on the Mac:** the owner tries the release build by ear (AI DJ, transitions, key lock, fit lights, crate, streaming). Fixes land on `main`. No public release until it passes.
3. **The `Core/` split, done by the Mac session:**
   - LyraCore, LyraDSPCore and the shared style data move into `Core/`, following `Windows/docs/core-dsp-split.md`;
   - the Mac app points at it, and every test must pass;
   - Mac feature work pauses for the day.

   Then the Windows session redoes P0 in the new layout, and PR #1 is closed.
4. **Automatic checks on GitHub Actions:** every pull request runs the Mac tests on a macOS runner and the `Core/` tests on a Windows runner. That enforces "Core passes on both".
5. **Two parallel tracks:**
   - Windows: P2, then P3 with Direct2D to the new design;
   - Mac: the listening-session fixes, the streaming sidebar question, the narration re-record, then the first public release of the new console.

Until step 3 lands, the Windows session keeps P1–P3 as local prototypes inside `Windows/` and edits no shared file.

### Toolchain note (from the Windows session, 2026-11-28)

For the GitHub Actions Windows job (from the Windows session):
- **Toolchain:** swift-6.4.3-RELEASE (x86_64-unknown-windows-msvc) from the swift.org installer, which sets SDKROOT. VS 2022 Build Tools 17.14 with `Microsoft.VisualStudio.Component.VC.Tools.x86.x64` (MSVC 14.44) and `Microsoft.VisualStudio.Component.Windows11SDK.22621`. Import the `vcvars64.bat` environment into the job; compnerd/gha-setup-swift plus ilammy/msvc-dev-cmd (x64) should be equivalent but is untested.
- **Harmless noise:** the `--build-system native` deprecation warning, "'vswhere.exe' is not recognized", and the WinSDK `wchar_t` context warnings.
- **Gotchas:**
  - `--filter LyraCoreTests` over the whole target fails with Win32 error 206 (command line too long). Run unfiltered, or split the filter (`'LyraCoreTests\.[A-L]'`, `'LyraCoreTests\.[M-Z]'`).
  - Keep checkout paths short.
  - `.gitattributes` `* -text` must stay (the runner defaults to autocrlf=true).
  - swift-corelibs-xctest needs an async `test0WindowsDiscoveryAnchor` in each `@MainActor` test class, and async copies of sync throwing `@MainActor` tests.
- **Counts at P0:** 651 run, 1 skipped (TutorialNarrationTests needs LYRA_NARRATION_EXPORT).

Swift 6.4.3 on Windows: build with `swift build --build-system native` (likewise `swift test`). The default build system fails with "'vcruntime.h' file not found". Load the vcvars64.bat environment (VS 2022 Build Tools, C++ x64 tools plus Windows 11 SDK 10.0.22621) and the SDKROOT user env var set by the Swift installer into the shell first.

## 6. Decisions log

| Date | Decision |
|---|---|
| 2026-11-28 | Same repository for both apps; files byte-identical through `.gitattributes`. |
| 2026-11-28 | **Windows stack: a shared Swift core with a native Windows shell** (owner). LyraCore stays one codebase for both apps; the Windows app is Swift with WinUI 3 through swift-winrt, WASAPI and Media Foundation for audio, WebView2 for the streaming helper. The C# route is not taken. |
| 2026-11-28 | **Strictly separate builds in one repository** (owner): three packages, `Core/` (shared engine, tested on both systems), the root package (Mac only) and `Windows/` (Windows only). Folder ownership is strict, and `Core/` changes need LyraCoreTests passing on both machines. Done after the Mac overhaul lands; PR #1 is then closed and redone in this layout. Separate repositories were considered and not taken (an engine fix would need a version bump in each app). |
| 2026-11-28 | **The portable audio code is shared in `Core/`** as `LyraDSPCore` (owner): mixing, EQ, filter, effects, key lock, transitions and analysis. Only the Mac's AVAudioEngine, file and network IO stay in the Mac package. A separate Windows copy was considered and not taken (the two apps' sound would drift). |
| 2026-11-28 | **Windows UI: a native Win32 window, custom-drawn with DirectComposition, Direct2D and DirectWrite** (owner; native edit boxes for text entry). Replaces WinUI 3 through swift-winrt, whose Swift bindings were archived in October 2025. The keycap/fader/LED style numbers become shared style data in `Core/`. |
| 2026-11-28 | **Order of work** (owner): the overhaul lands on main → a listening session on the Mac → the `Core/` split → GitHub Actions checks on macOS and Windows → parallel Windows P2/P3 and Mac release tracks. |
| 2026-11-29 | **The split is done** (3d6278a): `Core/` has LyraCore, LyraDSPCore, LyraStyle and LyraStreamingAdapters behind injected seams (`AudioOutputHost`, `AudioFileDecoding`, `RecordingFileWriter`, `DeckTapSource`); the Mac package keeps the AVFoundation and CoreAudio implementations. No Apple-named stand-ins in Core: a pure-Swift WAV decoder serves the tests and Windows plugs in its own decoder. Core/README.md lists the Apple-only imports the Windows Core pull request guards. PR #1 closed. |
| 2026-11-29 | **CI** (.github/workflows/ci.yml): a macOS job (xcode-27 runner: Core tests, Mac tests, release builds with no warnings) and a Windows job (windows-2022, Swift 6.4.3, MSVC x64). The Windows job is advisory until the Windows Core pull request makes Core build there; that pull request makes it blocking. |
| 2026-11-29 | **Capture latency is taken out of the live grid** (3f418da): song time at an analysed frame = playhead − latency × rate, with latency = the capture path upstream of the tap ring + the reader's backlog. Windows in-page measured at about 31 ms to the reader output; the Mac tap's upstream part is an estimate (one 512-frame buffer) until it is measured. Read-only `captureStatus(for:)` reports none / processTap / inPage / outsideMixer. |
| 2026-11-29 | **The owner delegated direction of the Windows session to the Mac session** ("full autonomy on what it does"). Merges to main, releases, signing and anything touching secrets or the owner's accounts still need the owner. |
| 2026-11-29 | **Windows builds on main.** PR #2 (Core builds and tests on Windows: shims, guards, test anchors) and PR #3 (the whole Windows app in `Windows/`, on the Core seams: WASAPI output, Media Foundation decoder, WAV/RF64 writer, in-page YouTube capture, Direct2D console, packaging) are merged. CI's Windows job now blocks: Core 2006 tests plus the Windows package on windows-2022 (`ci.ps1 -NoDevice`). Remaining Windows gaps: the deck sound-pad keys and split effect key (PR #4), Spotify/Apple outside the mixer (DRM), no Cast/MIDI hardware tested, unsigned MSIX. |

## 7. Working rules for the Windows session

- **Work on branches named `windows/*`** and open pull requests; the Mac session is changing `main` at the same time.
- **Keep all Windows code under `Windows/`** (its own `Package.swift`, sources and tests). Never edit the root `Package.swift` or any Mac folder; if something there is in the way, ask the Mac session.
- **The engine (`Core/` after the split, `Sources/LyraCore` until then)** is the only shared code. Change it only in its own pull request, run LyraCoreTests on Windows first, and say in the pull request what the Mac side must verify. It merges only after the Mac session has run the same tests on the Mac.
- **Privacy:** never commit keys, tokens or the owner's personal details; the repository is public.
- **Commit and push:** `windows/*` branches may be pushed as backups and for pull requests (approved by the Mac session under the owner's delegation, 2026-11-29). Never push to `main`; merges go through a reviewed pull request.
