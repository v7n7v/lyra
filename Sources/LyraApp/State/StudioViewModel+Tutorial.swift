import Combine
import Foundation
import QuartzCore
import SwiftUI
import LyraCore
import LyraDSP

// Learn Lyra: the console side of the tutorial.
//
//  1. StudioViewModel performs every `TutorialAction` for real, through the same methods a click uses
//     (no fake UI state): the faders move because the parameters move, the songs are the bundled samples.
//  2. It reports what the learner does (`reportTutorial`, called from one-line hooks in the existing action
//     methods) so a step's "Try it" goal can complete.
//  3. It keeps the learner's settings safe: what a lesson changes (AI DJ style, blend length, tempo mode,
//     "when the queue ends", crossfader curve, console, waveform zoom, the search text, and the queue it clears) is
//     restored when the lesson ends.
//
// Audio thread: nothing here runs on it. Glides step on the main actor through `update*ParamsLive`.

// MARK: - State kept with the view model

/// Which learner-driven parameter groups moved since the last report (reported on the final value, never per
/// drag frame).
struct TutorialDirty: OptionSet {
    let rawValue: UInt8
    static let eq = TutorialDirty(rawValue: 1)
    static let filter = TutorialDirty(rawValue: 2)
    static let fader = TutorialDirty(rawValue: 4)
    static let fx = TutorialDirty(rawValue: 8)
}

/// The settings a lesson may change; restored when it ends.
struct TutorialSettingsSnapshot {
    var style: TransitionStyle
    var preferredLengthBeats: Double
    var tempoMode: AutopilotTempoMode
    var continueWhenQueueEnds: Bool
    var curve: CrossfaderCurve
    /// The lanes' zoom (nil = the default from Settings) and the crate's search text.
    var zoom: WaveformZoom?
    var searchText: String
    /// The drawers that were open, whether the bigger list was open, and what the list showed.
    var openDrawers: Set<DeckID>
    var toneWasOpen: Bool
    var listWasBig: Bool
    var source: CrateSource
}

/// Everything the performer remembers between calls. One instance per view model (a single stored property).
@MainActor
final class TutorialRuntime {
    /// Bumped by `cancelTutorialActions()`: a glide, wait or load-wait that started earlier stops.
    var generation = 0
    /// Depth of `perform` calls in flight. While above 0 the learner hooks stay quiet, so the tutorial's own
    /// changes never count as the learner's.
    var performing = 0
    /// A lesson or tour is running (the hooks only do work then).
    var listening = false
    var cancellables = Set<AnyCancellable>()

    var snapshot: TutorialSettingsSnapshot?
    /// Whether the AI DJ was on when the lesson started, and whether the tutorial switched it since: the
    /// restore puts the learner's own state back (on or off), and only if a lesson touched it.
    var autopilotWasOn = false
    /// The run that was on was the queue-only one (My queue): the restore starts that again, not the stored setup's
    /// source (which may be Pick for me).
    var autopilotWasQueueRun = false
    var autopilotTouchedByTutorial = false
    /// A demo picked another source for the song list, and the songs demos added to Up next.
    var sourceTouchedByTutorial = false
    /// The drawers a card opened, and the lesson it belongs to.
    var openedDrawers: Set<DeckID> = []
    var openedToneDrawer = false
    var shownLesson: String?
    /// What Deck A's pads were before the card about sounds switched them.
    var padModeBefore: PadMode?
    var queuedByTutorial: Set<UUID> = []
    /// The learner's queue as it was before a lesson cleared it (put back when the lesson ends).
    var queueBackup: (items: [QueueItem], played: [UUID])?
    /// A lesson typed into the crate's search field, or zoomed the lanes: put back when the lesson ends.
    var searchTouchedByTutorial = false
    var zoomTouchedByTutorial = false
    /// The text the tutorial itself typed last: the debounced search signal ignores it.
    var lastTutorialSearch: String?

    var dirtyDeck: [TutorialDirty] = [[], []]
    var dirtyCrossfader = false
    /// Throttle for the parameter signals: 4 groups x 2 decks, plus the crossfader.
    var lastEmit = [CFTimeInterval](repeating: 0, count: 9)
}

private extension TutorialState {
    var tutorialIsRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - Samples

extension StudioViewModel {
    /// Where a bundled sample song lives: `Contents/Resources/Samples/<file>` in the app, else (running
    /// unbundled with `swift run`) the repository's `Assets/Samples/<file>`, found by walking up from the
    /// executable and from the current directory. nil when the file isn't there.
    public func tutorialSampleURL(_ sample: TutorialSample) -> URL? {
        let name = sample.fileName
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent(name),
           fm.isReadableFile(atPath: bundled.path) {
            return bundled
        }
        var roots: [URL] = []
        if let executable = Bundle.main.executableURL { roots.append(executable.deletingLastPathComponent()) }
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true))
        for root in roots {
            var directory = root.standardizedFileURL
            for _ in 0..<12 {
                let candidate = directory.appendingPathComponent("Assets/Samples/\(name)")
                if fm.isReadableFile(atPath: candidate.path) { return candidate }
                let parent = directory.deletingLastPathComponent()
                if parent.path == directory.path { break }
                directory = parent
            }
        }
        return nil
    }

    /// The sample song loaded on `deck`, nil when it holds anything else. Hot cues and mix points are only
    /// ever edited on these, never on the learner's own tracks.
    func tutorialSample(onDeck deck: DeckID) -> TutorialSample? {
        guard case .localFile(let path)? = deckState(deck).track?.source else { return nil }
        return TutorialSampleLibrary.samples.first { tutorialSampleURL($0)?.path == path }
    }

    private func tutorialDeckLoaded(_ deck: DeckID) -> Bool {
        guard let track = deckState(deck).track else { return false }
        return track.source != .empty
    }
}

// MARK: - Reporting what the learner does

extension StudioViewModel {
    /// Tells the tutorial the learner did something. Does nothing unless a lesson is running, and stays quiet
    /// while the tutorial itself is performing an action.
    func reportTutorial(_ kind: TutorialSignalKind, deck: DeckID? = nil) {
        let runtime = tutorialRuntime
        guard runtime.listening, runtime.performing == 0 else { return }
        tutorial.receive(TutorialSignal(kind, deck: deck))
    }

    /// A deck's mixer values changed (called from `updateDeckParamsLive`). Reports EQ, filter, channel fader
    /// and FX moves once the value is final (or a switch flipped), never on every drag frame.
    func tutorialNoteDeckParams(_ deck: DeckID, from old: DeckChannelParams, to new: DeckChannelParams, isFinal: Bool) {
        let runtime = tutorialRuntime
        // Ignore Autopilot / Mix now recipe moves (a transition in flight) and a stunt's own animation, but
        // not the learner's hand moves while Autopilot is merely switched on.
        guard runtime.listening, runtime.performing == 0, !isAutoTransitioning, autopilotSavedCurve == nil,
              activeStuntLabel == nil else { return }
        let index = deck == .a ? 0 : 1
        var dirty = runtime.dirtyDeck[index]
        let epsilon: Float = 0.0005

        let killsChanged = old.killLow != new.killLow || old.killMid != new.killMid || old.killHigh != new.killHigh
        if killsChanged || abs(old.eqLow - new.eqLow) > epsilon || abs(old.eqMid - new.eqMid) > epsilon
            || abs(old.eqHigh - new.eqHigh) > epsilon { dirty.insert(.eq) }
        if abs(old.filter - new.filter) > epsilon { dirty.insert(.filter) }
        if abs(old.channelFader - new.channelFader) > epsilon { dirty.insert(.fader) }
        let fxSwitched = old.fxEnabled != new.fxEnabled || old.fxMode != new.fxMode
            || old.fxBeatFraction != new.fxBeatFraction
        if fxSwitched || abs(old.fxWet - new.fxWet) > epsilon { dirty.insert(.fx) }

        guard isFinal || killsChanged || fxSwitched, !dirty.isEmpty else {
            runtime.dirtyDeck[index] = dirty
            return
        }
        runtime.dirtyDeck[index] = []
        let groups: [(TutorialDirty, TutorialSignalKind, Int)] = [
            (.eq, .eqChanged, 0), (.filter, .filterChanged, 1), (.fader, .channelFaderMoved, 2), (.fx, .fxChanged, 3)
        ]
        let now = CACurrentMediaTime()
        for (group, kind, slot) in groups where dirty.contains(group) {
            let key = index * 4 + slot
            guard now - runtime.lastEmit[key] > 0.15 else { continue }
            runtime.lastEmit[key] = now
            tutorial.receive(TutorialSignal(kind, deck: deck))
        }
    }

    /// The master mixer changed (called from `updateMasterParamsLive`): reports a crossfader move once final.
    func tutorialNoteMasterParams(from old: MasterMixerParams, to new: MasterMixerParams, isFinal: Bool) {
        let runtime = tutorialRuntime
        guard runtime.listening, runtime.performing == 0, !isAutoTransitioning, autopilotSavedCurve == nil else { return }
        if abs(old.crossfader - new.crossfader) > 0.0005 { runtime.dirtyCrossfader = true }
        guard isFinal, runtime.dirtyCrossfader else { return }
        runtime.dirtyCrossfader = false
        let now = CACurrentMediaTime()
        guard now - runtime.lastEmit[8] > 0.15 else { return }
        runtime.lastEmit[8] = now
        tutorial.receive(TutorialSignal(.crossfaderMoved))
    }

    /// Autopilot options changed (called from `updateAutopilotSettings`): style, blend length, tempo mode and
    /// keep playing each have their own signal.
    func tutorialNoteAutopilotSettings(from old: AutopilotSettings, to new: AutopilotSettings) {
        guard tutorialRuntime.listening, tutorialRuntime.performing == 0 else { return }
        if old.style != new.style { tutorial.receive(TutorialSignal(.styleChanged)) }
        if old.preferredLengthBeats != new.preferredLengthBeats { tutorial.receive(TutorialSignal(.barsChanged)) }
        if old.tempoMode != new.tempoMode { tutorial.receive(TutorialSignal(.tempoModeChanged)) }
        if old.continueWhenQueueEnds != new.continueWhenQueueEnds { tutorial.receive(TutorialSignal(.keepPlayingChanged)) }
    }

}

// MARK: - Observers and settings safety

extension StudioViewModel {
    /// Called once from `init`: follows the tutorial state (for settings safety) and the crate (for signals).
    func installTutorialObservers() {
        let runtime = tutorialRuntime
        tutorial.$state
            .removeDuplicates()
            .sink { [weak self] state in
                MainActor.assumeIsolated { self?.tutorialStateChanged(to: state) }
            }
            .store(in: &runtime.cancellables)
        // The bigger list opened.
        $isListBig
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] open in
                MainActor.assumeIsolated { if open { self?.reportTutorial(.crateOpened) } }
            }
            .store(in: &runtime.cancellables)
        // Another source picked for the song list.
        crateShell.$source
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.reportTutorial(.crateTabChanged) }
            }
            .store(in: &runtime.cancellables)
        // Something typed in the search field (after a short quiet; what the tutorial typed itself does not count).
        crateShell.$searchText
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(350), scheduler: DispatchQueue.main)
            .sink { [weak self] text in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, text != self.tutorialRuntime.lastTutorialSearch else { return }
                    self.reportTutorial(.searched)
                }
            }
            .store(in: &runtime.cancellables)
        // The lanes zoomed (a change the tutorial makes itself is ignored by `performing`).
        waveformStage.$zoom
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.reportTutorial(.waveformZoomed) }
            }
            .store(in: &runtime.cancellables)
        // What a step points at must be on screen: the bigger list hides the decks and the mixer, a closed drawer hides its
        // pads and keys, and Up next can be folded away.
        tutorial.$spotlight
            .removeDuplicates()
            .sink { [weak self] anchor in
                MainActor.assumeIsolated { if let anchor { self?.showForTutorial(anchor) } }
            }
            .store(in: &runtime.cancellables)
    }

    private func showForTutorial(_ anchor: TutorialAnchor) {
        if anchor.needsDecksVisible { setListBig(false) }
        let runtime = tutorialRuntime
        // One drawer at a time: what an earlier card opened closes when this one needs another.
        if anchor.drawerDeck != nil || anchor.isInToneDrawer {
            closeDrawersOpenedByLesson(except: anchor.drawerDeck, keepsTone: anchor.isInToneDrawer)
        }
        if let deck = anchor.drawerDeck, !console.openDrawers.contains(deck) {
            setDeckDrawer(deck, open: true, remember: false)
            runtime.openedDrawers.insert(deck)
        }
        if anchor.isInToneDrawer, !console.isToneOpen {
            setToneDrawer(open: true, remember: false)
            runtime.openedToneDrawer = true
        }
        if anchor.isInUpNext, crateShell.upNextFolded { crateShell.upNextFolded = false }
    }

    private func closeDrawersOpenedByLesson(except deck: DeckID? = nil, keepsTone: Bool = false) {
        let runtime = tutorialRuntime
        for opened in runtime.openedDrawers where opened != deck { setDeckDrawer(opened, open: false, remember: false) }
        runtime.openedDrawers.formIntersection(deck.map { [$0] } ?? [])
        if runtime.openedToneDrawer, !keepsTone {
            setToneDrawer(open: false, remember: false)
            runtime.openedToneDrawer = false
        }
    }

    /// A card came up: a new lesson starts with the drawers closed, and the card about sounds has them on the pads.
    private func cardOpened(_ step: TutorialStep, lessonID: String) {
        let runtime = tutorialRuntime
        if runtime.shownLesson != lessonID {
            runtime.shownLesson = lessonID
            closeDrawersOpenedByLesson()
            if let anchor = step.anchor { showForTutorial(anchor) }
        }
        if step.id == "sounds" {
            guard runtime.padModeBefore == nil, padMode(.a) != .sounds else { return }
            runtime.padModeBefore = padMode(.a)
            setPadMode(.a, .sounds)
        } else {
            putPadsBack()
        }
    }

    /// Opens the AI DJ's options for a demo, and closes what the demo opened.
    private func showAIDJOptions(_ shows: Bool) {
        if tutorialShowsAIDJOptions != shows { tutorialShowsAIDJOptions = shows }
    }

    private func putPadsBack() {
        guard let mode = tutorialRuntime.padModeBefore else { return }
        tutorialRuntime.padModeBefore = nil
        setPadMode(.a, mode)
    }

    /// Opens the bigger list for a lesson and waits for it to lay out.
    func openBigListForTutorial(gen: Int) async {
        guard !isListBig else { return }
        setListBig(true)
        _ = await tutorialSleep(0.3, gen: gen)
    }

    private func tutorialStateChanged(to state: TutorialState) {
        let runtime = tutorialRuntime
        let running = state.tutorialIsRunning
        runtime.listening = running
        if running {
            if runtime.snapshot == nil {
                runtime.snapshot = tutorialSnapshot()
                runtime.autopilotWasOn = isAIDJOn
                runtime.autopilotWasQueueRun = isAIDJOn && aiDJSession.isActive && aiDJSession.isQueueDriven
                runtime.autopilotTouchedByTutorial = false
            }
            if case .running(let lessonID, let index, let demoPlaying, _, _) = state,
               let steps = tutorial.lessons.first(where: { $0.id == lessonID })?.steps, steps.indices.contains(index) {
                cardOpened(steps[index], lessonID: lessonID)
                showAIDJOptions(demoPlaying && steps[index].anchor == .aiDJSetup)
            }
        } else if let snapshot = runtime.snapshot {
            runtime.snapshot = nil
            restoreAfterTutorial(snapshot)
        }
    }

    private func tutorialSnapshot() -> TutorialSettingsSnapshot {
        let autopilotSettings = autopilot.settings
        return TutorialSettingsSnapshot(
            style: autopilotSettings.style,
            preferredLengthBeats: autopilotSettings.preferredLengthBeats,
            tempoMode: autopilotSettings.tempoMode,
            continueWhenQueueEnds: autopilotSettings.continueWhenQueueEnds,
            curve: userCrossfaderCurve,
            zoom: waveformStage.zoom,
            searchText: crateShell.searchText,
            openDrawers: console.openDrawers,
            toneWasOpen: console.isToneOpen,
            listWasBig: isListBig,
            source: crateShell.source
        )
    }

    /// Puts back what the lesson changed: the AI DJ options, the crossfader curve, the lanes' zoom, the search text, the queue it cleared, and the AI DJ itself when the
    /// tutorial turned it on or off.
    private func restoreAfterTutorial(_ snapshot: TutorialSettingsSnapshot) {
        let runtime = tutorialRuntime
        runtime.generation += 1
        runtime.performing += 1
        defer { runtime.performing -= 1 }

        if runtime.autopilotTouchedByTutorial {
            runtime.autopilotTouchedByTutorial = false
            if isAIDJOn != runtime.autopilotWasOn {
                if runtime.autopilotWasOn, runtime.autopilotWasQueueRun {
                    startQueueAIDJ()
                } else {
                    setAIDJ(on: runtime.autopilotWasOn)
                }
            }
        }
        updateAutopilotSettings {
            $0.style = snapshot.style
            $0.preferredLengthBeats = snapshot.preferredLengthBeats
            $0.tempoMode = snapshot.tempoMode
            $0.continueWhenQueueEnds = snapshot.continueWhenQueueEnds
        }
        if userCrossfaderCurve != snapshot.curve { setUserCrossfaderCurve(snapshot.curve) }
        if runtime.zoomTouchedByTutorial {
            runtime.zoomTouchedByTutorial = false
            setWaveformZoom(snapshot.zoom)
        }
        if runtime.searchTouchedByTutorial {
            runtime.searchTouchedByTutorial = false
            runtime.lastTutorialSearch = snapshot.searchText
            crateShell.searchText = snapshot.searchText
        }
        tutorialXYPadDecks = []
        showAIDJOptions(false)
        for deck in DeckID.allCases where console.openDrawers.contains(deck) != snapshot.openDrawers.contains(deck) {
            setDeckDrawer(deck, open: snapshot.openDrawers.contains(deck), remember: false)
        }
        if console.isToneOpen != snapshot.toneWasOpen { setToneDrawer(open: snapshot.toneWasOpen, remember: false) }
        runtime.openedDrawers = []
        runtime.openedToneDrawer = false
        runtime.shownLesson = nil
        putPadsBack()
        if isListBig != snapshot.listWasBig { setListBig(snapshot.listWasBig) }
        if crateShell.source != snapshot.source, runtime.sourceTouchedByTutorial { selectCrateSource(snapshot.source) }
        runtime.sourceTouchedByTutorial = false
        // The songs a demo lined up go again; what the learner added stays.
        if !runtime.queuedByTutorial.isEmpty {
            queue.remove(ids: runtime.queuedByTutorial)
            runtime.queuedByTutorial = []
        }
        if let backup = runtime.queueBackup {
            runtime.queueBackup = nil
            queue.clear()
            queue.append(backup.items)
            for id in backup.played { queue.markPlayed(id) }
        }
        purgeSampleSongsFromHistory()
    }

    /// Takes the Learn Lyra sample songs out of Mix History. They show there while a lesson runs (the History
    /// lesson needs something to point at), then go when it ends and at launch, so practice plays never crowd
    /// out the learner's own history or feed Autopilot's refill.
    func purgeSampleSongsFromHistory() {
        let removed = cueStore.removeHistory { TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist) }
        if removed > 0 { history = cueStore.recentHistory(limit: 100) }
    }
}

// MARK: - The performer

extension StudioViewModel: TutorialActionPerformer {
    public func canPerform(_ action: TutorialAction) -> Bool {
        switch action {
        case .loadSample(let id, _, _):
            return TutorialSampleLibrary.sample(id: id).flatMap { tutorialSampleURL($0) } != nil
        case .queueSamples(let ids):
            return ids.contains { id in TutorialSampleLibrary.sample(id: id).flatMap { tutorialSampleURL($0) } != nil }
        case .clearQueue:
            return true

        case .play(let deck), .pause(let deck), .seek(let deck, _):
            return tutorialDeckLoaded(deck)

        case .glideCrossfader, .setCrossfaderCurve, .resetMixer:
            return true
        case .glideChannelFader(let deck, _, _):
            return tutorialDeckLoaded(deck)
        case .glideEQ(let deck, _, _, _), .glideFilter(let deck, _, _):
            return tutorialDeckLoaded(deck)

        case .setTempoMultiplier(let deck, _), .nudgeBPM(let deck, _), .roundBPM(let deck), .resetBPM(let deck):
            // These write per-track tempo memory (CueStore), so they only ever touch the sample tracks.
            return tutorialDeckLoaded(deck) && tutorialSample(onDeck: deck) != nil
        case .sync(let deck):
            return tutorialDeckLoaded(deck) && tutorialDeckLoaded(deck == .a ? .b : .a)
        case .tapTempo(let deck, _):
            return tutorialDeckLoaded(deck) && tutorialSample(onDeck: deck) != nil

        case .setHotCue(let deck, let slot), .clearHotCue(let deck, let slot):
            return Self.tutorialHotCueSlots.contains(slot) && tutorialSample(onDeck: deck) != nil
        case .triggerHotCue(let deck, let slot):
            return Self.tutorialHotCueSlots.contains(slot) && deckState(deck).hotCues[slot] != nil
        case .setMixPointHere(let deck, _), .clearMixPoints(let deck):
            return tutorialSample(onDeck: deck) != nil

        case .selectFX(let deck, let slot):
            return tutorialDeckLoaded(deck) && Self.tutorialFXSlots.contains(slot)
        case .showXYPad:
            return true
        case .glideFXWet(let deck, _, _):
            return tutorialDeckLoaded(deck)
        case .stunt(let deck, _):
            return tutorialDeckLoaded(deck)

        case .setAutopilot, .setAIDJ:
            return true
        case .mixNow:
            return mixNowAvailable
        case .setLiteStyle, .setTransitionBars, .setTempoMode, .setKeepPlaying:
            return true
        case .smartOrder:
            return queue.upcoming.count >= 2

        case .setInterfaceMode:
            return false    // the Mac has one console
        case .setCrateOpen, .selectCrateTab, .searchCrate:
            return true
        case .setWaveformZoom(let bars):
            return WaveformZoom(rawValue: bars) != nil
        case .wait, .spotlight, .caption:
            return true
        }
    }

    public func cancelTutorialActions() {
        tutorialRuntime.generation += 1
    }

    public func perform(_ action: TutorialAction) async {
        guard canPerform(action) else { return }
        let runtime = tutorialRuntime
        let gen = runtime.generation
        runtime.performing += 1
        defer { runtime.performing -= 1 }

        switch action {
        // Songs
        case .loadSample(let id, let deck, let autoPlay):
            await tutorialLoadSample(id, on: deck, autoPlay: autoPlay, gen: gen)
        case .queueSamples(let ids):
            await tutorialQueueSamples(ids, gen: gen)
        case .clearQueue:
            if runtime.queueBackup == nil, !queue.items.isEmpty {
                runtime.queueBackup = (queue.items, queue.playedIDs)
            }
            queue.clear()

        // Transport
        case .play(let deck):
            if !deckState(deck).isPlaying { togglePlayPause(deck) }
        case .pause(let deck):
            if deckState(deck).isPlaying { togglePlayPause(deck) }
        case .seek(let deck, let seconds):
            let duration = max(deckState(deck).duration, telemetry.playhead(for: deck).duration)
            let ceiling = duration > 1 ? duration - 1 : .greatestFiniteMagnitude
            seek(deck, to: min(max(0, seconds), ceiling))

        // Mixer
        case .glideCrossfader(let target, let seconds):
            await tutorialGlide(from: Double(liveMasterParams.crossfader), to: target, seconds: seconds,
                                range: -1...1, gen: gen,
                                apply: { value, publish in
                                    self.updateMasterParamsLive(isFinal: publish) { $0.crossfader = Float(value) }
                                },
                                settle: { self.updateMasterParamsLive(isFinal: true) { _ in } })
        case .glideChannelFader(let deck, let target, let seconds):
            await tutorialGlideDeck(deck, from: Double(liveDeckChannelParams(deck).channelFader), to: target,
                                    seconds: seconds, range: 0...1, gen: gen) { $0.channelFader = Float($1) }
        case .glideEQ(let deck, let band, let target, let seconds):
            let current = liveDeckChannelParams(deck)
            let from: Double
            switch band {
            case .low: from = Double(current.eqLow)
            case .mid: from = Double(current.eqMid)
            case .high: from = Double(current.eqHigh)
            }
            await tutorialGlideDeck(deck, from: from, to: target, seconds: seconds, range: 0...2, gen: gen) { params, value in
                switch band {
                case .low: params.eqLow = Float(value)
                case .mid: params.eqMid = Float(value)
                case .high: params.eqHigh = Float(value)
                }
            }
        case .glideFilter(let deck, let target, let seconds):
            await tutorialGlideDeck(deck, from: Double(liveDeckChannelParams(deck).filter), to: target,
                                    seconds: seconds, range: -1...1, gen: gen) { $0.filter = Float($1) }
        case .setCrossfaderCurve(let curve):
            setUserCrossfaderCurve(curve)
        case .resetMixer:
            for deck in DeckID.allCases {
                updateDeckParams(deck) { params in
                    params.eqLow = 1
                    params.eqMid = 1
                    params.eqHigh = 1
                    params.killLow = false
                    params.killMid = false
                    params.killHigh = false
                    params.filter = 0
                    params.fxEnabled = false
                    params.fxWet = 0
                    params.channelFader = 1
                }
            }

        // Tempo
        case .setTempoMultiplier(let deck, let multiplier):
            setTempoMultiplier(deck, multiplier)
        case .nudgeBPM(let deck, let delta):
            nudgeBPM(deck, by: delta)
        case .roundBPM(let deck):
            roundBPMToWholeNumber(deck)
        case .resetBPM(let deck):
            resetBPMToAnalysed(deck)
        case .sync(let deck):
            syncTempo(deck)
        case .tapTempo(let deck, let taps):
            await tutorialTap(deck, taps: taps, gen: gen)

        // Cues and mix points (sample tracks only: `canPerform` enforces it)
        case .setHotCue(let deck, let slot):
            if deckState(deck).hotCues[slot] != nil { clearHotCue(deck, slot: slot) }
            triggerHotCue(deck, slot: slot)   // an empty pad sets the cue at the playhead
        case .triggerHotCue(let deck, let slot):
            triggerHotCue(deck, slot: slot)
        case .clearHotCue(let deck, let slot):
            clearHotCue(deck, slot: slot)
        case .setMixPointHere(let deck, let point):
            setMixPointHere(deck, point == .mixIn ? .mixIn : .mixOut)
        case .clearMixPoints(let deck):
            clearMixPoints(deck)

        // Effects
        case .selectFX(let deck, let slot):
            selectFXSlot(deck: deck, slotIndex: slot)
        case .showXYPad(let deck, let show):
            if show { tutorialXYPadDecks.insert(deck) } else { tutorialXYPadDecks.remove(deck) }
        case .glideFXWet(let deck, let target, let seconds):
            await tutorialGlideDeck(deck, from: Double(liveDeckChannelParams(deck).fxWet), to: target,
                                    seconds: seconds, range: 0...1, gen: gen) { params, value in
                params.fxWet = Float(value)
                params.fxEnabled = value > 0.01   // like the MIDI wet knob: wet 0 means FX off
            }
        case .stunt(let deck, let stunt):
            switch stunt {
            case .bassDrop: triggerBassDrop(deck)
            case .echoFreeze: triggerEchoFreeze(deck)
            case .vinylBrake: triggerVinylBrake(deck)
            }
            let deadline = Date().addingTimeInterval(5)
            while activeStuntLabel != nil, Date() < deadline {
                guard await tutorialSleep(0.05, gen: gen) else { return }
            }

        // AI DJ: always the queue-only run (never a "Pick for me" set, which would reach the network)
        case .setAutopilot(let on), .setAIDJ(let on):
            if on, !isAIDJOn {
                startQueueAIDJ()
                runtime.autopilotTouchedByTutorial = true
            } else if !on, isAIDJOn {
                stopAIDJ()
                runtime.autopilotTouchedByTutorial = true
            }
        case .mixNow:
            mixNow()
        case .setLiteStyle(let word):
            updateAutopilotSettings { $0.style = LiteTransitionStyle.style(selecting: word, current: $0.style) }
        case .setTransitionBars(let bars):
            let beats = DeckControlMath.snappedBlendLength(Double(bars) * 4)
            updateAutopilotSettings { $0.preferredLengthBeats = beats }
        case .setTempoMode(let mode):
            updateAutopilotSettings { $0.tempoMode = mode }
        case .setKeepPlaying(let on):
            updateAutopilotSettings { $0.continueWhenQueueEnds = on }
        case .smartOrder:
            let arc = autopilot.settings.arc
            // Runs as its own task so an exit can cancel it. QueueModel.smartOrder returns without writing
            // once cancelled, so a lesson that already ended never reorders the learner's restored queue.
            let queue = self.queue, analysis = analysisService
            let work = Task { @MainActor in await queue.smartOrder(using: analysis, arc: arc) }
            let finished = TutorialDoneFlag()
            Task { @MainActor in
                _ = await work.value
                finished.done = true
            }
            while !finished.done {
                if !(await tutorialSleep(0.05, gen: gen)) {
                    work.cancel()
                    return
                }
            }
            if !tutorialCancelled(gen) {
                statusMessage = "Up next is in a good order now"
            }

        // Console and crate
        case .setInterfaceMode:
            break
        case .setCrateOpen(let open):
            if open {
                await openBigListForTutorial(gen: gen)
            } else if isListBig {
                setListBig(false)
                _ = await tutorialSleep(0.3, gen: gen)
            }
        case .selectCrateTab(let tab):
            // The tab names are the old ones; each is a source of the one list now.
            runtime.sourceTouchedByTutorial = true
            switch tab {
            case .streaming: selectCrateSource(.streaming(crateShell.source.streamingService ?? .youtubeMusic))
            case .localFiles: selectCrateSource(.library)
            case .history: selectCrateSource(.history)
            case .queue: selectCrateSource(.upNext)
            }
            _ = await tutorialSleep(0.3, gen: gen)
        case .searchCrate(let text):
            // The search that looks everywhere belongs to "All songs".
            if crateShell.source != .searchEverything {
                runtime.sourceTouchedByTutorial = true
                selectCrateSource(.searchEverything)
            }
            // Short, plain text from the catalog; capped anyway.
            let clipped = String(text.prefix(60))
            runtime.searchTouchedByTutorial = true
            runtime.lastTutorialSearch = clipped
            crateShell.searchText = clipped

        // Waveforms
        case .setWaveformZoom(let bars):
            guard let zoom = WaveformZoom(rawValue: bars) else { return }
            runtime.zoomTouchedByTutorial = true
            setWaveformZoom(zoom)

        // Pacing (the session handles captions and the spotlight itself)
        case .wait(let seconds):
            _ = await tutorialSleep(seconds, gen: gen)
        case .spotlight, .caption:
            break
        }
    }

    // MARK: Pieces

    static let tutorialHotCueSlots = 0..<4
    static let tutorialFXSlots = 0..<4

    private func tutorialCancelled(_ gen: Int) -> Bool {
        Task.isCancelled || tutorialRuntime.generation != gen
    }

    /// Sleeps until `deadline` in short chunks so a cancel is felt within 100 ms. False when cancelled.
    private func tutorialSleep(until deadline: ContinuousClock.Instant, gen: Int) async -> Bool {
        let clock = ContinuousClock()
        while true {
            if tutorialCancelled(gen) { return false }
            let now = clock.now
            if now >= deadline { return true }
            do { try await Task.sleep(for: min(deadline - now, .milliseconds(100))) } catch { return false }
        }
    }

    private func tutorialSleep(_ seconds: Double, gen: Int) async -> Bool {
        guard seconds.isFinite, seconds > 0 else { return !tutorialCancelled(gen) }
        return await tutorialSleep(until: ContinuousClock.now + .seconds(min(seconds, 120)), gen: gen)
    }

    /// Steps a value from `from` to `target` on the main actor at about 30 Hz. `apply(value, publish)` pushes
    /// one step; `settle()` runs if the glide is stopped early, so the screen shows where it stopped.
    private func tutorialGlide(from: Double, to target: Double, seconds: Double, range: ClosedRange<Double>, gen: Int,
                               apply: (Double, Bool) -> Void, settle: () -> Void) async {
        let plan = TutorialGlide.plan(from: from, to: target, seconds: seconds, clamp: range)
        guard !plan.values.isEmpty else { return }
        let start = ContinuousClock.now
        for (index, value) in plan.values.enumerated() {
            if plan.interval > 0 {
                let deadline = start + .seconds(plan.interval * Double(index + 1))
                guard await tutorialSleep(until: deadline, gen: gen) else {
                    settle()
                    return
                }
            }
            apply(value, plan.publishes(step: index))
        }
    }

    private func tutorialGlideDeck(_ deck: DeckID, from: Double, to target: Double, seconds: Double,
                                   range: ClosedRange<Double>, gen: Int,
                                   set: @escaping (inout DeckChannelParams, Double) -> Void) async {
        await tutorialGlide(from: from, to: target, seconds: seconds, range: range, gen: gen,
                            apply: { value, publish in
                                self.updateDeckParamsLive(deck, isFinal: publish) { set(&$0, value) }
                            },
                            settle: { self.updateDeckParamsLive(deck, isFinal: true) { _ in } })
    }

    private func tutorialLoadSample(_ id: String, on deck: DeckID, autoPlay: Bool, gen: Int) async {
        guard let sample = TutorialSampleLibrary.sample(id: id), let url = tutorialSampleURL(sample) else { return }
        if !localLibraryFiles.contains(url) { addLocalFiles([url]) }
        loadLocalFile(deck: deck, url: url, autoPlay: autoPlay)
        // The local load is synchronous, so a deck that doesn't report the track now failed to load it.
        guard deckState(deck).track?.id == url.path else { return }
        let deadline = Date().addingTimeInterval(10)
        while !(deckState(deck).track?.id == url.path && deckState(deck).duration > 0) {
            guard Date() < deadline, await tutorialSleep(0.05, gen: gen) else { return }
        }
    }

    private func tutorialQueueSamples(_ ids: [String], gen: Int) async {
        var urls: [URL] = []
        var items: [QueueItem] = []
        for id in ids {
            guard let sample = TutorialSampleLibrary.sample(id: id), let url = tutorialSampleURL(sample) else { continue }
            if tutorialCancelled(gen) { return }
            items.append(await QueueIntake.localItem(for: url))
            urls.append(url)
        }
        guard !tutorialCancelled(gen), !items.isEmpty else { return }
        addLocalFiles(urls)   // the library knows them too (Keep playing draws from it)
        // A lesson's setup queues quietly: "Already in the queue" on the status line would read as a
        // comment on what the learner did.
        let status = statusMessage
        let before = Set(queue.items.map(\.id))
        QueueIntake.add(items, to: self)
        tutorialRuntime.queuedByTutorial.formUnion(queue.items.map(\.id).filter { !before.contains($0) })
        statusMessage = status
    }

    private func tutorialTap(_ deck: DeckID, taps: Int, gen: Int) async {
        var bpm = deckState(deck).displayBPM
        if bpm <= 0 { bpm = tutorialSample(onDeck: deck)?.bpm ?? 0 }
        if bpm <= 0 { bpm = 120 }
        let rate = max(0.25, telemetry.playbackRate(for: deck))
        let beat = 60.0 / min(240, max(40, bpm * rate))   // tapBPM only accepts 40...240 BPM
        for tap in 0..<min(max(taps, 1), 16) {
            if tap > 0, !(await tutorialSleep(beat, gen: gen)) { return }
            tapBPM(deck)
        }
    }
}

/// Main-actor completion flag shared between the smart-order task and its generation-aware waiter.
@MainActor private final class TutorialDoneFlag {
    var done = false
}
