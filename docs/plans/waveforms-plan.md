# Waveforms, rebuilt from the ground up: plan

Status: plan, 2026-11-28. Not started. Part of the console overhaul in [ai-dj-merge-clean-console-plan.md](ai-dj-merge-clean-console-plan.md), where it is work package **C7**. It is built the same way: contracts first, builders in isolated worktrees, an Opus critic on each package, then review and a live check.

Concept image: [waveforms](../mockups/waveforms.png).

## 1. What is wrong today

| Problem | Where | Effect |
|---|---|---|
| Local songs get **600 columns for the whole song** | `LocalDeckPlayer` (`columnCount: 600`) | A 4-minute song has only 2.5 columns per second, so the scrolling lane stretches each column into a wide block. Kicks blur together and the beats can't be read. |
| Streams learn only **360 slices** | `CueStore.setLearnedWaveform`, `LiveAnalyzer.snapshot` | The overview is coarse, and the lane shows live tiles instead of the real song. |
| Bands come from 1-pole filters at 200 Hz and 4 kHz | `LocalDeckPlayer.analyze` | The bands leak into each other and don't match the EQ knobs (the isolator splits at 250 Hz / 2.5 kHz), so turning the bass down doesn't change the red you see. |
| Rounded, separated bars with a 3-tap smoothing filter | `WaveformStageView` | It looks like a level meter, not a song. Transients are smeared. |
| Fixed palette (blue lows, teal mids, amber highs, white peaks) | `WaveformStageView` | It reads as decoration, not information. Mixing colours don't mean anything. |
| Lanes separated by headers and scrubbers | `WaveformStageView` | The two songs can't be compared beat for beat (also raised in UI_UX_ROADMAP #4). |
| No beat grid, bar numbers, phrases or mix window on the lane | – | The AI DJ's plan and the song structure are invisible. |

## 2. The new look (see the concept image)

### Colour means frequency, height means loudness

- Each column's colour mixes three band colours by energy: **bass red** `#FF3A2A`, **mids green** `#2EE270`, **highs blue** `#4092FF`. When all three are strong, the column turns **white**: a full-range hit.
- Brightness follows loudness, so quiet passages fade and drops look bright.
- This is the frequency-coloured convention DJs already know from Mixxx, Serato and rekordbox (RGB view), so it needs no learning.
- **Styles** in Settings (decided by the owner, 2026-11-28: RGB is the default, the others are options): *RGB* (default), *3-band layered* (bass, mids and highs drawn as stacked envelopes, the classic "filtered" look), and *Simple* (one colour per deck: blue for A, orange for B, for people who find RGB busy).

### Shape

- A **continuous, filled, symmetric envelope**, one column per screen pixel, drawn edge to edge, with no gaps or rounded bars.
- Each column draws **peak** (outer, lighter) and **RMS** (inner body, full colour), so kicks have a hard edge and sustained sounds a solid body.
- Anti-aliased edges. No smoothing filter, so transients stay sharp.

### Layout

- **Two parallel lanes**, A above B, on **one shared time scale** with the **playhead fixed in the middle**. When the decks are synced, the beats line up vertically across both lanes.
- The track name, BPM and key sit in a small label inside each lane (top right), in the deck colour. The separate header and scrubber rows go away, which gives the lanes the height back.
- The overviews (whole song) move below the lanes, one per deck.

### Markings

| Marking | Look |
|---|---|
| Playhead | A white 2 pt line with a small deck-coloured triangle on top |
| Played part | Dimmed to 40 % (left of the playhead) |
| Beats | Thin lines, 7 % white |
| Bars | Full-height lines, 18 % white, with **bar numbers** |
| Phrases (8 / 16 bars) | A slightly stronger line; the phrase tracker already finds these |
| Hot cues | A full-height line in the cue's colour with a numbered flag |
| AI DJ mix window | Shaded on **both** lanes (5 % white) with edge lines and a tag ("MIX 16 BARS · IN 0:12"). Drag its edges to move the mix points. |
| Breakdowns | A tag where the bass drops out ("BREAKDOWN · NO BASS FOR 3 BARS"), from the existing low-band energy |
| End of song | A magenta strip on the overview for the last 30 seconds; the playhead triangle blinks in the last 15 |
| Loops | A tinted band between the loop in and out points |

### Zoom

- Scroll or pinch zooms through **2 · 4 · 8 · 16 bars** (8 is the default), and both lanes zoom together.
- Double-click resets the zoom.
- Without a tempo, zoom works in seconds.

### Overviews

- The whole song in the same colours, with the played part dimmed, cue lines, the mix window and the end strip.
- Click or drag to jump (this replaces the thin progress bar's seek, using `DeckSeekModifier`'s logic).
- Streams that haven't been learned yet show **phrase ticks projected ahead** once the beat tracker locks (UI_UX_ROADMAP #4), filled in as the song plays.

### Light rule

There is no glow anywhere: no bloom on the playhead, no halo on cue flags, no shadow under the envelope. Colour lives only inside the waveform, as the console's light rule requires.

## 3. Data

### Analysis (LyraDSP)

- **Resolution:** **150 columns per second** of audio. That is about 36,000 columns for a 4-minute song, enough for one column per pixel at the 2-bar zoom on a wide window.
- **Bands:** the same 4th-order Linkwitz-Riley crossovers the isolator EQ uses (250 Hz / 2.5 kHz), so the colours match what the EQ knobs do. Each column stores, per band, **peak and RMS**, plus an overall peak and RMS.
- **Storage:** `UInt8` per value (0–255 on a perceptual curve). That is 8 bytes per column, about 290 KB per 4-minute song.
- **Mip levels:** precomputed halvings (150 → 75 → 37.5 … columns per second) down to about 1,000 columns, so every zoom level and the overview read ready-made data without resampling on the main thread.
- **Speed:** a background analysis pass during loading, with the vDSP biquad and 4 cores in chunks. It must finish a 4-minute song in under 1 second on an M1. Until it finishes, the lane shows the old low-resolution waveform, then swaps.
- **Cache:** saved per file (content hash plus size plus modification time) in Application Support, so the second load is instant. Old caches are trimmed by least-recent use past 500 MB.

### Streams

- The tap path feeds the same band filters live, at full resolution (150 columns per second), into the song's waveform as it plays.
- Learned waveforms are saved at full resolution in the same format (replacing the 360-slice `learnedWaveform`, with a migration that upsamples the old slices so nothing is lost).
- When a learned song is played again, the lane shows the full waveform ahead of the playhead from the start.

### Models (LyraCore)

- `WaveformData`: format version, columns per second, a channel layout, the mip levels, and a `slice(from:to:pixels:)` read that returns ready columns for a time range at a pixel width.
- `WaveformSlice` stays for live meters. The stage reads `WaveformData`.
- Beat grid, phrases, cues and mix window come from what already exists (`BeatGrid`, the phrase tracker, `CueStore`, the Autopilot plan). The stage only draws them.

## 4. Rendering (LyraApp)

The rule from earlier work stays: **no per-frame CPU drawing.**

- The lanes draw into **tiles** (one tile is 512 px of the current zoom level), rasterized on a background queue into `CGImage`s and set as `CALayer` contents.
- During playback, only the tile strip's **layer position** moves (on the render server, synchronised to the display). New tiles are made ahead of the playhead.
- Markings live in their own static layers per tile (beat and bar lines, cues). The mix window and the loop band are separate layers so dragging them never re-rasterizes the waveform.
- Played-part dimming is a single overlay layer whose edge follows the playhead, so tiles never redraw when the playhead passes.
- Zoom changes swap to the matching mip level and re-tile in the background. The old tiles stay visible, scaled, until the new ones arrive (no blank frames).
- **Budget:** under 1 ms of main-thread time per frame at 120 Hz with both decks playing. It is measured with the existing performance hooks and checked in CI by a micro-benchmark on tile rasterization.

## 5. Interaction

| Action | Result |
|---|---|
| Drag a lane sideways | Scratch-free nudge: moves the song (local decks), or seeks (streams) |
| Click an overview | Jump there |
| Scroll / pinch on the lanes | Zoom |
| Drag the mix window edges | Moves the mix out / mix in points (`CueStore.setSongRange`) |
| Right-click a lane | Waveform style, zoom, set a hot cue or mix point here |
| Hover | Time and bar number under the pointer |

## 6. Settings

- Waveform style: RGB (default) / 3-band / Simple.
- Default zoom: 4 / 8 / 16 bars.
- Show bar numbers: on.
- Show the AI DJ mix window: on.

## 7. Learn Lyra

- A new card in the **Advanced** tour: "Reading the waveforms" (colours, bar numbers, the mix window), with narration recorded by `Scripts/generate_narration.sh`.
- The **Lite** tour's waveform caption is updated.
- Showcase pictures and the timeline snapshot are retaken.

## 8. Work packages

| WP | Package | Size | Depends on |
|---|---|---|---|
| W0 | Contracts: `WaveformData` format and reads, analysis and cache protocols, tile renderer interface | S | – |
| W1 | Analysis: LR4 band split, peak and RMS per band at 150 columns per second, mip levels, background pass, file cache; tests on synthetic kicks, hats and pads (each must land in the right band) | L | W0 |
| W2 | Streams: full-resolution live learning from the tap, the new learned format and the migration from 360 slices | M | W0 |
| W3 | Renderer: RGB, 3-band and Simple colouring; the peak and RMS envelope; background tiles; mip-level zoom; played-part overlay; the performance benchmark | L | W0 |
| W4 | Stage layout: parallel lanes on one time scale, in-lane labels, beat and bar lines with numbers, phrases, cues, loops, the mix window on both lanes, breakdown tags, overviews with seek and the end strip | L | W3 |
| W5 | Interaction: zoom gestures, dragging the mix window, lane nudge, hover readout, the right-click menu, Settings | M | W4 |
| W6 | Learn Lyra card and narration, showcase pictures | S | W4, W5 |

W1, W2 and W3 can be built at the same time after W0. The stage view (1,117 lines today) is split into the renderer, the lane and the overview files in W0, so the builders never edit the same file.

## 9. Risks

- **Analysis time on long mixes:** a 2-hour file is about 1 million columns, 8.6 MB. It is analysed in chunks with progress, and the lane is usable before it finishes.
- **Memory:** two decks at the 2-bar zoom keep about 20 tiles each. Tiles outside the window are released.
- **RGB can look busy** on some genres. The Simple style and the 3-band style are one click away.
- **Learned stream waveforms** depend on the tap. If a stream plays without the tap, the lane falls back to live tiles, as today.
