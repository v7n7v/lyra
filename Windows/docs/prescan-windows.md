# Stream pre-scan on Windows: design

Design only, no code. Written 2026-11-29 on `windows/p1-audio`, against the Mac pre-scan on `origin/main` at 3dbd02b. To be built after the `Core/` split ([status.md](status.md), step 2).

Read-only sources on the Mac side: `Sources/LyraCore/Streaming/PreScan.swift`, `Sources/LyraApp/State/StudioViewModel+PreScan.swift`, the gate in `Sources/LyraDSP/DualDeckAudioEngine.swift`, the time scale in `LiveWaveformCapture.swift` / `LiveBeatTracker.swift` / `LiveKeyEnergyAnalyzer.swift`, and `Sources/LyraAgent/main.swift`. Nothing was run: this is a reading of code, not a measurement. Where a Windows fact is unmeasured it is marked "to verify".

## 1. What the Mac does, in one paragraph

A streaming song cued on a deck that is not on air is played once by that deck's own helper at 2x with pitch preserved, from the start. An engine gate keeps the deck out of master, cue, recording and cast the whole time, while the live learners (waveform, beat tracker, key and energy) keep hearing it through the deck's tap. The learners place what they hear by song time, taken from the time the helper reports, so 2x lands correctly. When the scan ends, the helper goes back to 1x, seeks to where the deck was cued and pauses, and the gate lifts only after the helper reports that it is paused there. The decisions are pure value types in LyraCore (`PreScanPolicy`, `PreScanRateCheck`, `PreScanSession`); `StudioViewModel+PreScan.swift` samples app state and carries the commands out. On Windows the LyraCore half is reused unchanged; the work is the helper, the capture, the app glue and the safety rules.

## 2. The Windows stack the scan runs on

```
YouTube Music page (WebView2 helper, one per deck)
  <video> at playbackRate 2, preservesPitch true
    -> createMediaElementSource -> mix -> AudioWorklet 'lyra-tap' -> GainNode(0) -> destination
       (silent at the speakers; the worklet posts 512-frame blocks)
    -> page ring (shared buffer the host posted; writer = page JS, read cursor = helper's drain thread)
    -> shared-memory ring Local\Lyra-DeckAudio-<A|B>-<appPID> (writer = helper drain thread, 5 ms tick)
    -> app reader thread (lyra_deckaudio_reader, own read cursor) -> deck tap ring (SPSC, 2 s)
    -> DualDeckAudioEngine: DriftCompensatedReader -> live learners -> [gate] -> mixer -> WindowsOutputEngine (WASAPI)
```

Three rings, three read cursors, each owned by a different thread or process. That matters for `discardTapBacklog` (section 5.4).

Two facts make the scan safer on Windows than on the Mac in one respect and riskier in another:

- Safer: the page is silent at the device by construction, not by a tap flag. The Mac relies on the process tap's `mutedWhenTapped`, which does not hold during a re-attach (that is why `preScanQuietBeforeRetap` exists). On Windows the element feeds a gain node of 0, so a re-tap cannot leak the helper to the speakers.
- Riskier: the silence only holds while the element is actually wired into the in-page graph. If the element plays directly (the page could not be tapped, the tap was switched off for the tab, the graph failed, or the media is protected) a scan at 2x would be audible to the audience, and the engine gate cannot stop that, because the gate only controls what reaches the mix. The Mac cannot get into this state, so `PreScanPolicy` has no condition for it. Section 3 adds one.

## 3. Eligibility on Windows (the part with no Mac equivalent)

A scan runs only when the helper's sound is positively known to go through the in-page graph.

1. **Service is YouTube Music.** Decide this from `track.source.streamingService`, before anything else, and never from the DRM detection. Reason: the page reports protected media only after the element has played and set its media keys. A cued Spotify deck has not done that, so it still looks like "not DRM". A scan started on it would play at 2x straight to the speakers. So Spotify and Apple Music are excluded by service, full stop (section 6).
2. **The deck's capture is the in-page source.** `ProcessTapCapture.activeSource == .inPage` and `deckAudioStatus.mode == 1` (in-page capture live) with `tapSources >= 1`. Never `.loopback` (in that mode the page element plays at the speakers and loopback only copies it) and never `.none`.
3. **The element is already wired before the scan plays it.** In the page script the element is wired when it is first played (the `play` hook calls `consider(el)` before the real `play()`, so the first sample is already silent at the device), or by the 200 ms poll. For a cued deck that has never played in this page, `mode` is 0 (none), so condition 2 cannot be confirmed in advance. Proposed small helper change: for YouTube Music (never EME), after a load settles the helper calls a new `window.__lyraTap.prepare()` that runs `consider()` on the media element without playing. Then `mode` becomes 1 while the deck is still paused, and the app can gate the start on it. Without this change the fallback is to accept the first-play wiring and rely on abort rule 5 below; I recommend the change.
4. The tap must not have been switched off for the tab (`tapOff` in session storage; shows as mode 3 with detail "tapoff").

Abort rules added for Windows (all end the scan through the normal restore, which pauses the helper first):

5. **Source or mode change.** `activeSource` leaves `.inPage`, or the mode leaves 1: `.tapLost`. Pause at once. (A switch to loopback during a scan would also feed the learners the silent page output, so the scan would learn silence.)
6. **Capture integrity.** If the app reader's `overruns` or the helper's `dropped` counter rises, or `tapStreamStats` shows a resync or underrun, during `.scanning`: treat as a gap. Audio is missing, so the tap clock no longer matches the song clock. Use the existing hold plus `restartAnalysers` path (a hold of at least 3 s restarts the analysers; for a short gap add an explicit hold), or end as `.stalled` if it repeats. The Mac tap has equivalent counters, but the Windows chain has two more hand-offs (page main thread, shared memory) that can drop.
7. **No sound after play.** If the element reports playing for 1.5 s and the in-page `blocks` counter has not advanced, pause (the page's own silence check waits 4 s, too long for a scan).

## 4. Mapping `PreScanCommand` to Windows

| Command | Mac | Windows |
|---|---|---|
| `gate(Bool)` | `engine.setPreScanGate` | Same call, same shared code (section 5.2). Nothing Windows-specific. |
| `pinPitch` | `.setKeyLock(true)` to the helper | Same IPC command. The Windows helper has `setKeyLock`, `keyLockAssertJS` (sets `preservesPitch` and `webkitPreservesPitch`), a load/rate/playing/loadedmetadata re-assert hook and a 1 s re-push from the poll (`DeckAgent+Commands.swift`). Already in place. |
| `restorePitch` | `.setKeyLock(keyLockWasSet ? keyLockEnabled : true)` | Same. `keyLockWasSet` exists on Windows (`keyLockState.touched`). |
| `setRate(Double)` | `.setPlaybackRate` | Same IPC. The Windows helper has the same page hook (`window.__lyraRate`, `ratechange` listener) and the poll re-sends `desiredPlaybackRate` when the element disagrees (`DeckAgent+Polling.swift`). Section 5.1. |
| `seek(Double)` | `.seek(seconds:)` | Same IPC. Windows helper change: after a seek, `scheduleImmediateStatePoll()` (the Mac added this in round 2 so the report of where the seek landed is never swallowed by the "report only on change" rule). Section 7, item 7. |
| `play` / `pause` | `.play` / `.pause` | Same IPC. `performPlay` sets `pendingAutoPlay` and clears the cue guard; `performPause` clears `pendingAutoPlay`; both queue an immediate poll 80 ms later. Matches the Mac timing the session's 0.12 s minimum assumes. |
| `setTimeScale(Double)` | `engine.setLiveAnalysisTimeScale` + reset waveform cursors | Same shared engine call. Section 5.3. |
| `persist` | `persistPreScan` | Port of `persistPreScan` and `persistLearnedWaveformIfNeeded`: shared types (`WaveformStreamLearner`, `CueStore`, `AnalysisService`), Windows copies of the view model. No platform code. |
| `requestReport` | `.requestState` | Same IPC. Windows helper clears the signature and polls at once. |
| `discardTapBacklog` | `engine.discardTapBacklog` (render thread drops the tap ring and resets the drift reader) | Shared engine call covers the tap ring; plus a flush of the app-side shared-memory reader. Section 5.4. |
| `restartAnalysers` | `engine.restartLiveBeatAndKeyEnergy` | Same shared engine call. |

## 5. The Windows-specific topics

### 5.1 playbackRate 2 with preservesPitch pinned

What the helper does is already the Mac's logic, ported: `setPlaybackRate` remembers the wanted rate in `window.__lyraRate`, hooks the element's `ratechange` once (`__lyraRateHook`) and puts the rate back whenever the player resets it, and the poll compares the element's rate to `desiredPlaybackRate` and re-sends. `setKeyLock(true)` does the same for `preservesPitch`, and its hook also fires on `loadstart`, `loadedmetadata`, `playing` and `ratechange`.

Will Chromium (WebView2) allow it on YouTube's MSE player? Expected yes, to verify live:
- Setting `playbackRate` on the element is what browser extensions do on YouTube; YouTube's own UI offers 2x, so the player accepts it. The player does reset the rate on some events (a new load, an ad), which is exactly what the `ratechange` hook and the poll cover.
- `preservesPitch` defaults to true in Chromium, and `webkitPreservesPitch` is accepted as an alias. The pin is mostly insurance against the page or an earlier user key-lock-off setting leaving it false.
- Chromium time-stretches (WSOLA-style) and, to my knowledge, mutes audio only at extreme rates, far from 2x. Not confirmed here.
- The stretch happens upstream of `createMediaElementSource`, so the worklet receives the stretched audio. The helper's own comment says the element's `volume`, `muted`, `playbackRate` and `preservesPitch` all apply upstream of the source node.

The design does not depend on any of that being true, because the Mac's `PreScanRateCheck` measures what actually plays: song time must advance 2x (within 12 %) for 3 s of steady playing. If the page plays at about 1x the session scans at 1x (`notHonoured`, time scale 1, longer budget); if neither it gives up after 12 s (`rateUnstable`). Open point: Chromium's stretch quality at 2x differs from WebKit's, so the beat tracker's onset detection and the key estimate could differ from a 1x live listen. To measure in the live check (section 9).

An ad plays in the same element; the helper now leaves the ad's rate (and key lock) alone and re-applies the wanted ones when the song resumes (section 6), as the Mac round 2 does.

### 5.2 The gate in the output path

Where Windows plugs in: nowhere new. `DualDeckAudioEngine.renderMaster` is shared code and calls `fillDeck`; `WindowsOutputEngine` is only the WASAPI stand-in for `AVAudioEngine` that calls the engine's render handler (see its header). So the round-2 gate works on Windows as soon as the Windows app builds the post-merge engine. What it does, from the Mac code:

- The gate flags (`preScanGateA/B`, `preScanDiscardA/B`) are `Atomic<Bool>` read once per render callback. `Synchronization` is already used on this branch (`WindowsOutputEngine` imports it), so nothing new for the Windows toolchain.
- `fillDeck` reads the tap ring and feeds the beat tracker, loudness, key/energy and waveform capture first, then, if gated, zeroes the buffer and skips trim, EQ, filter and FX. The gain and the headphone-cue flag are zeroed too. So master, headphone cue, the recorder and the Cast stream (all fed from the mixed master in the shared engine; to verify on Windows) carry nothing from a gated deck, and no effect tail can carry scanned audio past the gate.
- The release ramps in over 5 ms. A pending `discardTapBacklog` is handled before the gate is read.

The in-page capture already keeps the page silent at the device, so the gate only has to keep the scan out of the mix. Verify on Windows, not assume: a gated deck must read zero on the master, on the cue endpoint, in a recording and on the Cast stream, with `EndpointLoopbackProbe` (already in `DeckAudioStream+Windows.swift`) as the independent witness for the speakers.

Needs from the Mac side after the merge: the shared `DualDeckAudioEngine` has no public way to read a deck's capture source or the in-page status (the Windows `ProcessTapCapture.activeSource` and `deckAudioStatus` are public, but the engine's `tapCapture` is internal). Eligibility rules 2 and 5 need an accessor. Smallest option: a Windows-only extension in the Windows package that reads through an internal-visible seam, or one added line in the shared engine, `public func tapCaptureInfo(for:)`, to be listed in [shared-edits.md](shared-edits.md). It is a shared edit, so it goes to the Mac session (question 3).

### 5.3 The 2x time scale in the capture

The question: does the shared analysers' 2x handling work on the in-page ring's samples exactly as on the Mac tap?

What the analysers assume, from the Mac code:
- `LiveWaveformCapture.setTimeScale(scale)`: columns are cut every 1/150 s of song, that is 150 x scale columns per second of tap audio. It restarts the measurement.
- `LiveBeatTracker.setTimeScale(scale)`: the onset history stays on the tap clock (512-frame hops), and the analysis reads it at the song hop rate, so the 70 to 180 BPM search sees the song's own tempo. The published tempo is in playing time (song tempo x scale), which `AnalysisService` divides by the deck's rate.
- `LiveKeyEnergyAnalyzer`: nothing depends on real time; it holds two minutes of song in its one minute of audio; `analyzedSeconds` stays in tap seconds.

What the in-page ring carries: the worklet pulls the element's output at the context rate, so the ring holds 48 000 frames per wall second, each frame a moment of the 2x-stretched audio. That is the same thing the Mac tap delivers (real-time samples of the helper's output, which plays at 2x). Both feed `tapRing`, then the same `DriftCompensatedReader`, then the same learners. So the analysers see identical input in nature and the time scale applies identically. Three Windows differences to check, none a change of method:

1. Sample rate. The context is requested at 48 kHz; if the page falls back to the device rate the helper resamples to 48 kHz first. Both are real-time ratios, so the time scale is unaffected.
2. Latency. The Windows chain (worklet 512-frame blocks, page main thread, 5 ms drain, shared memory, reader thread, 20 ms tap backlog) is probably longer than the Mac tap's. A constant wall delay L means the audio drained now belongs to song time `now - scale x L`. At 2x the offset doubles versus 1x live play (for L of 50 ms: 100 ms of song). The learning clock is the reported song time extrapolated, with no latency term. For waveform columns a 0.1 s offset is a few pixels; for the stored beat-grid phase it is not negligible. Measured, see section 11 (about 8 ms at 1x and 14 ms at 2x to the tap ring, 31 and 34 ms to the reader's output). To confirm end to end: learn the same song live at 1x and by scan, compare the stored first-beat offset; if they differ by more than a few ms, subtract `scale x L` (L measured once with a click track) in the Windows clock. Open question 4 asks whether the Mac compensates.
3. Gaps. A dropped block shifts everything after it. Eligibility rule 6 covers it.

Clock drift (page's output clock against the engine's WASAPI clock) is absorbed by `DriftCompensatedReader` within 0.5 %, as on the Mac. Fine at 2x: the ratio is between tap clock and engine clock, which is independent of the song rate.

### 5.4 `discardTapBacklog`

Purpose on the Mac: when the gate lifts on a paused helper, drop the roughly 20 ms of scan audio still queued between the tap and the deck so none of it follows the gate out.

On Windows there are three places audio can wait, and each cursor belongs to a different owner, so the discard is three separate steps and nothing may touch another owner's index:

| Ring | Writer | Read cursor owner | Discard |
|---|---|---|---|
| Deck tap ring (SPSC, 2 s) + `DriftCompensatedReader` | app reader thread | engine render thread | Shared `discardTapBacklog`: on the next render callback the render thread drops `availableToReadFrames` and resets the drift reader. No change. |
| Shared-memory ring | helper drain thread | app reader thread (`lyra_deckaudio_reader`) | New: ask the reader thread to move its cursor to the write index. The reader already does exactly that when it is re-enabled (`was_enabled` edge) or after an epoch change. Add a flush flag (`lyra_deckaudio_reader_flush`) that the thread consumes. Zero-C fallback: `set_enabled(0)`, `quiesce`, `set_enabled(1)`; a short gap in delivery while the helper is paused costs nothing. Call it before `discardTapBacklog` so the tap ring is dropped after the shared ring stopped feeding it. |
| Page ring | page JS (`wpos`, published as `writeIndex`) | helper drain thread (`readIndex`, private) | Nothing. It holds at most one 5 ms drain tick plus the worklet's 512-frame block (10.7 ms), all of it older than the paused report by the time the gate lifts. |

Write index semantics to respect: the page ring's `writeIndex` is a free-running 32-bit counter the page publishes from its own local `wpos` after each block; the page never reads it back. So the host (or the app) must never "clear" the ring by resetting `writeIndex` or the page ring, because the page would overwrite it with its own `wpos` on the next block. The only discard is moving a reader's cursor up to the writer's index, which is what the drain thread does at attach or after an epoch change. Do not use `lyra_deckaudio_page_reset` for this: it zeroes `attach` and `mode`, and the supervisor would read "not in-page" and switch to loopback.

Also note `ProcessTapCapture.startTapping` begins with `stop()`, which clears the tap ring from the capture side. A re-tap during a scan therefore also drops audio. Section 5.5 makes the scan stop first, as on the Mac, so it is not a new case.

The gate lift is already ordered after the helper's own paused report, which arrives at least one poll (120 ms) after the pause; that is longer than the whole pipeline. The discard is belt and braces, as on the Mac.

### 5.5 Re-tap, handshake and the helper-restart paths

`PreScanPolicy.retapDecision` and `preScanQuietBeforeRetap` exist because on the Mac the re-attach leaves a gap where the helper is audible. On Windows there is no such gap (the page is silent anyway). Port them anyway but simplified: a re-tap while a scan runs stops the scan first with `.tapLost` (the re-tap clears the tap ring and the learners would see a gap), and does not need to wait for the helper to report paused before proceeding. Keeping the Mac function as is would also work (it waits at most 10 s) but costs a delay for nothing. The Windows view model's handshake (`performSingleDeckHandshake`) is "attach to the root PID", with no pulse and no search, so nothing in the scan depends on it except the call site.

`preScanHelperRestarted` (a new helper has no media) and `preScanShutdown` are platform-neutral and port as they are. On Windows a helper crash also drops the named shared-memory reader's stream (`epoch` bump); `endImmediately` already puts the learners back to 1x and lifts the gate, and the epoch change resets the reader on its own.

## 6. Ads

How the Mac decides, after round 2 (`Sources/LyraAgent/main.swift`): there is no "ad" bit in the IPC. The helper reads YouTube's own marker, the player element classes `ad-showing` / `ad-interrupting` on `#movie_player`, and while an ad plays it reports the song's last known time and duration instead of the ad's. The app then sees song time stand still, and the session reacts to that: `.scanning` stalls after 1.2 s into `.holding` (learning clock nil, nothing is placed), `playing` with song time moving again resumes it, and a hold of at least 3 s (or a jump back of the song time) restarts the beat tracker and the key/energy analyser (`restartAnalysers`) so ad audio does not shape the grid or the key. The end-hold (the helper pauses the song 0.3 s before its end so autoplay never starts the next one) skips ads, otherwise a pre-roll would freeze 0.3 s before its end and the song would never start.

Status: done in the Windows helper (`DeckAgent+Polling.swift`, `DeckAgent+Commands.swift`), same shape as the Mac fix. The poll reads `ad` (`#movie_player` has `ad-showing` or `ad-interrupting`) and, while it is true, reports the song's last known time and duration (0 until a song has reported one: never the ad's), and the WANTED rate (so the app does not keep re-sending it). During an ad the `ratechange` hook, the rate set right after `setPlaybackRate`, the key-lock assert and the poll's rate re-assert leave the ad's element alone; when the song is back the wanted rate and key lock are re-applied at once. `seek` triggers an immediate state poll. The shared `AgentEvent.playbackState` has no `ad` field on this branch (round 2 is not merged here), so the flag stays internal to the helper (`DeckAgent.youtubeAdShowing`); the app still sees an ad only as song time standing still. Tests: `AdParityTests` (a fake `#movie_player` page that swaps a song and an ad source on one element, resets the element's rate on each swap like YouTube, and publishes what the element really has in `document.title`). The signal is the same on both systems (it is the page's DOM), so no per-platform logic.

Pre-roll before the scan starts. Gap in the Mac code that Windows inherits: while a pre-roll plays at load, `youtubeLastDuration` is still 0, so the helper reports the ad's duration (`isAd && lastDuration > 0 ? lastDuration : duration`). The app's start check wants `duration >= 20`, a settled load of 5 s and a report; a 30 s ad would pass it with the ad's length, and the scan would start while the ad plays. The session corrects the duration from later reports, so it is not a disaster, but the first 30 s hold. Windows fix, helper only: during an ad with no known song duration, report duration 0 (so `loadSettled` stays false until the song is there). Open question 2.

What the scan must not analyse: ad audio. The learners are fed ad audio regardless (the ad plays in the same element and goes through the same tap); the protection is that nothing is placed while held (no clock), and the analysers restart after a long enough hold. A very short ad (under 3 s, under the stall limit) would leak into the key estimate; the Mac has the same limit.

## 7. What `PreScanSession` / `StudioViewModel+PreScan` assume that is macOS

| Item | Where | On Windows |
|---|---|---|
| CoreAudio process objects, `mutedWhenTapped` | "The deck's process tap is running (its mutedWhenTapped keeps the helper off the device)" in `PreScanConditions.tapActive`; the whole `retapDecision` | Replaced by eligibility rules 2 to 5 (section 3): positive confirmation that the helper is silent by construction. `tapActive` alone would be wrong: on Windows the capture runs for a paused Spotify deck too. |
| WebKit GPU processes, the WebAudio handshake pulse | `preScanQuietBeforeRetap` is called from the retap path in `StudioViewModel.swift` (line 2098 on main) | No GPU-process search on Windows (attach to the root PID). Keep the call site, simplified (5.5). |
| `CACurrentMediaTime` | all session timing | Already used throughout the Windows view model. |
| Timing: a load is "settled" after 5 s because the helper's cue guard after a paused load lasts 4 to 4.5 s | `preScanLoadSettleSeconds` | The Windows helper has the same guards (4.5 s and 4.0 s in `DeckAgent+Commands.swift`). Same constant. |
| Timing: the report after a pause arrives about 80 ms later | `restoreMinimumSeconds` 0.12, `scheduleImmediateStatePoll` | Windows uses 80 ms for the immediate poll and 120 ms for the regular poll. Same shape. WebView2's script completion goes through the helper's message loop: to measure the real latency in the live check. |
| Reports only on change | session relies on the helper re-sending on `requestState` | Windows `requestState` clears the signature, same. The `seek` fix (item 7 below) is also needed. |
| Helper-side report of the ad | section 6 | To port. |
| The report's track id | `videoID` equals the raw video id | Windows helper reports the same `videoID` from the page URL, with the `youtubeExpectedVideoID` autoplay backstop. Same. |
| `isStreamingDeck` for Spotify and Apple Music | the Mac scans them | Windows: never (section 3 rule 1, section 8). Add as a start condition in the Windows conditions builder. |
| `PreScanRetapTests` reads `StudioViewModel.swift` as text | shared-edits.md | Stays in the Mac package; a Windows equivalent is in the checklist. |
| Mac-only view model APIs | `engine.isTapActive`, `liveMasterParams`, `liveDeckChannelParams`, `CrossfaderMath` | Present in the shared engine and in the Windows copy of the view model (the Windows view model is a copy of the Mac one; confirm names when porting). |

Also in the helper, port from the Mac round-2 diff (`git diff 6abfd6ec origin/main -- Sources/LyraAgent/main.swift`, three hunks): (1) the end-hold ad guard (Windows has it); (2) the `ad` flag and song-time reporting during an ad (missing); (3) `scheduleImmediateStatePoll()` after `.seek` (missing). The title regex change is already on Windows. No new IPC command was added in `Models.swift` between the merge base and 3dbd02b; the scan uses only `setKeyLock`, `setPlaybackRate`, `seek`, `play`, `pause` and `requestState`.

## 8. DRM services (Spotify and Apple Music): no pre-scan on Windows

The session's behaviour: it never starts, silently. Concretely:

- `PreScanConditions.isStreamingDeck` is computed as `service == .youtubeMusic && !localMode`. The deck's start decision then returns `.blocked(.notStreaming)` and nothing else happens: no gate, no rate change, no status chip, no error line. (The Mac scans these services; on Windows the block reason is a platform decision and should be documented in the deck's code, not shown to the user.)
- The "Scan upcoming streams" setting stays on and means YouTube Music only on Windows. Its description in Settings must say so; `drm-streaming-limits.md` already says pre-scan skips these decks without an error.
- The AI DJ's early-load window (`autopilot.streamScanPrerollSeconds`, 240 s on the Mac) should be set only when the next queued track is a YouTube Music track, otherwise a Spotify track is loaded four minutes early for nothing.
- Do not read the DRM mode to decide: see section 3, rule 1. The DRM detection stays a second line of defence for a deck whose service was mis-keyed. The pre-scan block never relies on it.
- Hard safety net: if a deck that is gated ever reports mode DRM or 3 (unavailable), the session ends at once with `.tapLost`. The restore pauses the helper first. It is the same abort as rule 5.

## 9. Implementation checklist (after the split)

Files to touch (paths as in the current layout; after the split they are in `Windows/Sources/...` under the same names):

1. Windows `LyraWinAppModel/State/StudioViewModel+PreScan.swift`: new, a port of the Mac file with the changes in sections 3, 5.4, 5.5 and 8. Keep one `PreScanCoordinator` per app.
2. `StudioViewModel.swift` (Windows copy): the call sites the Mac file lists: `preScan` coordinator and `preScanProgress` property; `preScanShutdown`; `preScanHelperRestarted` on `.ready`; `preScanHandlesReport` at the top of the playback-state handler (before the deck is touched); `preScanMixerChanged` after fader, cue and crossfader changes; `preScanInterrupt` in play, seek, tempo, cue, and the three load paths; `preScanQuietBeforeRetap` before a re-tap; `preScanTick` in the telemetry loop; `preScanOwnsDeck` in the telemetry guard that overwrites `isPlaying` for stream decks.
3. `+Autopilot.swift`: `analysisService.trackPositionProvider` and `trackRateProvider` use the scan clock; the AI DJ's re-cue calls `preScanRetarget` / `preScanInterrupt(.aiDJTransition)`.
4. `+KeyLock.swift`: skip a deck whose scan is running when re-applying the user's key lock.
5. `+WaveformData.swift`: `recordLearnedWaveformSlice` uses the scan clock and column rate.
6. Deck status chip: "SCANNING 43%" in the Windows console's deck status (see `ui-spec.md`; not described there yet), shown when the deck is not playing.
7. Helper: `DeckAgent+Polling.swift` (ad flag, song-time and duration reporting during an ad, duration 0 for a pre-roll with no song duration); `DeckAgent+Commands.swift` (`scheduleImmediateStatePoll()` after `.seek`); `DeckAudioTapScript.swift` (`prepare()`, section 3 rule 3).
8. Capture: `CLyraWinAudio` `lyra_deckaudio_reader` (flush flag) and its Swift wrapper in `ProcessTapCapture+Windows.swift` / `DeckAudioStream+Windows.swift`; the engine accessor from 5.2 (shared edit, Mac session).
9. Settings (Windows console): the "Scan upcoming streams" row with the YouTube Music wording.
10. `docs/ui-spec.md`, `drm-streaming-limits.md` (already says pre-scan skips DRM decks), `status.md`.

Tests to write:

- Pure policy (LyraCore, runs on both machines): already covered by the Mac's `PreScanTests`. Add a Windows test for the eligibility function (service, in-page mode, source, tap-off, DRM, loopback).
- View model with `LyraWinFakeAgent` (it already logs every command it receives): a scripted fake that reports a 2x time ramp, a stall (ad), a seek that lands late and a paused-at-cue report; assert the exact command sequence of a clean scan, a user-seek abort, an ad hold with analyser restart, and a helper restart. Assert the gate is on before the first `play` and off only after the paused report. Assert no scan starts for a Spotify or Apple Music deck, and none for a YouTube deck whose source is loopback.
- Helper scripts: the poll's ad reporting (song time frozen, duration kept), and `prepare()` (`mode` 1 without playing), as `LyraWinAgentTests` do for the other scripts.
- Capture: the reader flush (fill the shared ring, flush, assert nothing older is delivered), and the integrity counters feeding the hold.
- Windows counterpart of `PreScanRetapTests` (a text check that the retap path calls the pre-scan hook).

Live check, `LyraWinStreamMixCheck` style (a new mode `--prescan`, or a sibling tool; plays through the default output, volume moderate, signs in nowhere, scratch profile):

1. Load a public YouTube Music video on deck B, cued, with deck A playing a local click track at known BPM. Start the scan.
2. During the scan, with `EndpointLoopbackProbe` on the default endpoint: peak must stay at deck A's own level. A tone or a second speech-like track on B must add nothing. Same check on the cue device, on a recording, and on Cast.
3. Log per second: `PreScanSession` phase, measured rate, progress, in-page `blocks`, `overruns`, `tapStreamStats` (resyncs, underruns), and the helper's reported rate and `preservesPitch`.
4. Pass criteria: rate honoured at 2x (12 % band); scan finishes within about duration / 2 plus 10 s; the learned waveform has coverage of at least 0.9; the grid and key are stored; the deck is back at its cue, paused, at 1x, with the gate lifted; the first note after Play is not cut; the probe never saw scan audio.
5. Compare against the same track learned at 1x live: BPM within 0.5 %, same key, first-beat offset within a few ms (this is the latency check of 5.3).
6. Abort paths on the live tool: user seek, Play, load, crossfader up, helper killed, source forced to loopback (`LYRA_AGENT_NO_TAP=1`, which must block the start).
7. Ads: a signed-out profile that gets a pre-roll (the check already waits for one with `--ad-wait`): the scan must wait, then run.
8. Two YouTube decks playing at once (deck A at 1x, deck B scanning): confirm YouTube Music does not pause or stop the other tab.
9. CPU with both decks: the 2x scan adds decode work in a hidden window; record the helper's CPU and the page main-thread headroom (overruns).

## 10. Open questions for the Mac session

1. Round 2 changed the poll to report the ad. Is that the complete ad story, or is there an app-side signal I have not seen (for example a flag in an IPC reply not in `Models.swift` at 3dbd02b)?
2. While a pre-roll plays at load, the helper reports the ad's duration (song duration still unknown). Did you see a scan start on an ad's length? Proposed fix, helper only: report duration 0 until the song's is known. Do you want it on the Mac too?
3. May the shared engine get a public read-only accessor for a deck's capture source and mode (Windows needs it for eligibility), listed in `shared-edits.md`? Or would you rather Windows keep it behind its own seam?
4. Does the Mac compensate for the tap's latency in the scan's song clock? If not, how large was the beat-grid offset between a scanned and a live-learned grid (at 2x the delay is doubled in song time)?
5. Is the 12 % tolerance and the 3 s window of `PreScanRateCheck` tuned to WebKit's rate reporting, or safe to keep for Chromium?
6. Should the rate hook leave an ad alone (not force 2x on it)? Did YouTube react to a forced rate on an ad on the Mac?
7. `exclusiveStreaming`'s doc comment still says "assumed, not yet observed". The Mac session now confirms it; please update the comment (outside `Windows/docs`, so not done here).
8. On the Mac, does YouTube Music keep playing in a second helper while another plays (same account, same profile)? The Windows mix check has only run one YouTube deck plus a local deck.

## 11. Measured capture latency

The Mac session asked for L: how late the in-page capture delivers audio, to be applied as `L x timeScale` in the shared scan clock. Measured with `LyraWinLatencyProbe` (`Windows/Sources/LyraWinLatencyProbe`), on the real chain: the real `LyraAgentA.exe` (WebView2 158.0.4370.45), its injected `DeckAudioTapScript`, the shared-memory ring, the app's own reader (`DeckAudioStreamReader`, the same `lyra_deckaudio_reader` that `ProcessTapCapture` runs), and the engine's own `DriftCompensatedReader`. No account, no network: the page is a generated click track served from a local folder (`LYRA_AGENT_TEST_PAGE_DIR`).

### Method

A click track (a 2 ms burst of 3 kHz that starts at full level; one click every 0.9137 s of SONG time, so the clicks never line up with the 10.67 ms worklet blocks, the 5 ms drain or the 10 ms render period) plays in an `<audio>` element at `playbackRate` 1 or 2, `preservesPitch` true. Everything is stamped on one clock, the system clock (`GetSystemTimePreciseAsFileTime` in the probe; `performance.timeOrigin + performance.now()` in the page; they agree to 0.5 ms, checked against `Date.now()` in the page on every run). For every click, the time at which:

| Stamp | What | How |
|---|---|---|
| Tc | the element's `currentTime` reaches the click's song time | the page stamps (wall, `currentTime`) pairs into `document.title`, which the helper's own poll reports (each pair carries its own time, so the report delay does not matter); a least-squares line through about 290 pairs (145 at 2x) gives the wall time at which the element reads each click's song time |
| W | the click's block reaches the page main thread | the page wraps `AudioWorkletNode` so that the tap's `port.onmessage` is timed on entry (the production handler runs right after), and finds the onset in the block |
| S | the click is visible in the shared-memory ring | a spinning observer on the `Local\Lyra-DeckAudio-A-<pid>` mapping, on the write index |
| A | the click is visible in the app's tap ring | a spinning consumer of the ring the app reader writes (it forwards what it reads to the next stage) |
| O | the click leaves the engine's `DriftCompensatedReader` | a simulated render callback, 480 frames every 10 ms on an absolute (not drifting) schedule, reading the forwarded ring; frame j of a block counts as `j / 48` ms into it |

Onsets are the first sample above 0.15 (the click peaks at 0.7) in every stage, so all stages see the same frame. Each stage is the time the frame becomes VISIBLE there, so the block aggregation is part of E1, not hidden. Also measured: D, how late a helper report reaches the app against the page's own clock (`receipt time - time at which the element read the reported currentTime`). 34 clicks per run, 3 runs per rate, fresh helper and profile each time (the 2x runs miss the first 7 clicks, which pass before the stream is live: 27 per run). Run on the dev machine, idle, with the probe and app code in debug builds (the audio path is C and the page's JavaScript, so build mode matters little). No overruns, no drops, every click found in every stage.

Repeat with `LyraWinLatencyProbe --rates 1,2 --trials 3 [--json out.json]` after building the Windows package (the helper is looked up next to the probe).

### Results (ms, mean of the three runs; sd is the per-click spread inside a run)

| Stage | 1x | 2x |
|---|---|---|
| E1 element time to page main thread | 4.6 (sd 4.4) | 10.2 (sd 5.4) |
|   of which worklet 512-frame block aggregation (the onset waits for its block to fill) | 5.7 (sd 3.1; 0 to 10.7 by construction) | 5.9 |
|   of which the rest: message hop to the main thread plus the offset between the element's clock and the graph | -1.1 (sd 3.4) | 4.2 (sd 4.0) |
| E2 helper drain (page ring to shared memory, 5 ms timer) | 2.7 (sd 1.5; 0 to 5 by construction) | 2.7 (sd 1.5) |
| E3 app reader (shared memory to tap ring, 2 ms poll) | 1.2 (sd 0.7) | 1.1 (sd 0.7) |
| **L = element time to the app's tap ring (E1+E2+E3)** | **8.5 (sd 4.4; per run 8.3 / 8.2 / 9.0)** | **14.0 (sd 5.5; per run 13.6 / 14.0 / 14.4)** |
| E4 tap ring and `DriftCompensatedReader` (backlog target 20 ms; measured fill 21 to 25 ms) | 22.4 (sd 4.8) | 20.2 (sd 5.1) |
| **Element time to the reader's output (L + E4)** | **30.9 (sd 2 to 4)** | **34.3 (sd 3 to 4)** |
| D: helper report to the app (median; mean 1 ms, rare outliers up to 190 ms are the helper's busy polls) | 0.5 | -0.7 |

Standard error of a run's mean L is about 0.8 ms (n = 34) at 1x and 1.0 ms (n = 27) at 2x; the three runs agree within 0.8 ms.

### Reading it

- L is small: about 8.5 ms at 1x, 14 ms at 2x (song-time offset `L x timeScale`: 8.5 ms at 1x, 28 ms at 2x). The 2x cost is Chromium's time stretch (E1 grows by 5.5 ms); the helper's own stages (E2, E3) do not depend on the rate. The `DriftCompensatedReader` backlog is the largest single part (20 to 25 ms) and is a design constant of the shared engine, not of the Windows path; with it the analysers see a click about 31 ms (1x) or 34 ms (2x, 68 ms of song time) after the element's clock read its position. Whether the scan clock should subtract L (to the ring) or L + E4 depends on whether the Mac's tap has the same backlog; both are given.
- The reference is the element's `currentTime` as the helper reports it. It advances in steps (the fit residual is 3.5 ms at 1x, 5 ms at 2x, about 12 ms of steps), so the line through the stamps is the mean of what a poll sees, which is what the app's extrapolated clock follows: L is "audio versus the reported clock". Against the true audio position it would be about half a step (about 5 ms) larger. The app's clock adds D (about 0 to 1 ms), so it can be ignored.
- The worklet/main-thread hop in the strict sense (message delivery) is not separable from Chromium's element-to-graph offset without instrumenting Chromium; E1 minus the aggregation (-1 ms at 1x, +4 ms at 2x) is the upper bound for both together. The 512-frame block aggregation is the bulk of the "hop" and averages 5.7 ms.
- The page ring, WebView2 shared buffer and the worklet have never been the limit: no run lost a block, and L stays under 30 ms at the 95th percentile.
- Spread: the per-click sd of L (4 to 5.5 ms) is the block aggregation (3.1), the drain (1.5), the reader (0.7) and the noise of the clock reference (3.5 to 5): a constant offset of the mean is what the clock should use, not a per-click value.
