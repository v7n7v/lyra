# Security

## Reporting a vulnerability

Please report security issues **privately** through GitHub: open the repository's
**Security** tab and choose **Report a vulnerability**. Please don't open a public issue
for anything security-related. You'll get an acknowledgement as soon as possible, and a
fix will be prepared before any details are made public.

## Security model

Lyra is a local desktop app. It has no server, no Lyra accounts and no telemetry.

**Process layout.** `Lyra.app` launches two helper apps (`LyraAgentA`, `LyraAgentB`), one per
deck. Each helper hosts a WebKit player for the streaming service its deck is playing:
YouTube Music, Apple Music or Spotify. Lyra captures only those helpers' audio through
Core Audio process taps. A third helper (`LyraAgentScan`) reads YouTube Music songs ahead: it
plays them once, silently, in a hidden page, listens to that page through a tap of its own, and
sends the app the finished waveform, beat and key. It never sends or stores audio. It runs only
while there is a song to read, and **Settings ▸ Read songs ahead** turns it off.

**App ↔ helper IPC.** This channel carries streaming session cookies and web storage, so:
- sockets live in `$TMPDIR/lyra-ipc` (the per-user private temp folder, mode `0700`), never in `/tmp`
- socket files are owner-only (`0600`)
- the app accepts a connection only from the same user (`getpeereid`) **and** from the PID of the helper it just launched (`LOCAL_PEERPID`); helpers only connect to a server owned by the same user
- a helper gets only one service's session: cookies on that service's session domains
  (YouTube Music: `youtube.com`, `google.com`; Apple Music: `apple.com`; Spotify: `spotify.com`)
  and `localStorage` for that service's player origin (`music.youtube.com`, `music.apple.com`
  or `open.spotify.com`). Nothing else crosses IPC. Cookie and storage values are never logged.
- the read-ahead helper has no socket: it talks to the app over its own standard input and output.
  It starts signed out. Only when YouTube Music does not play for a signed-out page, and you are
  signed in, does it get the YouTube Music cookies; it keeps them in memory.

**Helpers.**
- Main-frame navigation is limited to the current service's `https` allow-list. Single sign-on
  providers (Google, Apple, Facebook) are allowed only during sign-in. Other navigations are cancelled.
- Pop-ups exist only for sign-in, while the helper window is visible, at most two at a time.
- Track IDs are validated per service before use (for example `[A-Za-z0-9_-]{11}` for YouTube).
- Helpers exit as soon as the Lyra process ends, including a crash or force-quit. Lyra also stops any orphaned helpers at launch.

**Library browsers.** The YouTube Music, Apple Music and Spotify panes in the Library hold
navigation and sign-in pop-ups to the same allow-lists. Their JavaScript bridge only accepts messages from the main
frame of the service's own `https` player origin, and every field is validated: track IDs,
text length, artwork URLs (`https` only, no credentials, at most 2048 characters) and copied
links (`https` on the service's allow-list). A dropped `lyra://load` link goes through the same checks.

**AI DJ.** The AI DJ is optional. Nothing goes to an AI provider until you choose one in
Settings ▸ AI DJ and save a key (or pick a local server). Once one is set up, Lyra
checks the connection when it starts and when you change the settings.
- Requests go over `https` to the provider you configure: OpenRouter, OpenAI, Google Gemini,
  Groq, DeepSeek, Anthropic, or a custom OpenAI-compatible address. Plain `http` is accepted
  only for `localhost`, `127.0.0.1` and `::1`, which is how Ollama and LM Studio on your Mac are reached.
- What is sent: song titles, artists, years, YouTube video IDs, genre tags, play, view and like
  counts, rough tempo and energy estimates, the genre and options you chose for the set, the
  optional vibe text you type, and your recent feedback on songs. Never audio, files or sign-ins.
- Optional popularity lookups: with a Last.fm key, Lyra asks Last.fm (`ws.audioscrobbler.com`)
  about artist and track names and genre tags. With a YouTube Data API v3 key, it asks
  `www.googleapis.com` for video statistics, and searches there when the page search finds nothing.
- To find songs, the AI DJ loads `music.youtube.com/search` in an off-screen web view that shares
  the Library's sign-in. It is held to the YouTube Music allow-list and has no message handler.
  Because it uses your YouTube Music session, AI DJ searches can appear in your YouTube search history.
- API keys (AI provider, Last.fm, YouTube Data API) are stored in the macOS Keychain
  (service `com.glassdeck.studio.ai`, this device only, never synced). They are never shown
  again, written to a file, logged or put in an error message.

**Learn Lyra.** The lesson narration is pre-recorded audio shipped inside the app. Playing it
makes no network request.

**Casting.**
- The live mix is served over plain HTTP on the local network, because Cast receivers require it.
- The stream path holds a random 128-bit token per session, and every other request gets `404`.
- Cast V2 control uses TLS. Cast devices present self-signed certificates, so they can't be validated against a public CA.

**Build.**
- Hardened runtime. The only entitlement is `com.apple.security.device.audio-input`.
- App Transport Security is on; only local networking is allowed over plain HTTP. That exception
  is for Cast; artwork and every other web request use `https`.
- Debug-only test hooks are compiled out of release builds.
- Public releases are ad-hoc signed, so no personal signing identity is embedded. They aren't
  notarized, which is why macOS asks for confirmation on first launch. Because the signature
  changes with each release, macOS may ask once after an update before Lyra can read its saved
  Keychain keys again. Choose **Always Allow**.

## Supported versions

Security fixes go into the latest release.
