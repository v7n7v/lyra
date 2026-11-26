# Phase D: multi-service streaming decks (Apple Music, Spotify, YouTube Music, then more)

Status: **planned**, not started. Owner: orchestrator (Claude Opus 5.5), builders: Sonnet 5.5 swarm.
Evidence: `docs/research/apple-music-integration.md` (live tests on 2026-11-26). Apple Music and Spotify both:
- played full FairPlay-protected tracks in the deck helper's WKWebView;
- were captured by the process tap with no underruns;
- held a 0.95× rate, which the live beat tracker confirmed.

## 1. What the user gets

1. **Services.**
   - A **"+" button** in the Library tab bar adds a service (Apple Music, Spotify). YouTube Music is there by default.
   - Each added service gets its own Library tab, next to YouTube Music, Local Files, Mix History and Queue.
   - Signing in happens once per service, with the user's own account. Lyra never sees the password.
2. **Browse and pick.** Each service tab is that service's web player, with these actions:
   - **Load to A / Load to B**, **Add to Queue**, and drag to a deck, as YouTube has today;
   - **Queue Playlist** for playlists and albums.
3. **Decks play any service, switching per track.** For example, Deck A plays a Spotify track while Deck B plays Apple Music, and the next queued track can be YouTube.
4. **Autopilot runs across services** in one set: Spotify → Apple Music → YouTube → local files. The same analysis and transition rules apply, plus the policy in §4 for two tracks from one service.
5. **Honest status.** Each deck shows the service logo and sign-in state. A service whose page changed shows a clear message ("Spotify's player changed; this Lyra version can't control it") instead of failing silently.

**Out of scope:**
- More than two decks.
- Offline analysis of streamed audio. It would breach the services' terms; the decks use live tracking only.
- Beat-matched blends *into* a streamed track. That default stays off (plan decision 7).
- Tidal, Deezer, SoundCloud and others. The adapter design must make each a small addition (§3.4).

## 2. Acceptance criteria (verified live, not only in tests)

| ID | Criterion |
|---|---|
| **AS1** | Sign in once per service. After a restart, the Library tab and **both** deck helpers are still signed in, with no second sign-in. |
| **AS2** | Load by ID on either deck: audio starts within **6 s** when the deck's page is already on that service, within **15 s** when the deck switches service, and reports title, artist and duration. |
| **AS3** | Transport: play and pause respond within 300 ms; seek is accurate to ±0.5 s; a rate of 0.92–1.08 holds for 60 s; player volume is forced to 1.0 (level control stays in Lyra's mixer). |
| **AS4** | Capture: no tap underruns during 10 minutes of playback per service. |
| **AS5** | Library, per service: browse and search; Load to A/B; Add to Queue; Queue Playlist (Apple Music playlists and albums, Spotify playlists and albums), validated and capped like the YouTube import. |
| **AS6** | Autopilot: a **30-minute mixed set** (at least one transition of each pair type: cross-service, same YouTube, same Spotify, same Apple Music, local) with no silence over 1 s. **Same-service transitions on Spotify and Apple Music never overlap** (§4), and nothing gets stuck on "playing on another device". |
| **AS7** | Security: <ul><li>Each helper navigates only to its service's allow-listed domains (unit tested).</li><li>Bridge messages are accepted only from the service's own origin.</li><li>Only session cookies and storage for that service's domains cross IPC.</li><li>No audio is ever written to disk.</li><li>Release entitlements are unchanged.</li></ul> |
| **AS8** | Regression: the YouTube path is unchanged (live check). All existing tests pass, with 0 warnings in debug and release. The dev test mode (`LYRA_SPIKE_SERVICE`) is removed or kept dev-only. |

## 3. Design

### 3.1 Contracts (orchestrator scaffold, frozen for the swarm round)
**`LyraCore/Streaming/StreamingService.swift`**
- `enum StreamingService: String, Codable, CaseIterable { case youtubeMusic, appleMusic, spotify }` with:
  - `displayName` and `symbolName`;
  - `homeURL` and `signInURL`;
  - `allowedDomains`, the main-frame navigation allow-list that §3.5 defines;
  - `sessionDomains`, the cookie and storage domains that may be synced over IPC;
  - `trackURL(id:)`;
  - `isValidTrackID(_:)`. YouTube: 11 chars `[A-Za-z0-9_-]`. Spotify: 22-char base62. Apple Music: catalog `^\d{1,12}$`, or library `^i\.[A-Za-z0-9]{6,40}$`.
  - `exclusiveStreaming`: true for Spotify and Apple Music (one stream per account; §4), false for YouTube Music.

**`QueueSource`** gains `case stream(service: StreamingService, trackID: String)`.
- Old `.youtube(videoID:)` values still decode, through a custom `init(from:)`, and map to `.stream(.youtubeMusic, id)`. `queue.json` written by v1.0 must load.
- `trackID` (the CueStore and analysis key):
  - YouTube keeps the bare video ID, so existing memories survive;
  - other services use the `am:`/`sp:` prefixes.

**Deck and track model:** `DeckSource` and `TrackMetadata.source` gain `.stream(service:trackID:url:)`. `.youtubeMusic(videoID:url:)` keeps decoding.

**`AgentCommand` (app → helper) changes:**
- Add `.loadTrack(service:trackID:autoPlay:startSeconds:)`. `loadYouTube` stays as a thin alias until S1 removes its callers.
- Add `.syncSession(service:cookies:storage:)`, where `storage` is `[origin: [key: value]]`. It replaces `syncCookies`.
- Add `.signIn(service:)`, which shows the helper's window on the service's sign-in page.

**`AgentEvent.playbackState` changes:** gains `service`. `videoID` is renamed `trackID`; both ends are updated in the same commit.

**`ServiceAdapter` (LyraAgent target, protocol)** turns the helper's YouTube-specific JavaScript into per-service strategies. Required members:
- `service`;
- `loadScript(trackID:autoPlay:start:)`, or a navigation followed by a script;
- `playScript`, `pauseScript`, `seekScript(seconds:)`;
- `metadataScript`, which reads `navigator.mediaSession` first and service selectors second;
- `durationFallbackScript`;
- `signedInScript`;
- `selfTestScript`, which checks that the media element and metadata are reachable, for §1.5.

### 3.2 Helper (agent) architecture
- **One helper per deck, as today.** It stays on its current service and navigates only when the next track's service differs. Autopilot's 45 s pre-roll hides the switch.
  - *Not chosen:* a warm web view per service per deck. That costs roughly 300–500 MB per web player. Revisit only if AS2's 15 s fails.
- **Media element tracker:** a document-start user script that records every created or played `audio`/`video` element, including ones never attached to the page (Spotify's). Poll, rate, volume and seek all go through `__lyraActiveMedia()`. Proven in the live test.
- **Rate:** the existing "remember and re-apply" hook, plus the controller's ≤ 2 Hz throttle. Both are already shipped.
- **Pop-ups:** a `WKUIDelegate` opens SSO pop-ups (Google, Apple, Facebook) in a child window held to the same allow-list, and closes it on completion.
- **Lifetime, IPC security, parent watcher and orphan handling:** unchanged.

### 3.3 Sessions across the Library and both decks
Three separate WebKit data stores exist: the app's Library and helpers A and B, because the bundle IDs differ to keep the deck taps apart. YouTube works today by **syncing cookies**. Apple Music very likely keeps its user token in `localStorage` as well as cookies.
- **Pre-work S0 (orchestrator, before the round):** for each service, record exactly which cookies and `localStorage` keys carry the signed-in state, then verify by copying them into a fresh helper.
- **Then:** after sign-in, the Library reads cookies, plus the listed storage keys through a page script, for `sessionDomains` only, and sends `.syncSession` to both helpers.
- **In the helper:** cookies go into its store; storage is written by a document-start script for that origin only, before the service's own scripts run.
- **Fallback, if storage sync is impossible for a service:** a one-time "Sign in on Deck A / Deck B" button runs `.signIn(service:)` in each helper.
- Tokens travel only over the existing 0600 sockets with peer-PID checks, and are never logged.

### 3.4 Adding a fourth service later (the litmus test for the design)
A new service needs:
1. a `StreamingService` case with its domains and ID rules;
2. a `ServiceAdapter`;
3. Library page scripts (ID extraction, playlist scrape);
4. one live checklist run (§6).

Nothing in the engine, the autopilot or the queue changes.

### 3.5 Domain allow-lists (initial; S0 confirms them)
| Service | Domains |
|---|---|
| YouTube Music | youtube.com, youtu.be, google.com, googleusercontent.com, gstatic.com |
| Apple Music | apple.com, mzstatic.com, apple-cloudkit.com, icloud.com, cdn-apple.com, aaplimg.com |
| Spotify | spotify.com, scdn.co, spotifycdn.com, spotifycdn.net, pscdn.co, spotify.net |
| SSO pop-ups only | accounts.google.com, appleid.apple.com, facebook.com |

## 4. Same-service transitions (Spotify and Apple Music: one stream per account)
**Assumed, and accepted by the user without a test:** starting a second stream on the same account pauses the first.

**Policy:**
- **When it applies:** `TransitionConstraints.noOverlap` is set when the outgoing and incoming tracks share an `exclusiveStreaming` service.
- **Allowed transitions:** only `.quickCut` and `.echoOut`.
- **For an echo out**, the outgoing stream is **paused at the incoming start beat**. Lyra's own echo FX keeps ringing from its delay line, so the tail lasts after the source stops. That delay line is live FX memory, not a stored copy.
- **Pre-roll:** the incoming stream can't be pre-rolled audibly while the outgoing plays on the same account. It is loaded and paused, then started at its start beat. Planner and controller both enforce this, with unit tests.

**Live check:** observe what each service actually does. If it does *not* pause the first stream, the flag can be relaxed per service.

## 5. Work packages (swarm round, Sonnet 5.5 builders in worktrees, after the orchestrator scaffold)

| Pkg | Owner files | Deliverables | Tests |
|---|---|---|---|
| **S1 helper core** | `Sources/LyraAgent/main.swift`, new `Sources/LyraAgent/YouTubeAdapter.swift` | <ul><li>The `ServiceAdapter` plumbing; the YouTube logic moved into `YouTubeAdapter` with **no behaviour change**.</li><li>Media tracker for all services; the service-switch-on-load navigation.</li><li>`.loadTrack`, `.syncSession` (cookies plus document-start storage), `.signIn`.</li><li>The pop-up `WKUIDelegate` with the allow-list; volume forced to 1.0; Media Session metadata.</li><li>The adapter self-test reported as an `AgentEvent.error` with a stable code.</li></ul> | The allow-list and session-scope helpers moved into LyraCore and unit tested. YouTube still works live (orchestrator check). |
| **S2 new adapters** | new `Sources/LyraAgent/AppleMusicAdapter.swift`, `SpotifyAdapter.swift`, `Sources/LyraCore/Streaming/ServicePageScripts.swift`, `Sources/LyraCore/Streaming/StreamImportParser.swift` (an `extension QueueImportParser`, so `QueueModel.swift` stays S4's) | <ul><li>**Apple Music load-by-ID:** the page's MusicKit instance (`MusicKit.getInstance().setQueue({ song })`, then `play()`), with a DOM fallback.</li><li>**Spotify load-by-ID:** navigate to `/track/<id>` and press its play control, with selectors centralised.</li><li>Seek through the service's own control path where setting `currentTime` on encrypted MSE stalls; verify per service.</li><li>Library page scripts for both services: track-ID extraction for Load/Add/drag, and playlist/album scraping for Queue Playlist.</li></ul> | ID validators and URL builders, and the import parser (`QueueImportParser.streamItems`) for both services' payloads, all unit tested. |
| **S3 app UI** | `LibraryDrawerView.swift` (tabs, per-service browser, bridge), new `Views/ServicesMenu.swift`, `Sources/LyraCore/StudioSettings.swift`, `DeckView.swift` (service logo, status) | <ul><li>The "+" add-service menu and per-service tabs, persisted.</li><li>A browser web view per service with the `lyra` bridge, accepting messages only from that service's origin.</li><li>The session capture and `.syncSession` fan-out.</li><li>Sign-in state and adapter-error display.</li><li>Fixed-size layout (no card size jumps).</li></ul> | UI snapshot run at 1320×840 and 1720×1100 by the orchestrator. Bridge origin checks unit tested. |
| **S4 core and autopilot** | `QueueModel.swift`, `AutopilotContracts.swift` (only the §3.1 additions), `AutopilotController.swift`, `TransitionSelector.swift`, `QueuePanelView.swift` (service icons), `StudioViewModel+Autopilot.swift` (load generalised) | <ul><li>`QueueSource.stream` with the v1.0 migration.</li><li>The host's `load` dispatches by service, with a 15 s wait on a service switch.</li><li>The §4 no-overlap policy (selector, plus the controller pausing the outgoing at the incoming start).</li><li>CueStore keys; service icons in the queue.</li></ul> | <ul><li>Migration test with a v1.0 `queue.json` fixture.</li><li>Controller tests: same-Spotify pair → never overlaps, outgoing paused at the incoming start; cross-service pair → normal policy.</li></ul> |

**File ownership is disjoint.** The scaffold commit freezes §3.1, so the four builders can work in parallel. Merge order: S1 → S2 → S4 → S3.

## 6. Orchestrator integration and live verification (after the merge)
1. **S0 result applied:** session sync verified. Sign in once in the Library; both helpers are signed in after a restart (AS1).
2. **Per-service checklist** (Apple Music, Spotify, YouTube):
   - load to A and to B, warm and with a service switch, timed (AS2);
   - play, pause, seek and rate (AS3);
   - a 10-minute capture with no underruns (AS4);
   - Library actions and Queue Playlist (AS5).
3. **30-minute mixed autopilot set,** with the log of each transition type, the same-service no-overlap behaviour and a silence detector on the master (AS6).
4. **Security review:** allow-lists, bridge origins, what crosses IPC, and a grep for disk writes of audio (AS7).
5. **Full test run** with 0 warnings; a release build without dev hooks; the README updated ("uses your own subscriptions; live playback only, nothing is recorded") (AS8).

### 6.1 Live results (2026-11-26, after the merge)

Run with dev hooks: `LYRA_QUEUE="am=697195462|One More Time:sp=6dOtVTDdiauQNBQEDOtlAB|Birds of a Feather" LYRA_AUTOPILOT_START=1`.

| Check | Result |
|---|---|
| Spotify on a deck (AS2/AS4) | **Pass.** Deck A, with helper A's existing Spotify session: title and duration (210 s) reported about 2 s after the navigation; the playhead advanced for 30+ s; the capture fed the beat tracker (105 BPM, the song's tempo). |
| Apple Music on a deck | **Blocked on sign-in.** The page's MusicKit is complete (probed: `setQueue`, `seekToTime`, `play`, version 2646.4), but helper A has no authorized Apple Music session, so nothing was queued. The deck now says so ("not signed in") instead of "player changed". |
| Split view, Apple Music and Spotify tabs | Added (1789bf8); the user still has to sign in to see it filled. |
| AS7 security | Pass: entitlements unchanged since v1.0; bridge messages origin-checked; only session domains cross IPC; the mix recorder (the only audio writer) is now refused while an Apple Music or Spotify track is on a deck, and a running recording stops when one loads. |
| AS1, AS3, AS5, AS6 | Open: they need the user signed in on both services. |

Bugs found live and fixed:
1. **Stale page reports at a service switch.** `WKWebView.url` names the new page before the old document goes away, and a late `didFinish` from the replaced page (the startup YouTube page) ran the new service's load script on the old document. The helper now acts only on the load's own `WKNavigation` and polls a stream only after it finishes. Symptoms: the deck title reverted to the previous YouTube song, and Apple Music loads never ran.
2. **Adapter error codes hidden.** The helper sends `adapter:<service>:<code>`, the app parsed `adapter:<code>`, so every deck showed "(applemusic)". The parser accepts both; `off-player` maps to a sign-in hint.
3. **Apple Music self-test** reports distinct codes (`no-musickit`, `no-player-instance`, `no-player-api`, `not-signed-in`, `no-metadata`) and finds an instance through `getInstances()` too.

## 7. Risks
| Risk | Likelihood | Mitigation |
|---|---|---|
| A service changes its page, breaking load, seek or metadata | High over time | <ul><li>Selectors live only in adapters; the self-test reports a clear error.</li><li>Media Session plus the media tracker first, with DOM selectors last.</li><li>Easy adapter updates.</li></ul> |
| Session storage can't be synced (Apple's user token) | Medium | S0 checks it before the round; the per-deck "Sign in on Deck A/B" fallback. |
| Seeking an encrypted MSE stream by `currentTime` stalls (Spotify) | Medium | Use the service's own seek path; verify live in S2/§6. |
| Two streams on one account | Assumed | §4 policy; observe live. |
| Service sign-in blocked in an embedded web view (SSO pop-up rules) | Low to medium | Pop-up delegate; email login as fallback; Safari user-agent suffix, as today. |
| Terms of service | Ongoing | Live playback only, never record or cache audio; the user's own subscription; stated in the README. |
| Memory: two web players plus the Library pages | Medium | One web view per deck; Library tabs created lazily and released when closed. |

## 8. Estimate
- **S0:** about 1 hour (orchestrator, with the user signed in).
- **Swarm round:** about 30–40 minutes of builder time.
- **Integration and live verification:** about 2 hours. It needs the user present twice: for the sign-ins (AS1), and to listen during the 30-minute set.
