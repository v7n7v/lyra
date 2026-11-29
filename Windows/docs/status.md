# Lyra for Windows: status and handoff

Status: 2026-11-29, branch `windows/app` (the Windows tree on the Core seams). Plan: [../../docs/plans/windows-port-plan.md](../../docs/plans/windows-port-plan.md).

## Where it stands

All five phases of the plan are built, tested and packaged as a prototype in this branch's layout:

| Phase | State | Evidence |
|---|---|---|
| P0 Toolchain and core | Done | LyraCore builds on Windows; LyraCoreTests 651 run, 1 skipped by design |
| P1 Audio engine | Done | Core's LyraDSPCore runs on WASAPI through `WASAPIOutputHost`; 0 underruns at a 10 ms period; Core's tests pass on Windows |
| P2 Streaming helper | Done | WebView2 helper; YouTube Music plays on a deck through the in-page capture and Autopilot mixes it into a local track and back (`LyraWinStreamMixCheck`: 18/18) |
| P3 UI to the new design | Done | Custom-drawn Direct2D console (header, decks, mixer, RGB waveforms, crate, AI DJ, Settings, Lite, Learn Lyra); 60 fps, about 11 % of one core with both decks playing |
| P4 Platform services | Done | Credential Manager secrets, `%APPDATA%`/`%LOCALAPPDATA%` data, WinMM MIDI, Google Cast, file drops, Learn Lyra narration, daily update check for the zip |
| P5 Packaging | Done (unsigned) | `Scripts/build-release.ps1` (portable zip, clean-PATH check), `Scripts/package-msix.ps1` (MSIX), `Scripts/sign.ps1`, `docs/release.md` |

Tests: `Scripts/ci.ps1` runs everything in about 9 minutes: 2,537 tests (Core 1,990, WinDSP 62, WinAudio 60, UI 72, Console 173, AppModel 115, Agent 28, MIDI 10, Cast 27), 0 failures.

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

## After the `Core/` split

1. Done: the work is rebuilt in the three-package layout on branch `windows/app` ([split-migration.md](split-migration.md)); `Windows/` depends only on `Core/`.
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

### Sound pads, capture latency, genre tags

- **Sound pads (Mac: `StudioViewModel+SoundPads`, `SoundsPane`):** the model (`StudioViewModel+SoundPads.swift`, same names as the Mac: library, pad sets create / rename / delete, assign, import / remove, pad fire and release with beat quantize, preview, the Sounds level) plays through the engine's `SoundPadPlayer`; the crate's Sounds source (the "Sounds" row in My Music) draws `Crate/SoundsPane.swift` in place of the song table (bank menu, search, Import with the native picker, options card with the level and "Fire on the beat", the eight slots, the grouped list with Assign menus and drag onto a slot). Windows reads a sound's length through Media Foundation (`SoundCatalog.windows()`). The bundled sounds are staged next to the exe (`Sounds\`).
  **Deck side (`Deck/DeckView.swift`):** each deck header has the Cues | Sounds switch (two mini keycaps, the selected one latched and lit); in Sounds mode the four hot-cue keys show the slot's sound (name on the legend, category below, legend lit and LED in the category colour while it plays), a press fires and the release lets go (holdable sounds stop on release), an empty pad opens the crate's Sounds list, right-click offers "Choose a sound..." and "Clear". Z X C V (deck A) and M , . / (deck B) fire the pads through the console shortcut router (`ConsoleShortcuts.handlePadKeyDown` / `handlePadKeyUp`, Windows virtual-key codes; the window has a new `keyUpInterceptor`): only in Sounds mode, in the Advanced console, never with Ctrl or Alt, never while a text field, the song table, a menu or a running lesson has the keyboard; a held key does not repeat, and its release always arrives. The pad LEDs poll the engine on the frame tick. Lite has no pads (the Mac shows none there either).
  Differences from the Mac: the pad's right-click menu has no "Change sound" submenu (the popup layer has no submenus; the Sounds list assigns), and no drag-onto-pad drop target on the deck.
- **Deck effect key:** the effect key and FX ON are one split key (`Deck/DeckEffectKey.swift`, Mac `DeckEffectKey`): the main area toggles the effect (LED, lit name, "tap to switch on" detail), a chevron zone on the right edge opens the effect menu. The WET knob stays beside it. Learn Lyra's `deckEffectKey`, `deckFX` and `xyPad` anchors are registered as on the Mac.
- **Capture latency follows the deck rate:** the model tells `WindowsDeckTapSource` the streaming deck's rate wherever it sends it to the helper, hears it back from the helper's reports and resets it on a load, so the in-page latency is 31 ms at 1x and about 34 ms at 2x.
- **Genre tags:** `lyra_read_genre` (additive, beside `lyra_read_tags`) reads `PKEY_Music_Genre` through the same shell / media-source path; several genres are joined with ", ". `MFAudioFileDecoder.readTrackTags` returns it. A multi-valued genre could not be written into a test file on this machine (an MP4 tag holds one and the MP3 encoder is missing), so that join is the one part not exercised here.
