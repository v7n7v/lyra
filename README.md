<p align="center">
  <img src="docs/images/lyra-icon.png" width="128" alt="Lyra app icon">
</p>

<h1 align="center">Lyra</h1>

<p align="center">
  <b>A native macOS DJ app for your local music, with YouTube Music, Apple Music and Spotify built in.</b><br>
  Two decks, a hardware-style mixer, 20 studio effects and buttery-smooth platters.
</p>

<p align="center">
  <a href="https://github.com/v7n7v/lyra/releases/latest"><b>⬇︎ Download for macOS</b></a> ·
  <a href="#windows-preview"><b>Windows (preview)</b></a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#privacy--security">Privacy</a>
</p>

<p align="center">
  <img src="docs/images/lyra-console.png" alt="Lyra: two decks, mixer and scrolling waveforms">
</p>

---

## Why Lyra

Lyra is a DJ console that lives entirely on your Mac. Drop in your own MP3, WAV, AIFF or M4A files, or pull tracks straight from **YouTube Music**, **Apple Music** or **Spotify** with your own subscription: everything plays through the same mixer, EQ and effects. No Lyra account, no cloud: just open it and mix.

It is built natively for macOS in Swift with a real-time audio engine and Core Animation rendering, so platters spin at a steady 33⅓ rpm and waveforms glide without stutter.

## Features

**Decks**
- Two decks, each playing a **local file** or a track from **YouTube Music**, **Apple Music** or **Spotify** (either deck, any service)
- Spinning platters you can grab to scrub and nudge: clean black vinyl by default, album art optional
- Tempo fader (±15%), pitch-bend nudges, **TAP** tempo, one-click **SYNC**, automatic BPM detection for local files
- 4 hot cues per deck, remembered per track, plus a cue-return button
- Scrolling three-band (low / mid / high) waveforms and a full-track overview you can click to seek

**Mixer**
- Trim, filter and 3-band EQ with kill switches on every channel
- Channel faders, crossfader with Blend / Power / Cut curves, LED level meters
- Master volume and **headphone cue** on a separate audio device
- **Smart Auto-Mix**: a three-phase crossfade with bass swap and an echo-out tail

**Effects and performance**
- 20 studio effects in four groups (echo, tape and dub delay, reverbs, beat gate, beat repeat, flanger, phaser, chorus, bit crusher, tube drive, risers and more) with beat-synced timing
- XY touch pad for filter and effect sweeps
- One-tap moves: **Bass Drop**, **Echo Freeze**, **Vinyl Brake**

**Studio**
- Record your mix to WAV (`~/Music/Lyra Recordings`); recording is off while an Apple Music or Spotify track is on a deck
- Cast the live mix to Chromecast and Google Home speakers on your network
- MIDI controller support with MIDI Learn
- Mix history and built-in YouTube Music, Apple Music and Spotify browsers (split Library / Search panes) with drag-to-deck

<p align="center">
  <img src="docs/images/lyra-deck-mixer.png" width="820" alt="Deck and mixer close-up: hot cues, effects and LED-lit hardware controls">
</p>

## Learn Lyra

New to DJing? Lyra teaches itself. Press **Learn** in the top bar (or **Help ▸ Learn Lyra**) and pick a lesson. Every step explains a control, lights it up on the real console, and offers two things: **Show me**, where Lyra performs the feature itself with real audio from bundled sample songs, and **Try it**, where you do it and Lyra notices. **Watch the tour** plays every demo in order, hands-free, in either console.

The [step-by-step guide with pictures](docs/tutorial/README.md) is generated from the same tour. The sample songs are CC0 by Tricks & Traps ([credits](Assets/Samples/CREDITS.md)).

## Download and install

1. Download `Lyra-<version>-macOS.zip` from the [latest release](https://github.com/v7n7v/lyra/releases/latest) and unzip it.
2. Move **Lyra.app** to your Applications folder.
3. The first time, **right-click Lyra.app → Open**, then confirm.
   Lyra is an open-source build that isn't notarized by Apple, so macOS asks once. If macOS says the app "can't be opened", go to **System Settings → Privacy & Security** and click **Open Anyway**.

Requirements: **macOS 26 (Tahoe) or later**, on Apple Silicon or Intel.

To update, replace Lyra.app with the new one. If you use the AI DJ, macOS may then ask once to let Lyra use its saved keys: choose **Always Allow** (see [AI DJ](#ai-dj)).

Each release ships with a `.sha256` file. To check your download:

```bash
shasum -a 256 -c Lyra-1.2.0-macOS.zip.sha256
```

### Windows (preview)

Lyra also runs on **Windows 10 (version 2004 or newer) and Windows 11, 64-bit**, built from the same shared engine as the Mac app. It plays your own music files and YouTube Music; Apple Music and Spotify are Mac only for now.

1. Download `Lyra-<version>-windows-x64.zip` from the [latest release](https://github.com/v7n7v/lyra/releases/latest) and unzip the whole **Lyra** folder (don't run it from inside the zip).
2. Double-click **Lyra.exe**. No installer and no administrator password are needed.
3. The Windows build isn't signed with a paid certificate yet, so the first time Windows shows **"Windows protected your PC"**: click **More info → Run anyway**.

YouTube Music needs the Microsoft Edge WebView2 Runtime, which is already part of Windows 11 and up-to-date Windows 10. The `README.txt` inside the folder covers where Lyra keeps your data and how to uninstall it.

### Permissions Lyra asks for

| Permission | Why |
|---|---|
| **System Audio Recording** | Streaming tracks play inside two small helper players that belong to Lyra. Lyra captures *only those helpers'* audio so it can run them through the mixer. It never records your microphone or other apps. |
| **Local Network** | Only used to find and cast to Chromecast / Google Home speakers. |

## Using YouTube Music

Click **YouTube Music** in the top bar and sign in once (optional; it unlocks your library and playlists). Then drag a song onto a deck, use **→ 1 / → 2**, or paste a YouTube link. Your sign-in stays in macOS WebKit storage on your Mac, and Lyra never sees or stores your password.

> Lyra is an independent project and is not affiliated with, endorsed by or sponsored by YouTube or Google. YouTube and YouTube Music are trademarks of Google LLC. Use it for personal mixing, and respect YouTube's Terms of Service and the rights of artists.

## Using Apple Music and Spotify

Click **+** next to the Library tabs and add **Apple Music** or **Spotify**, then sign in once in that tab with your own subscription (email sign-in is the most reliable). Both decks pick up the sign-in. Hover a song and click **A**, **B** or **+Queue**, or drag it onto a deck; **Queue Playlist** queues a whole playlist or album. Each tab opens with a Library pane and a Search pane side by side.

- Playback is live only: Lyra never records, caches or saves Apple Music or Spotify audio, and the mix recorder stays off while one of their tracks is on a deck.
- Apple Music and Spotify allow one stream per account at a time, so Autopilot never overlaps two tracks from the same one of these services: it cuts or echoes out instead. Transitions between different services (or to YouTube and local files) blend as usual.

> Lyra is not affiliated with, endorsed by or sponsored by Apple or Spotify. Apple Music is a trademark of Apple Inc.; Spotify is a trademark of Spotify AB. Use them for personal mixing and follow their terms of service.

## AI DJ

The AI DJ is optional. To use it, open **Studio Settings ▸ AI DJ**, pick a provider (OpenRouter, OpenAI, Google Gemini, Groq, DeepSeek, Anthropic, a custom OpenAI-compatible address, or Ollama / LM Studio on your Mac) and save your own key. Then press the **AI DJ** keycap in the top bar.

- Only song titles, artists, genres, play counts and similar song facts go to the provider. Never audio, files or sign-ins.
- The AI DJ finds songs by searching YouTube Music with your sign-in, so its searches can appear in your YouTube search history.
- Keys are saved in the macOS Keychain on your Mac, never in a file.
- **After each update, macOS may ask once to let Lyra use a saved key.** Releases are ad-hoc signed, so macOS sees each new version as a different app. Choose **Always Allow**. Until you allow it, the AI DJ can't read the key and acts as if none is saved.

## Keyboard shortcuts

| Keys | Action |
|---|---|
| `Space` / `Shift Space` | Play / pause deck A / deck B |
| `[` / `]` | Nudge the crossfader left / right |
| `⌘⇧M` | Smart Auto-Mix |
| `⌘R` | Start / stop recording |
| `⌘L` | Show / hide the library |
| `⌘,` | Studio Settings |

## Privacy & security

- **No accounts, analytics or telemetry.** Lyra talks only to the streaming services you use (YouTube / Google, Apple, Spotify), the Cast device you pick, and, if you set up the AI DJ, the AI provider you chose plus Last.fm or the YouTube Data API when you add those keys.
- **Hardened runtime** with a single entitlement (audio input, for the deck players' audio). App Transport Security stays on; plain HTTP is allowed only for the local-network Cast stream.
- The app and its helper players talk over owner-only (`0600`) sockets in your private temp folder, and each end verifies the other process before sharing anything.
- Helper players only load the allow-listed domains of the service they are playing (plus its sign-in pages), and they quit the moment Lyra quits or crashes. Only that service's session cookies are passed to them.
- The Cast stream sits behind a random per-session URL, so other devices on your network can't open it.

See [SECURITY.md](SECURITY.md) for the full security model and how to report a vulnerability.

## Build from source

You need macOS 26 or later and Xcode 26 or later.

```bash
git clone https://github.com/v7n7v/lyra.git
cd lyra
./Scripts/bundle_app.sh          # builds and signs Lyra.app in the repo folder
open Lyra.app
```

Run all the tests with `./Scripts/test_all.sh` (the shared `Core` package, the Mac package and the release-warning check), or the Mac package's alone with `./Scripts/test.sh` (extra arguments go to `swift test`, for example `./Scripts/test.sh --filter StreamAdaptersTests`). `./Scripts/package_release.sh <version>` builds the universal, ad-hoc signed zip that is published on the Releases page.

### How it works

| Module | Role |
|---|---|
| `LyraApp` | SwiftUI and AppKit interface, view model, MIDI |
| `LyraDSP` | The Mac side of the audio engine: AVAudioEngine output, AVFoundation file decoding, Core Audio process taps and devices, Cast streaming |
| `LyraAgent` | The helper app: one hidden WebKit player per deck |
| `Core/`: `LyraCore` | Shared models, AI DJ, Autopilot, crate, settings and cue storage, IPC |
| `Core/`: `LyraDSPCore` | The real-time engine: mixer, EQ / filter / FX, local player, recorder, analysis, transitions |
| `Core/`: `LyraStyle`, `LyraStreamingAdapters` | The console's colours and control recipes as plain numbers; the helper's adapter per streaming service |

`Core/` is a separate Swift package shared with the Windows port (see [Core/README.md](Core/README.md)).

Each deck's streaming player runs in its own helper process, so Lyra can capture each deck's audio separately with a Core Audio process tap and feed it into the mixer alongside local files. The render path runs on pre-allocated buffers with no allocation, locking or disk I/O, and the platters, waveforms and meters are drawn by Core Animation so the UI stays smooth.

## License

Lyra is free software, released under the [GNU General Public License v3.0](LICENSE).
