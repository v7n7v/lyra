# Lyra for Windows: status and handoff

Status: 2026-11-29, branch `windows/firstrun` (from `windows/p1-audio`). Plan: [../../docs/plans/windows-port-plan.md](../../docs/plans/windows-port-plan.md).

## Where it stands

All five phases of the plan are built, tested and packaged as a prototype in this branch's layout:

| Phase | State | Evidence |
|---|---|---|
| P0 Toolchain and core | Done | LyraCore builds on Windows; LyraCoreTests 651 run, 1 skipped by design |
| P1 Audio engine | Done | The Mac's own LyraDSP code runs on WASAPI; 0 underruns at a 10 ms period; the Mac's DSP tests (1,228) pass on Windows |
| P2 Streaming helper | Done | WebView2 helper; YouTube Music plays on a deck through the in-page capture and Autopilot mixes it into a local track and back (`LyraWinStreamMixCheck`: 18/18) |
| P3 UI to the new design | Done | Custom-drawn Direct2D console (header, decks, mixer, RGB waveforms, crate, AI DJ, Settings, Lite, Learn Lyra); 60 fps, about 11 % of one core with both decks playing |
| P4 Platform services | Done | Credential Manager secrets, `%APPDATA%`/`%LOCALAPPDATA%` data, WinMM MIDI, Google Cast, file drops, Learn Lyra narration, daily update check for the zip |
| P5 Packaging | Done (unsigned) | `Scripts/build-release.ps1` (portable zip, clean-PATH check), `Scripts/package-msix.ps1` (MSIX), `Scripts/sign.ps1`, `docs/release.md` |

Tests: `Scripts/ci.ps1` runs everything in about 10 minutes: 2,379 tests, 0 failures.

Known limitation: Spotify and Apple Music decks play outside Lyra's mixer on Windows ([drm-streaming-limits.md](drm-streaming-limits.md)).

### First-run polish (branch `windows/firstrun`)

Made for the first person who downloads the zip and has never seen Lyra ([release.md, "First launch on a clean PC"](release.md)):

- **Portable zip:** the staged app is `Lyra.exe` (build product still `LyraWin.exe`), with a plain-language `README.txt` (unzip, run, SmartScreen "More info > Run anyway", WebView2, where data lives, uninstall). No installer, nothing that needs admin.
- **First launch:** the window is clamped to the primary monitor's work area and centred; a brand-new install opens the crate on its empty state ("Add Music", "Sign in to YouTube Music", drop files or a folder); no audio device and no WebView2 runtime each get a persistent card with a button (Try again / Sound settings, Download from Microsoft) instead of a header flash.
- **YouTube Music:** a "Sign in to YouTube Music" action in the empty library, the YouTube Music crate source and Settings > General. One sign-in serves both decks: the signed-in helper exports the session cookies and the app copies them into the other helper's profile (two helpers cannot share one WebView2 folder). Tested end to end with two real helpers and a local cookie page; no Google account used.
- **Not verified here:** a real Google sign-in (needs the owner or the cousin's PC), a PC without a WebView2 runtime or without any sound device (both simulated with `LYRA_SIMULATE_NO_WEBVIEW2` / `LYRA_SIMULATE_NO_AUDIO_DEVICE`), and a 125 % / 150 % laptop display below 1440 x 900 dp (the clamp is checked on a large display only).

## What only the owner can do

1. **Code signing.** A code-signing certificate (Azure Trusted Signing, an OV/EV certificate, or a token) and the publisher name it carries. Then run `Scripts/package-msix.ps1 -IdentityName <name> -Publisher "<CN=...>"` and `Scripts/sign.ps1` (see `release.md`). Until then the unsigned portable zip works; Windows SmartScreen warns on first run.
2. **Hardware checks.** Google Cast to a real device and a MIDI controller: neither exists on the development PC. The code paths are tested against fakes and loopback servers.
3. **Approve the order of work** already agreed with the Mac session: the listening session on the Mac, then the `Core/` split, then the Windows pull requests below.
4. **Public release.** Only with the owner's yes, after signing and the Mac listening session.

## After the `Core/` split (done by the Mac session)

The Windows session then:

1. Rebuilds this work in the three-package layout, following [split-migration.md](split-migration.md) and [shared-edits.md](shared-edits.md) (what goes into `Core/`, what moves to `Windows/`, what is dropped), with [`../Package.split.swift.draft`](../Package.split.swift.draft) as the starting manifest.
2. Wires the Windows stream pre-scan (WebView2 at 2×, in-page capture, the engine's mix gate) against round 2's `PreScan`.
3. Opens two pull requests (the owner merges):
   - **Core shims** (only if anything is left for the Windows session after the Mac session folds the Core items into the split): CombineCompat, FoundationCompat, PathCompat, VDSPCompat, the Windows ProcessTree/UnixSocketIPC code, the Windows test anchors. It must pass LyraCoreTests and LyraDSPCoreTests on both machines.
   - **Windows app**: `Windows/Package.swift` and everything under `Windows/`.

### Draft description for the Windows app pull request

> **Lyra for Windows**
>
> Adds the Windows app as its own package, `Windows/Package.swift`, depending only on `Core/`. Nothing outside `Windows/` changes.
>
> - Audio: the shared `LyraDSPCore` engine runs on WASAPI (event-driven shared mode, MMCSS, IAudioClient3 low latency) with Media Foundation decoding (MP3/AAC gapless trimming, FLAC, WAV/RF64, AIFF). 0 underruns at a 10 ms period.
> - Streaming decks: a WebView2 helper per deck (the shared adapters plus a port of the Mac helper). YouTube Music audio is captured inside the page and reaches the deck through shared memory, so it plays only through the mixer. Spotify and Apple Music play outside the mixer on Windows (DRM; see `Windows/docs/drm-streaming-limits.md`).
> - UI: custom-drawn Win32 + DirectComposition + Direct2D + DirectWrite console to the overhaul design.
> - Platform: Credential Manager, WinMM MIDI, Google Cast (mDNS, Schannel, WAV stream), file drops, daily update check (zip only).
> - Packaging: portable zip and MSIX (`Windows/Scripts`), signing script for the owner's certificate.
> - Tests: `Windows/Scripts/ci.ps1` (used by the Windows CI job).
>
> What the Mac side must verify: nothing (no shared files change).
