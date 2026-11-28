# AI DJ merge, clean console and real hardware feel: plan

Status: plan, 2026-11-28. Not started. To be built like the earlier rounds: frozen contracts first, a builder swarm in isolated worktrees, an Opus critic on every package (up to two fix rounds), then review, integration and a live check.

Concept images: [clean mixer](../mockups/clean-mixer.png), [clean deck](../mockups/clean-deck.png), [header](../mockups/header.png), [material study](../mockups/material-study.png), [waveforms](../mockups/waveforms.png), [crate](../mockups/crate.png). Before-pictures: [timeline 2026-11-28](../timeline/2026-11-28/).

## 1. Goals

1. **One feature, not two.** Autopilot (AUTO) and AI DJ merge into **AI DJ**. It mixes whatever you give it; when you give it nothing, it picks. With an AI key it is smarter; without one it still does everything Auto does today.
2. **A cleaner console.** Keep on screen only what you touch mid-mix. Everything else moves one click or long-press away, never lost.
3. **A real hardware feel.** Keys, faders and knobs get the physical construction Mixxx uses (studied from its LateNight skin), while Lyra keeps its own rule: light comes only from LEDs.

## 2. Decisions so far

| Question | Decision |
|---|---|
| Name | **AI DJ**, with its AI-connected light on (green when a provider answers). |
| Console | Clean center mixer and decks as in the two concept images. |
| Feel | Mixxx-style construction (key walls, top-left light, latched keys sit lower, embossed legends, gripped fader caps, slot tick scales), LED-only light. |
| Light | **Stays inside the LED and the lit legend**: no bloom past the lens, no wash on the key face, no halo around letters, icons or meter segments (owner, 2026-11-28; already applied to the current app). |
| When the queue ends | **Keep going** with songs similar to what was playing (owner, 2026-11-28); a setting lets you stop instead. |
| Waveform colours | **RGB frequency colours by default**; the Simple deck colours (blue A, orange B) and the 3-band style are options in Settings (owner, 2026-11-28). |
| Browsing the crate | **The decks fold into one line** and the waveforms stay on top while the crate is open (owner, 2026-11-28). |

## 3. The merged AI DJ

### Behaviour

| | With an AI key | Without a key |
|---|---|---|
| Mixing your queue or loaded songs | The AI chooses each transition and the moments | Genre playbook rules (today's Autopilot) |
| The queue runs out | Picks songs that fit what was playing (genre inferred, genre gate, energy arc) | Picks from your library and history by tempo, key and energy, same style |
| "Pick for me" with a genre | The full AI DJ set (hits, your library first, strict genre gate) | Ranking only (Last.fm hits, your library) |

Priority never changes: **a song you load → your queue → AI DJ's own picks.**

### Controls

- **Mixer:** one **AI DJ** key (on/off) with its green light and a one-line status ("mix in 1:25 · echo out"), plus **Skip**. It replaces AUTO, Style, Bars, Glide and Steady.
- **Top bar:** the AI DJ keycap opens the setup: **What to play** (My queue / Pick for me: genre, vibe, length, era, mode), **Mixing** (style, blend length, tempo handling, glide), **When the queue ends** (keep going / stop), and the connection line.
- **Live strip:** the existing AI DJ live strip becomes the status strip for every AI DJ run, including queue-only mixing.

### Engine changes

- `AIDJSessionController` gains a source: `.yourQueue` (it adds nothing while the queue or a loaded song has something to play) and `.pickForMe(request)` (today's set). Autopilot stays the hands, unchanged.
- The never-dry refill (`QueueRefill`) is replaced by the session's **continuation**. When the queue runs dry, the session infers the genre from the last songs (the AI classifies with the genre gate; without a key, tags, artists and Ethiopic script), then picks through the same pool, ranker and gate as a set. The "Keep playing" setting becomes **When the queue ends**, and old settings migrate.
- With an AI key, the transition advisor runs for **every** transition, including queue songs.
- The mixer's AI DJ key and the top-bar keycap control one session.
- `AutopilotSettings` (style, length, tempo mode, glide, steady) move into the AI DJ setup. They are stored in the same place, so nothing is lost.

## 4. Clean console

### Mixer (see the clean mixer image)

| Control today | Where it goes |
|---|---|
| Curve buttons (Blend / Power / Cut) | Right-click the crossfader; also in Settings |
| "Smart · 4 bars · play one deck…" line | The AI DJ key's status and tooltip |
| AUTO, Style, Bars, Glide, Steady row | One AI DJ key and Skip; options in the AI DJ setup |
| Separate A/B target key for moves | Moves aim at the deck you last touched; the label shows it in that deck's color, and clicking the letter flips it |

The knobs, channel faders, level meter, crossfader and one moves row stay.

### Decks (see the clean deck image)

| Control today | Where it goes |
|---|---|
| ÷2 / ×2 tempo-fix keys | Long-press the BPM (a small menu) |
| MIX flag (mix points) | Right-click the progress bar (already there) |
| 4 effect slot keys, ½ ¾ 1 beat keys, "20 FX" grid | One effect key ("Echo · ½ beat ▾") that opens the effect menu |
| FX / XY Pad tabs | The XY pad lives in the effect menu |
| "FX Ready" label, folder button | Removed; songs load from the crate |

The platter, song info (key badge with fit light, BPM), one tempo row (BPM, SYNC, fader, rate), the seekable progress bar, play with 4 hot cues, and one effects row (effect, WET, FX ON) stay.

### Header (see the header image)

Today: 11 items (Lyra, AI DJ, status pill, Lite, Advanced, Master, Cast, Routing, Record, Compact, Settings, Learn). Proposed: 7.

| Today | Proposed |
|---|---|
| Status pill ("Deck B: Starting Over") | A centre strip: `A Flying Temple ▸ Starting Over B` with the mix progress; short status messages appear there for a few seconds, then it returns to A ▸ B |
| AI DJ key | One wider AI DJ key: its light plus what it does next ("Ethiopian · mix in 1:25"); the same session as the mixer key |
| Lite / Advanced switch | The ⋯ menu (View) and ⌘1 / ⌘2 |
| Routing, Compact, Settings, Learn | The ⋯ menu; Compact also switches by itself on short windows |
| Cast button | One icon that lights while casting |
| Record button | A keycap with a red LED dot that lights while recording |
| Master meter and volume | One compact block: level meter, volume, percent |

Learn Lyra's spotlight anchors move with these controls (the mode switch, routing, settings and Learn buttons sit in the ⋯ menu, so their lessons point at the menu).

## 5. Real hardware feel (from Mixxx's LateNight skin)

What Mixxx does, read from `/Applications/Mixxx.app/Contents/Resources/skins/LateNight` (classic theme):

- **Fader caps:**
  - three stacked contact shadows (15 %, 50 %, 80 % opacity, each offset a little further);
  - a two-triangle bevel: top-left edge `#444`, bottom-right edge `#1a1a1a`, so the cap reads as machined with light from the top-left;
  - an inset face `#262626` one pixel inside;
  - a two-tone indicator line across the face: a dark core with a 1 px bright highlight;
  - the crossfader cap darkens one half to look cylindrical.
- **Tracks:** a black slot with tick marks every tenth on both sides (major and minor ticks).
- **Keys:** two families:
  - *elevated* keys: the face has a soft side-to-side shade (`#333` to `#232323`), a darkening overlay toward one edge for curvature, and a crisp black lip along the bottom-right that shows the key's wall;
  - *embedded* keys: pressed or active, they drop into the panel with an inner shadow from the top-left.
- **Legends:** every icon is drawn twice, a dark copy offset by one pixel and the light icon (`#d2d2d1`) on top, so it looks stamped in.
- **Lit state:** Mixxx fills the whole face with color. **Lyra does not**: the owner rejected fully lit faces, and light must not spill into the nearby pixels either, so light stays inside the LED lens and the lit legend: no bloom, no wash, no halo.

What changes in Lyra (`HardwareTheme.swift`, `HardwareLinearFader` and the knobs in `MixerCenterView.swift`, `HardwareKnob.swift`):

1. **Keycap:**
   - a visible **wall** under the face, about 6 pt at rest;
   - a **top-left chamfer** stroke (light to dark diagonal) in place of the even top highlight;
   - a soft side shade for curvature;
   - contact shadows from a fixed `shadowPath`, never live blur.
2. **States:**
   - *at rest*: full wall height;
   - *latched* (an on/off key that is on): the face sits about 4 pt lower and the LED is on;
   - *pressed* (momentary): fully sunk, with an inner shadow and the face darkened slightly.

   The press animates the face offset on the render server, with no per-frame CPU work.
3. **Embossed legends:** a one-pixel dark copy under every key label and icon, and the backlit tint when the LED is on.
4. **Fader caps** (channel, tempo, crossfader):
   - Mixxx's construction as `CALayer`s: three contact-shadow layers, the chamfer as two triangular sublayers, the inset face, grip lines, and the two-tone indicator line;
   - **slot tick scales** beside the tracks.

   All layers are static and only the cap layer moves, as today.
5. **Knobs:** an LED ring arc for the value (crisp, no bloom), a chamfered skirt, and the same top-left light.
6. **Performance rules stay:**
   - no glass, no backdrop blur behind animated content, no per-frame CPU redraw;
   - shadows are rasterized or path-based.

## 6. Learn Lyra

Lessons that mention moved controls need new text and narration:

- **Lite:** "Let Lyra DJ" (Meet Autopilot, Keep playing, Autopilot does it for you) and the ×2 step.
- **Advanced:** "Autopilot and Mix now", "Autopilot follows them", "Autopilot, advanced" (the Autopilot strip), the effects rack steps, and the tempo-fix steps.

They become AI DJ lessons. Spotlight anchors move to the new controls, the "Show me" demos use the new paths, `Scripts/generate_narration.sh` re-records only the changed lines on the owner's server, and the showcase pictures are regenerated.

## 7. Work packages

| WP | Package | Size | Depends on |
|---|---|---|---|
| C0 | Scaffold: frozen contracts (session source modes, continuation API, setting migration, AI DJ setup model, moves-target API, fader and keycap style types) | S | – |
| C1 | Session modes and continuation (LyraCore), replacing the refill; genre inference; advisor for queue songs; setting migration; tests | L | C0 |
| C2 | AI DJ setup panel, top bar, live strip for every run, the mixer's AI DJ key and its status | M | C0 |
| C3 | Mixer declutter: the crossfader right-click curve menu, the moves row with the touched-deck target, removal of the old rows | M | C0 |
| C4b | Header: AI DJ wide key, A ▸ B status strip, compact master, Record and Cast keys, the ⋯ menu with View (Lite/Advanced, ⌘1/⌘2), Routing, Compact, Settings and Learn | M | C0, C2 |
| C4 | Deck declutter: effect key and menu (slots, beat fraction, XY pad), BPM long-press tempo fix, removal of the old controls | M | C0 |
| C5 | Hardware feel: keycap wall, chamfer, latched and pressed states, embossed legends; fader caps and slot ticks; knob LED rings | L | C0 |
| C6 | Learn Lyra: lesson text, anchors, demos, narration re-record, showcase pictures | M | C1–C5 |
| C7 | Waveforms rebuilt: full-resolution analysis, frequency colours, parallel lanes with bars and the mix window, zoom (its own plan: [waveforms-plan.md](waveforms-plan.md), packages W0–W6) | XL | C0 |
| C8 | Crate rebuilt: one search across everything, a song table with mini RGB waveforms, BPM difference and key-fit lights, Up next always visible, decks fold while browsing so the waveforms stay (its own plan: [crate-plan.md](crate-plan.md), packages K0–K6) | XL | C0, C7 (W1) |

The fader drawing moves into its own file in C0, so C3 (mixer layout) and C5 (fader looks) never edit the same file.

## 8. Risks

- **Muscle memory:** existing users lose the AUTO row and the A/B key. The AI DJ key and the moves labels must make the new places obvious, with a one-time tip after the update.
- **Genre inference** on a mixed queue can guess wrong. The continuation says what it inferred in the DJ notes, and one click changes it.
- **Small screens:** the cleaner console must still fit 1320×840, and the visible key walls must not grow the layout.
- **Look versus speed:** the keycap and fader layers must stay static and rasterized, so they cost nothing per frame.
