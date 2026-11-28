# Console overhaul: scaffold, frozen contracts and file ownership

Status: scaffold (C0 / W0 / K0) committed on `overhaul/scaffold`, 2026-11-28; contract fixes after the critic's review on `overhaul/scaffold-fix1` (crate-core hooks, Space preview parked, seams in section 2.7); second round on `overhaul/scaffold-fix2` (song table keys, the one waveform cache, E2's streaming search and "analyse again", the learned-waveform flag, cross-package call sites in section 2.8). Plans: [AI DJ merge and clean console](ai-dj-merge-clean-console-plan.md) (C1–C6), [waveforms](waveforms-plan.md) (C7, W1–W6), [crate](crate-plan.md) (C8, K1–K6). Visual targets: `docs/mockups/*.png`. Before-pictures: `docs/timeline/2026-11-28/`.

The scaffold changes nothing the user can see or hear. It only:

1. adds the **frozen contracts** (types, protocols and signatures that cross packages);
2. **splits files** so every package edits its own files;
3. adds **placeholders** for each package's new files (the frozen initializers, with bodies that forward to today's behaviour or draw nothing);
4. gives every package its own **view-model store and extension file**, so nobody edits `StudioViewModel.swift`.

## 1. Rules for every builder

- Work only in the files your package **owns in the current wave** (section 4) and in new files inside **your folders** (section 3). Everything else is read-only. If you need a change in a file you do not own, stop and report it as a deviation; do not edit it.
- **Frozen** means: the name, the signature and the meaning stay. You may fill in a placeholder body you own. You may add new members to types you own. You may not change a frozen signature, even in your own file. Frozen signatures are marked `FROZEN` in the file header comment.
- Never edit: `Package.swift`, `Sources/LyraApp/State/StudioViewModel.swift`, `Sources/LyraApp/State/StudioViewModel+CratePreview.swift` (parked P1), `Sources/LyraCore/Overhaul/*`, `Sources/LyraApp/Overhaul/*`, `Sources/LyraCore/Waveform/WaveformData.swift`, `Tests/LyraDSPTests/OverhaulScaffoldTests.swift`, `.gitattributes`. These are the architect's.
- **Moved, never lost:** behaviour the plans move must stay reachable (one click or long-press away). Keep every `.tutorialAnchor(...)` on the control it marks, or on the control that replaces it; tag new controls with the new anchors (section 2.6). L1 rewrites the lessons in wave 3.
- **Keep user settings:** decode old files field by field; never drop a stored value. Public API that views in another package call must stay source-compatible (forward the old name to the new one). Section 2.8 lists the unfrozen cross-package call sites this covers; do not delete or rename one.
- **Observe the store, not only the view model.** The per-package stores (`movesTarget`, `headerStatus`, `waveformStage`, `crateShell`, `aiDJMerge`, `trackLibrary`, `waveforms`) are separate `ObservableObject`s: a view that observes only `viewModel` does not refresh when one of them changes (for example the colour of `movesTargetDeck`). Pass the store to the view as its own `@ObservedObject` (or forward its `objectWillChange` inside your own store) wherever a view reads it.
- Design bar, light rule, performance rules, audio-thread rules, privacy and security rules from the task brief apply to everything. Layouts must fit 1320×840 and look right at 1600×1000.
- Byte-for-byte portability: files are LF, UTF-8, no BOM (`.gitattributes` turns off line-ending conversion so the tree is identical on macOS and Windows). Do not add CRLF files.
- Build and test with the Xcode toolchain: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build`, `… swift test` (full suite), and `… swift build -c release 2>&1 | grep -c "warning:"` must stay 0.
- Put pure logic in LyraCore / LyraDSP and test it in **your own new test files** (section 5). Tests import LyraCore, LyraDSP and LyraAgent, never LyraApp.
- Do not launch the app, play audio, make network requests, or touch `~/Library/Application Support/Lyra`, the Keychain or `com.glassdeck.*` defaults. List what needs eyes or ears under `needsLiveVerification`.

## 2. Frozen contracts

### 2.1 Waveforms (C7) — `Sources/LyraCore/Waveform/WaveformData.swift`, `Sources/LyraCore/Overhaul/WaveformContracts.swift`

| Contract | What it is | Implemented by | Consumed by |
|---|---|---|---|
| `WaveformData` (fully implemented) | Format version 1, 150 columns/s, 8 `UInt8` values per column (low/mid/high/full × peak/RMS) on a −48…0 dBFS curve (`encode` / `decode`), mip levels halving to ≤ 1,000 columns, `slice(from:to:pixels:)`, `overview(pixels:)`, `levelIndex(forColumnsPerPixel:)`, binary `serialized()` / `init?(serialized:)` | architect (done) | E3, E4, U4, U6, E2 |
| `WaveformColumn`, `WaveformBand` | One column; band accessors | architect | all waveform packages |
| `WaveformStyle` (`rgb` default, `threeBand`, `simple`), `WaveformZoom` (2/4/8/16 bars, 8 default, seconds fallback), `WaveformDisplaySettings` | Settings model, stored as `StudioSettings.waveform` (old files decode to RGB) | architect | U4 (Settings UI), E4, U6 |
| `WaveformCacheKey`, `WaveformCaching` | Per-file cache (hash + size + mtime + version), 500 MB LRU | E3 (`WaveformDiskCache`) | E2 (import), E3 |
| `WaveformAnalyzing` | Full-resolution LR4 analysis of a file | E3 (`WaveformAnalyzer`, LyraDSP) | E2, E3 |
| `WaveformStreamLearning` | Full-resolution learning from the tap | E3 (`WaveformStreamLearner`) | E3 |
| `LearnedWaveformMigration.waveform(fromLegacySlices:duration:)` | 360-slice → full resolution | E3 | E3 |
| `WaveformRGB`, `WaveformTileRequest` (512 px tiles), `WaveformTileRendering` | Background tile rasterization into `CGImage` (in LyraCore so it is testable and benchmarkable) | E4 (`WaveformTileRasterizer`, `WaveformColorMath`) | E4 (lane), U4 (overviews), U6 (mini waveforms) |
| `DeckUIState.waveform: WaveformData?` | The deck's full waveform | E3 writes it | U4, E4 |

### 2.2 The merged AI DJ (C1) — `Sources/LyraCore/Overhaul/AIDJMergeContracts.swift`

| Contract | What it is | Implemented by | Consumed by |
|---|---|---|---|
| `AIDJSourceKind`, `AIDJSource` (`.yourQueue`, `.pickForMe(request)`) | Session source modes | E1 (`AIDJSessionController.start(source:)`, `.source`) | U1, U2 |
| `AIDJQueueEndBehavior` (`keepGoing` default, `stop`) | "When the queue ends" (replaces Keep playing) | E1 | U1, U5, L1 |
| `AIDJMixingSetup`, `AIDJSetup` | The setup panel model: a projection of `settings.autopilot` + `settings.aiDJ` (`AIDJSetup(settings:)`, `applied(to:)`), so nothing stored is lost | E1 (`AIDJ/Merge/AIDJSetup+Settings.swift`, `AIDJSetupMigration.migrated(_:)`) | U1, U2 |
| `AIDJRecentPlay`, `AIDJGenreGuess`, `AIDJGenreEvidence`, `AIDJGenreInferring` | Genre inference (AI with the gate; offline tags, artists, script) | E1 (`AIDJOfflineGenreInference`) | E1 |
| `AIDJContinuationContext`, `AIDJContinuationResult`, `AIDJContinuationProviding` | The continuation that replaces `QueueRefill` | E1 (`AIDJContinuationEngine`) | E1 |
| `AIDJKeyStatus` (+ `make(isOn:phase:providerAnswers:)`) | The AI DJ key's LED and one-line status | E1 | U1 (mixer key), U2 (header key), U5 (Up next card, collapsed strip) |
| VM: `aiDJSetup`, `updateAIDJSetup(_:)`, `isAIDJOn`, `setAIDJ(on:)`, `toggleAIDJ()`, `skipAIDJ()`, `aiDJKeyStatus`, `aiDJSetupDidChange`, store `aiDJMerge: AIDJMergeState` | One session behind both keys | E1 (`StudioViewModel+AIDJMerge.swift`) | U1, U2, U5, L1 |

### 2.3 Crate and MixFit (C8) — `Sources/LyraCore/Overhaul/CrateContracts.swift`

| Contract | What it is | Implemented by | Consumed by |
|---|---|---|---|
| `TrackOrigin`, `TrackRecord` (text capped) | One song in the index | E2 | U5, U6 |
| `TrackFilters`, `TrackSortKey`, `TrackSort`, `TrackSearchQuery`, `TrackSearchResult` | Search and filter chips | E2 (`TrackIndex.search(_:reference:)`) | U5, U6 |
| `TrackIndex` | In-memory index (`upsert`, `remove`, `records`, `search`) | E2 | E2 VM, U5 |
| `MixFitTrack`, `MixFitResult`, `TempoFitLight` (2 % / 3 %), `KeyFitLight`, `MixFit.evaluate(_:against:)` | Shared fit scoring; the AI DJ ranker must use it | E2 | E1 (ranker), U5, U6 |
| `Crate`, `CrateTrackRef`, `CrateStoring`, `CrateStore(storageURL:)` | User crates (playlists) as JSON references | E2 | U5 (sidebar), U6 (context menu) |
| `ImportAnalysisProgress`, `LibraryImportAnalyzing`, `LibraryImportAnalyzer` (LyraDSP) | Analysis on import | E2 | U5 (collapsed strip progress) |
| `StreamingSearchResolving`, `YouTubeMusicCrateSearch` (app) | Streaming results in the one search. The frozen no-argument init stays; E2 may add `init(resolver:)` (or an accessor) to reach the app's one `YouTubeMusicResolver` (section 2.7) | E2 | E2 |
| VM: `searchStreamingTracks(_ text: String, limit: Int) async -> [TrackSearchResult]` in `StudioViewModel+CrateCore.swift` (placeholder returns []) | The one search's streaming half. The caller debounces and cancels stale calls; E2 routes it through the existing `YouTubeMusicResolver`, validates IDs, caps text and the count, scores the fit, and returns [] when unavailable or on failure | E2 (wave 1), then U6 (wave 2) | U5 |
| VM: `analyzeCrateTracksAgain(_ tracks: [CrateTrackDrag])` in `StudioViewModel+CrateCore.swift` (placeholder: nothing) | "Analyse again": bypass the cached analysis and the cached waveform and re-enqueue at low priority (E2 adds the force path in its own `AnalysisService.swift` / `LyraDSP/Crate/*` in wave 1) | E2 (wave 1), then U6 (wave 2) | U6 (context menu) |
| `TrackMemory.hasLearnedWaveform` (`LyraCore/Models.swift`, implemented and tested) | True when a waveform was learned for the track (a stream played here) | architect (done); E3 keeps it truthful after the format change | E2 (`TrackRecord.hasWaveform` for history and streams) |
| `CrateBrowseState` (`collapsed`, `browse`, `full`), `CrateBrowseRules` | The three heights. Storage stays `isLibraryExpanded` (browse) / `showFullLibrarySheet` (full): the menu commands and the lessons write those flags directly (section 2.7) | U5 | U3, U4, U6, L1 |
| `CrateSource` | Sidebar selection | U5 | U6, L1 |
| `SongTableColumn`, `SongTableRow`, `SongTableRow.make(result:position:loadedOn:isPlayed:)` | Ready-to-draw rows | U6 | U5, L1 |
| `CrateDropTarget`, `CrateTrackDrag` (validated "lyra-track:" text), app `CrateDragItem.provider(for:)` / `.read(_:handler:)` | Drag a row onto a lane, a folded deck line or Up next | architect (done) | U6 writes; U4, U3, U5 read |
| VM: store `trackLibrary: TrackLibraryModel` (`index`, `crates`, `importProgress`), `searchTracks(_:)`, `mixFitReference(for:)`, `loadCrateTrack(_:on:)`, `queueCrateTrack(_:at:)`, `playCrateTrackNext(_:)`, `addToCrate(_:crate:)` | Crate core wiring | E2 (wave 1), then U6 (wave 2) | U4, U5, U6 |
| VM hooks (FROZEN call sites in `StudioViewModel.swift`; placeholder bodies in `StudioViewModel+CrateCore.swift`): `crateCoreDidStart()` (end of `start()`), `crateCoreDidAddLocalFiles(_ urls: [URL])` (end of `addLocalFiles(_:)`, only the newly added files, never empty), `crateCoreDeckLoadWillBegin(_ deck: DeckID)` (`resetDeckForLocalLoad`, start of `loadYouTubeTrack` / `loadStreamTrack`), `crateCoreDeckLoadDidFinish(_ deck: DeckID)` (when `decodeAndPublishLocal` returns, on every outcome; after the hand-off to the helper for streams), `crateCoreWillShutdown()` (in `shutdown()`) | Feed the index at start and on import, analysis on import, pause while a deck loads, flush on quit. Each `WillBegin` is balanced by exactly one `DidFinish` for the same deck, but loads can overlap (a superseded decode finishes after the newer load began): count in-flight loads, don't toggle a flag | E2 (wave 1), then U6 (wave 2) | — |
| VM: `canPreviewCrateTracks`, `previewCrateTrack(_:)`, `stopCratePreview()` in `State/StudioViewModel+CratePreview.swift` (frozen; placeholder: unavailable / no-op) | Space headphone preview on the cue output | P1 (parked, section 3) | U6 (binds Space behind `canPreviewCrateTracks`) |
| VM: store `crateShell: CrateShellModel` (`source`, `searchText`, `filters`, `sort`), `crateBrowseState` (get/set; scaffold maps to `isLibraryExpanded` / `showFullLibrarySheet`), `openCrateSearch()`, `collapseCrate()` | Shell state | U5 | U3, U4, U6, L1 |

### 2.4 Console (C3, C4, C4b) — `Sources/LyraCore/Overhaul/ConsoleContracts.swift`

| Contract | What it is | Implemented by | Consumed by |
|---|---|---|---|
| `DeckTouchKind`, `MovesTargetRules.target(explicit:lastTouched:crossfader:)`, VM `noteDeckTouched(_:kind:)`, `movesTargetDeck`, `flipMovesTarget()`, store `movesTarget: MovesTargetModel` | Moves aim at the deck last touched | U1 | U3 (deck touches), U5 (folded deck touches), U1 |
| `HeaderMenuItem`, `HeaderMenuEntry`, `HeaderMenuModel.entries(mode:isCompact:)`, `HeaderMenuModel.autoCompactBelowHeight` | The ⋯ menu | U2 | U2, L1 |
| `HeaderStatusStrip` (+ `make(…)`), VM `headerStatusStrip`, `headerMenuEntries`, `performHeaderMenu(_:)`, store `headerStatus: HeaderStatusModel` | The A ▸ B centre strip | U2 | U2, L1 |
| `DeckTempoFixChoice`, VM `setTempoFix(_:on:)`, `tempoFixChoice(for:)` | BPM long-press menu | U3 | U3, L1 |

### 2.5 App-side contracts — `Sources/LyraApp/Overhaul/OverhaulAppContracts.swift` and frozen signatures in owned files

| Contract | Where | Implemented by | Consumed by |
|---|---|---|---|
| `KeycapPose` (`rest`, `latched`, `pressed`), `KeycapMetrics` (`.standard`, `.small`) | contracts | — | all UI |
| `View.hardwareKeycap(led:pose:metrics:)`, `View.embossedLegend()`, `SlotTickScale(orientation:majorEvery:count:)` | `Theme/HardwareKeycap.swift` | E5 | U1, U2, U3, U6 |
| `WaveformStageLayout` (`standard`, `expanded`, `overviewsOnly`); `WaveformStageHost(telemetry:viewModel:expandedMode:layout:)` | contracts; `Views/Waveform/WaveformStageView.swift` | U4 | U5 (Full height) |
| `WaveformTileLane(deck:data:style:tint:visibleSeconds:telemetry:playedDimming:)`, `WaveformTileLaneNSView.update(…)` | `Views/Waveform/WaveformTileLane.swift` | E4 | U4 |
| `AIDJSetupPanel(viewModel:dismiss:)` | `AIDJ/AIDJSetupPanel.swift` | U1 | U2 (header key popover) |
| `FoldedDeckLine(deck:viewModel:)`, `FoldedDecksBar(viewModel:)`, `FoldedDecksBar.height` | `Views/Deck/FoldedDeckLine.swift` | U3 | U5 |
| `SongTableView(viewModel:rows:sort:showsWaveform:showsEnergy:)` | `Views/Crate/Table/SongTableView.swift` | U6 | U5, L1 |
| `CrateCollapsedStrip(viewModel:)`, `CrateSourcesSidebar(viewModel:)`, `UpNextColumn(viewModel:)` | `Views/Crate/CrateShellParts.swift` | U5 | L1 |
| `WaveformSettingsSection(viewModel:)` (already placed in Settings → General) | `Views/Settings/WaveformSettingsSection.swift` | U4 | — |
| `ConsoleTopBar(viewModel:isNarrow:)`, `DeckView(deck:viewModel:)`, `MixerCenterView(viewModel:)` | `Views/Header/ConsoleTopBar.swift`, `Views/DeckView.swift`, `Views/MixerCenterView.swift` | U2, U3, U1 | U5 (`MainConsoleView` calls them) |
| VM store `waveformStage: WaveformStageModel` (`zoom`, `hoverReadout`), `waveformSettings`, `updateWaveformSettings(_:)`, `setWaveformZoom(_:)` | `State/StudioViewModel+WaveformStage.swift` | U4 | U5 |
| `CrateTableConsoleKey`, `CrateTableKeyOwner` (`handleConsoleKey(_:)`), `CrateTableKeyFocus.owner` / `.route(_:)` | contracts | U6 (its `NSTableView` subclass conforms) | U5 (`ConsoleShortcutButtons` already yields; keep it) |
| `WaveformLibraryModel.cache: any WaveformCaching` (placeholder `WaveformDiskCache(directory: WaveformDiskCache.defaultDirectory)`, memory-only) and `WaveformLibraryModel.analyzer: any WaveformAnalyzing` (placeholder `WaveformAnalyzer()`): the app's one cache and one analyzer | `State/StudioViewModel+WaveformData.swift` | E3 | E2 (passes both to `LibraryImportAnalyzer`), E3 |
| VM store `waveforms: WaveformLibraryModel`; hooks `resetWaveformLearning(for:)`, `restoreLearnedWaveformBuffer(for:saved:)`, `recordLearnedWaveformSlice(for:slice:now:)`, `persistLearnedWaveformIfNeeded(for:)`, `waveformDidLoadLocalTrack(deck:url:overview:)` (called from `StudioViewModel.swift`) | `State/StudioViewModel+WaveformData.swift` | E3 | — |

### 2.6 New Learn Lyra anchors (additive, in `TutorialContracts.swift`)

`aiDJKey`, `aiDJSkip`, `aiDJHeaderKey`, `aiDJSetup`, `headerMenu`, `headerStatusStrip`, `deckEffectKey(DeckID)`, `waveformLanes`, `waveformOverview(DeckID)`, `waveformMixWindow`, `crateCollapsedStrip`, `crateSources`, `crateSongTable`, `crateUpNext`, `crateWhenQueueEnds`, `foldedDecks`. Wave-2 builders tag their new controls with them; nothing carries them yet. L1 points lessons at them.

### 2.7 Seams every brief carries

These are not new contracts; they are constraints the frozen files put on the builders. Each package's brief in section 3 repeats the ones that concern it.

| Seam | Package | What to do |
|---|---|---|
| Menu and lesson writes to the crate flags | U5 | `LyraStudioApp.swift` (Show Library / Full Library commands, U2) and `StudioViewModel+Tutorial.swift` (frozen until L1) write `isLibraryExpanded`, `showFullLibrarySheet` and `crateHasRoom` directly. U5 keeps those two flags as the storage behind `crateBrowseState` (as the placeholder does), so the menu and the lessons keep working without edits outside U5's files. |
| `CrateStore(storageURL: nil)` is memory-only | E2 | The frozen `OverhaulScaffoldTests` call `CrateStore()`. A nil URL stays in memory forever and never falls back to Application Support/Lyra/crates.json; the app passes the real URL explicitly from `TrackLibraryModel`. Tests use a temp directory. |
| Frozen tests pin placeholder details | E1, E3 | E3: `LearnedWaveformMigration` maps `slice.mid` to the mid band's RMS (`encode(0.5)` at column 0 for the test's slices). E1: `AIDJSetupMigration.migrated(s)` returns `s` unchanged and `AIDJSetup(settings:).applied(to:)` round-trips for a settings value built in code, so any version stamp E1 adds must already be current in `StudioSettings()`; `settings.autopilot.continueWhenQueueEnds` stays the readable source of truth for "When the queue ends" (old files with `false` decode to stop). |
| `DeckUIState.waveform` is cleared by E3 | E3 | `StudioViewModel.swift`'s load paths only set `learnedWaveform = nil`. E3 clears `waveform` in `resetWaveformLearning(for:)` (called from all three load paths before the new track). "The lane keeps the old waveform until the new one arrives" applies inside one track's re-analysis, never across tracks. |
| One hidden YouTube Music page | E2 | `YouTubeMusicCrateSearch()` has a frozen no-argument init and no route to the app's `YouTubeMusicResolver` (created in E1's `StudioViewModel+AIDJ.swift`). E2 adds `init(resolver:)` or an accessor on its own types (it owns `YouTubeMusicResolver.swift` and `LyraApp/Crate/*`) and never builds a second hidden web view. If reaching the instance needs a change in E1's file, report it to the architect. |
| The ranker stays E2's | E1 | `CandidateRanker` / `RankerFeatureMath` are E2's in wave 1. E1's continuation uses the existing ranker API as it is ("the same ranker as a set"). A new ranker entry point is a cross-package change: ask the architect. |
| Auto-Compact on short windows | U2 | `ConsoleTopBar(viewModel:isNarrow:)` gets only a width flag and the `GeometryReader` is in `MainConsoleView` (U5). U2 measures the height itself at the window root in `LyraStudioApp.swift` (its own file) and stores the result where its header reads it. The `ConsoleTopBar`, `DeckView` and `MixerCenterView` initializers are frozen (section 2.5) so wave 2 cannot break U5's call sites. |
| Crate-core hooks | E2, U6 | Fill the bodies in `StudioViewModel+CrateCore.swift`; never move the call sites. Hooks run on the main actor: start work there, run indexing and analysis off it, and never block a load. |
| Space preview is parked | U6 | Bind Space to `previewCrateTrack` / `stopCratePreview` only when `canPreviewCrateTracks` is true (false until P1). Until then Space does nothing and no hint, tooltip or menu item advertises it. |
| Song table keys vs the console shortcuts | U5, U6 | `ConsoleShortcutButtons` (U5) binds Space (play / pause A), Shift+Space (B), `[` / `]` (crossfader nudge) as hidden key equivalents that can fire before the first responder. The scaffold already makes all four yield: when `CrateTableKeyFocus.route(_:)` finds a `CrateTableKeyOwner` as the key window's first responder, it hands the key to it and the console does nothing. U5 keeps that yield (and adds it to any new plain-key console shortcut that could collide with the table). U6's table view conforms to `CrateTableKeyOwner` and routes the same keys from its own `keyDown(with:)` to the same `handleConsoleKey(_:)`, so the result does not depend on which path AppKit takes. Owner decision until P1: Space, Shift+Space, `[` and `]` are inert in the table (they never touch a deck from the table); Space previews once `canPreviewCrateTracks` is true. |
| One waveform cache, one analyzer | E2, E3 | `WaveformLibraryModel.cache` and `.analyzer` are the app's only instances. E2 passes `waveforms.cache` and `waveforms.analyzer` to `LibraryImportAnalyzer(analysis:waveforms:cache:)` and never creates another `WaveformDiskCache`; E3's `waveformDidLoadLocalTrack` reads the same cache, so a file analysed on import is not analysed again on load. E3 may change the placeholder values (same names, same protocol types). |
| Streaming search and "analyse again" | E2, U5, U6 | U5's one search calls `searchStreamingTracks(_:limit:)` (debounced by U5) next to `searchTracks(_:)`; U6's context menu calls `analyzeCrateTracksAgain(_:)`. Neither caller reaches the resolver, `AnalysisService` or `LibraryImportAnalyzer` directly. |
| Live strip for queue-only runs | E1, U1 | `AIDJStripDock` and `AIDJCollapsedStripSlot` receive only `session`. E1's `.yourQueue` mode makes `session.isActive` true for the whole run (and the strip model reads sensibly with no AI picks), so U1's strip shows for queue runs without a new initializer. |
| Learned-waveform flag | E2, E3 | E2 sets `TrackRecord.hasWaveform` for history and streams from `cueStore.memory(for:)?.hasLearnedWaveform`; E3 keeps that property true for every learned track after its format change. |
| Slot tick scales | E5, U1, U3 | E5 builds `SlotTickScale`; U1 / U3 place it next to the faders in wave 2. E5 does not also draw ticks inside `HardwareLinearFader` or `HardwarePitchSlider` (no double scales). |

### 2.8 Unfrozen cross-package call sites (keep them compiling through wave 2)

Rule 1 ("public API that views in another package call must stay source-compatible") covers these. The owner may change the body and add parameters with defaults; it may not delete or rename the entry point or change its existing labels.

| Entry point | Owner (wave 2) | Called from |
|---|---|---|
| `AIDJStripDock(session:isCrateExpanded:crate:)`, `AIDJCollapsedStripSlot(session:)` | U1 | `MainConsoleView` (U5) |
| `AIDJTopBarButton(viewModel:compact:)` | U1 | `ConsoleTopBar` (U2), `LiteTopBar` (U2, then L1) |
| `AIDJLiveStrip(session:style:)`, `StudioSettingsView(viewModel:)` | U1 | `LiteConsoleView` (frozen in wave 2), `MainConsoleView` (U5) |
| `InterfaceModeSwitch(viewModel:height:)` | U2 | `StudioSettingsView` (U1) |
| `TutorialTourOffer` (`shared`, `isVisible`, `decline()`) | U2 | `ConsoleShortcutButtons` (U5) |
| `MainConsoleView.format` | U5 | `TopBarControls` (U2) |
| `QueuePanelView.arcName` | U5 | `StudioViewModel+Tutorial` (frozen until L1) |
| `QueueIntake.add` / `addLocal` | U5 | `StudioViewModel+CrateCore` (U6), `CrateLibraryLists` (U6), `StudioViewModel+Tutorial` (frozen until L1) |
| `DeckView.highResArtworkURL` | U3 | `LiteConsoleView` (frozen in wave 2) |
| `AmbientBackdropHost`, `ConsoleShortcutButtons`, `FullLibraryOverlay`, `LibraryDrawerView` (initializers) | U5 | `LiteConsoleView` (frozen in wave 2) |
| `CrateLibraryLists.swift` is `extension LibraryDrawerView`: it reads U5's `viewModel` and `@State localSearchText`; U5's drawer calls U6's `localTab` / `historyTab` | U5 / U6 | each other |

## 3. Packages

Folders a package may create files in are its own; inside a shared folder only the files listed are its own.

### Wave 1 (engine and looks; run in parallel)

#### E1 aidj-merge (plan C1, §3)
- **Owns:** `LyraCore/AIDJ/AIDJContracts.swift`, `LyraCore/AIDJ/Session/*` (all four files plus `AIDJSessionController+Source.swift`), `LyraCore/AIDJ/Planning/*`, `LyraCore/AIDJ/Genres/*`, `LyraCore/AIDJ/Log/*`, `LyraCore/AIDJ/Providers/*`, `LyraCore/AIDJ/Popularity/{AIDJCache,LastFMClient,PlayCountParser,PopularityHTTP,PopularityService,YouTubeDataAPIClient}.swift`, `LyraCore/AIDJ/Merge/*`, `LyraCore/Autopilot/{AutopilotContracts,AutopilotController,QueueModel,QueueRefill,SetPlanner,TransitionSelector,TransitionScorer}.swift`, `LyraCore/StudioSettings.swift`, `LyraApp/State/StudioViewModel+{AIDJ,AIDJMerge,Autopilot,QueueRefill}.swift`.
- **Creates in:** `LyraCore/AIDJ/Merge/`, `LyraCore/AIDJ/Continuation/`.
- **Implements:** 2.2 (all). **Consumes:** `MixFit` (E2, after merge; in wave 1 call it through the frozen signature), `QueueIntake.maxQueueSize` / `filenameParts` (read only).
- **Acceptance:** session `.yourQueue` adds nothing while the queue or a loaded song has something to play (§3 Engine); continuation replaces `QueueRefill` when the queue runs dry, with genre inference (AI + gate with a key; tags, artists, Ethiopic script without), the same pool / ranker / gate as a set, and a DJ note naming the inferred genre (§3, §8 risk); with a key the transition advisor runs for every transition including queue songs; priority loaded → queue → AI picks; "Keep playing" becomes "When the queue ends" (keep going default, stop option) and old files migrate (both values of the old key, missing key → keep going) without dropping anything; `AutopilotSettings` live in the AI DJ setup storage (still readable by old code paths); `AutopilotSettings.continueWhenQueueEnds` and other public names stay source-compatible for views owned by others; the mixer and header keys drive one session (`toggleAIDJ`); `aiDJKeyStatus` reads like "Ethiopian · mix in 1:25 · echo out"; no network in tests (inject transports).
- **Seams (2.7):** frozen tests pin `AIDJSetupMigration.migrated` (identity for a current value), the `AIDJSetup` round trip and `continueWhenQueueEnds` as the source of truth; stay on the existing ranker API (E2 owns it in wave 1); `.yourQueue` makes `session.isActive` true for the whole run, so U1's live strip (which receives only `session`) shows for queue-only runs.
- **Tests (new):** `AIDJContinuationTests.swift`, `AIDJSetupMigrationTests.swift`, `AIDJGenreInferenceTests.swift`, `AIDJSourceModeTests.swift`. **Existing tests it may update:** `QueueRefillTests.swift`, `StudioSettingsAutopilotTests.swift`, `AIDJSessionTests.swift`, `AIDJPlannerTests.swift`, `TransitionAdviceTests.swift`, `AutopilotControllerTests.swift`, `AutopilotPlannerTests.swift`, `AIDJFakes.swift`, `AIDJDecisionLogTests.swift`, `AIDJGenreHarnessTests.swift`, `GenreProfileTests.swift`, `PopularityTests.swift`, `AIProviderTests.swift`, `AIDJLiveStripTests.swift`.

#### E2 crate-core (crate plan K1 + K2)
- **Owns:** `LyraCore/Crate/{TrackIndex,MixFit,CrateStore}.swift` (and new files in `LyraCore/Crate/` except U5's and U6's), `LyraCore/AIDJ/Ranking/*`, `LyraCore/AIDJ/Popularity/{ResolverRules,ResolverText,SearchRow}.swift`, `LyraDSP/Crate/*`, `LyraDSP/Analysis/AnalysisService.swift`, `LyraApp/Crate/*`, `LyraApp/AIDJ/{YouTubeMusicResolver,YouTubeMusicSearchScript}.swift`, `LyraApp/State/StudioViewModel+CrateCore.swift`.
- **Creates in:** `LyraCore/Crate/`, `LyraDSP/Crate/`, `LyraApp/Crate/`.
- **Implements:** `TrackIndex`, `MixFit`, `CrateStore` (JSON at Application Support/Lyra/crates.json, atomic, tolerant, capped; a nil `storageURL` stays memory-only), `LibraryImportAnalyzer`, `YouTubeMusicCrateSearch`, the E2 VM API in 2.3 (including `searchStreamingTracks(_:limit:)` and `analyzeCrateTracksAgain(_:)`), and the crate-core hook bodies (`crateCoreDidStart`, `crateCoreDidAddLocalFiles`, `crateCoreDeckLoadWillBegin` / `DidFinish`, `crateCoreWillShutdown`). **Consumes:** `WaveformAnalyzing` / `WaveformCaching` (E3; frozen signatures) through the app's one instances `waveforms.analyzer` / `waveforms.cache`, `TrackMemory.hasLearnedWaveform`, `CrateTrackDrag`.
- **Acceptance:** one index over local files (BPM, key, length, energy, waveform flag), history (`CueStore` memories), crates and streaming results; fuzzy title/artist match; filters (fits deck A/B, BPM range ±4 % default, genre, energy, source); best-fit sort; under 10 ms for 10,000 songs (test); `MixFit` reproduces the ranker's tempo, key and energy terms and `CandidateRanker` calls it (ranker tests still pass); analysis on import at low priority, pausing while a deck loads, cached, with progress; YouTube Music results through the resolver, reached by U5 through `searchStreamingTracks(_:limit:)` (debounced by the caller, validated IDs, capped text and count, [] / "unavailable" on failure); `analyzeCrateTracksAgain(_:)` bypasses the cached analysis and waveform and re-enqueues at low priority (add the force path in `AnalysisService` / `LibraryImportAnalyzer`, both yours in wave 1); history and streams get `hasWaveform` from `TrackMemory.hasLearnedWaveform`; `queueCrateTrack(_:at:)` honours the index (`QueueModel.insert(_:at:)`), `playCrateTrackNext` uses `playNextIndex`.
- **Seams (2.7):** `CrateStore(storageURL: nil)` never touches the disk; reach the existing `YouTubeMusicResolver` through `init(resolver:)` or an accessor, no second hidden web view; count overlapping deck loads; pass `waveforms.cache` and `waveforms.analyzer` to `LibraryImportAnalyzer` and never create another `WaveformDiskCache`.
- **Tests (new):** `TrackIndexTests.swift`, `MixFitTests.swift`, `CrateStoreTests.swift`, `LibraryImportAnalyzerTests.swift`, `StreamingCrateSearchTests.swift`. **Existing:** `CandidateRankerTests.swift`, `ResolverParsingTests.swift`, `AnalysisServiceTests.swift`.

#### E3 wave-data (waveform plan W1 + W2)
- **Owns:** `LyraCore/Waveform/{WaveformCache,LearnedWaveformMigration}.swift` (and new files in `LyraCore/Waveform/` except `Render/` and `WaveformData.swift`), `LyraDSP/Waveform/*`, `LyraDSP/{LocalDeckPlayer,LiveAnalyzer,IsolatorEQ,MixerParameters,ProcessTapCapture,DualDeckAudioEngine}.swift`, `LyraCore/{CueStore,Models}.swift`, `LyraApp/State/{TelemetryStore,StudioViewModel+WaveformData}.swift`.
- **Creates in:** `LyraCore/Waveform/` (not `Render/`), `LyraDSP/Waveform/`.
- **Implements:** `WaveformAnalyzer`, `WaveformDiskCache`, `WaveformStreamLearner`, `LearnedWaveformMigration`, fills `DeckUIState.waveform`. **Consumes:** `WaveformData`.
- **Acceptance:** LR4 crossovers at 250 Hz / 2.5 kHz shared with the isolator; peak + RMS per band at 150 columns/s; `UInt8` storage through `WaveformData`; mip levels; background pass in chunks on 4 cores with the vDSP biquad, under 1 s for a 4-minute song on an M1 (benchmark test, skip or relax on CI load); the lane keeps the old waveform until the new one arrives; cache per file in Application Support (key: hash + size + mtime + version), LRU past 500 MB (tested in a temp dir); streams learned at full resolution from the tap (capture path: no locks, allocations or ObjC; lock-free hand-off), stored in the new format with an upsampling migration from the 360-slice `learnedWaveform` (nothing lost; `CueStore` decodes old files); never writes streamed audio to disk (only the analysis columns).
- **Seams (2.7):** clear `DeckUIState.waveform` in `resetWaveformLearning(for:)`; the frozen migration test pins `slice.mid` → mid RMS; `WaveformLibraryModel.cache` / `.analyzer` are the app's only instances (E2 uses them too); keep `TrackMemory.hasLearnedWaveform` true for learned tracks after the format change.
- **Tests (new):** `WaveformAnalyzerTests.swift` (synthetic kicks, hats and pads land in the right band), `WaveformCacheTests.swift`, `WaveformStreamLearningTests.swift`, `WaveformAnalysisBenchmarkTests.swift`. **Existing:** `LiveAnalysisTests.swift`, `LocalLoadingAuditTests.swift`, `DSPHygieneAuditTests.swift`, `LyraDSPTests.swift`.

#### E4 wave-render (waveform plan W3)
- **Owns:** `LyraCore/Waveform/Render/*`, `LyraApp/Views/Waveform/{WaveformLaneRenderer,WaveformTileLane,WaveformOverviewView}.swift`.
- **Creates in:** `LyraCore/Waveform/Render/`, `LyraApp/Views/Waveform/Render/`.
- **Implements:** `WaveformTileRasterizer`, `WaveformColorMath`, `WaveformTileLane`. **Consumes:** `WaveformData`, `WaveformStyle`, `DeckUIState.waveform`.
- **Acceptance:** RGB (bass `#FF3A2A`, mids `#2EE270`, highs `#4092FF`, white when all three are strong, brightness follows loudness), 3-band layered and Simple (deck colour) styles; continuous filled symmetric envelope, one column per pixel, peak outer / RMS inner, anti-aliased, no smoothing; 512 px tiles rasterized on a background queue into cached `CGImage`s; only the strip's layer position moves per frame; played part as one overlay layer (40 %); mip-level zoom with old tiles kept, scaled, until new ones arrive; tiles outside the window released; no glow, bloom or shadow; overview colouring in `WaveformOverviewView`; the existing lanes keep working until U4 switches them over; tile benchmark test (budget: rasterizing one tile well under a frame, so < 1 ms main-thread time per frame is reachable).
- **Tests (new):** `WaveformColorTests.swift`, `WaveformTileBenchmarkTests.swift`.

#### E5 hardware-feel (plan C5, §5)
- **Owns:** `LyraApp/Theme/{HardwareTheme,HardwareKeycap}.swift`, `LyraApp/Views/Hardware/*` (`HardwareLinearFader`, `HardwarePitchSlider`, `HarmonicKeyLED`), `LyraApp/Views/{HardwareKnob,LevelMeter}.swift`.
- **Creates in:** `LyraApp/Views/Hardware/`, `LyraCore/Hardware/` (pure geometry, e.g. tick layout).
- **Implements:** `hardwareKeycap(led:pose:metrics:)`, `embossedLegend()`, `SlotTickScale`, and the new look of `hardware3DKeycap` / `HardwareLinearFader` / knobs in place (every existing key gets the wall without call-site changes).
- **Acceptance:** keycap wall (~6 pt at rest) drawn inside the frame (layouts do not grow); top-left chamfer stroke; soft side shade; contact shadows from a fixed `shadowPath`; latched (face ~4 pt lower, LED on) and pressed (sunk, inner shadow, slightly darker) states animated on the render server; embossed legends (1 px dark copy) with the backlit tint only when the LED is on; Mixxx-style fader caps as static `CALayer`s (three contact shadows, two-triangle bevel `#444` / `#1a1a1a`, inset face `#262626`, grip lines, two-tone indicator, cylindrical crossfader half) where only the cap layer moves; slot tick scales (the `SlotTickScale` view only: U1 / U3 place it in wave 2; do not also draw ticks inside `HardwareLinearFader` / `HardwarePitchSlider`); knob LED ring arcs, chamfered skirt, top-left light; LIGHT RULE (no bloom, glow, halo or wash on faces or rows); no per-frame CPU redraw.
- **Tests (new):** `HardwareFeelGeometryTests.swift` (pure tick / ring geometry in LyraCore).

### Wave 2 (the console; run in parallel after wave 1 merges)

#### U1 mixer-aidj (plan C2 + C3)
- **Owns:** `LyraApp/Views/MixerCenterView.swift`, `LyraApp/AIDJ/{AIDJCoPilotCard,AIDJLiveStrip,AIDJNotesView,AIDJPanelView,AIDJSettingsView,AIDJSheetView,AIDJSetupPanel}.swift`, `LyraApp/Views/StudioSettingsView.swift`, `LyraApp/State/StudioViewModel+MixerMoves.swift`, `LyraCore/Mixer/*`, `LyraCore/AIDJ/Session/AIDJStripModel.swift` (wave 2 only).
- **Creates in:** `LyraApp/Views/Mixer/`, `LyraApp/AIDJ/Setup/`, `LyraCore/Mixer/`.
- **Implements:** `AIDJSetupPanel`, `MovesTargetRules`, the moves VM API. **Consumes:** 2.2 VM API (E1), keycaps (E5), `HardwareLinearFader`.
- **Acceptance:** the setup panel (What to play: My queue / Pick for me with genre, vibe, length, era, mode; Mixing: style, blend length, tempo handling, glide; When the queue ends; the connection line) — plan §3 Controls; the mixer's AUTO / Style / Bars / Glide / Steady row replaced by one AI DJ key (green light, one-line status) + Skip (clean-mixer image); the live strip shows for every AI DJ run, including queue-only; crossfader right-click curve menu (Blend / Power / Cut) and the curve also in Settings; the readout line moves into the AI DJ key's status and tooltip; the separate A/B key goes: moves aim at the last-touched deck, the label in that deck's colour, clicking the letter flips it; knobs, channel faders, meter, crossfader and one moves row stay; the Settings "Autopilot" tab becomes the AI DJ mixing setup (nothing lost); fits 1320×840; anchors `aiDJKey`, `aiDJSkip`, `aiDJSetup` tagged; `crossfaderCurve` anchor moves to the crossfader.
- **Seams (2.7, 2.8):** keep `AIDJStripDock(session:isCrateExpanded:crate:)`, `AIDJCollapsedStripSlot(session:)`, `AIDJTopBarButton(viewModel:compact:)`, `AIDJLiveStrip(session:style:)` and `StudioSettingsView(viewModel:)` compiling for their callers; `WaveformSettingsSection(viewModel:)` stays in the General tab (above the sample-songs credits) unless U4 asks to move it; observe `movesTarget` itself wherever a view shows the moves target.
- **Tests (new):** `MovesTargetTests.swift`, `AIDJSetupPanelModelTests.swift` (any pure panel logic placed in `LyraCore/Mixer/`). **Existing:** `CrossfadeAndMixNowTests.swift`, `AIDJLiveStripTests.swift` (it owns `AIDJStripModel.swift` in wave 2).

#### U2 header (plan C4b)
- **Owns:** `LyraApp/Views/Header/*`, `LyraApp/Views/{InterfaceModeChoiceView,AudioRoutingPopover,GoogleCastPopover}.swift`, `LyraApp/LyraStudioApp.swift`, `LyraApp/State/StudioViewModel+Header.swift`, `LyraCore/Header/*`.
- **Creates in:** `LyraApp/Views/Header/`, `LyraCore/Header/`.
- **Implements:** 2.4 header contracts. **Consumes:** `aiDJKeyStatus`, `toggleAIDJ` (E1), `AIDJSetupPanel` (U1), keycaps (E5).
- **Acceptance:** 7 items (header image): Lyra; one wide AI DJ key (light + what it does next; opens the setup; the same session as the mixer key); the centre strip `A <title> ▸ <title> B` with mix progress and transient messages for a few seconds; one compact master block (meter, volume, percent); Record as a keycap with a red LED dot lit while recording; Cast as one icon lit while casting; the ⋯ menu with View (Lite / Advanced, ⌘1 / ⌘2), Routing, Compact, Settings, Learn; Compact also switches by itself on short windows; Lite's header (`LiteTopBar`) follows; anchors `modeSwitch`, `routingButton`, `settingsButton`, `learnButton` move to the ⋯ menu (or the closest surviving control), new `aiDJHeaderKey`, `headerMenu`, `headerStatusStrip` tagged; fits 1320×840.
- **Seams (2.7, 2.8):** measure the window height for auto-Compact at the root in `LyraStudioApp.swift`; `ConsoleTopBar(viewModel:isNarrow:)` stays as it is; keep the Show Library / Full Library commands writing the existing flags; keep `InterfaceModeSwitch(viewModel:height:)` and `TutorialTourOffer` (`shared`, `isVisible`, `decline()`) compiling for U1's settings and U5's shortcuts.
- **Tests (new):** `HeaderModelTests.swift`.

#### U3 deck (plan C4 + the folded line)
- **Owns:** `LyraApp/Views/{DeckView,SmoothPlatterView,PrismXYPadView,DeckSeekModifier}.swift`, `LyraApp/Views/Deck/*`, `LyraApp/State/StudioViewModel+DeckChrome.swift`.
- **Creates in:** `LyraApp/Views/Deck/`, `LyraCore/Deck/`.
- **Implements:** `FoldedDeckLine`, `FoldedDecksBar`, the tempo-fix VM API. **Consumes:** `noteDeckTouched` (U1's frozen API), keycaps, `HardwarePitchSlider` (E5), `CrateDragItem.read` (a drop on a folded line loads that deck via `loadCrateTrack`).
- **Acceptance:** clean-deck image: ÷2 / ×2 move to a BPM long-press menu; MIX flag gone (right-click on the progress bar stays); the 4 FX slot keys, ½ ¾ 1 keys and "20 FX" grid become one effect key ("Echo · ½ beat ▾") opening the effect menu with slots, beat fraction and the XY pad; FX / XY Pad tabs, "FX Ready" and the folder button removed; platter, song info (key badge with fit light, BPM), one tempo row (BPM, SYNC, fader, rate), seekable progress, play + 4 hot cues, one effects row (effect, WET, FX ON) stay; folded line per deck: play, name, time, BPM and key, SYNC, with a mini crossfader between (crate image), touch-reporting, layer-transform fold; anchors `deckTempoFix` → the BPM, `deckFX` → the effects row, new `deckEffectKey`, `foldedDecks`; fits 1320×840.
- **Seams (2.8):** keep `DeckView(deck:viewModel:)` and `DeckView.highResArtworkURL` (Lite calls it).
- **Tests (new):** `DeckChromeTests.swift` (pure parts in `LyraCore/Deck/`). **Existing:** `DeckControlsTests.swift`, `TempoFixTests.swift`.

#### U4 stage (waveform plan W4 + W5)
- **Owns:** `LyraApp/Views/Waveform/*` (all, including E4's files in wave 2), `LyraApp/Views/Settings/WaveformSettingsSection.swift`, `LyraApp/State/StudioViewModel+WaveformStage.swift`.
- **Creates in:** `LyraApp/Views/Waveform/Stage/`, `LyraCore/Waveform/Stage/`.
- **Implements:** `WaveformStageHost(…layout:)`, `WaveformStageLayout`, `WaveformSettingsSection`, the stage VM API. **Consumes:** `WaveformTileLane` (E4), `DeckUIState.waveform`, `CueStore` / `setMixPoint` (song range), `BeatGrid`, phrases, Autopilot plan, `CrateDragItem.read` (drop on a lane loads that deck).
- **Acceptance:** waveforms image: two parallel lanes on one time scale with the playhead fixed in the middle; in-lane labels (name, BPM, key in deck colour); beats 7 %, bars 18 % with numbers, phrases, hot cues with numbered flags, loops, the AI DJ mix window on both lanes with a tag, breakdown tags, played part 40 %; overviews below with seek (replacing the progress-bar seek logic of `DeckSeekModifier`), played dimming, cues, mix window and the magenta end strip (last 30 s, playhead triangle blinks in the last 15); zoom 2/4/8/16 bars by scroll / pinch, both lanes together, double-click resets, seconds without a tempo; drag the mix window edges (`setMixPoint`), lane nudge / seek, hover readout, right-click menu; Settings section (style, default zoom, bar numbers, mix window); `overviewsOnly` layout for the crate's Full height; light rule; < 1 ms main-thread per frame at 120 Hz with both decks; anchors `waveformStage` kept, new `waveformLanes`, `waveformOverview`, `waveformMixWindow`.
- **Seams:** the `WaveformSettingsSection` call site is in U1's `StudioSettingsView` (General tab, above the sample-songs credits); fill the section, do not move the call (ask through the architect if it must move). E4's `LyraApp/Views/Waveform/Render/*` files become U4's in wave 2.
- **Tests (new):** `WaveformStageLayoutTests.swift` (bar / phrase line positions, mix window geometry, zoom math in `LyraCore/Waveform/Stage/`). **Existing:** `SongRangeAndTempoModeTests.swift`.

#### U5 crate-shell (crate plan K3 + K5)
- **Owns:** `LyraApp/Views/MainConsoleView.swift`, `LyraApp/Views/ConsoleShortcutButtons.swift`, `LyraApp/Views/ServiceLibraryBrowser.swift`, `LyraApp/Views/Crate/*` except `CrateLibraryLists.swift` and `Table/`, `LyraApp/State/StudioViewModel+CrateShell.swift`, `LyraCore/Crate/CrateBrowseRules.swift`, `LyraCore/Streaming/{ServicePageScripts,LibraryBridge}.swift`, `LyraCore/LibraryCrateLayout.swift`.
- **Creates in:** `LyraApp/Views/Crate/` (not `Table/`), `LyraCore/Crate/Shell/`.
- **Implements:** `CrateBrowseState` behaviour, `CrateBrowseRules`, `CrateCollapsedStrip`, `CrateSourcesSidebar`, `UpNextColumn`, the shell VM API. **Consumes:** `FoldedDecksBar` (U3), `WaveformStageHost(layout:)` (U4), `SongTableView` (U6), `searchTracks` / `trackLibrary` (E2), `aiDJKeyStatus` / `aiDJSetup` (E1), `CrateDragItem.read` (drops on Up next → `queueCrateTrack(_:at:)`).
- **Acceptance:** crate image: collapsed (one 40 pt line: search ⌘K, Up next with name, BPM, key and fit light, the AI DJ countdown, counts, a quiet import-progress line), Browse (default when opened; the crate fills the deck area, the waveforms stay on top, the decks fold into one line, play / sync / crossfader in reach), Full (lanes shrink to overviews; automatic below 900 pt or when Browse cannot show 8 rows); the fold animates with layer transforms at 120 Hz; sources sidebar (Find, My music with crates and folders, Streaming) with an LED dot on the selection; crates UI (new, rename, delete, reorder, drag to add); streaming sites inside their source in the centre column with the crate CSS hiding the site's own player bar and sidebars ("Queue Playlist" and "Load to A/B" stay; allow-lists and bridge origin checks intact); Up next column always visible (AI DJ card with light, countdown and planned transition; queue rows with BPM, key and fit light, pin; drop zone; "When it ends: keep going · <genre>"), collapsing to a rail on narrow windows; ⌘K opens Browse with the cursor in the field, Esc collapses; the "make the window taller" bar is gone at 1600×1000; fits 1320×840 with both lanes and ≥ 8 rows; anchors `crate`, `crateSearch`, `queueList`, `keepPlaying` (→ When it ends), new `crateCollapsedStrip`, `crateSources`, `crateUpNext`, `crateWhenQueueEnds`.
- **Seams (2.7, 2.8):** `isLibraryExpanded` / `showFullLibrarySheet` stay the storage behind `crateBrowseState` (the menu commands and the lessons write them); call `ConsoleTopBar`, `DeckView` and `MixerCenterView` only through their frozen initializers; keep the `CrateTableKeyFocus.route(_:)` yield on Space, Shift+Space, `[` and `]` in `ConsoleShortcutButtons` (the song table owns them while focused); the streaming half of the one search is `searchStreamingTracks(_:limit:)` (you debounce and cancel stale calls); keep `MainConsoleView.format`, `QueuePanelView.arcName`, `QueueIntake.add` / `addLocal` and the `AmbientBackdropHost` / `ConsoleShortcutButtons` / `FullLibraryOverlay` / `LibraryDrawerView` initializers compiling (Lite and the lessons call them, frozen in wave 2); `CrateLibraryLists.swift` (U6) is an `extension LibraryDrawerView` that reads your `viewModel` and `@State localSearchText`, and your drawer calls its `localTab` / `historyTab`: keep both sides compiling through wave 2 (if the drawer stops showing them, leave the members in place).
- **Tests (new):** `CrateBrowseRulesTests.swift`, `CrateSourcesTests.swift`. **Existing:** `CrateCSSTests.swift`, `LibraryBridgeTests.swift`, `LibraryCrateLayoutTests.swift`.

#### U6 crate-table (crate plan K4)
- **Owns:** `LyraApp/Views/Crate/Table/*`, `LyraApp/Views/Crate/CrateLibraryLists.swift`, `LyraCore/Crate/SongTableRowBuilder.swift`, `LyraApp/State/StudioViewModel+CrateCore.swift` (wave 2).
- **Creates in:** `LyraApp/Views/Crate/Table/`, `LyraCore/Crate/Table/`.
- **Implements:** `SongTableView`, `SongTableRow.make`, row actions through the crate-core VM API (and the crate-core hook bodies, which it inherits from E2 in wave 2). **Consumes:** `TrackIndex` results (E2), `MixFit` lights, `WaveformTileRendering` for mini waveforms (E4), `CrateDragItem.provider` (writes drags), keycaps `.small` (E5).
- **Acceptance:** `NSTableView` wrapped for SwiftUI with reused row views; columns #, Track (artwork, title, artist, ON A / ON B tag, deck-coloured edge), Waveform (mini RGB overview, cached `CGImage`s from the overview mip level, made on a background queue), BPM with difference (green ≤ 2 %, amber ≤ 3 %, grey; "÷2"), Key with fit LED, Time, Energy (5 segments), Source tag; sort by any column, best fit default while a deck plays; played rows dimmed; flat, slightly lighter selected row (no tinted rows, no glow); row keycaps A / B / + on hover / selection; double-click loads the deck that is not playing (never the live deck); drag onto a lane, a folded line or Up next; keys 1 / 2, Return, ⇧Return, Space bound to `previewCrateTrack` / `stopCratePreview` behind `canPreviewCrateTracks` (false until the parked P1 lands, so Space stays inert and unadvertised; the preview itself is not U6's acceptance), context menu (load, queue, play next, add to crate, show in Finder / open on the service, analyse again); 10,000 rows scroll at 120 Hz; anchors `localFiles`, `historyList` move onto the table (or its Library / History sources), new `crateSongTable`.
- **Seams (2.7, 2.8):** Space preview is parked (bind it behind `canPreviewCrateTracks` only); your table view conforms to `CrateTableKeyOwner` and routes Space, Shift+Space, `[` and `]` from its own `keyDown(with:)` to the same `handleConsoleKey(_:)` (inert until P1; the console already yields them to you); "analyse again" calls `analyzeCrateTracksAgain(_:)`; fill the crate-core hooks in place, never move their call sites; `CrateLibraryLists.swift` is an `extension LibraryDrawerView` (U5): keep reading only `viewModel` / `localSearchText` from it and keep `localTab` / `historyTab` compiling for the drawer; keys 1 / 2 load deck A / B only while the table has focus (see the open question below).
- **Open question for the owner (settle before U6 starts):** the crate plan says "Hot cues 1–4 stay on the keyboard", but no hot-cue keys exist today and the table's keys 1 / 2 load deck A / B. Proposed: 1 / 2 load only while the table has focus; hot-cue keys stay out of this overhaul.
- **Tests (new):** `SongTableRowTests.swift`.

### Wave 3

#### L1 lite-learn (plan C6 + waveform W6 + crate K6)
- **Owns:** `LyraApp/Views/LiteConsoleView.swift`, `LyraApp/Views/Header/LiteTopBar.swift`, `LyraApp/Views/Tutorial/*`, `LyraApp/Theme/TutorialAnchorModifier.swift`, `LyraApp/State/{StudioViewModel+Tutorial,StudioViewModel+TutorialShowcase,StudioViewModel+TutorialVoice,TutorialVoiceNarrator}.swift`, `LyraCore/Tutorial/*`, `LyraCore/InterfaceModePresentation.swift`, `Scripts/{generate_narration.sh,tutorial_showcase.sh}`, narration resources. In wave 3 it may also edit any view file, **only** to add or move `.tutorialAnchor(...)` modifiers.
- **Creates in:** `LyraApp/Views/Lite/`, `LyraApp/Views/Tutorial/`, `LyraCore/Tutorial/`.
- **Implements:** the Lite crate (collapsed strip; Browse with search, the song list without waveform and energy columns — `SongTableView(showsWaveform: false, showsEnergy: false)` — and Up next; one source menu instead of the sidebar; same LEDs and deck edges) and Lite AI DJ controls; lessons. **Consumes:** everything above.
- **Acceptance:** Lite "Let Lyra DJ" (Meet Autopilot, Keep playing, Autopilot does it for you) and the ×2 step become AI DJ lessons; Advanced "Autopilot and Mix now", "Autopilot follows them", "Autopilot, advanced", the effects rack and tempo-fix steps rewritten; new Advanced card "Reading the waveforms"; Lite waveform caption; crate lessons ("Find music", queue, ⌘K, fit lights, dragging onto a lane) and the Lite "Up next" step; spotlight anchors on the new controls; "Show me" demos use the new paths; `generate_narration.sh` re-records only the changed lines (owner's server; live); showcase pictures regenerated (live).
- **Tests (new):** `TutorialOverhaulLessonsTests.swift`. **Existing:** `TutorialCatalogTests.swift`, `TutorialSessionTests.swift`, `TutorialLayoutTests.swift`, `TutorialNarrationTests.swift`, `TutorialGlideTests.swift`, `InterfaceModeTests.swift`.

### Parked (after wave 3; not in this overhaul's waves)

#### P1 cue-preview (Space headphone preview)
- **Owns (when scheduled):** `LyraApp/State/StudioViewModel+CratePreview.swift`, plus the engine files it needs then (a third player routed to the cue bus in `DualDeckAudioEngine` / `LocalDeckPlayer`; a hidden player for streams), agreed with the architect.
- **Implements:** `canPreviewCrateTracks` (true only with a cue output), `previewCrateTrack(_:)`, `stopCratePreview()`.
- **Acceptance:** Space previews the selected row on the cue output only, never the master or a deck; it stops on Space again, Esc or a load; audio-thread rules apply; local files first, streams only once a hidden player exists. When it lands, U6's Space binding lights up with no U6 edits (the console already yields Space to the table through `CrateTableKeyFocus`).

#### Windows port notes (shared-core Windows build; not this overhaul)
- `CrateTrackDrag.init?(dragText:)` (frozen, `LyraCore/Overhaul/CrateContracts.swift`) accepts only POSIX absolute paths (`path.hasPrefix("/")`). The Windows build needs drive-letter (`C:\...`) and UNC (`\\server\share\...`) handling in that validator; change it through the architect, with tests.
- `CrateDragItem` uses AppKit's `NSItemProvider`; the Windows shell needs its own drag adapter over the same `CrateTrackDrag` text.
- The scaffold files contain no CR characters (Sources, Tests, docs/plans and Package.swift checked).

## 4. File ownership by wave

Every source file, its owner in each wave (`—` = frozen in that wave: nobody edits it). Files not listed under a package are frozen in every wave.

| File | Wave 1 | Wave 2 | Wave 3 |
|---|---|---|---|
| `Package.swift`, `LyraApp/State/StudioViewModel.swift`, `LyraApp/State/StudioViewModel+CratePreview.swift` (P1 later), `LyraCore/Overhaul/*`, `LyraApp/Overhaul/*`, `LyraCore/Waveform/WaveformData.swift`, `Tests/LyraDSPTests/OverhaulScaffoldTests.swift` | — | — | — |
| `LyraCore/AIDJ/AIDJContracts.swift`, `AIDJ/Session/{AIDJSessionController,AIDJSessionController+Source,AIDJSessionModels,AIDJGenreGate}.swift`, `AIDJ/Planning/*`, `AIDJ/Genres/*`, `AIDJ/Log/*`, `AIDJ/Providers/*`, `AIDJ/Merge/*` | E1 | — | — |
| `LyraCore/AIDJ/Session/AIDJStripModel.swift` | E1 | U1 | — |
| `LyraCore/AIDJ/Popularity/{AIDJCache,LastFMClient,PlayCountParser,PopularityHTTP,PopularityService,YouTubeDataAPIClient}.swift` | E1 | — | — |
| `LyraCore/AIDJ/Popularity/{ResolverRules,ResolverText,SearchRow}.swift`, `LyraCore/AIDJ/Ranking/*` | E2 | — | — |
| `LyraCore/Autopilot/{AutopilotContracts,AutopilotController,QueueModel,QueueRefill,SetPlanner,TransitionSelector,TransitionScorer}.swift` | E1 | — | — |
| `LyraCore/Autopilot/{HarmonicBadge,HarmonicRules,MixPointFinder,PhaseLockController,RecipeFactory,RecipeValidator,TransitionRecipe,TransitionRecipe+Evaluate}.swift` | — | — | — |
| `LyraCore/StudioSettings.swift` | E1 | — | — |
| `LyraCore/Crate/{TrackIndex,MixFit,CrateStore}.swift` | E2 | — | — |
| `LyraCore/Crate/CrateBrowseRules.swift` | — | U5 | — |
| `LyraCore/Crate/SongTableRowBuilder.swift` | — | U6 | — |
| `LyraCore/Waveform/{WaveformCache,LearnedWaveformMigration}.swift` | E3 | — | — |
| `LyraCore/Waveform/Render/*` | E4 | — | — |
| `LyraCore/{CueStore,Models}.swift` (`TrackMemory.hasLearnedWaveform` frozen) | E3 | — | — |
| `LyraCore/Mixer/*` | — | U1 | — |
| `LyraCore/Header/*` | — | U2 | — |
| `LyraCore/Streaming/{ServicePageScripts,LibraryBridge}.swift`, `LyraCore/LibraryCrateLayout.swift` | — | U5 | — |
| `LyraCore/Streaming/{SessionSync,StreamImportParser,StreamingService}.swift`, `LyraCore/{DeckControlMath,ProcessTree,StuntTiming,UnixSocketIPC}.swift`, `LyraCore/Analysis/*` | — | — | — |
| `LyraCore/Tutorial/*` (anchors already added), `LyraCore/InterfaceModePresentation.swift` | — | — | L1 |
| `LyraDSP/Waveform/*`, `LyraDSP/{LocalDeckPlayer,LiveAnalyzer,IsolatorEQ,MixerParameters,ProcessTapCapture,DualDeckAudioEngine}.swift` | E3 | — | — |
| `LyraDSP/Crate/*`, `LyraDSP/Analysis/AnalysisService.swift` | E2 | — | — |
| other `LyraDSP/*` (analysis, FX, filter, cast, recorder, ring buffer, time stretch, scheduler, devices) | — | — | — |
| `LyraAgent/*` | — | — | — |
| `LyraApp/State/StudioViewModel+{AIDJ,AIDJMerge,Autopilot,QueueRefill}.swift` | E1 | — | — |
| `LyraApp/State/StudioViewModel+CrateCore.swift` | E2 | U6 | — |
| `LyraApp/State/{StudioViewModel+WaveformData,TelemetryStore}.swift` | E3 | — | — |
| `LyraApp/State/StudioViewModel+MixerMoves.swift` | — | U1 | — |
| `LyraApp/State/StudioViewModel+Header.swift` | — | U2 | — |
| `LyraApp/State/StudioViewModel+DeckChrome.swift` | — | U3 | — |
| `LyraApp/State/StudioViewModel+WaveformStage.swift` | — | U4 | — |
| `LyraApp/State/StudioViewModel+CrateShell.swift` | — | U5 | — |
| `LyraApp/State/StudioViewModel+{Tutorial,TutorialShowcase,TutorialVoice}.swift`, `TutorialVoiceNarrator.swift` | — | — | L1 |
| `LyraApp/State/StudioViewModel+{AgentRecovery,BPMNudge,KeyLock,LiveLoudness,MixNow,Modes,RecordingFailure,SongRange,SyncMode,TempoFix,TransitionVisual}.swift` | — | — | — |
| `LyraApp/Crate/*`, `LyraApp/AIDJ/{YouTubeMusicResolver,YouTubeMusicSearchScript}.swift` | E2 | — | — |
| `LyraApp/AIDJ/{AIDJCoPilotCard,AIDJLiveStrip,AIDJNotesView,AIDJPanelView,AIDJSettingsView,AIDJSheetView,AIDJSetupPanel}.swift` | — | U1 | — |
| `LyraApp/AIDJ/KeychainStore.swift`, `LyraApp/MIDI/*` | — | — | — |
| `LyraApp/Theme/{HardwareTheme,HardwareKeycap}.swift`, `LyraApp/Views/Hardware/*`, `LyraApp/Views/{HardwareKnob,LevelMeter}.swift` | E5 | — | — |
| `LyraApp/Theme/FlatControls.swift` | — | — | — |
| `LyraApp/Theme/TutorialAnchorModifier.swift`, `LyraApp/Views/Tutorial/*` | — | — | L1 |
| `LyraApp/Views/Waveform/{WaveformLaneRenderer,WaveformTileLane,WaveformOverviewView}.swift`, `LyraApp/Views/Waveform/Render/*` (new, E4) | E4 | U4 | — |
| `LyraApp/Views/Waveform/{WaveformStageView,WaveformLaneView}.swift`, `LyraApp/Views/Settings/WaveformSettingsSection.swift` | — | U4 | — |
| `LyraApp/Views/{MixerCenterView,StudioSettingsView}.swift` | — | U1 | — |
| `LyraApp/Views/Header/{ConsoleTopBar,TopBarControls}.swift`, `LyraApp/Views/{InterfaceModeChoiceView,AudioRoutingPopover,GoogleCastPopover}.swift`, `LyraApp/LyraStudioApp.swift` | — | U2 | — |
| `LyraApp/Views/Header/LiteTopBar.swift` | — | U2 | L1 |
| `LyraApp/Views/{DeckView,SmoothPlatterView,PrismXYPadView,DeckSeekModifier}.swift`, `LyraApp/Views/Deck/*` | — | U3 | — |
| `LyraApp/Views/{MainConsoleView,ConsoleShortcutButtons,ServiceLibraryBrowser}.swift`, `LyraApp/Views/Crate/{LibraryDrawerView,CrateStreamingPanes,SharedYTMusicWebStore,CratePaneHeader,ServicesMenu,QueuePanelView,QueueIntake,FullLibraryOverlay,CrateShellParts}.swift` | — | U5 | — |
| `LyraApp/Views/Crate/CrateLibraryLists.swift`, `LyraApp/Views/Crate/Table/*` | — | U6 | — |
| `LyraApp/Views/LiteConsoleView.swift` | — | — | L1 |
| any other view file, anchor modifiers only | — | — | L1 |

## 5. Test files per package

Each package creates its own new test files (listed in section 3) and may update only the existing test files listed for it. `OverhaulScaffoldTests.swift` (the scaffold's) stays frozen. The suite at the scaffold commit: all of 6ac0b03's tests plus 20 scaffold tests.

| Package | New test files | Existing test files it may update |
|---|---|---|
| E1 | `AIDJContinuationTests`, `AIDJSetupMigrationTests`, `AIDJGenreInferenceTests`, `AIDJSourceModeTests` | `QueueRefillTests`, `StudioSettingsAutopilotTests`, `AIDJSessionTests`, `AIDJPlannerTests`, `TransitionAdviceTests`, `AutopilotControllerTests`, `AutopilotPlannerTests`, `AIDJFakes`, `AIDJDecisionLogTests`, `AIDJGenreHarnessTests`, `GenreProfileTests`, `PopularityTests`, `AIProviderTests`, `AIDJLiveStripTests` |
| E2 | `TrackIndexTests`, `MixFitTests`, `CrateStoreTests`, `LibraryImportAnalyzerTests`, `StreamingCrateSearchTests` | `CandidateRankerTests`, `ResolverParsingTests`, `AnalysisServiceTests` |
| E3 | `WaveformAnalyzerTests`, `WaveformCacheTests`, `WaveformStreamLearningTests`, `WaveformAnalysisBenchmarkTests`, `LiveWaveformCaptureTests`, `WaveformStreamLearningRulesTests` | `LiveAnalysisTests`, `LocalLoadingAuditTests`, `DSPHygieneAuditTests`, `LyraDSPTests` |
| E4 | `WaveformColorTests`, `WaveformTileBenchmarkTests` | — |
| E5 | `HardwareFeelGeometryTests` | — |
| U1 | `MovesTargetTests`, `AIDJSetupPanelModelTests` | `CrossfadeAndMixNowTests`, `AIDJLiveStripTests` |
| U2 | `HeaderModelTests` | — |
| U3 | `DeckChromeTests` | `DeckControlsTests`, `TempoFixTests` |
| U4 | `WaveformStageLayoutTests` | `SongRangeAndTempoModeTests` |
| U5 | `CrateBrowseRulesTests`, `CrateSourcesTests` | `CrateCSSTests`, `LibraryBridgeTests`, `LibraryCrateLayoutTests` |
| U6 | `SongTableRowTests` | — |
| L1 | `TutorialOverhaulLessonsTests` | `TutorialCatalogTests`, `TutorialSessionTests`, `TutorialLayoutTests`, `TutorialNarrationTests`, `TutorialGlideTests`, `InterfaceModeTests` |

All other existing test files (`SecurityAuditTests`, `IPCHardeningTests`, `StreamAdaptersTests`, …) are frozen: a package that breaks one fixes its own code, not the test.

## 6. What the scaffold moved (pure moves, no behaviour change)

| From | To |
|---|---|
| `Views/WaveformStageView.swift` | `Views/Waveform/WaveformStageView.swift` (stage + `WaveformStageHost`, from MainConsoleView), `WaveformLaneView.swift` (lane, time readout, cue pins, mix-point ticks), `WaveformLaneRenderer.swift` (scrolling layer renderer), `WaveformOverviewView.swift` (overview scrubber) |
| `MixerCenterView.swift` (fader section) | `Views/Hardware/HardwareLinearFader.swift` |
| `DeckView.swift` (pitch slider; key LED) | `Views/Hardware/HardwarePitchSlider.swift`; `Views/Hardware/HarmonicKeyLED.swift` |
| `MainConsoleView.swift` (top bar; header controls; full crate sheet; shortcuts) | `Views/Header/ConsoleTopBar.swift`; `Views/Header/TopBarControls.swift`; `Views/Crate/FullLibraryOverlay.swift`; `Views/ConsoleShortcutButtons.swift` |
| `LiteConsoleView.swift` (top bar) | `Views/Header/LiteTopBar.swift` |
| `LibraryDrawerView.swift` | `Views/Crate/LibraryDrawerView.swift` (shell), `CrateStreamingPanes.swift` (streaming panes, deck drop zones), `CrateLibraryLists.swift` (Local Files and History lists), `SharedYTMusicWebStore.swift` (web views, sign-in, bridge coordinator) |
| `QueuePanelView.swift` | `Views/Crate/QueuePanelView.swift` (Up next panel), `Views/Crate/QueueIntake.swift` |
| `ServicesMenu.swift`, `CratePaneHeader.swift` | `Views/Crate/` (the current sources tab bar and pane headers) |
| `StudioViewModel.swift` (stream waveform learning and its private buffers) | `State/StudioViewModel+WaveformData.swift` (`WaveformLibraryModel` holds the buffers) |

Access changes made by the splits: types and members that were `private` and are now used across the new files became internal (or `fileprivate` where one file still owns them). No logic changed.

## 7. Merge order

Wave 1 packages merge in any order (disjoint files); then the architect runs build, full tests, release warnings and fixes integration seams before wave 2 branches from the merged main. Same for wave 2 before L1. Each package gets an Opus critic (up to two fix rounds) before it merges.
