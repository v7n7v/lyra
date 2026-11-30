# Lyra for Windows: UI specification

Status: spec for the P3 build, 2026-11-28. Written from the plans and concept images; the Mac overhaul branch (`overhaul/*`) was not available, so behaviour came from the pre-overhaul Mac sources. It is read-only reference: nothing here changes the Mac app.

**Corrected against the merged overhaul code (a643f41, 2026-11-29).** The overhaul code is now the source of truth for behaviour (what shows when, thresholds, wording, keys); the plans and concept images remain the source for look. Passages corrected against the code are marked *(overhaul code)*. The "Mac today" table below describes the pre-overhaul Mac; the overhaul has merged, so the Mac now follows its right-hand column except where a passage is marked.

**Surface:** a native Win32 top-level window, composed with DirectComposition, drawn with Direct2D and DirectWrite. Native `EDIT` controls are used only where the user types text (search, vibe, model, URLs, API keys). Everything else (keys, faders, knobs, meters, waveforms, menus, tooltips) is custom drawn.

## 0. Sources and precedence

| Priority | Source | Used for |
|---|---|---|
| 1 | `docs/plans/windows-port-plan.md` §1 (owner's design rules) | The rules that never bend |
| 2 | `ai-dj-merge-clean-console-plan.md`, `waveforms-plan.md`, `crate-plan.md`, concept images in `docs/mockups/` | The new design: what is on screen and how it looks |
| 3 | `lite-advanced-modes-plan.md`, `ai-dj-plan.md`, `streaming-services-plan.md`, `tutorial-plan.md` | Behaviour, Lite scope, AI DJ setup, Learn Lyra |
| 4 | Mac code (`Sources/LyraApp`, `LyraCore`, `LyraDSP`) | Ranges, defaults, states, interaction numbers, API names |

**Where the Mac app today differs, the plans and mockups win.** The differences that matter, so nobody copies the old behaviour by mistake:

| Area | Mac today | This spec (plans/mockups) |
|---|---|---|
| Header | 11 items (Lyra, AI DJ, status pill, Lite, Advanced, Master, Cast, Routing, Record, Compact, Settings, Learn) | 7 items: Lyra, AI DJ key, A ▸ B strip, Master block, Record key, Cast icon, ⋯ menu |
| Mixer | Curve row, AUTO/Style/Bars/Glide/Steady row, separate A/B target key, VU spine of 40 segments | Curve in a crossfader right-click menu; one AI DJ key + Skip; moves aim at the last-touched deck; 16-segment meter |
| Deck | ÷2/×2 keys, MIX flag, 4 effect-slot keys, ½ ¾ 1 keys, "20 FX", FX / XY tabs, "FX Ready" label, folder button | Long-press BPM for ÷2/×2; right-click progress bar for mix points; one effect key opening one effect menu (effects, beat fraction, XY pad); no folder button |
| Waveforms | 600-column overview, fixed palette, rounded bars, shown only when the window is 920 pt tall or more | 150 columns per second, RGB by frequency, filled envelope, two parallel lanes on one time scale, always on top |
| Crate | Four tabs, websites, a 240 pt minimum, "make the window taller" bar | One search, song table with mini waveforms and fit lights, Up next always visible, decks fold while browsing |
| Light | The knob arc and some labels have glow/shadow | Light only inside LEDs and lit legends: no bloom, wash or halo anywhere |
| Colours | "Frosted" deck colours `#7AB8FA` / `#EBB87A` | Mockup colours `#3B9CFF` / `#FF9A2E` |
| AI DJ | AUTO (Autopilot) and AI DJ are two features | One feature, AI DJ, with sources "My queue" and "Pick for me" |

Units: **dp** = device-independent pixel (1/96 in, DirectWrite/Direct2D DIPs). One Mac point is treated as one dp, so every Mac number below carries over 1:1. All sizes are at 100 % scale. The mockup PNGs are 1200×1200 artboards at roughly 1.8–2× the dp size; use their ratios and colours, not their pixel counts.

---

## 1. Visual system

### 1.1 Rules (owner, 2026-11-28; apply everywhere)

1. **Hardware keycaps on the deck and mixer** (and the header's AI DJ and Record keys): visible wall, top-left chamfer, latched keys sit lower, embossed legends. Mixxx-style fader caps with slot ticks.
2. **Flat, simple controls everywhere else** (crate, settings, popovers, menus, Learn Lyra card, AI DJ setup): text and icons on a soft fill; the selected item gets a flat, slightly lighter fill. No walls, no chamfers.
3. **Light comes only from LEDs and stays inside them.** No glow, bloom, halo, blur-shadow of light, lit key face, tinted row, or wash. A lit legend (text or icon tinted by its LED colour) is allowed; it has no halo. This also removes today's Mac knob-arc glow, pointer glow and Lyra-mark glow.
4. **No glass, no backdrop blur, no acrylic/Mica.** Every surface is opaque.
5. **No per-frame CPU redraw of static content.** See §4.

### 1.2 Colour tokens

All colours are sRGB. `a` is alpha. Hex was sampled from the mockups where the mockup shows the element, otherwise read from `HardwareTheme.swift` (Mac RGB × 255), marked *(Mac)*; values I derived are marked *(derived)*.

**Surfaces**

| Token | Hex | Where |
|---|---|---|
| `bg.window` | `#0D0E11` | Window background (all mockups) |
| `bg.stage` | `#0B0C0F` | Behind the waveform stage and crate board |
| `lane.bg` | `#0C0D10` | Waveform lane and overview background |
| `panel.card` | `#1B1E24` | Deck card, header bar, popovers, flat panels |
| `panel.outer` | `#15171C` | Mixer shell (outer), crate Up-next card, folded-deck bar |
| `panel.inner` | `#121418` | Mixer inner, header sub-blocks, crate board |
| `panel.tray` | `#171A1F` | Effects tray on the deck |
| `panel.gradient` | `#1C1F24` → `#15171B` → `#111216` | Optional vertical gradient on deck/mixer panels *(Mac `panelTop/Mid/Bottom`)*; use `panel.card` flat if gradients are not wanted |
| `hairline` | `#2A2D34` | 1 dp borders of panels, chips, cells |
| `edge` | `#3A3F48` | Border of keys and pills, key hairline |
| `well.deep` | `#060708` | Recess around a key |
| `well.slot` | `#0B0C0F` | Fader slot, knob socket |
| `well.meter` | `#0F1114` | Meter background |
| `field` | `#0C0D10` | Edit box background |
| `row.sel` | `#1D2027` | Selected / hovered crate row, selected source |
| `row.hover` | `rgba(255,255,255,0.06)` | Flat button hover *(Mac `flatFill`)* |
| `flat.on` | `rgba(255,255,255,0.13)` | Flat tab / button selected *(Mac)* |
| `flat.press` | `rgba(255,255,255,0.10)` | Flat button pressed *(Mac)* |
| `flat.track` | `rgba(255,255,255,0.045)` | Track behind flat tab groups, live strip fill *(Mac)* |

**Keycap material**

| Token | Hex | Where |
|---|---|---|
| `key.face.top` | `#3C3F47` | Face gradient top (rest) *(material study: `#3A3D45` – `#3B3E45`)* |
| `key.face.bottom` | `#2A2D34` | Face gradient bottom (rest) |
| `key.face.latched.top` | `#3B3E45` | Latched face top (material study) |
| `key.face.latched.bottom` | `#2F3239` | Latched face bottom (material study) |
| `key.face.pressed` | `#292C31` | Pressed face, flat (material study) |
| `key.chamfer.light` | `#5A5E67` | Top-left chamfer start *(derived)* |
| `key.chamfer.dark` | `#15171B` | Bottom-right chamfer end *(derived)* |
| `key.wall.top` | `#16171B` | Wall gradient near the face *(derived)* |
| `key.wall.bottom` | `#0C0D0F` | Wall gradient at the bottom (material study `#0C0D0F`) |
| `legend.off` | `#D9DCE2` | Key legend, LED off (material study) |
| `legend.emboss` | `rgba(0,0,0,0.65)` | The dark copy under every legend |

**Text**

| Token | Hex | Where |
|---|---|---|
| `text.title` | `#F2F4F7` | Deck title, big numerals |
| `text.primary` | `#E8EAEE` | Table titles, labels, knob pointer |
| `text.secondary` | `#9AA0AA` | Artist, knob labels, subtitles |
| `text.tertiary` | `#7B818B` | Service name, column headers, durations |
| `text.quiet` | `#646A74` | Footer hints, disabled text |

**Deck and LED colours**

| Token | Hex | Where |
|---|---|---|
| `deckA` | `#3B9CFF` | Deck A dot, letter, LED, waveform tag, "ON A" |
| `deckA.dim` | `#2A5B8F` | Crossfader A half |
| `deckA.progress` | `#7FB6F0` | Deck progress fill (mockup) |
| `deckA.mix` | `#3B7FD0` | Header strip progress fill (mockup) |
| `deckB` | `#FF9A2E` | Deck B dot, letter, LED, "ON B" |
| `deckB.dim` | `#8F5A1C` | Crossfader B half |
| `deckB.progress` | `#FFBF7A` | Deck B progress fill *(derived: mockup shows only A)* |
| `led.green` | `#23D36A` | Playing, AI DJ on, fits, meter normal |
| `led.green.dim` | `#16301E` | Meter segment off |
| `led.amber` | `#FFB020` | Meter warn, "lifts the energy", amber legends *(derived from Mac `#FFB333`)* |
| `led.amber.dim` | `#3A2A12` | Meter segment off |
| `led.red` | `#FF2E47` | Record, kill, clip *(Mac `ledRed`)* |
| `led.red.dim` | `#3A1416` | Record LED off, meter segment off (header mockup) |
| `led.blue` | `#3B9CFF` | Same as `deckA`; used for generic "on" LEDs and spotlight ring |
| `led.grey` | `#6B7079` | "Key clashes" fit light *(derived: mockup grey dot)* |
| `led.core` | `#F2FFF7` | White-hot core of a lit LED (material study) |
| `legend.lit.green` | `#C9F2D6` | Lit legend of a green-LED key (material study "AI DJ") |

Lit legend colour for other LEDs: mix the LED colour 78 % with white 22 % *(derived from the green example)*.

**Waveform colours** (waveforms plan §2)

| Token | Hex |
|---|---|
| `wf.bass` | `#FF3A2A` |
| `wf.mid` | `#2EE270` |
| `wf.high` | `#4092FF` |
| `wf.full` | `#F4F6FF` (all three bands strong) |
| `wf.end` | `#FF4FD8` (last 30 s strip on an overview) |
| `wf.simple.A` / `.B` | `deckA` / `deckB` (Simple style) |

**Hot-cue colours** (one LED colour per slot, as the Mac: blue, green, amber, red; the stored `HotCue.colorHex` default is `#38BDF8`): slot 1 `#3B9CFF`, slot 2 `#23D36A`, slot 3 `#FFB020`, slot 4 `#FF2E47`. The waveform mockup shows flag 2 green and flag 1 blue, which matches.

**Lyra mark ring:** gradient `#40A8FF` → `#9473FF` (≈ `(0.58,0.45,1.0)`) → `#FFB34D`, 300° arc, round caps, no shadow *(Mac `LyraMark` minus its glow)*.

### 1.3 Typography

The repo has no font files (`Assets/` holds the app icon, narration and samples only). The Mac uses the system font (SF Pro), SF Pro Rounded for many labels, and SF Mono for numbers.

| Role | Windows font | Notes |
|---|---|---|
| UI text and legends | **Segoe UI Variable Text** (sizes ≤ 15 dp), **Segoe UI Variable Display** (≥ 16 dp) | Ships with Windows 11. Fallback on Windows 10: Segoe UI. There is no rounded equivalent; the mockups are not rounded either. |
| Numerals (BPM, time, rate, percentage, tags) | **Cascadia Mono**, bundled as a private font (SIL OFL) in `Assets/Fonts/` through `IDWriteFactory5::CreateInMemoryFontFileLoader` | Fallback: Consolas. Tabular figures matter: the readouts must not jitter. |
| Ge'ez (Amharic, Tigrinya) song titles | DirectWrite system fallback (**Segoe UI Ethiopic**, then **Nyala**) through a custom `IDWriteFontFallback` | Ethiopian is the first AI DJ genre; test titles in Ge'ez script at every size. |
| Icons | **Segoe Fluent Icons** (Win11) / Segoe MDL2 Assets (Win10) for flat controls; **vector geometry** for keycap legends (play, pause, skip, headphones, record dot) | Keycap legends need an offset dark copy, so they are drawn as paths, not font glyphs. |

Weight mapping: Mac `bold` = 700, `black` = 900 → use 700 plus +0.3 dp tracking (Segoe UI Variable stops at 700); `semibold` = 600; `medium` = 500 (Segoe UI Variable has 400/600/700, so 500 renders as 600 at ≤ 11 dp and 400 otherwise: pick 400 for secondary text, 600 for emphasis).

Type scale (dp; `tr` = tracking; sizes carry over from the Mac code unless marked mockup):

| Style | Size / weight | Font | Used for |
|---|---|---|---|
| `title.app` | 18 / 600, tr +0.4 | UI Display | "Lyra" wordmark |
| `deck.title` | 22 / 700, tr −0.35 (compact deck: 17) | UI Display | Song title, up to 2 lines (compact: 1) |
| `deck.artist` | 15 / 400 (compact: 12.5), `text.secondary` | UI | Artist · length |
| `deck.album` | 11.5 / 400, 48 % white | UI | Album (regular deck only) |
| `caption.status` | 10 / 700, tr +1.0, caps | UI | NOW PLAYING / CUED / READY TO MIX |
| `num.bpm.big` | 24 / 700 *(mockup)* | UI Display, tabular | Tempo row BPM |
| `num.bpm` | 16 / 700 (compact: 14) | Mono | BPM in pills |
| `num.time` | 22 / 700 *(mockup: 01:24)* | UI Display, tabular | Platter elapsed; remaining 12 / 400 `text.secondary` |
| `num.rate` | 11.5 / 700 | Mono | "1.000×" |
| `num.small` | 9.5–11 / 600 | Mono | Progress duration, hot-cue time, tags |
| `key.legend.xl` | 22 glyph | Path | Play / pause |
| `key.legend.l` | 15 / 900→700 | UI | Hot-cue number |
| `key.legend.m` | 11.5–12.5 / 700 | UI | Moves, SYNC (10.5), FX ON (12.5), tempo fix (10.5) |
| `label.knob` | 9.5–10 / 700, tr +0.4, caps | UI | TRIM FILTER HI MID LOW WET |
| `label.badge` | 11 / 700 | UI | CH A, DECK A |
| `label.section` | 10 / 600–700, tr +0.8, caps, `text.tertiary` | UI | LEVELS, crate column headers, UP NEXT |
| `flat.tab` | 12 / 600 selected, 500 otherwise | UI | Flat tabs and segments |
| `flat.button` | 11.5 / 500 | UI | Flat text buttons |
| `flat.tag` | 10.5 / 600 | Mono | BPM, key, "Auto" tags |
| `row.title` / `row.artist` | 12.5 / 600; 11 / 400 `text.secondary` | UI | Crate table |
| `aidj.key.title` / `.sub` | 15 / 700; 11.5 / 500 in `led.green` *(mockup)* | UI | Mixer AI DJ key; header key is 14 / 11 |
| `hint` | 11 / 400, `text.quiet` | UI | Footer hints |
| `tooltip` | 11 / 400 | UI | Tooltips |

Text rendering: DirectWrite, `DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC`, ClearType off on bitmaps that are composited over transparency (use grayscale AA in cached key bitmaps; ClearType only on opaque panel backgrounds).

### 1.4 Spacing grid and radii

Base unit 4 dp. Allowed spacings: 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24. Common values from the Mac layouts: window side padding 14; vertical gap between regions 10; gap between deck, mixer, deck 14; panel padding 16 (mixer) / 16–20 (deck); control rows 8–12 apart.

| Element | Radius (dp) |
|---|---|
| Deck card, mixer shell | 26 |
| Header bar | 20 |
| Popover / menu panel | 12 |
| Learn Lyra card | 14 |
| Effects tray | 16 |
| Artwork | 16 (compact 12) |
| Keycap (by height H of the layout box) | H ≥ 56: 14 · 48–55: 12 · 40–47: 11 · 36–39: 10 · 30–35: 9 · < 30: 7 |
| Well around a key | key radius + 2 |
| Flat control (button, tab, field, chip) | 6 |
| Flat tab group track | 8 |
| Tag | 5 |
| Pills (readouts, badges) | full capsule |
| Fader cap | 5 (vertical) / 6 (horizontal) |
| Fader slot | half its width |

### 1.5 Keycap

The keycap is the main piece of the hardware feel. **The layout box includes the wall**, so walls never grow the layout (plan §8 risk): a key of box height `H` has a face of height `H − wall` at rest.

**Dimensions**

| Box height H | Wall | Latched drop | Corner radius |
|---|---|---|---|
| ≥ 48 | 6 | 4 | 12–14 |
| 36–47 | 5 | 3 | 10–11 |
| 28–35 | 4 | 3 | 7–9 |
| < 28 | 3 | 2 | 7 |

**States** (face offset `dy` from the rest position, positive = down)

| State | Face offset | Wall visible | LED | Face fill | Notes |
|---|---|---|---|---|---|
| Rest | 0 | `wall` | off | `key.face.top` → `key.face.bottom` | |
| Latched (an on/off key that is on) | `latched drop` | `wall − drop` | on | `key.face.latched.*` | "sits about 4 pt lower and the LED is on" |
| Pressed (momentary, while the button is down) | `wall` (fully sunk) | 0 | unchanged | `key.face.pressed` | Inner shadow, face darkened |
| Disabled | 0 | `wall` | off | rest fill at 45 % opacity, legend `text.quiet` | |
| Hover | 0 | `wall` | unchanged | rest + 3 % white overlay | Keys do not glow or change colour on hover; hover only on deck and mixer where a pointer cursor matters |
| Keyboard focus | 0 | `wall` | unchanged | rest | 1.5 dp ring `rgba(255,255,255,0.55)` outside the well, 2 dp gap |

A key that is both latched and held shows the pressed offset, then returns to latched on release.

**Layers, back to front** (coordinates in dp, key box origin top-left, `W×H` box, `f = H − wall` face height, `r` radius, `d` = face offset of the current state)

1. **Well:** rrect `(−3, −3, W+6, H+6)` radius `r+3`, fill `well.deep` `#060708`, 1 dp stroke vertical gradient `rgba(0,0,0,0.8)` → `rgba(255,255,255,0.10)`. Skipped for keys inside flat strips (header Record key keeps it).
2. **Contact shadow:** rrect `(0.5, wall+1.5, W−1, f)` radius `r`, fill `rgba(0,0,0,0.55)`; second rrect `(1, wall+3, W−2, f)` fill `rgba(0,0,0,0.25)`. Pre-blurred once into the cached bitmap (D2D `Shadow` effect, std dev 1.5 dp); never blurred live. Drawn only while `d < wall` (a fully sunk key has no shadow).
3. **Wall:** rrect `(0, wall, W, f)` radius `r`, fill vertical gradient `key.wall.top` → `key.wall.bottom`, plus a 1 dp lip along the bottom and right edges `#050506` (Mixxx's crisp black lip). The wall is the same width as the face; the face covers it from above.
4. **Face:** rrect `(0, d, W, f)` radius `r`:
   - base: vertical gradient `key.face.top` → `key.face.bottom`;
   - side shade (curvature): horizontal overlay `rgba(255,255,255,0.04)` at the left edge → `rgba(0,0,0,0.12)` at the right edge;
   - inset: rrect inset 2 dp, radius `r−2`, vertical gradient `rgba(255,255,255,0.05)` → `rgba(0,0,0,0.10)` (Mixxx's "inset face").
5. **Chamfer:** 1.25 dp stroke on the face outline inset 0.6 dp, **linear gradient from the top-left corner to the bottom-right corner**: `key.chamfer.light` at 0 → `rgba(255,255,255,0.05)` at 0.45 → `key.chamfer.dark` at 1. Plus a 1 dp `edge` `#3A3F48` hairline outside it at 40 % opacity so the cap separates from the well. (This replaces the Mac's even top highlight.)
6. **Pressed inner shadow** (pressed only): rrect clip of the face, a 4 dp wide gradient from the top and left edges `rgba(0,0,0,0.45)` → 0, and `rgba(0,0,0,0.12)` fill over the whole face.
7. **Legend:** drawn twice, in the face's coordinate system moved by `d`: first the dark copy offset (0, +1) in `legend.emboss`, then the legend in `legend.off`; **lit** = tinted to the LED's lit-legend colour, same position, no halo. The legend's visual centre is 3 dp above the face centre when a LED is present (Mac `offset(y: −3)`).
8. **LED lens** (bottom centre of the face, `d`-offset): width `min(30, max(10, 0.32 W))`, height 3 (2.5 when `H < 44`), capsule, centre at `y = d + f − (H ≥ 44 ? 6 : 4.5)`.
   - Off: vertical gradient `rgba(0,0,0,0.85)` → `ledColor` at 22 % alpha; 0.5 dp stroke `rgba(255,255,255,0.07)`.
   - On: vertical gradient `led.core` at 96 % → `ledColor` → `ledColor` at 92 %; 0.5 dp stroke `ledColor` at 90 %.
   - **Nothing is drawn outside the capsule.** No outer glow, no spill onto the face.

**Caching:** key bitmaps are rendered per `(W, H, r, state, ledColor?, lit, deviceDpi)` into `ID2D1Bitmap1` with `D2D1_BITMAP_OPTIONS_TARGET`; layers 1–6 and 8 are a single bitmap per state; the legend is a separate cached text bitmap (or a DirectWrite layout drawn into the key's own visual only when the text changes). A key is two composition visuals: **base** (well + shadow + wall, never changes) and **face** (face + legend + LED, animated). Press and latch animate the face visual's vertical offset on the compositor (§4).

**Segmented keys** (Mac `HardwareSegmented`: crossfader curve, sync mode, Lite transition style): a row of mini keycaps, 5 dp apart; the selected key is latched with its LED on. Used on the deck and mixer only; settings and popovers use flat tabs.

**Backlit legend rule:** keys whose legend is an icon or word (AI DJ, Drop A) light the legend + LED when on; the face colour never changes.

### 1.6 Faders (Mixxx-style caps, slot ticks)

Mixxx values (plan §5) in bold. Three fader types: **vertical channel fader**, **horizontal crossfader**, **horizontal tempo / master slider**.

**Slot**
- Vertical channel fader: slot 6 dp wide, full travel height, radius 3, fill `well.slot` `#0B0C0F`, 1 dp inner shadow on the top and left edges (`rgba(0,0,0,0.7)`), 1 dp lower lip `rgba(255,255,255,0.06)`.
- Crossfader: slot 4 dp tall; split at centre: left half fill `deckA.dim`, right half `deckB.dim` (the mockup shows both halves coloured, with a 1 dp `#3A3F48` centre mark at 0 that is 14 dp tall).
- Tempo slider: slot 4 dp, fill `well.slot`, no colour; master slider: slot 4 dp with `led.green` fill from the left to the cap centre.
- Channel fader value fill: a 3.5 dp wide bar from the bottom of the slot to the cap centre in the deck colour (`deckA` / `deckB`), no glow.

**Tick scales** (beside the slot): 11 ticks at every tenth of the travel on both sides (vertical) or above (horizontal); major ticks (0, 0.5, 1.0) 8 dp long, minor 5 dp, 1 dp thick, `#5B616B` at 70 %; offset 10 dp from the slot edge. The crossfader shows 5 ticks (0, 25, 50, 75, 100 %) above the slot, the end ticks tallest and the centre tick marked.

**Cap** (vertical 34×20, crossfader 28×36, tempo 32×24, master 20×30), layers back to front:
1. **Three contact shadows** `rgba(0,0,0,0.15)`, `0.50`, `0.80`, rrects of the cap size offset `(0, 1)`, `(0, 2)`, `(0, 3.5)` for vertical caps and `(1, 0)`, `(2, 0)`, `(3.5, 0)` for the crossfader (static, pre-rendered).
2. **Bevel, two triangles:** the cap's rrect split on its diagonal; the top-left triangle `#444444`, the bottom-right triangle `#1A1A1A`, so it reads machined with light from the top-left.
3. **Inset face:** rrect inset 1 dp, fill `#262626`, with a faint vertical gradient (`#2B2B2B` → `#222222`).
4. **Grip lines** (vertical channel cap only): two 1 dp lines above and two below the indicator, spaced 3 dp, `#121316` with a 1 dp `#4A4D55` highlight 1 dp below each.
5. **Indicator:** vertical caps: a horizontal line 24×2.5 dp; crossfader: a vertical line 2.5×22 dp. **Two-tone**: core `#B85A00` (material study) 2 dp, plus a 1 dp bright `#FF9A2E` highlight on its top (or left) edge.
6. Crossfader only: the **left half of the cap is darkened** (black at 12 %) to look cylindrical.

The cap is the only moving layer; everything else is static. The slot fill and the cap move together; the fill bar changes size on the compositor via a scale transform on a pre-rendered bar bitmap.

### 1.7 Knobs

Sizes: TRIM and FILTER 46, EQ (HI, MID, LOW) 44, WET 52 (dp, diameter of the cap). Control box = `size + 8` square, plus a label row 16 dp tall below.

Layers, back to front:
1. **Socket:** circle `size + 6` fill `well.slot`, 1 dp stroke `rgba(255,255,255,0.06)` on the lower half and `rgba(0,0,0,0.8)` on the upper half (recess).
2. **LED ring arc:** radius `size/2 + 2`, 3.1 dp stroke, round caps, 270° sweep from 135° (bottom left) clockwise to 45° (bottom right), measured from 3 o'clock. Value arc in the LED colour (crisp: **no second wide glow stroke**). Unipolar knobs fill from the start; bipolar knobs (trim, filter, EQ) fill from 12 o'clock to the value, with a minimum visible length of 0.4 % so the centre is marked. The unfilled arc is not drawn (or drawn at 10 % of the LED colour as a track; recommended).
3. **Skirt:** circle `size` fill `#1B1D22`, 1 dp chamfer stroke (top-left `#4A4D55` → bottom-right `#0E0F12`).
4. **Cap:** circle `0.78 × size`, centred; fill linear gradient top-left `#42464D` → bottom-right `#2B2E35`, 1 dp chamfer stroke as above; a faint inner circle `0.62 × size` `rgba(255,255,255,0.03)`.
5. **Pointer:** 2.4 dp wide, `0.35 × cap` long, from 8 % of the cap diameter inside its edge, `text.primary` `#E8EAEE`; rotates `−135° + normalized × 270°`. Kill state: `led.red`. **No shadow or glow on the pointer.**

LED colours (Mac): TRIM amber `#FFB020`, FILTER green `#23D36A`, HI red `#FF2E47`, MID blue `#3B9CFF`, LOW green `#23D36A`, WET blue (`#3B9CFF`; the effects row follows the deck colour in the mockup).

Static layers 1, 3, 4 are one cached bitmap per size; layer 2 and 5 update on value change (event-driven, on drag).

### 1.8 LED

A standalone LED (status dots: the "● DECK A" dot, fit lights, source dots, header AI DJ light, recording dot, Cast, the AI DJ status) is the same lens as the key LED but circular: diameter 6–8 dp (7 for deck dots, 6 for small, 8 for the AI DJ status).
- Off: fill `rgba(0,0,0,0.85)` → `ledColor` at 22 %, stroke `rgba(255,255,255,0.07)`.
- On: radial `led.core` at the centre (radius 25 %) → `ledColor`; stroke `ledColor` 90 %.
- No glow, ever.

### 1.9 Level meter

- **Mixer meter ("LEVELS" spine):** box 36 × (channel-fader height, 128 dp), two columns (L, R), **16 segments per column** (mockup: 16 rows; Mac used 40), column width `(36 − 10 − 3) / 2 = 11.5`, gap between columns 3, padding 5 / 6, segment gap 1.8.
  - Colours from the bottom: segments 0–12 green, 13–14 amber, 15 red. Lit: `led.green` `#23D36A`, `led.amber` `#FFB020`, `led.red` `#FF4D4D`. Off: `led.green.dim` `#16301E`, `led.amber.dim` `#3A2A12`, `led.red.dim` `#3A1416`. (The Mac split was 68 % / 20 % / 12 %: 0–10 green, 11–13 amber, 14–15 red; the mockup shows one red and two amber. Mockup wins.)
  - Background `well.meter` `#0F1114`, radius 8, 1 dp `rgba(255,255,255,0.05)` border.
  - Peak hold: one segment in `rgba(255,255,255,0.92)` that falls 0.012 of full scale per frame at 60 Hz (scale to the frame time); no glow around it.
- **Header master meter:** two vertical bars, 10 segments each, 5 dp wide, 28 dp tall (mockup shows a small three-bar glyph), same colours, same ballistics.
- **Ballistics** (Mac): input = `masterPeakLeft/Right` clamped to 0…1.2; fast attack (instant), release `level × 0.82` per 60 Hz frame; `lit = ceil(level × segments)`.
- Lit state is drawn by repainting only the changed segments into the meter's own surface.

### 1.10 Flat controls (everywhere that is not deck or mixer)

From `FlatControls.swift`:
- **Flat button / tab:** height 24, radius 6, padding 8 (text button) or 10 (tab), label 11.5 / 12 dp. Fill: none; hover `row.hover`; pressed `flat.press`; selected `flat.on`. Label colour: `rgba(255,255,255,0.62)` → `0.95` on hover or selected; disabled `0.28`; prominent (a call to action) `led.blue`.
- **Tab group:** tabs on a `flat.track` track, radius 8, padding 2, gap 2.
- **Icon button:** 26 × 24.
- **Tag:** height 18, radius 5, padding 7, mono 10.5 / 600; fill = text colour at 8 %.
- **Search / edit field:** height 24 (settings) or 36 (crate search), radius 6 (crate search 10), fill `rgba(255,255,255,0.06)` (crate search `field` `#0C0D10` with `hairline` border), text 12 dp.
- **Switch (toggle):** 34×18 track `rgba(255,255,255,0.12)`, knob 14 dp circle `text.secondary`; on: track `rgba(35,211,106,0.35)`, knob `led.green` (a state colour, not a glow).
- **Slider:** 4 dp track `rgba(255,255,255,0.12)`, fill `deckA` (settings) , thumb 14 dp circle `#E8EAEE`.
- **Popup menu rows** (custom-drawn): height 28, padding 12, `panel.card` fill, 1 dp `edge` border, radius 10, hover `row.sel`, separator 1 dp `hairline`, disabled `text.quiet`. A selected row shows a 6 dp LED dot (`led.green`) at the left instead of a check mark.
- **Tooltip:** `panel.outer` fill, `edge` border, radius 6, padding 8×5, 11 dp text, 500 ms delay, no shadow.

### 1.11 Panels and surfaces

- **Deck card / mixer shell / header:** rounded rect, fill `panel.card` (deck, header) or `panel.outer` with `panel.inner` inset 8 dp (mixer, as in the mockup: shell radius 26, inner radius 22); 1 dp border `hairline`; 1 dp inner top highlight `rgba(255,255,255,0.05)`. No drop shadow (the Mac's blur shadow is optional and, if kept, is a pre-rendered path shadow under the panel: `rgba(0,0,0,0.5)`, 16 dp, offset y 8, cached once).
- **Deck atmosphere:** the Mac tints the deck from the artwork. Not in the new design (mockups show a flat card); omit. *(Open question 12.)*
- **Window backdrop:** flat `bg.window`. The Mac's animated mesh gradient and vignette are not in the mockups; omit.
- **Pills (readouts):** capsule, fill `panel.inner` or `field`, 1 dp `hairline`; the deck chip "● DECK A" and "● CH A" are pills with an LED dot.
- **Popover / panel (AI DJ setup, routing, effect menu, BPM menu, settings):** `panel.card`, `edge` border, radius 12, 16 dp padding, one level of nesting only, no shadow beyond a 1 dp border and a 12 dp pre-rendered contact shadow `rgba(0,0,0,0.45)`.

---

## 2. Layout

### 2.1 Window

| Property | Value |
|---|---|
| Default size | 1440 × 900 dp, centred on the primary display's work area |
| Minimum size | **1320 × 840 dp** (plan §8: "the cleaner console must still fit 1320×840"; same as the Mac) |
| Maximum | None; extra width goes to the decks and the waveform lanes, extra height to the waveform stage and the crate |
| DPI | Per-Monitor V2 (`SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)`). All layout in dp, `px = dp × dpi / 96`. On `WM_DPICHANGED` resize to the suggested rect, rebuild every cached bitmap at the new DPI, keep waveform tiles' *time* ranges and re-rasterize in the background (old tiles stay, scaled, until the new ones arrive). |
| Small screens | Minimum is in dp, so a 1920×1080 panel at 150 % (1280×720 dp) is below it. Rule: if the work area in dp is smaller than 1320×840, apply a uniform **fit scale** `s = max(0.8, min(workW/1320, workH/840))` on top of the DPI scale, so the layout is always laid out as 1320×840 dp at least. Below `s = 0.8` the window may scroll nothing: it simply refuses to shrink below 1056×672 dp. *(Open question 2.)* |
| Frame | Standard caption and borders with the dark title bar (`DWMWA_USE_IMMERSIVE_DARK_MODE`) and caption colour `bg.window` (`DWMWA_CAPTION_COLOR`), so there is no custom caption to build. The Mac's 26 dp top inset (for its traffic lights) is not needed. *(Open question 3.)* |
| Composition | `WS_EX_NOREDIRECTIONBITMAP` top-level window; `IDCompositionDevice` target created with `topmost = FALSE` so child `EDIT` windows draw above the visual tree *(verify in the first prototype)*. |
| Fullscreen | F11 toggles borderless fullscreen; same layout, extra height to the stage and crate. |
| Compact | Never automatic *(overhaul code)*: only the user's choice, in ⋯ ▸ Compact Layout (Advanced only). A window shorter than 920 dp gets the compact waveform stage instead (§2.11). |

### 2.2 Regions at 1440 × 900 dp

All pads: 10 dp top and bottom, 14 dp sides; 10 dp gaps between regions.

```
y=0   ┌───────────────────────────────────────────────────────────────────┐
y=10  │ HEADER                                           56 dp            │
y=76  ├───────────────────────────────────────────────────────────────────┤
      │ WAVEFORM STAGE  lanes A, B (one time scale) + overviews           │
      │                                  by height class: see below │
y=334 ├───────────────────────────────────────────────────────────────────┤
      │ DECK A (486)      │ MIXER (412)       │ DECK B (486)              │
      │ console row: fixed 516 dp                                         │
y=850 ├───────────────────────────────────────────────────────────────────┤
      │ [AI DJ live strip 36 dp + 10 gap, only when it fits]              │
      │ CRATE collapsed line 40 dp                                        │
y=890 └─ 10 pad ──────────────────────────────────────────────────────────┘
```

| Region | Height | Share of 900 | Width |
|---|---|---|---|
| Header | 56 | 6.2 % | 1412 (full, minus 14 + 14) |
| Waveform stage | by height class (the compact stage at 1440 × 900; see below) | 27.6 % | 1412 |
| Console row | **516 fixed** | 57.3 % | deck 486 · mixer 412 · deck 486, gaps 14 |
| AI DJ live strip | 36 (+10 gap) | 4 % when shown | 1412 |
| Crate (collapsed) | 40 | 4.4 % | 1412 |
| Padding and gaps | 10 + 10 + 10 + 10 | 4.4 % | |

*(overhaul code)* The stage is not a flexible block: with the crate collapsed it takes one of three sizes by the client height `H` (the console content, below the title bar), from `CrateShellLayout` and `WaveformStageMath`:

| Client height `H` (collapsed crate) | Stage |
|---|---|
| `H` < **920** | **Compact stage**: sized to the room the decks, mixer, strips and gaps leave (`CrateShellLayout.compactPlan`): both lanes first (up to the standard lane height), thin overviews once the lanes keep 40 dp beside them, nothing when even 14 dp lanes do not fit. The parts move in one cut when the window height changes, never an animated relayout. |
| 920 ≤ `H` < **1060** | **Standard**: lanes 46, overviews 18, gaps 3 / 6 / 3 (140 dp). |
| `H` ≥ **1060** | **Expanded**: lanes 92, overviews 24 (244 dp). |
| Compact Layout on (the user's choice) | No stage at all in the collapsed console. |

The console row (decks and mixer) keeps its own height. The slack goes to the flexible gap between the console row and the crate line; that gap is where the AI DJ live strip (36 dp) sits while a set runs, when the gap is at least 40 dp (`AIDJCollapsedStripSlot`). A short window keeps the plain gap and the header AI DJ key and the crate line carry the status. Above the open crate the strip is shown while the region holds 36 + 6 + 100 dp (`AIDJStripModel.showsStripAboveCrate`); the crate keeps its 100 dp floor.

The 248 / 202 dp figures above were derived before the code existed and are superseded by this table. At 1320 × 840 the stage is the compact stage; at 1920 × 1080 it is the expanded stage.

Horizontal: `deckWidth = (W − 28 − 412 − 28) / 2` → 426 at 1320, 486 at 1440, 726 at 1920. The mixer is fixed at 412; below it nothing else is fixed.

### 2.3 Header (56 dp tall, radius 20, `panel.card`, 14 dp horizontal padding, items 12 dp apart)

Concept: `docs/mockups/header.png` ("proposed, 7 items").

| # | Item | Size | Type |
|---|---|---|---|
| 1 | **Lyra** mark (26) + "Lyra" wordmark | 112 × 40 | static |
| 2 | **AI DJ key** | flex, 240–340 × 44 box | keycap (wall 6), latched when a session runs |
| 3 | **A ▸ B strip** | flex, ≥ 280 × 40 | recessed readout window |
| 4 | **Master block** | 200 × 40 | recessed readout window |
| 5 | **Record key** | 56 × 44 box (88 wide while recording) | keycap with red LED. Advanced only *(overhaul code)*: Lite's header leaves it out |
| 6 | **Cast icon** | 36 × 36 | flat square (radius 10, `hairline` border), icon lights green while casting |
| 7 | **⋯ menu** | 36 × 36 | flat square, opens the menu |

Widths at 1440 (inner 1384 = 1412 − 28): Lyra 112, AI DJ 330, strip 460, master 200, rec 56, cast 36, more 36, gaps 6 × 12 = 72 → 1302; the remaining 82 dp go to the AI DJ key and strip proportionally (AI DJ 360, strip 502). At 1320 (inner 1264): fixed 112 + 200 + 56 + 36 + 36 = 440, gaps 72, left 752 → AI DJ 290, strip 462.

Item 2, AI DJ key: **left** a status LED (8 dp circle, green when a provider answers and the session plays; amber warming up or no AI key; red failed; off = dark). **Right of it, two lines**: line 1 "AI DJ" 14 / 700 `legend.off` (lit: `legend.lit.green`); line 2 the next action in 11 / 500 `led.green`, for example "Ethiopian · mix in 1:25", ellipsised. When off, line 2 reads "Off · tap to set up" in `text.tertiary` (`HeaderAIDJKeyCopy`); on without a plan line it reads "On". *(overhaul code)*

Item 3, strip: left "A" (12 / 700 `deckA`) + title of deck A (12 dp, `text.primary`, ellipsis; "Empty" when nothing is loaded); right title of deck B + "B" (`deckB`); the badge of the deck on air is lit. A 6 dp tall bar below shows **where the crossfader sits** *(overhaul code; the earlier "fraction toward the planned mix" is superseded, see open question 20)*: deck A's colour up to the marker (`(crossfader + 1) / 2`), deck B's colour, dim, after it, a 2 dp white marker at the join; the colours are brighter while a transition runs (`mixProgress != nil`). The marker follows `transitionVisual.crossfader` during a transition. A running stunt (`activeStuntLabel`: Bass Drop, Echo Freeze…) **replaces the titles for as long as it lasts**; short status messages (`statusMessage`) replace them for a few seconds (§4.2), then the strip returns to A ▸ B. Messages are cleaned to one line (control characters out, whitespace collapsed, 160 characters at most; titles 120); a message swapped out and put back in one turn is not shown again (`HeaderStatusBurst`). One time only, for a user upgrading past the AI DJ merge, a small flat popover under the strip says "What moved" with a "Got it" button (`AIDJMergeTip`; never on a fresh install, and it waits while the first-launch choice is on screen).

Item 4, master: the meter glyph (§1.9), "MASTER" 9.5 / 700 tr +0.9 `text.tertiary`, a horizontal level fader 90 dp wide (§1.6, green fill) and the percentage in mono 11 / 700 (`led.amber` above 100 %).

**⋯ menu** (custom popup) *(overhaul code, `HeaderMenuModel`)*: three groups with dividers: **Lite** (Ctrl+1) · **Advanced** (Ctrl+2) (a check on the active one) | **Audio Routing…** (opens the routing popover) · **Compact Layout** (a toggle, **Advanced only**; reads "Compact Layout (automatic)" only for a Compact an older build switched on by itself) | **Settings…** (Ctrl+,) · **Learn Lyra…**. There is no "Watch the tour" row (the tour is in the Help menu and the Learn picker). The shortcut is shown as text in the row; the main menu owns the keys. While the first-launch Lite / Advanced choice is on screen the Lite, Advanced and Learn rows are disabled. The Mac's per-deck menu commands are listed in §5.

### 2.4 Decks

Two identical cards, A left and B right. Concept: `docs/mockups/clean-deck.png`. Deck card: radius 26, `panel.card`, padding 16 (compact deck) / 20 (regular). Vertical order and heights at the compact deck metrics (card width < 560 dp, which includes 1440×900 where the card is 486):

| Block | Height (compact) | Contents |
|---|---|---|
| Header | 28 | "● DECK A" pill (left); "ON AIR" pill when live; service name, right-aligned, `text.tertiary` 12 dp ("YouTube Music", "Local audio", "Ready"); adapter problems appear here in amber |
| Platter row | 160 | Platter 160 (left); right column: artwork 72 + now-playing text, then the chips row (key badge with fit light, BPM pill) |
| Tempo row | 36 | BPM big (24 / 700), SYNC key (box 48 × 36), tempo fader (flex), rate readout |
| Progress row | 14 | Seekable bar (6 dp) with thumb, total time on the right |
| Transport row | 58 | Play key 72 × 58; four hot-cue pads (equal width, 58 tall), gaps 10 |
| Effects tray | 76 | Tray (radius 16, `panel.tray`, padding 8 × 10): effect key (flex, 44 box), WET knob (52 + label), FX ON key (box 76 × 44) |
| Gaps | flex, minimum 10–12 | The 56 dp that the 516 console row has beyond the sum is spread over the five gaps |

Regular deck metrics (card ≥ 560 dp wide, windows ≥ 1588 dp wide): platter 192, artwork 88, title 22 / artist 15, padding 20. The Mac's regular platter is 206 and artwork 118; the mockup shows the platter at about a third of the card's width, which is what 160–192 gives.

Right column of the platter row (x to the right of the platter, 16 dp gap): row 1 artwork (rounded 12) + 14 dp gap + text stack (status caption with LED dot, title, artist · length); row 2 the chips: **key badge** (capsule 24 tall: LED dot + "8A fits" / "8A lifts" / "8A clashes" / "8A") and **BPM pill** (capsule 24 tall, mono "124.0 BPM").

### 2.5 Mixer

412 dp wide shell, radius 26, `panel.outer` with `panel.inner` inset 8; padding 16; concept `docs/mockups/clean-mixer.png`.

| Block | Height | Contents |
|---|---|---|
| Channel headers | 24 | "● CH A" pill · "LEVELS" label · "● CH B" pill. With a headphone output chosen in Routing, a CUE mini key (44 × 24, headphone glyph, amber LED) sits to the right of each pill. |
| Knob row 1 | 70 | A: TRIM, FILTER; B: TRIM, FILTER. Knobs 46 with labels; 16 dp apart |
| Knob row 2 | 68 | A: HI, MID, LOW; B: HI, MID, LOW. Knobs 44, 8 dp apart; each label is also the kill toggle |
| Faders + meter | 128 | Channel fader A (44 × 128) · meter spine (36 × 128) · channel fader B |
| Crossfader | 46 | "A" label (12 / 700 `deckA`, 14 wide), horizontal fader (flex, 44 box with 6 dp of ticks above), "B" label |
| AI DJ row | 48 | AI DJ key (flex, with LED, title and status) + Skip key (72 × 48) |
| Moves row | 44 | Drop A, Echo A, Brake A, Mix now: four equal keys, 6 dp apart |
| Gaps | 12, 8, 8, 8 | |
| Hint | (not in the 516) | The mockup's footer hint is an annotation, not UI (open question 13) |

Columns: channel strip A and B each `(380 − 36 − 24) / 2 = 160` wide, 12 dp gaps around the meter. Fader at the horizontal centre of its strip.

### 2.6 Waveform stage

Concept: `docs/mockups/waveforms.png`. The stage is one panel (`bg.stage`, no border) with, top to bottom:

| Block | Standard | Expanded | Overviews only (Full) | Notes |
|---|---|---|---|---|
| Lane A | 46 | 92 | none | Radius 8, `lane.bg`, 1 dp `hairline` |
| gap | 3 | 3 | | |
| Lane B | 46 | 92 | none | Same |
| gap | 6 | 6 | | |
| Overview A | 18 | 24 | 26 | |
| gap | 3 | 3 | 3 | |
| Overview B | 18 | 24 | 26 | Sums: standard 140, expanded 244, overviews only 55 |

*(overhaul code, `WaveformStageMath.metrics`)* These heights replace the 90 / 22 dp lanes and overviews derived from the mockup: the mockup gives the look (colours, radii, tags), the code gives the sizes. The compact stage (a window shorter than 920 dp with the crate collapsed) is sized to the room left over: lanes up to 46, thin overviews (at least 8 dp) once the lanes keep 40 dp, lanes alone down to 14 dp, nothing below that; its in-lane label is the slimmer one (12 dp tall, 2 dp inset) when a lane is shorter than 34 dp.

- **Lanes:** one shared time scale, playhead fixed in the middle (x = laneWidth / 2). Default zoom 8 bars; at 128 BPM that is 15 s across the lane; a lane 1412 dp wide shows about 94 dp per second. The envelope is filled and symmetric around the lane's horizontal centre line, one column per physical pixel.
- **Label** inside each lane at the top right (`caption`, 10 / 700 in the deck colour on a 55 %-opaque `lane.bg` pill): "A · Flying Temple · 128.0 BPM · 8B".
- **Bar numbers** at the top-left of each bar line (9 dp mono, `text.quiet`).
- **Tags** at the bottom (mix window tag, breakdown tag): 9.5 / 700, `legend.off` on `rgba(12,13,16,0.85)`, radius 5, padding 6×3.
- **Overviews:** the whole song, same colours, played part dimmed to 40 %, cue lines, mix window, end strip (3 dp magenta `wf.end` line at the bottom for the last 30 s), playhead 2 dp white.
- No headers or scrubbers (they are removed); the overview is the scrubber.

**Browse state** (crate open, §2.8): the standard stage, lanes and overviews, stays on top *(overhaul code; the earlier "lanes 56, no overviews" is superseded)*. **Full state**: no lanes, overviews only (2 × 26 + 3). The label's wording: "A · Flying Temple · 128.0 BPM · 8B" (title cut at 80 characters; "A · No track loaded" when empty); while a deck's full-resolution waveform is on its way a suffix says why: "· ANALYSING" (local file), "· LEARNING" (a streaming deck whose audio is tapped) or "· STREAM", and the old live lane draws meanwhile.

### 2.7 Crate (collapsed line)

40 dp, radius 12, `panel.outer`, 1 dp `hairline`; content padding 10:
`[⌃ toggle 24]  [search field 260, "Search everything"  Ctrl+K]  UP NEXT ● <title> · <BPM> · <key>   ● AI DJ · mix in 1:25   …………   412 songs · 6 queued`.
The search field is a native `EDIT`. The key-fit LED dot beside the Up-next song follows §3.7. The AI DJ countdown is the session's own 1 Hz value.

### 2.8 Crate (Browse) and the deck fold

Concept: `docs/mockups/crate.png` (top: "Browse mode · the waveforms stay on top · the decks fold into one line").

Opening the crate (button, ⌃ on the collapsed line, Ctrl+K, Ctrl+L) animates the console row into the **folded-deck line** and the crate fills the freed space. Vertical order at 1440×900:

| Block | Height |
|---|---|
| Header | 56 |
| Waveform stage (Browse: the standard stage, lanes and overviews) *(overhaul code)* | 140 |
| gap | 10 |
| **Folded deck line** | 40 |
| gap | 10 |
| **Crate panel** | 900 − (10 + 56 + 10 + 140 + 10 + 40 + 10 + 10) = **614** |

Folded deck line (radius 12, `panel.outer`; one row, left to right): `[play key 36×32] ● DECK A <title> 1:41 −0:35 128.0 BPM 8B [SYNC 56×28] [mini crossfader 90×24] [SYNC 56×28] 9B 128.0 BPM 0:13 −4:36 <title> DECK B ● [play key]`. Keys here are small keycaps (wall 4). Everything else of the deck (hot cues, effects, EQ) is one Esc away.

Crate panel (radius 14, `panel.inner`, padding 14; three columns, 12 dp gaps):

| Column | Width | Content |
|---|---|---|
| **Sources** | 188 (160 below a window width of 1280) *(overhaul code)* | Groups, `label.section` headers: **FIND** (Search everything, Up next, History, AI DJ picks); **MY MUSIC** (Library, your crates, "+ New crate"); **STREAMING** (YouTube Music, Spotify, Apple Music; only the enabled services). Rows 28 tall; the selected row has an 6 dp LED dot (`led.green`) and `row.sel` fill; each shows its count right-aligned in `text.quiet` |
| **Songs** | flex (≈ 740 at 1440) | Search field row (36), chip row (32), table header (24), table (rows 40 dp) |
| **Up next** | 292 (a 44 dp rail below a **window** width of 1180; the user can also fold it into the rail, a clean cut, and unfold it) *(overhaul code)* | See §3.7 |

Table columns (dp): `#` 28 · **Track** flex (min 220: artwork 32 + title/artist) · **Waveform** 150 × 24 · **BPM** 64 · **Key** 56 · **Time** 48 · **Energy** 48 · **Source** 36. Header cells `label.section`.

*(overhaul code, `CrateBrowseRules.effectiveState`)* The crate is stored in three heights (Collapsed · Browse · Full) but the console **shows** `effectiveState`: a requested Browse is shown as **Full below a client height of 900 dp** (`fullBelowHeight`), and also when Browse could not show **8 rows** (`minimumRows`; the row budget there is the Mac's: 10 + 26 insets, header 50, the standard stage 150, the folded line 40, the crate chrome 128, 38 per row). The request itself is never rewritten, so a taller window brings Browse back, and the Full button shows as forced ("The window is short, so the crate uses Full: the waveforms shrink to overviews") and is disabled. So at 1320 × 840 the crate is shown in **Full** (open question 4 is settled by the code: the literal "below 900" rule applies, and the minimum window is Full): the crate panel gets 840 − (10 + 56 + 10 + 55 + 10 + 40 + 10 + 10) = 639 dp, of which the header rows use 118, so (639 − 118 − 14) / 40 = **12 rows**.

Full state: the lanes shrink to the two overviews (2 × 26 + 3), the folded line stays. Switching Browse ↔ Full is a plain cut (the table is never re-laid out frame by frame); opening from or closing to the collapsed line uses the region swap (§4.2). A requested Collapsed / Browse / Full is stored in the two legacy flags (`isLibraryExpanded` = Browse, `showFullLibrarySheet` = Full).

Lite: see §2.10.

### 2.9 AI DJ surfaces

- **Setup** (opens from the header AI DJ key, and from the sliders glyph or the right-click menu of the mixer's AI DJ key): a popover *(overhaul code)* **460** dp wide anchored under the key, `panel.card`, flat controls, 16 dp padding; the scrolling body never grows past **520** dp, so it fits an 840 dp window. Top to bottom (flat; section title `label.section`):
  0. **Header:** a 10 dp status LED (the key's tone), "AI DJ" 15 / 600, one line of detail under it (the key's status line, lit in its colour while on), and at the right the **primary action** ("Start AI DJ" while off, "Turn off" while on: `AIDJSetupPanelModel.primaryActionTitle`; turning off leaves the songs on the decks playing), which starts or ends the same session as the mixer key. Starting first stores a field still being edited (the vibe, a bias slider). While the AI DJ runs, a tab group **Setup · Live** sits under the header; the session ending returns it to Setup.
  1. **What to play:** tab group "My queue" · "Pick for me" with one line of explanation. For "Pick for me": Genre (two rows of three flat tabs: Ethiopian, Pop, Hip-Hop / Rap, R&B, Dance / EDM, Rock), Vibe (native `EDIT`, max 200 chars, placeholder "e.g. wedding after-party, high energy"; stored on Return, on losing focus and before a start), Length (30 min · 60 min · 90 min · 120 min · Endless), **Era** (two sliders "Classic ↔ Modern" and, for Ethiopian only, "Traditional ↔ Electronic"; 74 dp labels, range −1…1; a slider keeps its position while dragged and stores once when the drag ends; the Traditional / Electronic position is remembered while another genre is chosen), Mode (Hands-free · Co-pilot, with one line of explanation), Allow explicit lyrics (switch). While the AI DJ runs on "Pick for me", a caption under the section says "Genre, vibe, length, era and mode apply the next time you start." (`AIDJSetupPanelModel.runningNote`); changing the source itself while it runs hands over to the new one at once and the music keeps playing.
  2. **Mixing:** Style (Smart · Classic · Variety · Crossfade · Cut), Blend length (2 · 4 · 8 · 16 bars), Tempo handling (Hold tempo · Sync · Sync, then glide back), Energy across the set (Steady · Build · Peak, then cool). Each choice has a one-line caption.
  3. **When the queue ends:** Keep going · Stop, with a caption that names the genre the continuation inferred ("Keep going · Ethiopian"). While the AI DJ mixes your queue, a line "Keeping it: <genre>" with a menu ("Read the genre from the songs" and the six genres) changes the continuation's genre.
  4. **Connection line** (below the body, after a rule; there is no footer button): an LED (green ready or no key (unlit), amber checking, red failed) + a headline ("AI connected · <provider> · Ready", "Checking the AI connection…", "AI not connected", "No AI key yet") + one detail sentence ("Model: <model>. The AI DJ will choose each transition.", "<error> The AI DJ still works from the playbook and the ranking.", "Works from the playbook and the ranking. Add an AI key in Settings ▸ AI DJ for smarter picks and mixes.") + flat buttons: Retry and Settings when failed, Open Settings when there is no key. Opening the popover tests the connection.
- **Live strip** (36 dp, radius 9, `flat.track` fill, 12 dp padding, 10 dp gaps; one row): status LED (8 dp) · headline (12 / 500, `rgba(255,255,255,0.7)`, ellipsis) · decision area (co-pilot proposal "Next <title> · <artist>" with the countdown, Approve (prominent), Swap, Remove; or the three swap options) · steering buttons (More energy, Chill, **Surprise me (a set only: left out while the AI DJ mixes your queue)**, Love, Skip; collapse to icons below 900 dp strip width) · **Panel** (opens the Live tab of the setup popover; hidden when the run failed) · **Stop** for a set (hands over to mixing your queue), **Turn off** for a queue run (turns the AI DJ off; the songs on the decks keep playing), **Close** after a failure. It is the status strip for every AI DJ run, including queue-only mixing.
- **Live tab** (the second tab of the setup popover; there is no separate "full panel" popover): status line, energy curve (54 dp tall; 2 dp "you are here" marker with an 8 dp dot, "Target now 6.5"; **a set only**, a queue run has no set arc), tags "CONTINUING" / "MY QUEUE" and the genre for a queue run, steering buttons, co-pilot card, DJ notes (max 150 dp, scrolling; "Notes about each pick appear here."), token line ("AI tokens used: 12,345 of 400,000"), the "Keeping it" menu for a queue run, and Stop / Turn off as above.

### 2.10 Lite and Advanced

One engine, one AI DJ; the mode only changes what is on screen (plan: switching never stops the music). Switch: ⋯ menu ▸ View and Ctrl+1 / Ctrl+2. First launch: a two-card choice (§3.12).

| | Advanced | Lite |
|---|---|---|
| Header | All 7 items | 6 items: no Record key (Record is an Advanced control; the AI DJ key is the main control) *(overhaul code)* |
| Waveform stage | Lanes + overviews | **Hidden** (the old Lite plan hides it; the waveform plan mentions a Lite waveform caption: open question 5) |
| Decks | Full deck (§2.4) | **Deck card:** artwork, title and artist, time left (progress bar, 5 dp, with elapsed and LEFT labels), BPM badge with ÷2 / ×2 keys, play/pause key. No platter, hot cues, effects, SYNC, tempo fader |
| Mixer | Full mixer | **Centre column (412):** a crossfader card (64 tall: A, fader, B) and the **AI DJ panel** (AI DJ key and its status, Mix now, the four transition words Auto · Smooth · Crossfade · Cut with a one-line explanation). No knobs, EQ, filter, trim, channel faders, meter, moves, CUE |
| Up next | In the crate | A 92 dp strip under the decks: "UP NEXT", queue tiles (262 × 62: artwork 46, number, title, artist, pin), "Manage" |
| Crate | Browse: search, sources, table with waveform + energy columns, Up next | Browse: search, a **single source menu** instead of the sidebar, song list **without** the waveform and energy columns, Up next. *(overhaul code, `LiteCrateLayout`)* Lite shows the stored request as it is (no forced Full): Browse folds the decks into the one-line bar under the header; **Full shows the crate alone under the header** (no decks; the keys stay on the keyboard, but Space, Shift+Space, `[` and `]` are off while it is open) |
| Deck/mixer geometry | 516 console row | Deck row 340 (max 470 when the crate is collapsed and the window is tall), Up next 92, then the crate; the block is centred in tall windows |
| Disabled shortcuts | none | Actions with no visible control are refused: cue return, tap BPM, hot cues, effects, stunts, XY pad, EQ/filter, headphone cue (`isActionAllowed`) |
| Lite-only controls | | Transition word picker (maps `LiteTransitionStyle` → `TransitionStyle`: Auto→smart, Smooth→classic, Crossfade→crossfade, Cut→cut) |

Lite lays out the same regions as Advanced minus the stage: header 56, deck row 340–470, Up next 92, crate.

### 2.11 Compact

*(overhaul code; open question 6 is settled)* **Compact Layout is only ever the user's choice** (⋯ ▸ Compact Layout, Advanced only): it does not switch on by itself, whatever the window height (`windowHeightChanged` only records the height; `AutoCompactPolicy` is unused). Turned on, it **hides the waveform stage in the collapsed console** (stage `.hidden`) and nothing else: the decks and the mixer keep their own sizes and controls. Their "compact" metrics (platter 160 instead of 206, artwork 72, 16 dp padding, a shorter BPM label) are chosen by the **deck card's width** (below 560 dp), not by Compact Layout. A window shorter than 920 dp with the crate collapsed draws the **compact waveform stage** (§2.2) so the waveforms stay visible at 1320 × 840; that is not Compact Layout. A Compact left on by an older build counts as automatic and does not hide the stage.

### 2.12 Settings window

A modal child window (the Mac sheet is 660 × 540). Size 680 × 560 dp, `panel.card`, radius 14, flat controls only. Header: title "Settings" and a **Done** flat button. A tab group (flat): **General · AI DJ Mixing · Waveforms · Effects · AI DJ** *(overhaul code: the Mac's tabs are General · AI DJ Mixing · 20-FX Studio Bank · AI DJ, with the waveform options as a section of General; "AI DJ Mixing" was "Autopilot". Windows keeps Waveforms as its own tab, as waveforms plan §6 draws it.)*

| Tab | Content (control → setting) |
|---|---|
| **General** | Interface: Lite · Advanced (`settings.interfaceMode`). Default start position: slider 0…60 s, step 0.5, plus presets 0, 4, 7, 12, 16, 30 s and an `mm:ss` readout (`defaultStartOffsetSeconds`). "Stay paused on track load (wait for Play)" switch (inverse of `autoPlayOnLoad`). "Show album art on the platter" switch (`platterShowsAlbumArt`). Deck SYNC: Tempo only · Tempo + beat · Auto (`syncMode`). Crossfader curve: Blend · Power · Cut (`userCrossfaderCurve`; plan §4: "also in Settings"). Learn Lyra narration voice: female · male (`tutorialVoice`). Streaming services: enabled list with Add / Remove (`enabledServices`). Credits line: "Sample songs: Tricks & Traps, CC0 (opengameart.org)" with a link. |
| **AI DJ Mixing** *(overhaul code)* | The AI DJ's mixing setup, the same stored settings the setup popover edits: **When the queue ends** (Keep going · Stop, with the continuation genre caption), **Mixing** (Style, Blend length, Tempo handling, Energy across the set), and **Skip silence** (switch; "The AI DJ ignores silent starts and ends of songs when it picks where to mix."; only here). What to play (My queue / Pick for me) is in the setup popover; the tab says so in one line. |
| **Waveforms** | Style: RGB (default) · 3-band · Simple. Default zoom: 4 · 8 · 16 bars. Show bar numbers (on). Show the AI DJ mix window (on). (waveforms plan §6) |
| **Effects** | The four favourite effect slots and the 20-effect bank (`favoriteFXSlots`, `setFXSlot(index:mode:)`): 4 slot cards ("SLOT 1" + effect name), then the 20 effects in four groups of five (Time & Space: Echo Out, Tape Delay, Dub Delay, Space Verb, Dark Hall; Rhythmic: Beat Gate, Beat Repeat, Auto-Pan, Tremolo, Spiral; Modulation: Jet Flanger, Phaser, Lush Chorus, Vinyl Warmth, Radio Lo-Fi; Club Power: Bit Crusher, Tube Drive, Sub Punch, White Riser, Wash Out). Whether the slots survive the one-effect-key design is open question 7. |
| **AI DJ** | AI provider (menu of: OpenRouter, OpenAI, Google Gemini, Groq, DeepSeek, Anthropic (Claude), Ollama, LM Studio, Custom), Model (native `EDIT` + "Find models"), Advanced ▸ base URL with Reset, Test button, **Key** (native password `EDIT`; Save / Replace / Remove; stored in Windows Credential Manager, never shown again, never logged), optional data keys (YouTube Data API key, Last.fm API key, each with a "How to get one (free)" link), Token cap per set (100k · 400k · 1M · No cap), "When co-pilot gets no answer" (Play the AI's pick · Play my queue), "Key lock during AI DJ sets" switch, privacy line ("Only song titles, artists, genres and play counts go to the AI provider you chose. Never audio, files, your library, or any sign-in."), Open sessions folder, Export last session as CSV. The mixing options are on the AI DJ Mixing tab and in the AI DJ setup popover (same stored settings). |

### 2.13 Other windows and overlays

- **Audio routing popover** (from ⋯ ▸ Routing…): "Audio & MIDI Routing". Master output device list, headphone (cue) device list with a "None" row (`selectMasterDevice`, `selectCueDevice`), "Re-lock audio taps" with per-deck tap status ("Deck A: …"), MIDI devices, MIDI Learn rows (§5). Flat popover, 420 dp wide.
- **Cast popover** (Cast icon): status (Idle · Scanning · Connecting · Casting to <name> · Cast failed), device list, "Mute speakers while casting", "Turbo low-latency mode (< 1 s)", "Snap to live edge · RESYNC", empty state text. Flat popover.
- **Record:** no window; toast in the strip on stop ("Recording saved"), and the recorder refusal for Apple Music / Spotify decks surfaces as a strip message (`recordingBlockingService`).
- **Learn Lyra:** §3.11.

---

## 3. Controls

Notation: **VM** = `StudioViewModel` (and its extensions); **Engine** = `DualDeckAudioEngine` (LyraDSP, moving to Core/DSPCore); **Core** = `LyraCore` types. The Windows app talks to the same API names. Where a plan introduces an API that does not exist on the Mac yet, it is marked **(new)** with the plan package that defines it (for example C1, K0, W0).

### 3.1 Interaction rules shared by all controls

| Rule | Value |
|---|---|
| Pointer capture | A drag on a knob, fader, platter, progress bar, zoom or mix-window edge captures the pointer (`SetCapture`) until button-up, even outside the window |
| Value changes | While dragging: `onValueChange(value, isFinal: false)` at the pointer rate. On button-up, and 160 ms after the last wheel tick: `isFinal: true`. These map to the VM's `updateDeckParamsLive(_:isFinal:_:)` and `updateMasterParamsLive(isFinal:_:)`, which update the Engine immediately and publish UI state and persistence on `isFinal` |
| Knob drag | Vertical: `Δvalue = −Δy / 150 × span` (up = more), plus horizontal `Δx × 0.35 / 150 × span` (right = more). **Shift** held = fine (0.25 ×; the Mac used Option) |
| Wheel | One notch (120 units) = 2 % of the span (Mac: knobs `0.0022 × span` per scroll unit, faders `0.0025`). Fractional (precision touchpad) deltas accumulate. Shift = fine (0.25 ×) |
| Fader drag | The cap follows the pointer: `norm = (pos − capSize/2) / (trackLength − capSize)`; a click on the track jumps the cap there |
| Double-click | Resets to the default value (`isFinal: true`): knobs, faders, tempo slider (1.000), tempo readout, crossfader (0), master (0.9), waveform zoom (default) |
| Detent | The crossfader snaps to 0 inside ±0.025 |
| Right-click | Opens a custom popup menu at the pointer (never a native menu) |
| Long-press | 500 ms hold without moving more than 4 dp |
| Keyboard focus | Every control is tabbable (order: header, stage, deck A, mixer, deck B, crate). Space or Enter activates keys; arrow keys step sliders by 1 % (Shift 0.25 %, PageUp/PageDown 10 %); the focus ring is in §1.5 |
| Accessibility | Every control exposes a UI Automation provider: Name (the Mac `accessibilityLabel`), Value or RangeValue (formatted like the tooltip), Toggle state for latched keys, Invoke for keys |
| Tooltips | The Mac `.help` strings, shown after 500 ms |
| Cursor | Arrow; knobs open hand, closed hand while dragging; the platter open hand, closed while scrubbing; faders and progress bars arrow |
| Lite | A control that is hidden in Lite is also disabled for its shortcuts (§2.10) |

### 3.2 Header

| Control | What it does | Calls |
|---|---|---|
| **Lyra mark + wordmark** | Static; click does nothing | none |
| **AI DJ key** (keycap, 44 box) | Click opens (or closes) the AI DJ setup popover (§2.9) and tests the connection; the popover's header Start / Stop controls the session. States: off (rest), warming up (rest, amber LED), playing (latched, green LED), failed (rest, red LED, line 2 shows the reason). Line 2 is the session's next action ("Ethiopian · mix in 1:25 · echo out"; queue-only: "My queue · mix in 1:25"). Right-click *(overhaul code; open question 8 is settled)*: "Turn AI DJ On" / "Turn AI DJ Off", "Skip to Next Mix" (disabled while off), a divider, "AI DJ Setup…". Line 2 when off: "Off · tap to set up"; on without a plan line: "On" | `viewModel.aiDJSession` (`AIDJSessionController`: `phase`, `statusLine`, `isActive`, `isCoPilot`, `request`), `startAIDJ(_:)`, `stopAIDJ()`; queue-only status from `viewModel.autopilot` (`AutopilotController.phase`, `AutopilotPhase`); connection from `AIDJConnectionStatus` |
| **A ▸ B strip** | Read-only. Titles `deckA.track?.title`, `deckB.track?.title`, letters in the deck colours. The bar is the crossfader position (A colour up to the marker, B colour after it; brighter while a mix runs) *(overhaul code, §2.3)*. Click does nothing. A running stunt, then a message, replaces the titles (§4.2) | `deckState(_:)`, `transitionVisual` (`TransitionVisualModel`, 15 Hz), `statusMessage`, `activeStuntLabel`, `autopilotReadoutPreview` |
| **Master block** | Meter (read-only); fader `masterVolume` 0…1.25, default 0.9, drag, wheel, double-click reset; percentage `round(100 × volume)`, amber above 100 | `telemetry.masterPeakLeft/Right`; `updateMasterParamsLive(isFinal:) { $0.masterVolume = v }` |
| **Record key** | Latched while recording; click toggles. While recording shows `mm:ss` (mono 11 / 700, `led.red`) beside the dot, otherwise dot only. Tooltip "Record Mix (Ctrl+R)" / "Stop Recording". Refused with a strip message while an Apple Music or Spotify track is on a deck | `toggleRecording()`, `isRecording`, `telemetry.recordingDuration`, `recordingBlockingService`; Engine `startRecording()` / `stopRecording()` (WAV) |
| **Cast icon** | Click opens the Cast popover; the icon is tinted `led.green` while `castManager.activeDevice != nil` | `castManager` (`GoogleCastManager`), Engine `setCastStreaming(active:muteLocalSpeakers:)` |
| **⋯ menu** | Items per §2.3. View items call `setInterfaceMode(_:)`; Routing opens the routing popover; Compact toggles `isCompactMode`; Settings sets `showSettings`; Learn opens `TutorialEntry.openPicker(viewModel)`; the Help menu's "Watch the Tour" and the picker's "Watch the full tour" row call `TutorialEntry.startTour(viewModel)`; the Lite, Advanced and Learn rows are disabled while `needsInterfaceModeChoice`, and Compact exists only in Advanced (`performHeaderMenu(_:)`) | as listed |

### 3.3 Deck (A and B identical; colours follow the deck)

**Display elements**

| Element | Position and size | States | Source |
|---|---|---|---|
| **Deck chip** "● DECK A" | Top-left, pill 28 tall | LED dot full colour while live (playing and on air), 78 % otherwise | on air = crossfader gain > 0.08 and channelFader > 0.05 and playing (`CrossfaderMath.gains`) |
| **ON AIR** pill | Beside the chip | Shown only while live | as above |
| **Service name** | Top-right text | "YouTube Music", the service's display name, "Local audio" or "Ready". An adapter problem replaces the artist line (amber, warning icon, tooltip = the full text) | `deckState.track?.source`, `deckAdapterStatus[deck]` |
| **Platter** | 160 (regular 192) square, left of the info | Idle: static. Playing: the grooved disc rotates **counter-clockwise** at 33⅓ rpm × `playbackRate` (one revolution = 1.8 s at 1.0×); a small notch makes the spin visible. While scrubbing the spin stops. Optional album art on the disc (setting) | `isPlaying`, `telemetry.playbackRate(for:)` |
| **Platter centre** | Elapsed "01:24" (`num.time`) and remaining "−02:51" below, updated 4 Hz | | `telemetry.playhead(for:)` |
| **Platter progress ring** | Outer ring arc in the deck colour from 12 o'clock to the position, with a 2 dp white tick at 12 o'clock | Read-only (the progress bar seeks) | same |
| **Artwork** | 72 (regular 88), radius 12, silhouette placeholder | "NEXT" badge (amber LED + caption) at its top-left while this deck holds the track the AI DJ plays next and is not on air | `autopilotNextTrackID`, `autopilotReadoutPreview.nextDeck` |
| **Status caption** | "● NOW PLAYING" (green LED and text), "CUED", "READY TO MIX" | | `isPlaying`, `track` |
| **Title and artist · length** | `deck.title`, `deck.artist` | Placeholder "No Track Loaded" at 68 % white; hint "Drop audio or drag from your Library" | `track.title`, `artist`, `duration` |
| **Key badge** | Capsule 24 tall: LED dot + Camelot key ("8A") + verdict word | On the **idle** deck, the verdict against the playing song: `.match` green "fits", `.boost` amber "lifts", `.clash` grey "clashes", `.unknown` no LED. On the playing deck: the key only, no verdict (the mockup shows "8A fits" on the playing deck: open question 9). Tooltip: `HarmonicBadge.text` and "key 8A, A minor" | `deckAnalysis[deck]?.key`, `HarmonicBadge.compatibility(onAir:candidate:)`, `onAirDeckForKeys` |
| **BPM pill** | Capsule 24 tall, mono "124.0 BPM" | Amber text when the tempo is a value the user set (`bpmOverride != nil && manualBPM == nil`); click opens the BPM popover | `deckState.displayBPM` |

**Controls**

| Control | Position and size | States | Interaction | Range / default | Calls |
|---|---|---|---|---|---|
| **Platter** (drag) | As above | | **Drag:** angular scrub, clockwise = forward, `Δseconds = Δangle / 2π × 12`; inside a radius of 18 dp from the centre the drag uses `Δx × 0.02` revolutions instead. **Right-click:** "Show album art on platter" toggle, then the mix-point menu | | `seek(deck, to: clamp(base + Δ, 0…duration))` with `base = telemetry.playhead(for:).currentTime`; `updateSettings { $0.platterShowsAlbumArt }` |
| **BPM big readout** | Tempo row, left, 24 / 700 | Amber when user-set; "—" with no track; disabled with no track | **Click:** BPM popover. **Long-press (400 ms, moving at most 8 dp; the click that follows its release is ignored for 300 ms):** *(overhaul code)* a small menu **Halve (÷2)** · **Double (×2)** · Back to detected tempo, with an amber LED dot on the active correction | multiplier ∈ {0.5, 1, 2} | `toggleTempoCorrection(deck, doubling:)`, `setTempoMultiplier(deck, _)` (stored per track in `CueStore`, restored on every load) |
| **BPM popover** | 292 dp wide flat popover under the readout | Header "TEMPO 124.00 BPM"; cells ANALYSED and YOURS / TAPPED; keys −1, −0.1, −0.01, +0.01, +0.1, +1; **Whole number** (disabled when already whole); **Reset to analysed** (disabled without an override); **Tap tempo** (click on each beat); note "Corrects what Lyra reads as this track's tempo (kept for the track, used by SYNC and the AI DJ). Playback speed is unchanged." | | nudge steps ±0.01 … ±1 | `nudgeBPM(deck, by:)`, `roundBPMToWholeNumber`, `resetBPMToAnalysed`, `tapBPM(deck)` (taps more than 2 s apart restart; the last 4 intervals are averaged), `analysedBPM` |
| **SYNC key** | Box 48 × 36, mini keycap | Momentary; no latch | **Click:** match tempo to the other deck. **Right-click:** sync mode menu Tempo only · Tempo + beat · Auto (beat for files, tempo for streams), LED dot on the current one | rate clamp 0.75…1.25 | `syncTempo(deck)` (local files in tempo + beat mode also align beats: `alignBeatsAfterTempoSync`), `setSyncMode(_:)`, `settings.syncMode` |
| **Tempo fader** | Flex width (about 200), 18 tall; cap 32 × 24 with the orange indicator | Cap position = `playbackRate` | Drag, wheel, double-click resets to 1.000 | **0.85…1.15**, default 1.0 (the VM accepts 0.5…1.5) | `setPlaybackRateLive(deck, rate:, isFinal:)`; Engine `LocalDeckPlayer.playbackRate` or the stream helper's rate |
| **Rate readout** | Right of the fader, mono 11.5 / 700, "1.000×" | Deck colour when `|rate − 1| > 0.002`, else white 88 % | Double-click resets to 1.0 | | same |
| **Progress bar** | 6 dp tall (hit area 18 dp), thumb 14 dp circle (white, 1.5 dp deck-colour ring) always visible, total time at the right (mono 9.5, `text.tertiary`) | Fill `deckA.progress` / `deckB.progress`; IN and OUT mix-point ticks (2 × 10 dp, labelled) | **Click or drag:** seek, with a time tooltip above the thumb while dragging and a hover preview; seeks on release. **Right-click:** mix-point menu. The larger hit area never changes the layout | 0…duration | `seek(deck, to: fraction × duration)` (`DeckSeekModifier` logic), `deckState.songRange` |
| **Mix-point menu** (progress bar, platter, hot-cue pad) | Popup | | Set mix-in here · Set mix-out here · "Mix-in at m:ss" / "Mix-out at m:ss" (info) or "No mix points set" · Clear mix points | | `setMixPointHere(deck, .mixIn/.mixOut)`, `setMixPoint(deck, kind, at:)`, `clearMixPoints(deck)` (`CueStore.setSongRange`; the AI DJ uses them) |
| **Play key** | Box 72 × 58, XL key | Latched + green LED while playing; legend ▶ at rest and ⏸ while playing, tinted green when playing (the mockup shows a green ▶ on a playing deck: open question 10) | Click toggles | | `togglePlayPause(deck)` (local: `engine.localPlayer(for:).isPlaying`; stream: a play / pause command to the deck helper) |
| **Hot-cue pads 1–4** | Flex width, 58 box. Legend: slot number (15 / 700) over the time "0:35" (mono 11 / 600; "--:--" `text.quiet` when empty) | Assigned: LED on (slot colour) and the number tinted. Empty: LED off | **Click:** empty → sets the cue at the playhead; assigned → jumps there **and plays**. **Right-click:** Use as mix-in point · Use as mix-out point · Clear Hot Cue n | 4 slots (0…3) | `triggerHotCue(deck, slot:)`, `clearHotCue(deck, slot:)`, `setMixPoint(...)`; persisted by `CueStore.setHotCue`. Disabled in Lite |
| **Effect key** | Tray left, flex, 44 box; two lines: the effect name 15 / 700 ("Echo") and "½ beat · 20 effects ▾" 11 `text.secondary`; a deck-colour LED dot at its right edge, lit while `fxEnabled` | Latched while the effect menu is open | Click opens the **effect menu** | | `params.fxMode`, `fxBeatFraction`, `fxEnabled` |
| **Effect menu** | Flat popover about 420 × 360 under the key; tab group "Effects · XY pad" | **Effects:** four groups of five effects (names in §2.12), the current one with an LED dot; beat fraction **½ · ¾ · 1**. **XY pad:** a square pad (at least 240 × 240): X = filter (−1 low-pass, +1 high-pass, centre 0; readout "LPF 40 %", "HPF 25 %", "CENTER"), Y = FX wet (0…1); touching turns FX on. HOLD mode snaps filter and FX off on release; LOCK mode holds the position | Pick effect → `fxMode`. Pick fraction → `fxBeatFraction` (0.5, 0.75, 1.0; default 0.75) | wet 0…1, default 0.35 | `updateDeckParams(deck) { $0.fxMode …; $0.fxBeatFraction … }`; pad: `updateDeckParamsLive(deck, isFinal:) { $0.filter; $0.fxWet; $0.fxEnabled }`; favourites `selectFXSlot(deck:slotIndex:)` if the slots stay (open question 7). Disabled in Lite |
| **WET knob** | 52 + label "WET" | | Standard knob | 0…1, default 0.35 | `updateDeckParamsLive(deck, isFinal:) { $0.fxWet = v }` |
| **FX ON key** | Box 76 × 44; LED dot left of the legend | Latched when on; legend "FX ON" / "FX OFF" | Click toggles | | `updateDeckParams(deck) { $0.fxEnabled.toggle() }` |
| **Drop target** | The whole card | While a drag hovers: 32 % black wash, 1.5 dp deck-colour border, a centred flat pill "Drop to Load Deck A" | Accepts audio files, URLs and text (a stream URL or video id), and a **crate song dragged out of the song table** (validated "lyra-track:" text, loaded like a click on A / B) *(overhaul code, `DeckDrop`)*; the folded deck line takes the same drops | | `loadLocalFile(deck:url:)`, `handleDroppedURLOrText(deck:text:)`; local extensions `mp3 wav flac m4a aiff aif aac caf` (Media Foundation may decode more) |

### 3.4 Mixer

| Control | Position and size | States | Interaction | Range / default | Calls |
|---|---|---|---|---|---|
| **Channel badge** "● CH A" | Header row, pill | LED dot in the deck colour | none | | |
| **CUE key** (only with a headphone output chosen) | Header row beside the badge, mini key 44 × 24 | Latched + amber LED when on | Click toggles | on / off | `updateDeckParams(deck) { $0.cueEnabled.toggle() }`; shown when `selectedCueDeviceID != nil`; hidden in Lite |
| **TRIM** knob | 46, LED amber, bipolar | Tooltip "+3 dB" | Standard knob | **−12…+12 dB**, default 0 | `updateDeckParamsLive { $0.trimDB }` |
| **FILTER** knob | 46, LED green, bipolar | | | **−1…+1**, default 0 (−1 = low-pass down to 120 Hz, +1 = high-pass up to 12 kHz) | `updateDeckParamsLive { $0.filter }` (`filterResonance` 0.7…4.0, default 1.4, not on screen) |
| **HI / MID / LOW** | 44; LEDs red / blue / green; bipolar around 1.0 | The label is the **kill switch**: a small LED dot left of the word lights red when killed; a killed knob shows a red pointer | Knob standard; click on the label toggles kill | **0…2**, default 1.0 (0 = full kill, 2 ≈ +6 dB) | `updateDeckParamsLive { $0.eqHigh / eqMid / eqLow }`; kill `updateDeckParams { $0.killHigh / killMid / killLow.toggle() }` |
| **Channel fader** | 44 × 128, cap 34 × 20 | Fill bar in the deck colour. During an AI DJ transition the cap glides (`transitionVisual.fader(deck)`, a 15 Hz model, interpolated over 1/15 s) | Standard fader | **0…1**, default **0.85** | `updateDeckParamsLive { $0.channelFader }` |
| **Level meter** | 36 × 128, 16 segments | | Read-only | | `telemetry.masterPeakLeft/Right` (Engine `telemetrySnapshot()`), display-rate tick |
| **Crossfader** | Flex × 44 box, cap 28 × 36, ticks above | During a transition the cap follows `transitionVisual.crossfader` | Standard fader with detent at 0; **right-click:** curve menu; keys `[` and `]` nudge ∓0.08 | **−1…+1**, default 0 (−1 = A only) | `updateMasterParamsLive(isFinal:) { $0.crossfader }`, `nudgeCrossfader(delta:)` |
| **Crossfader curve menu** | Popup, three rows, LED dot on the current | | **Blend** (`smoothBlend`) · **Power** (`constantPower`, default) · **Cut** (`sharpCut`) | | `setUserCrossfaderCurve(_:)` (`userCrossfaderCurve`; the AI DJ saves and restores it around transitions) |
| **A / B letters** | Ends of the crossfader | Deck colours | none | | |
| **AI DJ key** | Flex × 48 box (wide). Left: the LED (8 dp, in a 24 dp dark recess). Title "AI DJ" 15 / 700; line 2 in `led.green`: "Ethiopian · mix in 1:25 · echo out" (from `autopilot.phase`: "MIX IN 1:25", "MIXING 12/32", "ARMED · 0:08", "PREPARING", "RECOVERING", "WAITING FOR TRACKS", plus the plan summary) | Latched + green LED while a session runs; amber while warming up; red failed. The tooltip carries the full plan ("Smart · 4 bars · play one deck…") that the Mac showed as a status line | Click toggles the session (start with the saved setup, or stop). A **sliders glyph** at the key's right end (a 40 dp click zone) and a right-click ("Turn AI DJ off/on", "AI DJ setup…") open the setup popover *(overhaul code)* | | `startAIDJ(request)`, `stopAIDJ()`, `toggleAutopilot()` per source (My queue = queue mixing only; Pick for me = an AI set). Both AI DJ keys control one `AIDJSessionController` **(new: C1)** |
| **Skip key** | 72 × 48 | Momentary | Starts the next transition at the next phrase; disabled when no session runs | | `skipAutopilot()` (`autopilot.skipToNext()`); `aiDJSession.send(.skip)` while a set runs |
| **Moves target label** | The deck letter inside each moves key ("Drop **A**", the letter in that deck's colour) | The target is **the deck you touched last** (play, fader, knob, hot cue, load); the letter changes colour with it. **Clicking the letter flips A / B** | | A or B | new state `lastTouchedDeck` **(new: C3)**; the old target key and `selectedStuntDeck` go away |
| **Drop key** | Moves row, equal width, 44 box | Latched + LED (target deck colour) while that move runs on that deck | Click: a **bass drop** on the target deck (waits for the deck's next beat, at most one beat; the AI DJ cancels it before a transition) | | `triggerBassDrop(deck)` |
| **Echo key** | same | same | **Echo freeze** | | `triggerEchoFreeze(deck)` |
| **Brake key** | same | same | **Vinyl brake** | | `triggerVinylBrake(deck)` |
| **Mix now key** | same | Legend "Mix now", then "Mixing 40 %" during a transition (`transitionVisual.progress`, 15 Hz); LED green while `isAutoTransitioning`; disabled when `!mixNowAvailable` | Click: start the next transition now (one deck playing, a track loaded on the other; with the AI DJ on it equals Skip: open question 11). Ctrl+Shift+M | | `mixNow()`, `mixNowAvailable`, `isAutoTransitioning` |

In Lite only the crossfader, the master volume and the AI DJ controls exist; the knobs, faders, meter, moves and CUE are not drawn.

### 3.5 Waveform stage

Data (waveforms plan §3): `WaveformData` **(new: W0)** per deck (format version, columns per second, mip levels, `slice(from:to:pixels:)`); beat grid and phrases from `deckAnalysis[deck]` (`TrackAnalysis.grid`); hot cues `deckState.hotCues`; mix window from the AI DJ plan and `songRange`; loops; breakdown from the low-band energy. Until the new analysis finishes the lane shows the old low-resolution waveform (`localOverview`, `learnedWaveform`, live `WaveformSlice { low, mid, high, peak }` from `telemetry.waveformHistoryA/B`, a ring of 240 slices) and then swaps.

**Drawing**
- Envelope: per column, the **peak** (outer, lighter) and the **RMS** (inner body, full colour). Column colour = the energy-weighted mix of `wf.bass`, `wf.mid`, `wf.high` (weights normalised to sum to 1), moved toward `wf.full` as all three bands exceed 0.6; brightness follows loudness (quiet fades). One column per physical pixel, anti-aliased edges, no smoothing.
- **Styles** (Settings ▸ Waveforms): *RGB* (above, default); *3-band layered* (bass, mid and high as stacked envelopes, bass outermost); *Simple* (one colour per deck: `deckA`, `deckB`).
- Markings: playhead 2 dp white with an 8 dp deck-colour triangle on top; played part (left of the playhead) dimmed to 40 % by one overlay layer; beat lines `rgba(255,255,255,0.07)` (1 px); bar lines full height `rgba(255,255,255,0.18)` with the bar number; phrase lines (8 / 16 bars) `rgba(255,255,255,0.28)`; hot cues: a full-height 1.5 px line in the slot colour with a 12 × 12 numbered flag; mix window: both lanes shaded `rgba(255,255,255,0.05)` between two edge lines, with the tag "MIX 16 BARS · IN 0:12"; breakdown tag "BREAKDOWN · NO BASS FOR 3 BARS"; loop band tinted between loop in and out; end of song: a 3 dp `wf.end` strip on the overview for the last 30 s, and the playhead triangle **blinks** (1 Hz, 50 % duty, visibility only, no glow) in the last 15 s.

| Control | Interaction | Result and calls |
|---|---|---|
| **Lane drag sideways** | Drag horizontally | Nudge: local decks move the song, streams seek: `seek(deck, to: playhead − Δpx / pxPerSecond)` (plan: "scratch-free nudge") |
| **Wheel or pinch on the lanes** | *(overhaul code)* The plain wheel or a pinch zooms **both lanes together** through **2 · 4 · 8 · 16 bars** (no modifier key): one step per wheel notch, one per about 30 dp of a precise (touchpad) scroll, one per 18 % of a pinch, and never more than one step per 0.14 s, so a fling does not run through every level | The zoom is a per-session value (`waveformStage.zoom`; nil = the Settings default, which is stored: Settings ▸ Waveforms ▸ Default zoom, and choosing a default forgets a scrolled zoom). Without a tempo zoom works in seconds: 4 · 8 · 16 · 32 s *(derived)* |
| **Double-click a lane** | Reset zoom to the default | `setWaveformZoom(nil)` |
| **Overview click or drag** | Jump or scrub, with a time tooltip while dragging | `seek(deck, to: fraction × duration)` (replaces the thin progress bar's seek; `DeckSeekModifier` logic) |
| **Mix-window edge drag** | Edges have 8 dp hit zones and a resize cursor; dragging moves the mix-out (outgoing lane) or mix-in (incoming lane) point, snapped to the nearest bar line (hold Alt to move freely) with a readout "MIX OUT m:ss" / "MIX IN m:ss" *(overhaul code)*; shading and tag follow live without re-rasterizing | `setMixPoint(deck, .mixIn / .mixOut, at:)` (`CueStore.setSongRange`); the AI DJ honours it |
| **Right-click a lane** | *(overhaul code)* Menu, top to bottom: a header line "At 1:42 · bar 57" · Set hot cue here ▸ (slots 1–4) · Set mix-out here · Set mix-in here (disabled with no track) · Clear mix points (only when there are some) · divider · Zoom ▸ (2 · 4 · 8 · 16 bars with a check, divider, Reset zoom) · Waveform style ▸ (RGB · 3-band · Simple, checked) · Show bar numbers (check) · Show AI DJ mix window (check) | `triggerHotCue` semantics for an empty slot at the clicked time; `setMixPoint`; `updateSettings` |
| **Hover** | A readout near the pointer: "1:41 · bar 61" (mono 10 on a `panel.outer` pill) | |
| **Drop a crate row onto a lane** | The lane's deck shows the drop target (1.5 dp deck-colour border and the pill "Drop to load Deck A") | `loadLocalFile` / `loadStreamTrack` (crate plan §4) |
| **Cue flag click** | Jump to the cue | `triggerHotCue(deck, slot:)` (assigned slots only) |

### 3.6 AI DJ controls

Layout in §2.9; header and mixer keys in §3.2 and §3.4. Behaviour and calls:

| Control | Range / values | Calls |
|---|---|---|
| Source **My queue / Pick for me** | | `AIDJSessionController` source `.yourQueue` / `.pickForMe(request)` **(new: C1)**. Priority never changes: a song you load, then your queue, then the AI DJ's own picks |
| Genre | `AIDJGenre`: ethiopian, pop, hipHop, rnb, dance, rock | `AIDJSessionRequest.genre` |
| Sound sliders | `eraBias` −1…1 (Classic ↔ Modern); `styleBias` −1…1 (Traditional ↔ Electronic), shown and used only for Ethiopian | `request.eraBias`, `request.styleBias` |
| Vibe | Text of at most 200 characters (untrusted, passed as data) | `request.vibe` |
| Length | 30 / 60 / 90 / 120 min, Endless (0) | `request.lengthMinutes` (0…600) |
| Mode | Hands-free (`handsFree`) / Co-pilot (`coPilot`) | `request.mode` |
| Allow explicit | On by default | `request.allowExplicit` |
| Style | `TransitionStyle`: smart ("Smart"), classic ("Smooth blend"), variety, crossfade, cut | `updateAutopilotSettings { $0.style }` |
| Blend length | 2 / 4 / 8 / 16 bars = 8 / 16 / 32 / 64 beats (`DeckControlMath.blendLengthOptionsBeats`, `snappedBlendLength`); default 32 beats (8 bars) | `$0.preferredLengthBeats` |
| Tempo | `AutopilotTempoMode`: holdNative, sync, syncThenGlide (default) | `$0.tempoMode` |
| Energy | `EnergyArc`: steady (default), build, peakThenCool | `$0.arc` |
| When the queue ends | Keep going (default) / Stop | `$0.continueWhenQueueEnds` (replaced by the session's continuation, **new: C1**, with a settings migration) |
| Connection | `AIDJConnectionStatus`: notConfigured, checking, ready(provider, model), failed(String) | `checkAIDJConnection(force:)` |
| Steering buttons | More energy (target shifts by 1.5 per press, capped at ±3), Chill, Surprise me, Love, Skip | `session.send(.moreEnergy / .chill / .surpriseMe / .love / .skip)` |
| Co-pilot proposal | Approve (prominent), Swap (three alternatives with "Use this" and Cancel), Remove; a **60 s countdown** (1 Hz) after which the setting decides (play the AI's pick or play my queue) | `session.approve(_:)`, `requestSwap`, `chooseSwap`, `cancelSwap`, `remove`; `coPilotCountdown`, `coPilotTimeout` |
| Stop | Ends the AI DJ set; the queue keeps playing | `stopAIDJ()` |

### 3.7 Crate

Concept: `docs/mockups/crate.png`. New data (crate plan §5, **new: K0 to K2**): `TrackIndex` (one in-memory searchable index over local files with BPM, key, length, energy and waveform overview; history entries (`CueStore` memories); crates; streaming results; fuzzy title and artist match; under 10 ms for 10 000 songs), `MixFit` (shared with the AI DJ ranker: tempo distance, key through `HarmonicRules`, energy), a crate store (JSON in `%APPDATA%\Lyra`, track references not copies), a browse-state model. Existing: `QueueModel` (`items`, `upcoming`, `append`, `insert(at:)`, `move`, `remove(ids:)`, `setPinned`, `markPlayed`, `removePlayed`, `resetPlayed`, `smartOrder(using:arc:)`, `playNextIndex(after:)`, `clear`), `localLibraryFiles`, `history`, `addLocalFiles(_:)`, `YouTubeMusicResolver`.

Heights: Collapsed (40) · Browse (the default when opened) · Full (small screens). Opening and closing animates the deck fold with layer transforms only.

| Control | Behaviour |
|---|---|
| **Collapse / expand toggle** | A ⌃ / ⌄ icon button on the collapsed line and the crate header; also Ctrl+L, which toggles Collapsed ↔ Browse from any height (never animating layout) *(overhaul code)*. Esc, in order: the tour offer, Learn Lyra (stopping a demo), a crate name being typed in the sidebar (cancels it), the search text while the field has focus (clears it), then collapses the crate (a streaming page that has the keyboard keeps its own Esc) |
| **Search field** | Native `EDIT`, 36 dp, placeholder "Search everything", hint "Ctrl+K". One field searches library, history, your crates and YouTube Music (through the existing resolver, debounced **450 ms**, at most **12** results *(overhaul code, `CrateSearchRules`; the list itself refreshes 70 ms after the last keystroke or filter change and calmly, 250 ms after, when the library, queue or decks change)*, results appended as they arrive with a "YT" tag; if slow or blocked, library and history show first and the result line says "· searching YouTube Music…" while it runs and "· YouTube Music results unavailable" if it could not answer). Ctrl+K opens the crate in Browse with the caret in the field; Ctrl+F does the same |
| **Filter chips** (row under the field) | **Fits deck A / B** (key and tempo against the playing deck, with a green LED dot), **BPM range** (defaults to ±4 % of the playing deck, for example "124–132 BPM"; click opens a two-handle range), **Genre** (from tags, the AI DJ genre-gate rules and Ethiopic script), **Energy**, **Source**, "+ Filter"; the result count right-aligned ("38 results"). Chips are flat (`flat.on` when active) |
| **Sources sidebar** | §2.8. Selecting a source filters the table. "YouTube Music", "Spotify" and "Apple Music" show that service's own site in the centre column (crate CSS hides its player bar and sidebars; the "Queue Playlist" and "Load to A/B" buttons in the page stay); search, Up next and the deck fold work unchanged around it. The streaming pages are WebView2 surfaces (child windows above the composition tree) |
| **Song table** | Virtualised list (rows reused; built for 10 000 and more rows at the display's refresh rate). Columns in §2.8. Sort by any header (a click toggles ascending / descending); default sort **"Best fit"** while a deck plays (tempo distance, key fit, energy: `MixFit`), otherwise title |
| **Row anatomy** | `#`; artwork (32, radius 6) + title 12.5 / 600 + artist 11 `text.secondary`; **mini RGB waveform** (150 × 24 from the overview mip level, drops in red and white, breakdowns in green; streaming songs show their learned waveform if played before; made on a background queue as cached bitmaps, scrolling only blits); **BPM** (12.5 / 700 mono and under it the difference from the playing deck at 10 dp: green within 2 %, amber within 3 %, grey beyond, "÷2" when halving fits, signed like "+3.1%"); **Key** (LED dot + Camelot: green fits `.match`, amber lifts `.boost`, grey clashes `.clash`, no LED when unknown); **Time** `m:ss`; **Energy** (5 segments, lit `#D0D3D9` on `#3A3D45`, from loudness and bass energy); **Source** tag (LIB, YT, SP, AM, HIS; 9.5 / 700 `text.quiet`) |
| **Row states** | Hover or selected: `row.sel` fill (flat, no glow). **Loaded on a deck:** a 3 dp edge bar in that deck's colour at the row's left and an "ON A" / "ON B" tag (outlined capsule in the deck colour). **Already played tonight:** the whole row at 45 % opacity. A selected or hovered row shows three small **keycaps A, B, +** (24 × 24, wall 3) at the right of the Track cell |
| **Row actions** | Double-click: load onto the deck that is **not playing** (never the live deck). Keys **1 / 2** load A / B; **Return** adds to Up next; **Shift+Return** plays next; **Space** previews in the headphones when Routing has a cue output (otherwise hidden); **Esc** collapses. **Right-click:** Load A, Load B, Queue, Play next, Add to crate ▸, "Show in Explorer" (local) or "Open on <service>", Analyse again. Drag a row onto a **waveform lane** to load that deck, onto **Up next** to queue at that position |
| **Local library** | "Add files" and drop of files or a folder, analysed in the background (BPM, key, energy, waveform; low priority; pauses while a deck is loading; the table shows songs before their analysis arrives; a quiet progress line in the collapsed strip) → `addLocalFiles(_:)` |
| **Up next column** | 292 wide (§2.8); header "UP NEXT" and "6 · 31 min". **AI DJ card** (`flat.track` fill): status LED + "AI DJ · mix in 1:25" and a second line "Echo out into Blue Nile Tizita" (the planned transition). **Queue rows** (44 tall): index, artwork 28, title 12 / 600, "129.0 · 8B" with the fit LED, a "PINNED" tag or pin toggle, an "ON B" tag on the loaded song; drag to reorder (`queue.move`), Delete removes (`queue.remove(ids:)`), pin holds a slot (`setPinned`); right-click: Load A / B, Play next (`playNextIndex(after:)`), Remove. **Drop zone:** a dashed 1 dp `hairline` rectangle, radius 10, text "Drop songs here to queue them". Footer: "When it ends: keep going · Ethiopian" with a green LED when keep-going is on (click toggles). Below a window width of 1180 dp the column collapses to a 44 dp rail (count, "UP NEXT" turned sideways, the AI DJ light; a drop on the rail queues the song), and the user can fold it into the rail and open it again (a clean cut) *(overhaul code)* |
| **Queue menu** (on the Up-next header) | Smart Order (`smartOrder(using:arc:)`; one run at a time, then "Smart Order applied (build)" in the status line), an Energy Arc picker (`autopilot.settings.arc`) *(overhaul code)*, Remove played (`removePlayed()`), Clear (confirmation: "N songs will be removed. This can't be undone. (asked only when more than one song would go; one song is cleared at once)" → `clear()`), played count and remaining time ("12 played", "31:20 remaining") |

### 3.8 Lite-specific controls

| Control | Details |
|---|---|
| **Lite deck card** (flex × 340, radius 26, padding 18) | Top row (24): "● DECK A" pill, "ON AIR" pill, service name. Middle (132): artwork (88), title, artist, "NEXT" badge. Progress bar (5 dp) with elapsed at the left and "LEFT m:ss" at the right, updated 4 Hz while playing. Bottom (50): **Play key** (72 × 50) at the left; at the right the **BPM badge**: key "÷2" (42 × 40), pill "124.0 BPM" (mono 20 / 700), key "×2" (42 × 40). A lit ÷2 / ×2 key has its LED lit and an amber legend |
| **÷2 / ×2 keys** | `setTempoMultiplier(deck, key.multiplier(afterPressingFrom:))` (`TempoFixKey`); tooltips "Tempo reads double: halve it" and "Tempo reads half: double it"; remembered per song |
| **Lite centre column** (412) | **Crossfader card** (64 tall): A, fader (44), B. **AI DJ panel** (flex): header with a 14 × 3 status LED and the title "AI DJ" (tracking +1.2); readout window (46 tall: "MIX IN 1:25" + plan); a big **AI DJ / Stop key** (60 box) and **Mix now** (148 × 60); label "TRANSITIONS" and the four-word picker **Auto · Smooth · Crossfade · Cut** (segmented keys, 36 tall) with a one-line explanation below ("Lyra picks the best blend for each pair of songs" · "Long, beat-matched EQ blends" · "A plain volume crossfade, no beat-matching" · "A hard cut on the beat") |
| **Master volume** | In the header, as in Advanced |
| **Up next strip** (92) | §2.10; tiles are 262 × 62 |

### 3.9 Routing, MIDI and Cast popovers

| Control | Behaviour | Calls |
|---|---|---|
| Master output list | Radio rows (LED dot on the current device); text "Main speakers / PA output." | `refreshAudioDevices()`, `selectMasterDevice(_:)` (a WASAPI endpoint) |
| Headphone (cue) output | "None" row plus the devices; choosing one shows the CUE keys on the mixer | `selectCueDevice(_:)` |
| Tap status | "Deck A: …" rows and "Re-lock audio taps"; the Mac's help text about System Audio Recording permission does not apply, Windows captures the helper's process tree by loopback | `relockAudioTaps()` |
| MIDI | Connected devices; one row per `MIDIControlTarget` with a **Learn** flat button; while learning: "MIDI Learn: <target>: move a control on your controller…" with Cancel; a last-activity line ("CC 7 ch 1 value 64") | §5 |
| Cast | §2.13 | `castManager` |

### 3.10 Streaming status on the deck

Each deck shows the service name and, when something is wrong, a state in the artist line: "not signed in", or "<service>'s player changed; this Lyra version can't control it" (amber, warning icon). The crate's streaming sources show a "Sign in" flat button that opens the service's sign-in page; sign-in happens once per service (Lyra never sees the password). Same-service transitions on Spotify and Apple Music never overlap (cut or echo out only), which the AI DJ readout states in its plan summary. `signInOnDecks(_:)` is the fallback "Sign in on Deck A / B" button in the crate source header.

### 3.11 Learn Lyra

Built from `TutorialSession` (LyraCore): state `idle | picker | running(lesson, step, demoPlaying, goalMet, tour) | finished`; lessons and steps from `TutorialCatalog`; anchors from `TutorialAnchor`.

- **Entry points:** ⋯ ▸ Learn Lyra…, the Help menu ("Learn Lyra…", "Watch the Tour"), the first-launch tour offer (§3.12). Esc always leaves Learn Lyra first (stopping a demo on the way): `tutorial.stopDemo(); tutorial.exit()`.
- **Picker window:** 560 × 640, flat. Header "Learn Lyra" and "Short lessons on the real console. Lyra shows you, then you try it." A **Narration** row (voice female / male; narration is the recorded `Assets/Narration/<voice>/*.m4a`, files named by the hash in `manifest.json`, played through Media Foundation), a **Watch the full tour** row ("Lyra plays every demo for you, hands-free. About N minutes."), a progress line ("3 of 14 lessons done"), and the lesson list for the current console (Both, Lite and Advanced lessons, a mono step count, a done mark).
- **Overlay** (mounted on both consoles; the dim layer and ring never take clicks, so the learner uses the real console; only the card is interactive): dim `rgba(0,0,0,0.5)` over the window with a **rounded cut-out** (radius 10) around the spotlighted control (its frame inflated by 6 dp) and a **1.5 dp `led.blue` ring** on the cut-out; one even-odd geometry, redrawn only when the step, the spotlight or the window size changes; the cut-out **glides** between steps over 280 ms ease-in-out. If the anchor is not on screen (crate collapsed, no headphone output, narrow window) there is no cut-out and the card centres.
- **Card:** 340 wide, radius 14, fill `#15171B`, 0.75 dp `rgba(255,255,255,0.12)` border, no blur; content: lesson caption (9.5 / 700), title 16 / 700, body 12.5 (at most 3 sentences or 240 characters), a goal row ("Try it: …") with a 12 × 3 LED that lights green when the goal is met ("Nice!"), buttons Back · **Show me** (becomes Stop while a demo runs) · Next, a narration (speaker) button, a close ×. The finished card: "LESSON COMPLETE" with Back to lessons · Done · Next lesson.
- **Placement** (`TutorialLayout.place`, pure math): gap 14, edge inset 12; prefer below, then above, right, left (the first side whose free space fits the card), else the side with most room; clamp to the window; centre when there is no anchor.
- **Anchors move with the controls** (plan §6): the mode switch, routing, settings and Learn lessons point at the **⋯ menu**; the AUTO-row lessons become **AI DJ key and AI DJ setup**; the tempo-fix lessons point at the **BPM readout** (long-press); effects lessons at the **effect key and menu**; crate lessons at the search field, the fit lights and a lane (drag a song onto it). Each new control gets a `TutorialAnchor` case and publishes its frame (window dp) on layout.
- **Demos** use the same VM paths a click would (faders move because parameters move; about 30 Hz parameter steps through `update*ParamsLive`, a final `isFinal: true`). Sample songs are bundled in `Assets/Samples/` (CC0, Tricks & Traps; AAC 192 kbps) and credited in Settings. New or changed lessons: AI DJ (replacing Autopilot / Keep playing), "Reading the waveforms" (Advanced), the crate lessons.

### 3.12 First launch

A full-window, borderless choice (`needsInterfaceModeChoice`): "How do you want to play?" and "You can switch any time from the top bar or in Settings. The music never stops when you do.", two large flat cards **"Let Lyra DJ" (Lite)** and **"I'll DJ" (Advanced)** (hover `row.hover`, selected `flat.on`), and "Esc chooses the full console". Choosing Lite also applies the Lite defaults once (style Auto = smart, keep going when the queue ends, skip silence). Then a **tour offer** card: "New to DJing? Take the tour": "Lyra plays every feature for you on the real console, with sample songs. About N minutes; stop any time with Esc. You can find it later under Help or the Learn button." Buttons Not now · Start tour. Until the choice is made all shortcuts are disabled.

---

## 4. Animation, timing and performance

### 4.1 Composition architecture

- **One `IDCompositionDevice` + one `ID3D11Device`/`ID2D1Device`** shared by every surface. The window's visual tree is built once; its main nodes are:
  - **panel visuals** (header, deck A, mixer, deck B, stage, crate): each holds a static `IDCompositionSurface` of its opaque background and non-moving content;
  - **per-control visuals** only for things that move or change often: key faces (offset), fader caps (offset), knob pointer and arc, LEDs, meters, progress bars, platter disc, waveform tile strips, playhead, overlays;
  - **popups** (menus, popovers, tooltips, the effect menu) are separate no-activate `WS_POPUP` windows with their own composition tree (they can extend beyond the main window).
- **Static layers are drawn once** (`BeginDraw` on creation, resize, DPI change or a state change that alters them) and then composed by the GPU. **Nothing static is redrawn per frame.**
- **Bitmap cache** keyed by `(kind, size, state, colour, dpi)`: key bitmaps (§1.5), knob sockets / skirts / caps, fader caps and slot, LED lenses, platter disc (grooves), panel backgrounds, icons, text bitmaps for fixed strings. Invalidate on DPI change.
- **Text**: `IDWriteTextLayout` objects are cached per string and style; redrawn into a control's own surface only when the string changes (time readouts change at 1 Hz, BPM on change).
- **Press and latch animations** run on the compositor: the key face visual's vertical offset uses an `IDCompositionAnimation` (a 50 ms ease-out for press, 90 ms ease-out for latch), no per-frame CPU.
- **Pointer-driven controls** (knobs, faders, progress bars) redraw their dynamic parts on pointer events only, coalesced to at most one update per display refresh; a fader cap move is a visual offset change, a knob arc is a small `ID2D1PathGeometry` redraw into the knob's own surface.
- **No backdrop blur, no `Mica`/acrylic, no layered-window alpha tricks.** Shadows are pre-rendered bitmaps.

### 4.2 Timings

| Thing | Rate / duration | How |
|---|---|---|
| Meters (master header, mixer spine) | Display refresh (60 or 120 Hz), slowing to **15 Hz** after 1.5 s of silence and returning to full rate on the first non-zero level (≤ 67 ms late) | A compositor-clock tick thread (`DCompositionWaitForCompositorClock` if available, else a waitable timer at the monitor rate); repaint only the changed segments |
| Waveform scroll | Continuous at the playback rate | The tile strip's container visual offset is driven by an `IDCompositionAnimation` (linear, slope = `playbackRate × pxPerSecond`), re-anchored whenever the rate changes, a seek happens, or the playhead report differs from the animation by more than 8 ms (telemetry arrives at 4–10 Hz). Zero CPU between anchors |
| Platter rotation | Continuous | The disc visual's rotation uses a looping linear animation, period `1.8 s / playbackRate`; speed 0 when paused or scrubbing; re-anchored on rate change, with the same wrap-safe phase bookkeeping as the Mac (`anchorOffset`) |
| Platter / progress time text | 4 Hz while playing; once on state change when paused | Text surface redrawn only when the displayed second changes |
| Progress bar fill | 4 Hz while playing (the Mac `TimelineView` at 0.25 s) | Scale transform of a pre-rendered fill bitmap |
| AI DJ transition visuals (channel faders, crossfader, "Mixing 40 %") | Model at **15 Hz** (`transitionVisualInterval = 1/15`) | Visual offsets interpolated over 66 ms linear |
| AI DJ countdown ("mix in 1:25", co-pilot 60 s) | 1 Hz | Text only |
| Hot-cue / key LEDs | Instant on state change | No fade (a lit legend colour may blend over 80 ms) |
| Press / latch of a key | 50 ms / 90 ms ease-out | Compositor |
| Tooltip | 500 ms delay, instant hide | |
| Header status message | *(overhaul code, `HeaderStatusStrip.messageDuration`)* At least **4 s**, longer for long messages (2 s + 0.4 s per word), at most **9 s**; then back to A ▸ B. A running stunt holds the strip until it ends | Timer |
| Crate open / close, deck fold | *(overhaul code)* **220 ms** ease in-out for the collapsed ↔ open swap (opacity and a scale from 0.985 anchored at the top; opening, closing, Ctrl+K / L / F, Esc, the chevrons). **Browse ↔ Full, the Up next fold and unfold, a new window height, and the compact stage are plain cuts** (no animation at all). The decks' own fold math (`DeckFoldMath`) runs 320 ms | Layer transforms only (scale/offset of cached surfaces); the table and the stage are never re-laid out per frame |
| Tutorial spotlight glide, card move | 280 ms ease in-out | |
| End-of-song blink | 1 Hz, 50 % duty, last 15 s | Visibility toggle |
| Streaming deck position | Interpolated between telemetry reports: `position = report + (now − reportTime) × rate` | `agentPlayheadStamp` logic; the UI never waits for a report |

### 4.3 Waveform rendering

- **Tiles:** each lane is a strip of tiles, one tile = **512 physical px** of the current zoom level, rasterized on a background thread into `IDCompositionSurface`s (or `ID2D1Bitmap1` composed into surfaces) at the mip level that matches the zoom (150 → 75 → 37.5 … columns per second, down to about 1000 columns). Tiles are made **ahead of the playhead**; tiles that have left the window are released (about 20 per deck at 2-bar zoom).
- **Static overlay layers per tile:** beat and bar lines, cue flags. The mix window and the loop band are separate layers (dragging them never rasterizes the waveform). The played-part dimming is one overlay whose edge follows the playhead: tiles never redraw as the playhead passes.
- **Zoom:** swap to the matching mip level and re-tile in the background; the old tiles stay visible, scaled, until the new ones arrive (no blank frames).
- **Budget:** under **1 ms of UI-thread time per frame at 120 Hz** with both decks playing; checked with a tile-rasterization micro-benchmark in CI and a frame-time HUD (Ctrl+Shift+F12) in dev builds.
- **Resolution note:** 150 columns per second at a 2-bar zoom and 128 BPM is 376 dp per second (about 2.5 dp per column), so the plan's claim of "one column per pixel at the 2-bar zoom" does not hold; columns are drawn 2–3 px wide at the finest zoom (open question 14).
- **Streams** show live tiles from the tap until a learned waveform exists (as today).

### 4.4 Performance rules (non-negotiable)

1. No per-frame CPU drawing of anything static; every moving thing is a compositor animation or a small dirty-region redraw on its own surface.
2. No live blur or glow; shadows are pre-rendered; the only "light" is LED fill.
3. UI thread never decodes, rasterizes waveforms, or waits on audio; telemetry is read from lock-free snapshots (`TelemetryStore` equivalent) and rendering reads the latest.
4. Lists are virtualised; row bitmaps (mini waveforms) are cached and only blitted while scrolling.
5. GPU memory budget: under 64 MB of waveform tiles for both decks plus mini waveforms (cached `CGImage`-equivalent bitmaps at 150 × 24 dp, LRU).
6. Idle: with both decks paused the app draws nothing and wakes only for input, the 1 Hz countdowns and the 15 Hz meter poll.
7. Target: smooth at the display's refresh rate with both decks playing, a transition running and the crate open.

---

## 5. Keyboard shortcuts and MIDI

### 5.1 Shortcuts

Mac Command maps to **Ctrl**. *(overhaul code, `ConsoleShortcutButtons`)* The four transport keys (Space, Shift+Space, `[`, `]`) yield to a focused text field (a native `EDIT`, or an editable web page) and to the **song table while it has the keyboard** (Space and Shift+Space are inert in the table; `[` and `]` too; Space previews only once a cue output exists); the Ctrl combinations stay live while typing. All shortcuts are off while the first-launch choice is up, and (per action) in Lite (`isActionAllowed`). In Lite there are no Ctrl+K / Ctrl+F, and the transport keys are off while the full crate is open. Source: `ConsoleShortcutButtons` and `LyraStudioApp` menus, plus the plans.

| Shortcut | Action | Calls |
|---|---|---|
| Space | Play / pause Deck A | `togglePlayPause(.a)` |
| Shift+Space | Play / pause Deck B | `togglePlayPause(.b)` |
| `[` / `]` | Nudge the crossfader toward A / B by 0.08 | `nudgeCrossfader(delta: ∓0.08)` |
| Ctrl+R | Record / stop | `toggleRecording()` |
| Ctrl+L | Show / hide the crate | Advanced: collapsed ↔ Browse from any height (`crateBrowseState`); Lite: `isLibraryExpanded.toggle()` |
| Ctrl+K, Ctrl+F | Open the crate in Browse with the caret in search | (new: K3) |
| Ctrl+Shift+M | Mix now | `mixNow()` |
| Ctrl+Shift+A | AI DJ on / off (the Mac's Start / Stop Autopilot) | `toggleAutopilot()` / `stopAIDJ()` |
| Ctrl+Shift+→ | Skip to the next transition | `skipAutopilot()` |
| Ctrl+, | Settings | `showSettings.toggle()` |
| Ctrl+1 / Ctrl+2 | Lite / Advanced | `setInterfaceMode(.lite / .advanced)` |
| Esc | In order: leave the first-launch tour offer, leave Learn Lyra (stop the demo), in Lite close the full crate; in Advanced cancel a crate name being typed, else clear the search text while the field has focus, else collapse the crate (not while a streaming page has the keyboard), as §3.7 | `performConsoleShortcut(.escape, …)` |
| F11 | Fullscreen | |
| Crate (when the table has focus) | **1 / 2** load A / B; **Return** add to Up next; **Shift+Return** play next; **Space** preview (only with a cue output); **Delete** remove from Up next; arrows move the row; **Ctrl+A** select all | |
| Menu-only on the Mac (no key bound), kept as ⋯ ▸ Deck A / Deck B submenus *(open question 15)* | Cue return (`cueReturn(deck)`), Tap BPM (`tapBPM(deck)`), Set mix-in here, Set mix-out here, Clear mix points, Show / Hide deck agent window (`toggleAgentWindow(deck)`), Bass Drop / Echo Freeze / Vinyl Brake (Deck A), Cycle colour theme (no longer applies: one palette), Smart Order queue, Show queue | as listed |
| Hot cues 1–4 | The plan says hot cues 1–4 "stay on the keyboard" while browsing; the Mac binds none | Open question 15 |

### 5.2 MIDI

Windows MIDI Services (windows-port-plan P4) replaces CoreMIDI, with the same model: Learn a target, then the next incoming control message binds to it.

- **Messages:** MIDI 1.0 channel voice: **CC (0xB0)** for continuous targets, value 0…127 → `v / 127`; **Note On (0x90, velocity > 0)** for triggers (Note Off and velocity 0 do nothing).
- **Bindings** `{ channel (0…15), isNote, number }` are stored per target (the Mac key is the target's raw name) in `%APPDATA%\Lyra\midi.json`; reconnect re-listens to all sources.
- **Targets and mapping** (from `handleMIDIControl`, `handleMIDITrigger`):

| Target | Kind | Mapping |
|---|---|---|
| `crossfader` | CC | `v × 2 − 1` → crossfader −1…1 |
| `masterVolume` | CC | `v × 1.25` |
| `cueVolume` | CC | `v × 1.25` (headphone cue level; Lite: ignored) |
| `cueMasterMix` | CC | `v` (0 = cue only, 1 = master; Lite: ignored) |
| `deckAFader`, `deckBFader` | CC | channel fader `v` |
| `deckAEQLow/Mid/High`, `deckBEQ…` | CC | `v × 2` (Lite: ignored) |
| `deckAFilter`, `deckBFilter` | CC | `v × 2 − 1` (Lite: ignored) |
| `deckAFXWet`, `deckBFXWet` | CC | wet `v`, `fxEnabled = v > 0.01` (Lite: ignored) |
| `deckAPlay`, `deckBPlay` | Note | `togglePlayPause(deck)` |
| `deckACue`, `deckBCue` | Note | `cueReturn(deck)` (Lite: ignored) |

- **UI:** in the routing popover (§3.9): the list of targets with Learn; while learning the status line reads "Learning <target>: move a control…"; a successful bind reads "Bound <target> → CC 7 ch 1". Controls that are MIDI-driven show a small amber "MIDI" tag while their target is being learned (the Mac knob does this).
- No MIDI mapping for the AI DJ, Skip, Mix now, hot cues or the moves is in the sources; none is added here.

---

## 6. Open questions

Where the sources disagree or are silent. Each lists the default used in this spec.

| # | Question | Default in this spec |
|---|---|---|
| 1 | **Stack.** `windows-port-plan.md` §4 chose WinUI 3 through swift-winrt with Win2D / Direct2D composition for custom drawing. This brief says Win32 + DirectComposition + Direct2D + DirectWrite with native edit boxes only. | The brief wins (later, and stricter). Everything here assumes the custom-drawn console; WebView2 stays for the streaming pages and the deck helpers. |
| 2 | **Small displays.** The 1320 × 840 minimum is in dp; a 1080p laptop at 150 % is 1280 × 720 dp. Neither a smaller minimum nor a scaled layout is specified. | A uniform "fit scale" down to 0.8, then a hard floor of 1056 × 672 dp (§2.1). |
| 3 | **Title bar.** Custom caption or the system one? The Mac's 26 dp top inset is for its traffic lights. | System caption in dark mode, colour `#0D0E11`. |
| 4 | **Full state threshold.** The crate plan says Full "switches by itself below 900 pt" but also that Browse "must still show both waveform lanes and at least 8 rows" at 1320 × 840 (else use Full). Literal "below 900" would make the minimum window always Full. | **Settled by the overhaul code:** a requested Browse is shown as Full below a client height of 900 dp or when fewer than 8 rows fit, so the 1320 × 840 minimum window shows Full (§2.8). |
| 5 | **Waveforms in Lite.** The Lite plan hides the waveform stage; the waveform plan updates "the Lite tour's waveform caption". | Hidden in Lite. |
| 6 | **Compact mode** is not defined for the new design (it hid the waveform stage on the Mac, but waveforms must stay on top). | **Settled by the overhaul code (§2.11):** only the user's choice, Advanced only; it hides the stage in the collapsed console; short windows get the compact waveform stage instead. |
| 7 | **Favourite effect slots.** The plan removes the four slot keys and the "20 FX" grid from the deck, but Settings ▸ FX Bank (`favoriteFXSlots`) still exists on the Mac and `selectFXSlot` is wired to the keys. | Keep the 4 favourites in Settings ▸ Effects and as the first four rows of the effect menu; decide whether to drop them. |
| 8 | **Header AI DJ key.** The key "opens the setup" and is "the same session as the mixer key", but how does it start or stop a set? | **Settled by the overhaul code (§3.2):** click opens setup (Start / Stop in its header); right-click: Turn AI DJ On / Off, Skip to Next Mix, AI DJ Setup…. |
| 9 | **Key fit on the playing deck.** The clean-deck mockup shows "8A fits" on the playing deck; the Mac shows a verdict only on the idle deck (fit is relative to the playing song). | Verdict on the idle deck only; the playing deck shows its key with the LED off. |
| 10 | **Play glyph.** The mockup shows a green ▶ while "NOW PLAYING"; the Mac switches to ⏸ and tints it green. | ▶ ↔ ⏸, green while playing. |
| 11 | **Skip vs Mix now.** With the AI DJ on, `mixNow()` is `skipAutopilot()`; the mixer mockup has both. | Both exist; Skip is disabled when no session runs, Mix now also works for a manual blend. |
| 12 | **Deck atmosphere** (artwork-tinted deck background and the animated window backdrop). Not in the mockups; a tint conflicts with "light only from LEDs". | Omitted. |
| 13 | **Footer hint lines** under the deck and mixer in the mockups ("÷2 / ×2 tempo fix: long-press the BPM…"). | Treated as annotations, not UI; the same text goes into tooltips and Learn Lyra. |
| 14 | **Waveform resolution.** 150 columns/s gives ~2.5 dp per column at the 2-bar zoom, not one per pixel as the plan says. | Columns widen at the finest zoom; consider 300 columns/s for the finest mip (2× storage, 580 KB per 4-minute song). |
| 15 | **Shortcuts.** Hot cues 1–4 "stay on the keyboard", but nothing binds them; the Mac menu holds Cue return, Tap BPM, mix points and the agent windows with no keys; crate keys 1 / 2 conflict if hot cues use digits. | Menu-only items live in ⋯ ▸ Deck A / Deck B; hot cue keys undecided (crate focus owns 1 / 2). |
| 16 | **Hot-cue pad LED colour.** The clean-deck mockup lights both assigned pads in the deck blue; the Mac (and the waveform mockup's flags) use per-slot colours. | Per-slot colours. |
| 17 | **FX ON LED colour.** The mockup shows blue (deck A); the Mac uses red. | The deck's colour. |
| 18 | **Platter.** The mockup shows a flat ring with a progress arc and the time; the Mac rotates a grooved disc at 33⅓ rpm with the time centred. | Mockup look + the Mac's rotation (notch on the disc). |
| 19 | **Meter segment count and look.** The mixer mockup has 16 segments (1 red, 2 amber); the Mac has 40 (68 / 20 / 12 %). | 16, 13 / 2 / 1. |
| 20 | **Mix-progress bar semantics** in the header strip (before a mix starts: through the song, or through the planned mix?). | **Settled by the overhaul code (§2.3):** the bar is the crossfader position, A colour up to the marker, B after it; brighter while a mix runs. |
| 21 | **Record key timer.** The mockup shows only the red dot; the Mac shows `mm:ss` while recording. | Dot plus `mm:ss` while recording (key widens to 88). |
| 22 | **Headphone cue level and cue/master mix.** MIDI maps them; no on-screen control is in the sources. | Not on the mixer; reachable by MIDI. Add sliders to the routing popover if wanted. |
| 23 | **Crate streaming sites on Windows.** The crate shows the service's website inside the centre column; on Windows that is a WebView2 child window, which sits above the composition tree (popups and the deck-fold animation must account for it). | Pages are parented to a dedicated child HWND region; during the fold animation the web view is hidden and a cached snapshot is shown. |
| 24 | **Spotify / Apple Music recording** is refused with a message; the exact wording is undefined. | "Recording is off while Spotify or Apple Music is on a deck." |
| 25 | **Fonts.** None are bundled; Cascadia Mono is proposed for numerals. | Bundle Cascadia Mono (OFL); everything else is a system font. |
