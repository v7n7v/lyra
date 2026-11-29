# Streaming decks on Windows: what the mixer can and cannot do

Short note for the owner and for the plan, 2026-11-29. It explains why Spotify and Apple Music decks behave differently from YouTube Music decks on Windows.
The behaviour described here is what the Windows app does today (`StudioViewModel+DirectAudio.swift`, `DeckAgent+DeckAudio.swift`).

## The short version

| Deck source | Where its sound goes | Lyra's mixer on it |
|---|---|---|
| Local file | through Lyra's mixer | everything |
| YouTube Music | through Lyra's mixer (Lyra captures it inside the page) | everything, including key lock, tempo and the future pre-scan |
| Spotify | straight to the speakers, **outside** the mixer | nothing |
| Apple Music | straight to the speakers, **outside** the mixer | nothing |

"Nothing" means: no EQ, no filter, no effects, no channel fader or crossfade, no pre-scan, no key lock or tempo change, and the AI DJ cannot beat-match a mix into or out of that deck.
The deck still plays, pauses, seeks and shows what is playing, and the Autopilot still moves on to the next song, but the change is a cut, an echo-out or a wash, not a beat-matched mix.
The deck shows a status line so nobody wonders why the faders do nothing: "Spotify plays outside Lyra's mixer on Windows — faders and effects don't apply" (the service's own name).

## Why

Spotify and Apple Music protect their audio with DRM (encrypted media, EME, in the browser engine). On Windows each streaming deck is a hidden browser (WebView2). Two things follow:

1. **Lyra cannot take the sound out of the page.** For YouTube Music the page is ordinary web audio, so Lyra's helper reads the samples inside the page and hands them to
   the mixer. For a protected stream the browser gives page code silence instead of the decoded audio, so there is nothing to read.
2. **Lyra cannot capture it from outside without doubling it.** Windows lets a program capture another program's output (process loopback), but the player keeps playing to the
   speakers as well, so the listener would hear it twice (once directly, once through the mixer). The way around that would be to move the player's audio to a second output that Lyra
   mutes and captures: that needs the browser's per-element output routing (`setSinkId`), and WebView2 denies the media permission the page needs to see the devices, so it cannot be done.

So the only thing Lyra can do with these two services on Windows is let them play on their own, and say so. We do not try to get around the protection: that would break the services' terms
and the platform's rules, and it is not something we want to ship. (The services' terms also forbid recording their audio, which is why the recorder is blocked for these decks on both systems; see "What is the same on both systems".)

## What YouTube Music gets

YouTube Music plays through the same kind of page, but its audio is not DRM-protected, so the in-page capture works. That path was built and measured in phase P2: the samples travel from
the page to the mixer through shared memory, with the deck's own timing. Because it is real audio inside Lyra, YouTube Music decks get the whole mixer, key lock and tempo, the live beat and key
analysis, the waveform learning, and the future pre-scan (analysing a stream ahead of its turn).

## What the Mac does differently

Confirmed by the Mac session (live-tested 2026-11-26): on the Mac, Apple Music and Spotify play their FairPlay tracks in the helper's WKWebView, and the Core Audio process tap on the helper captures them with no underruns and holds rate changes. So on the Mac these decks go through the mixer. That is the difference from Windows, where the browser engine hands page code silence for protected media and there is no capture of the player that also keeps it off the speakers. Whether this keeps working across macOS and service updates is for the Mac session to watch; we cannot test it from Windows.

## What is the same on both systems

Two rules come from `StreamingService` (`Sources/LyraCore/Streaming/StreamingService.swift`) and apply on the Mac and on Windows. Both are confirmed by the Mac session.

- **No recording.** Spotify and Apple Music block Lyra's mix recorder (`allowsMixRecording` is false), because their terms forbid recording their audio. YouTube Music does not block it.
- **Exclusive: one track at a time.** Each of these services lets one account play one track at a time (`exclusiveStreaming`), so two tracks from the same service can never overlap: a change between them is a cut or an echo-out, never a blend. YouTube Music is not exclusive.

## What could change this in future (no promise)

- **A virtual audio device.** A driver that appears as an output device, so the player plays into it and Lyra reads from it. It would only help if the services accept a non-protected output
  for their DRM streams, which they may refuse (lower quality, or no playback). It is also a signed kernel-mode driver that the owner would have to build, sign and support. Worth one test on a real
  account before any decision; not a plan.
- **A service-provided SDK or API** that gives apps decoded audio. Spotify and Apple Music offer playback SDKs, but they play on their own and do not hand out samples.
- **A change in the services' policy or in WebView2** (for example the media permission, which would reopen the second-output route). Out of our hands.
- **Local files** are unaffected and give the full mixer: the sure path for sets that need it.

Until one of these exists, the product statement is: on Windows, Spotify and Apple Music are for listening and queueing; YouTube Music and local files are for mixing.

## What this means for the work

- The status line must stay visible on the deck while the deck plays such a service, and the mix controls on that deck should stay visible rather than disappear; `ui-spec.md` does not describe this yet.
- The AI DJ and Autopilot treat such a deck as tempo-agnostic: `beatMatchStreamingIncoming` is forced off while a deck is direct or the next queued track is from such a service, and the shared
  controller plans a cut, echo or wash. Where the Mac plan offers a beat-matched streaming transition, the Windows plan lists it as a known difference, not a bug.
- Pre-scan and key lock skip these decks without an error (nothing is captured, so there is no live beat estimate).
- Release notes and the website should say it in one sentence, so it is not a surprise.
