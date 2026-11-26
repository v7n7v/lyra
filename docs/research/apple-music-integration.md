# Apple Music integration: options for Lyra (research, 2026-11-26)

## Constraints
- Lyra is GPL-3.0 and ships as an ad-hoc signed, hardened-runtime zip. It has no Apple Developer Program provisioning and isn't on the App Store.
- Each deck needs transport control (play, pause, seek), ideally a playback rate, and the audio samples for EQ, filters, FX and beat analysis.
- The queue and autopilot also want metadata, and ideally offline analysis.

Some claims below are marked *unconfirmed*: none of the sources checked established them.

## 1. "DJ with Apple Music" (the official integration)
- **What it is:** it launched on 2025-03-25 in djay, rekordbox 7.1+, Serato DJ Pro/Lite, Engine DJ (Denon, Numark) and RANE. Users stream the catalog inside the DJ app with their own subscription. ([MacRumors](https://www.macrumors.com/2025/03/25/dj-with-apple-music/), [Mixmag](https://mixmag.net/read/rekordbox-adds-apple-music-support-alphatheta-update-software-dj-tech))
- **Access:** there is no public SDK, entitlement or application process. Developer-forum threads asking how to get the DJ partner entitlement, or a two-deck/tempo API, have no reply from Apple ([805027](https://developer.apple.com/forums/thread/805027), [843627](https://developer.apple.com/forums/thread/843627), [783914](https://developer.apple.com/forums/thread/783914)).
- **Verdict:** a closed business partnership. It is the only path to real Apple Music decks with tempo, FX and analysis.

## 2. MusicKit for Swift (macOS)
- **Setup:** needs a paid Developer Program account and an explicit App ID with the MusicKit service, which enables automatic developer tokens. It also needs `NSAppleMusicUsageDescription` and `MusicAuthorization.request()`.
- **Ad-hoc builds:** they very likely fail, because there is no Team ID to tie the bundle ID to (*unconfirmed*). Even Developer ID builds outside the Mac App Store have an open question ([844108](https://developer.apple.com/forums/thread/844108)).
- **Players:** on macOS only `ApplicationMusicPlayer` (macOS 14+) exists, and it is a single shared instance, so one deck per process. `SystemMusicPlayer` isn't available on native macOS.
- **No audio access:** there is no PCM or sample access. Playback rate exists but is reset by `play()` and was buggy in 2021 ([687931](https://developer.apple.com/forums/thread/687931)), so it isn't usable for beatmatching.
- **Verdict:** search, library browsing and metadata. It is not a mixable deck source.

## 3. Apple Music REST API
- **Key problem:** it needs an ES256 developer token signed with the team's private key, and an open-source client can't ship that key. The workarounds are a token server, which needs a paid account and costs quota, or users bringing their own keys.
- **What it offers:** catalog metadata, artwork, ISRC and 30 s previews.
- **No-key alternative:** the iTunes Search API needs no key and returns artwork, duration and preview URLs, at about 20 calls/min ([terms](https://performance-partners.apple.com/search-api)). Its terms limit previews to store promotion, so they can't be decoded for analysis or mixing.

## 4. iTunesLibrary (`ITLibrary`): shippable today
- **Status:** it still ships, and the framework is present on this Mac (macOS 27.2). It is read-only.
- **Permission:** it requires `NSAppleMusicUsageDescription`, or the app is terminated on access. The TCC service is `kTCCServiceMediaLibrary` ([ITLibrary](https://developer.apple.com/documentation/ituneslibrary/itlibrary), [767160](https://developer.apple.com/forums/thread/767160)).
- **Prompts:** with ad-hoc signing, TCC matches the cdhash, so users will likely be re-prompted after each update (*unconfirmed*).
- **What it exposes:** all playlists and items, with title, artist, album, `totalTime`, `beatsPerMinute`, artwork, `location`, `isDRMProtected`, `isCloud` and `locationType`.
- **Playable (with `AVAudioFile`):**
  - ripped or imported MP3/AAC/ALAC/WAV;
  - purchased iTunes Plus AAC.
- **Not playable:**
  - Apple Music subscription downloads, which are FairPlay-protected ([84902](https://developer.apple.com/forums/thread/84902));
  - cloud-only items.
- **Lyra feature:** an "Apple Music Library" tab that lists Music.app playlists. DRM-free local tracks load onto the local decks with full analysis, sync, FX and autopilot; protected and cloud-only tracks are greyed out. A playlist can be queued whole.

## 5. Scripting Music.app and tapping its audio
- **Control:** Music's scripting dictionary has play, pause, a read/write `player position`, `current track` and duration. It needs the Apple Events entitlement and Automation consent.
- **Limits:** there is one Music app, so this gives one deck. There is no rate control, and seeking is coarse.
- **Capture:** no evidence was found that process taps silence FairPlay audio. Whether this works on macOS 26/27 is *unconfirmed* and needs a spike.
- **Terms:** the [Apple Media Services Terms](https://www.apple.com/legal/internet-services/itunes/us/terms.html) limit use to personal, noncommercial purposes and forbid reproducing Content or circumventing its security technology. Re-mixing live is a grey area; caching or offline analysis is very likely a breach. Public DJ use also needs a performance licence.
- **Verdict:** weak on both technical and legal grounds. At most an experimental, off-by-default option.

## 6. Other paths
- **MusicKit JS / music.apple.com in a WKWebView helper** (as Lyra does for YouTube):
  - It needs FairPlay EME. WKWebView support on macOS is *unconfirmed*, and Electron fails ([825925](https://developer.apple.com/forums/thread/825925)).
  - Embedding MusicKit JS on your own page needs a developer token (the same key problem as section 3).
  - This route has the same terms caveats as section 5.
- **ShazamKit:** identifies tracks on YouTube or tapped decks to fill in metadata. Catalog matching needs the ShazamKit service on an App ID, so a paid account.

## Recommendation
| Tier | Ship | Value |
|---|---|---|
| Now (no Apple account) | **iTunesLibrary playlist import + DRM-free local playback**, with protected/cloud tracks greyed out | High: the user's real Music library and playlists, fully mixable. Low risk. |
| Now | iTunes Search API for queue metadata and artwork (no previews) | Medium |
| Paid Developer account | MusicKit catalog/library search for metadata; ShazamKit identification | Medium. Needs Developer ID signing instead of ad-hoc. |
| Apple partnership only | Real Apple Music streaming decks with tempo, FX and analysis | The only route to parity with djay or Serato; there is no public process. |

## Update: live test of web players as decks (2026-11-26)
The YouTube approach (a hidden web view per deck, signed in as the user, captured with a process tap) was tested against the real services. The test used `LYRA_SPIKE_SERVICE=applemusic|spotify` in dev builds, with the user signed in to their own accounts.

| Check | Apple Music (music.apple.com) | Spotify (open.spotify.com) |
|---|---|---|
| Copy protection in WKWebView | FairPlay `com.apple.fps` 1.0–3.0 ✅. Widevine ✗ (unused). | Same: Spotify uses FairPlay here ✅ (`encrypted: true`). |
| Full tracks, not previews | ✅ 1:59 track, streamed from `aod-ssl.itunes.apple.com` | ✅ 2:58 track ("luther") |
| Media element | `<audio>` in the page | `<video>` **not in the page**: found by a document-start script that records every created or played media element |
| Process-tap capture | ✅ no underruns while playing | ✅ no underruns while playing (27 while idle on the login page; harmless) |
| Playback rate 0.95× | ✅ held. Live tracker 108.2 → 102.5 BPM | ✅ held. Live tracker 138 ↔ 131.1 BPM |
| Now-playing metadata | `navigator.mediaSession.metadata` | `navigator.mediaSession.metadata` |

**Conclusion:** both services can drive Lyra decks the same way YouTube Music does. They share the same limits: no offline analysis (live tracking only), and beat-matched blends into them are off by default (plan decision 7).

**Notes for the real integration:**
- Set the player volume to 1.0 (Apple Music's was 0.5).
- Read title and artist from Media Session.
- Find the media element with the document-start tracker, not DOM queries.
- Sign-in pop-ups (Google, Apple, Facebook SSO) need a `WKUIDelegate`. Email login works without one.
- The terms caveat from section 5 applies equally to every web-player deck: live use only, never record, cache or offline-analyse the audio.
