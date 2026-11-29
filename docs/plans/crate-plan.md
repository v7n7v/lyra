# The crate (Music, Queue, History), rebuilt: plan

Status: plan, 2026-11-28. Not started. Part of the console overhaul in [ai-dj-merge-clean-console-plan.md](ai-dj-merge-clean-console-plan.md), where it is work package **C8**. It follows the [waveform plan](waveforms-plan.md) and speaks the same visual language.

Concept image: [crate](../mockups/crate.png).

## 1. What is wrong today

| Problem | Effect |
|---|---|
| At 1600×1000 the drawer **can't open inside the console**. It only says "Make the window taller to browse here, or open the full crate". | Browsing means a full-height sheet that hides the decks and waveforms. You can't watch the mix while you pick the next song. |
| Four tabs for four different things (Streaming, Local Files, History, Queue) | You have to know where a song lives before you can find it. There is no search across them. |
| Streaming tabs show the service's own website | Each looks different, and none of them shows the DJ facts. |
| Local and History rows show a title, a subtitle and a time | No BPM, key, length or energy, so you can't tell whether a song will mix before loading it. |
| The queue lives in its own tab | "What's next" is hidden while you browse. |
| The bottom bar is just counts ("0 Local · 100 History · 0 Queued") | The collapsed state wastes the space it takes. |

## 2. Design rules (shared with the waveforms and the console)

1. **Colour means something:**
   - deck blue and orange mean "on that deck";
   - green, amber and grey LEDs mean key fit;
   - RGB means frequency (the mini waveforms);
   - nothing is coloured for decoration.
2. **Played means dimmed:** songs already played tonight are dimmed, like the played part of a waveform.
3. **Light stays in the LED:** no glow, halo or tinted row backgrounds. The selected row gets a flat, slightly lighter fill.
4. **Keycaps for actions:** Load A, Load B and Queue are small keycaps with walls (from the hardware-feel work), shown on the hovered or selected row.
5. **Never lose the mix:** while the crate is open, the waveforms and both decks' essentials stay visible.

## 3. Layout (see the concept image)

### Three heights

| State | What you see |
|---|---|
| **Collapsed** (one 40 pt line) | The search field (⌘K), **Up next** with the next song's name, BPM, key and key-fit light, the AI DJ countdown ("mix in 1:25"), and the counts |
| **Browse** (the default when opened; the deck fold was confirmed by the owner, 2026-11-28) | The crate fills the deck area. **The waveforms stay on top** and the decks **fold into one line** each: play, name, time, BPM and key, SYNC, with a mini crossfader between them. You can still mix: play, sync and the crossfader stay within reach, and everything else is one click (close the crate) away. |
| **Full** | Browse plus the waveform lanes shrink to overviews only, for small screens (switches by itself below 900 pt) |

Opening and closing animates the deck fold on the render server (layer transforms only), at 120 Hz.

**Docked** (owner feedback, 2026-11-28: no empty space under the decks). Collapsed on a tall window, when the room under
the full decks and the mixer (after the stage, the decks, the AI DJ live strip while a set runs, and the gaps) is at
least 200 pt, the strip grows into the whole crate (search, sources, songs, Up next) in that room; the decks keep their
full size. Below about 340 pt Up next is the rail. `CrateShellLayout.dockPlan` decides from measured heights: in
practice docked from a 1156 pt console (1198 with a live set; the standard stage below 1060 leaves too little).
Controls, flat with labels: the docked or open crate's header has **Expand** (Docked → Browse → Full; Full shows
**Shrink**) and **Hide list** (chevron down: only the decks; remembered in settings). The strip's left end has the mirror
**Show list** (chevron up), which docks the crate where it fits and opens Browse where it does not. Esc still collapses
one level (Browse / Full → collapsed). Strip ↔ docked is a cut.

### Inside the crate

Three columns:

- **Sources (left)**, grouped:
  - **Find:** Search everything, Up next, History, AI DJ picks.
  - **My music:** Library, your crates (playlists you make in Lyra, such as "Ethiopian", "Warm-up", "Peak time"), and folders.
  - **Streaming:** YouTube Music, Spotify, Apple Music.

  The selected source has an LED dot, nothing else.
- **Songs (centre)**, a table:

  | Column | Content |
  |---|---|
  | # | Position |
  | Track | Artwork, title, artist; an **ON A / ON B** tag and a deck-coloured edge when loaded |
  | Waveform | A **mini overview in the RGB colours** (drops in red and white, breakdowns in green), from the waveform plan's analysis; streaming songs that were played before show their learned waveform |
  | BPM | The tempo, and under it the **difference from the playing deck** (green within 2 %, amber within 3 %, grey beyond; "÷2" shown when halving fits) |
  | Key | Camelot key with the **fit LED** against the playing song (green fits, amber lifts the energy, grey clashes) |
  | Time | Length |
  | Energy | A 5-segment bar from loudness and bass energy |
  | Source | LIB, YT, SP, AM, HIS |

  Sorting by any column. "Best fit" is the default when a deck is playing: tempo distance, key fit and energy, the same scoring the AI DJ's ranker uses.
- **Up next (right), always visible:**
  - the AI DJ card (its light, the countdown, the planned transition: "Echo out into Blue Nile Tizita");
  - the queue rows with their BPM, key and fit light, and a pin;
  - a drop zone;
  - "When it ends: keep going · Ethiopian" at the bottom.

  It collapses to a thin rail on narrow windows.

### Search

- **One field searches everything:** the library, history, your crates, and YouTube Music (through the existing `YouTubeMusicResolver`, debounced, results appended as they arrive with a YT tag).
- **Filter chips:**
  - **Fits deck A/B** (key and tempo);
  - a BPM range (defaults to ±4 % of the playing deck);
  - genre (from tags, the AI DJ genre gate's rules, and Ethiopic script);
  - energy;
  - source.
- ⌘K opens the crate in Browse with the cursor in the field (UI_UX_ROADMAP #6).

### The streaming websites

They stay, for browsing playlists and charts, but they move inside their source ("YouTube Music" in the sidebar shows the site in the centre column, with the crate CSS hiding the site's own player bar and sidebars). Search, Up next and the deck fold work the same around it. The "Queue Playlist" and "Load to A/B" buttons in the page stay.

## 4. Interaction

| Action | Result |
|---|---|
| Hover / select a row | Keycaps **A**, **B**, **+** appear in the row |
| Double-click | Loads onto the deck that is not playing (the AI DJ rule: never the live deck) |
| Drag a row onto a **waveform lane** | Loads that deck (the lane's deck light shows the drop target) |
| Drag onto Up next | Queues at that position |
| 1 / 2 | Load A / B |
| Return | Add to Up next |
| ⇧Return | Play next |
| Space | Preview in the headphones, when Routing has a cue output (otherwise hidden) |
| ⌘F / ⌘K | Search |
| Esc | Collapse |
| Right-click | Load, queue, play next, add to crate, show in Finder / open on the service, analyse again |

## 5. Data and engine

- **Track index (LyraCore):** one searchable index over:
  - local files (with BPM, key, length, energy and the waveform overview from analysis);
  - history entries (`CueStore` memories);
  - crates;
  - streaming results.

  It is kept in memory, with a fuzzy title/artist match. It must be under 10 ms for 10,000 songs.
- **Analysis on import:** adding a folder analyses its files in the background (BPM, key, energy, waveform), with a quiet progress line in the collapsed strip. Results are cached (the same cache as the waveform plan).
- **Crates:** user playlists stored in Application Support as JSON (track references, not copies), with drag to add and reordering.
- **Fit scoring:** reuses the AI DJ ranker's tempo, key (`HarmonicRules`) and energy terms. It moves into LyraCore as a shared `MixFit` so the crate and the AI DJ always agree.
- **Queue:** unchanged (`QueueModel`). Up next is a new view of it.

## 6. Rendering and speed

- The table is an `NSTableView` (the AppKit list, built for 10,000+ rows at 120 Hz scrolling), wrapped for SwiftUI. Row views are reused.
- Mini waveforms are tiny `CGImage`s made on a background queue from the overview mip level, then cached. Scrolling only blits them.
- No live blur or shadows in rows. Keycaps use path shadows.
- The deck fold uses layer transforms, never relayout per frame.

## 7. Lite mode

Lite keeps it simpler:

- the collapsed strip;
- a Browse view with **search, the song list (without the waveform and energy columns) and Up next**;
- the same LEDs and deck edges.

The sources sidebar becomes a single source menu.

## 8. Learn Lyra

- The "Find music" and queue lessons get new text, anchors and narration (the crate, ⌘K, the fit lights, dragging onto a lane).
- The Lite "Up next" step is updated.
- The showcase pictures are retaken.

## 9. Work packages

| WP | Package | Size | Depends on |
|---|---|---|---|
| K0 | Contracts: track index, `MixFit`, crate store, browse-state model, table row model | S | – |
| K1 | Index and search: local, history, crates, YouTube Music results; fuzzy match; filter chips; background analysis on import; tests | L | K0, waveform W1 |
| K2 | `MixFit` from the AI DJ ranker; BPM difference, key fit, energy; best-fit sort; tests (the AI DJ uses the same code) | M | K0 |
| K3 | Crate shell: collapsed strip, Browse and Full heights, the deck fold into one line, waveforms kept on top, small-screen rules | L | K0 |
| K4 | Song table: `NSTableView`, the columns, mini RGB waveforms, deck edges and tags, played dimming, row keycaps, keyboard, drag onto lanes and Up next, context menu | L | K1, K2 |
| K5 | Sources sidebar, crates (playlists), streaming sites inside their source with the crate CSS, Up next column with the AI DJ card | M | K3 |
| K6 | Lite version, Learn Lyra lessons and narration, showcase pictures | M | K4, K5 |

K1, K2 and K3 can be built at the same time after K0. `LibraryDrawerView.swift` (1,368 lines) and `QueuePanelView.swift` (559) are split in K0 into the shell, the table, the sidebar and Up next, so builders never edit the same file.

## 10. Risks

- **Mixing while browsing:** folding the decks hides the effects and hot cues. Hot cues 1–4 stay on the keyboard, and closing the crate is one key (Esc).
- **YouTube Music search** goes through the hidden resolver page. If it is slow or blocked, results show library and history first and say "YouTube Music results unavailable".
- **Analysis on import** of a large library takes a while. It runs at low priority, pauses while a deck is loading, and the table shows songs before their analysis arrives.
- **Small screens (1320×840):** Browse must still show both waveform lanes and at least 8 rows. If not, it uses Full.
