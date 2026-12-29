<p align="center">
  <img src="docs/images/lyra-icon.png" width="128" alt="Lyra app icon">
</p>

<h1 align="center">Lyra</h1>

<p align="center">
  <b>A native macOS DJ app for your local music, with YouTube Music, Apple Music and Spotify built in.</b><br>
  Two decks, a mixer you can read at a glance, 20 studio effects and buttery-smooth platters.
</p>

<p align="center">
  <a href="https://github.com/v7n7v/lyra/releases/latest"><b>⬇︎ Download for macOS</b></a> ·
  <a href="#windows-preview"><b>Windows (preview)</b></a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#privacy--security">Privacy</a>
</p>

<p align="center">
  <img src="docs/images/lyra-console.png" alt="Lyra: two waveforms, two decks with the mixer between them, and the songs below">
</p>

---

## Why Lyra

Lyra is a DJ console that lives entirely on your Mac. Drop in your own MP3, WAV, AIFF or M4A files, or pull tracks straight from **YouTube Music**, **Apple Music** or **Spotify** with your own subscription: everything plays through the same mixer, EQ and effects. No Lyra account, no cloud: just open it and mix.

Everything is on one screen: your songs, two decks and the mixer. The buttons say what they do in plain words, and pointing at anything shows a one-line explanation at the top. The deeper tools (effects, sounds, tone knobs) wait in drawers until you want them.

It is built natively for macOS in Swift with a real-time audio engine and Core Animation rendering, so platters spin at a steady 33⅓ rpm and waveforms glide without stutter.

## Features

**Songs**
- One search over your own files and YouTube Music. Every song has an **A** and a **B** key: press one and it plays on that deck, or waits there while the other deck plays
- **Up next**, your own playlists, history, and Lyra's hint which songs fit the one that is playing
- **Start AI DJ** mixes the songs in Up next for you and goes on with similar ones; **Mix now** does a single mix, and a second press stops it. Both start a waiting song where you put it, on the beat

**Decks**
- Two decks, each playing a **local file** or a track from **YouTube Music**, **Apple Music** or **Spotify** (either deck, any service)
- Scrolling three-band (low / mid / high) waveforms, and a small one of the whole song you can click to jump. Songs from YouTube Music are read ahead, so their waveform, beat and key are complete before you need them
- **Match speed** (DJs call it sync), automatic BPM and key detection, speed ±15%
- Spinning platters you can grab to move through the song, with its cover in the middle

**Mixer**
- Crossfader, a volume fader for each deck with LED level meters, master volume
- Bass, mid, treble and filter for each deck, each tone with a Cut key
- **Headphones**: hear the next song before everybody else does, on a separate audio device

**Effects and sounds** (a drawer in each deck)
- 4 saved spots per song (DJs call them cue points), remembered for next time
- 4 sound pads: horns, sirens, risers, or your own files
- 20 effects that follow the beat: echoes, reverbs, beat gate, flanger, bit crusher, risers and more, plus a touch pad for sweeps
- One-press moves: **Drop**, **Echo** and **Brake**

**Studio**
- Record your mix to WAV (`~/Music/Lyra Recordings`); recording is off while an Apple Music or Spotify track is on a deck
- Cast the live mix to Chromecast and Google Home speakers on your network
- MIDI controller support with MIDI Learn
- Built-in YouTube Music, Apple Music and Spotify pages with drag-to-deck

<p align="center">
  <img src="docs/images/lyra-deck-mixer.png" width="820" alt="Deck and mixer close-up: saved spots, effects and the mixer">
</p>

## Learn Lyra

New to DJing? Lyra teaches itself. Press **Help** at the top right and pick a lesson. Every card explains a control, lights it up on the real console, and offers two things: **Show me**, where Lyra does it itself with bundled sample songs, and **Try it**, where you do it and Lyra notices. **Watch the tour** plays the first three lessons by itself.

The [step-by-step guide with pictures](docs/tutorial/README.md) is made from the same lessons. The sample songs are CC0 by Tricks & Traps ([credits](Assets/Samples/CREDITS.md)).

## Download and install

1. Download `Lyra-<version>-macOS.zip` from the [latest release](https://github.com/v7n7v/lyra/releases/latest) and unzip it.
2. Move **Lyra.app** to your Applications folder.
3. The first time, **right-click Lyra.app → Open**, then confirm.
   Lyra is an open-source build that isn't notarized by Apple, so macOS asks once. If macOS says the app "can't be opened", go to **System Settings → Privacy & Security** and click **Open Anyway**.

Requirements: **macOS 26 (Tahoe) or later**, on Apple Silicon or Intel.

To update, replace Lyra.app with the new one. If you use the AI DJ, macOS may then ask once to let Lyra use its saved keys: choose **Always Allow** (see [AI DJ](#ai-dj)).

Each release ships with a `.sha256` file. To check your download:

```bash
shasum -a 256 -c Lyra-1.3.0-macOS.zip.sha256
```

### Windows (preview)

Lyra also runs on **Windows 10 (version 2004 or newer) and Windows 11, 64-bit**, built from the same shared engine as the Mac app. It plays your own music files and YouTube Music; Apple Music and Spotify are Mac only for now. Its screen still has the earlier layout with a simple and an advanced console, so some names in this README differ there; its lessons are inside the app.

1. Download `Lyra-1.2.1-windows-x64.zip`, the newest version for Windows, from [its release](https://github.com/v7n7v/lyra/releases/tag/v1.2.1) and unzip the whole **Lyra** folder (don't run it from inside the zip).
2. Double-click **Lyra.exe**. No installer and no administrator password are needed.
3. The Windows build isn't signed with a paid certificate yet, so the first time Windows shows **"Windows protected your PC"**: click **More info → Run anyway**.

YouTube Music needs the Microsoft Edge WebView2 Runtime, which is already part of Windows 11 and up-to-date Windows 10. The `README.txt` inside the folder covers where Lyra keeps your data and how to uninstall it.

### Permissions Lyra asks for

| Permission | Why |
|---|---|
| **System Audio Recording** | Streaming songs play inside small helper players that belong to Lyra. Lyra captures *only those helpers'* audio so it can run them through the mixer and draw their waveforms. It never records your microphone or other apps. |
| **Local Network** | Only used to find and cast to Chromecast / Google Home speakers. |

## Using YouTube Music

Type a song's name in the search box, or paste a YouTube link, and press **A** on the song. That's all: no sign-in needed. To see your own library and playlists, choose **YouTube Music** in the menu beside the search and sign in once. Your sign-in stays in macOS WebKit storage on your Mac, and Lyra never sees or stores your password.

- **Reading ahead.** To have a whole waveform, beat and key ready before a song plays, Lyra plays it once by itself, silently and faster, in a hidden player. This uses more data, and the song can show up an extra time in your listening history. You can turn it off: **More ▸ Settings ▸ Read songs ahead**.
- **Without YouTube Premium** a song may open with an advert, as on the website. Lyra never skips one. When the song is only waiting on a deck, the advert plays out silently, so the song is ready when you press Play.
- **When a song doesn't come on**, its deck says why: YouTube blocks it in your country, wants you to sign in, or can't be reached. In that last case Lyra keeps trying, and the song is ready once you're online again.

> Lyra is an independent project and is not affiliated with, endorsed by or sponsored by YouTube or Google. YouTube and YouTube Music are trademarks of Google LLC. Use it for personal mixing, and respect YouTube's Terms of Service and the rights of artists.

## Using Apple Music and Spotify

Choose **Apple Music** or **Spotify** in the menu beside the search, then sign in once on that page with your own subscription (email sign-in is the most reliable). Both decks pick up the sign-in. Every song on the page has the same keys as in Lyra's own list (**A**, **B** and **+**), and you can drag it onto a deck. **Add all to Up next**, above the page, takes the whole playlist or album you have open.

- Playback is live only: Lyra never records, caches or saves Apple Music or Spotify audio, and the mix recorder stays off while one of their tracks is on a deck.
- Apple Music and Spotify allow one stream per account at a time, so the AI DJ never overlaps two songs from the same one of these services: it cuts or echoes out instead. Transitions between different services (or to YouTube and local files) blend as usual.

> Lyra is not affiliated with, endorsed by or sponsored by Apple or Spotify. Apple Music is a trademark of Apple Inc.; Spotify is a trademark of Spotify AB. Use them for personal mixing and follow their terms of service.

## AI DJ

Press **Start AI DJ** at the top, and Lyra mixes the songs in Up next, then goes on with similar ones. **Options** beside it asks what to play, how long a mix should last, and what to do when your songs run out.

It works without an AI service. If you want an AI to choose the songs and the mixes too, open **More ▸ Settings ▸ AI DJ**, pick a provider (OpenRouter, OpenAI, Google Gemini, Groq, DeepSeek, Anthropic, a custom OpenAI-compatible address, or Ollama / LM Studio on your Mac) and save your own key.

- Only song titles, artists, genres, play counts and similar song facts go to the provider. Never audio, files or sign-ins.
- The AI DJ finds songs by searching YouTube Music with your sign-in, so its searches can appear in your YouTube search history.
- Keys are saved in the macOS Keychain on your Mac, never in a file.
- **After each update, macOS may ask once to let Lyra use a saved key.** Releases are ad-hoc signed, so macOS sees each new version as a different app. Choose **Always Allow**. Until you allow it, the AI DJ can't read the key and acts as if none is saved.

## Keyboard shortcuts

| Keys | Action |
|---|---|
| `Space` / `Shift Space` | Play / pause Deck A / Deck B |
| `[` / `]` | Move the crossfader to A / to B |
| `⌘K` or `⌘F` | Search songs |
| `1` / `2` / `Return` in the song list | Put the song on Deck A / on Deck B / in Up next |
| `⌘L` | Bigger song list / decks back |
| `⌘⇧M` | Mix now |
| `⌘⇧A` | Start / stop the AI DJ |
| `⌘⇧→` | Skip to the next song (AI DJ) |
| `⌘R` | Start / stop recording |
| `⌘,` | Settings |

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
| `LyraAgent` | The helper app: one hidden WebKit player per deck, and the silent one that reads YouTube Music songs ahead |
| `Core/`: `LyraCore` | Shared models, AI DJ and its mixing engine, song lists, settings and cue storage, IPC |
| `Core/`: `LyraDSPCore` | The real-time engine: mixer, EQ / filter / FX, local player, recorder, analysis, transitions |
| `Core/`: `LyraStyle`, `LyraStreamingAdapters` | The console's colours and control recipes as plain numbers; the helper's adapter per streaming service |

`Core/` is a separate Swift package shared with the Windows port (see [Core/README.md](Core/README.md)).

Each deck's streaming player runs in its own helper process, so Lyra can capture each deck's audio separately with a Core Audio process tap and feed it into the mixer alongside local files. The render path runs on pre-allocated buffers with no allocation, locking or disk I/O, and the platters, waveforms and meters are drawn by Core Animation so the UI stays smooth.

## License

Lyra is free software, released under the [GNU General Public License v3.0](LICENSE).
