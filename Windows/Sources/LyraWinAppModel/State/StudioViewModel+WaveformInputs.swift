import Foundation
import LyraCore
import LyraWinAudio

// Mac: Views/Waveform/Stage/StageInputs.swift, Views/Waveform/WaveformStageView.swift (`WaveformStageHost`,
// `WaveformStageBody`) and Views/Waveform/WaveformLaneView.swift (`StageLaneLabel`). The plain-data inputs of the
// stage's lanes and overviews, and how they are built from the decks, the analysis, the settings and the stage store.
// The Windows stage draws from these exactly as the Mac's AppKit views do; nothing here draws.

/// Wraps a waveform so two inputs compare by storage identity (never byte by byte: a waveform is hundreds of KB).
public struct WaveformDataBox: Equatable {
    public var data: WaveformData?

    public init(data: WaveformData? = nil) { self.data = data }

    public static func == (lhs: WaveformDataBox, rhs: WaveformDataBox) -> Bool {
        switch (lhs.data, rhs.data) {
        case (nil, nil): return true
        case let (a?, b?): return a.sharesStorage(with: b)
        default: return false
        }
    }
}

/// Everything one lane draws, as plain data.
public struct StageLaneInput: Equatable {
    public var deck: DeckID = .a
    public var waveform = WaveformDataBox()
    public var style: WaveformStyle = .rgb
    /// The Simple style's colour and the playhead triangle: the deck colour.
    public var tint: WaveformRGB = .deckA
    /// Seconds of song time across the lane.
    public var visibleSongSeconds: Double = 16
    public var duration: Double = 0
    public var grid: BeatGrid?
    public var phrases: PhraseMap?
    public var hotCues: [HotCue] = []
    public var loop: WaveformLoopRegion?
    /// Mix windows to draw (already limited to what the Settings allow).
    public var mixWindows: [LaneMixWindow] = []
    public var showBarNumbers = true
    public var isPlaying = false
    public var isLocal = false
    public var rate: Double = 1
    public var zoom: WaveformZoom = .default
    public var hasUsableWaveform: Bool { !(waveform.data?.isEmpty ?? true) }

    public init() {}
}

/// Everything one overview draws, as plain data.
public struct StageOverviewInput: Equatable {
    public var deck: DeckID = .a
    public var waveform = WaveformDataBox()
    public var legacySlices: [WaveformSlice]?
    public var style: WaveformStyle = .rgb
    public var tint: WaveformRGB = .deckA
    public var duration: Double = 0
    public var grid: BeatGrid?
    public var phrases: PhraseMap?
    public var hotCues: [HotCue] = []
    public var mixWindows: [LaneMixWindow] = []
    public var isPlaying = false
    public var isLocal = false

    public init() {}
}

/// Everything the lane view can ask the app to do. Closures only; the view holds no view model.
public struct StageLaneActions {
    public var seek: @MainActor (Double) -> Void = { _ in }
    public var setMixPoint: @MainActor (LaneMixWindow.Role, Double) -> Void = { _, _ in }
    public var clearMixPoints: @MainActor () -> Void = {}
    public var setHotCue: @MainActor (Int, Double) -> Void = { _, _ in }
    public var setZoom: @MainActor (WaveformZoom?) -> Void = { _ in }
    public var setStyle: @MainActor (WaveformStyle) -> Void = { _ in }
    public var toggleBarNumbers: @MainActor () -> Void = {}
    public var toggleMixWindow: @MainActor () -> Void = {}
    public var hover: @MainActor (String?) -> Void = { _ in }
    /// Current Settings the right-click menu shows as checks.
    public var style: WaveformStyle = .rgb
    public var showBarNumbers = true
    public var showMixWindow = true
    public var hasMixPoints = false

    public init() {}
}

/// The in-lane label: "A · Flying Temple · 128.0 BPM · 8B", in the deck colour, top right.
public struct StageLaneLabelText: Equatable, Sendable {
    public var deckLetter: String
    public var title: String
    public var bpm: String?
    public var key: String?
    public var status: String?
    public var hasTrack: Bool
    /// Short lanes (the compact stage): a smaller, lower label that leaves most of the lane to the waveform.
    public var dense: Bool = false

    public init(deckLetter: String, title: String, bpm: String?, key: String?, status: String?, hasTrack: Bool,
                dense: Bool = false) {
        self.deckLetter = deckLetter
        self.title = title
        self.bpm = bpm
        self.key = key
        self.status = status
        self.hasTrack = hasTrack
        self.dense = dense
    }

    /// The label's height and its inset from the lane's top-right corner.
    public var height: Double { dense ? 12 : 16 }
    public var inset: Double { dense ? 2 : 5 }

    public var summary: String {
        guard hasTrack else { return "\(deckLetter) · No track loaded" }
        var parts = [deckLetter, title.isEmpty ? "Untitled" : String(title.prefix(80))]
        if let bpm { parts.append(bpm) }
        if let key { parts.append(key) }
        return parts.joined(separator: " · ")
    }

    /// The status suffix ("  ·  ANALYSING") drawn after the summary.
    public var statusSuffix: String? { status.map { "  ·  " + $0 } }

    public var accessibility: String {
        hasTrack ? "Deck \(deckLetter): \(title), \(bpm ?? "tempo unknown"), \(key.map { "key \($0)" } ?? "key unknown")"
                 : "Deck \(deckLetter): no track loaded"
    }
}

/// A theme colour as a `WaveformRGB` (for the Simple style and the playhead triangle). Mac: `StageColors.rgb`.
public enum StageColors {
    public static func rgb(_ color: StudioRGB) -> WaveformRGB {
        WaveformRGB(r: Float(color.red), g: Float(color.green), b: Float(color.blue))
    }

    /// The lane background (sRGB).
    public static let laneBackground = StudioRGB(red: 0.035, green: 0.043, blue: 0.063)
    /// The end strip on an overview.
    public static let endStrip = WaveformRGB(r: 1.0, g: 0.30, b: 0.74)
}

extension StudioViewModel {
    // MARK: Stage size

    /// The stage's size class for a layout (Mac: `WaveformStageHost.size`).
    public nonisolated static func waveformStageSize(layout: WaveformStageLayout, expandedMode: Bool) -> WaveformStageMath.Size {
        switch layout {
        case .overviewsOnly: return .overviewsOnly
        case .expanded: return .expanded
        case .standard, .compact: return expandedMode ? .expanded : .standard
        }
    }

    /// The lane / overview metrics for a stage layout. `.compact` is sized to the height the console gives it (nil
    /// when the lanes do not fit: the stage draws nothing then).
    public nonisolated static func waveformStageMetrics(layout: WaveformStageLayout, expandedMode: Bool,
                                                        compactHeight: Double? = nil) -> WaveformStageMath.Metrics? {
        if layout == .compact { return compactHeight.flatMap { WaveformStageMath.compactMetrics(height: $0) } }
        return WaveformStageMath.metrics(for: waveformStageSize(layout: layout, expandedMode: expandedMode))
    }

    /// Short lanes (the compact stage) carry a slimmer label so the waveform stays readable under it.
    public nonisolated static func stageDenseLabels(_ metrics: WaveformStageMath.Metrics) -> Bool { metrics.laneHeight < 34 }

    /// The zoom the lanes show: a zoom picked by scrolling, else the Settings default.
    public var waveformStageZoom: WaveformZoom { waveformStage.zoom ?? settings.waveform.defaultZoom }

    // MARK: Per deck

    private func stageAnalysis(_ deck: DeckID) -> TrackAnalysis? { deckAnalysis[deck] }

    /// The beat grid worth drawing: one the tracker is reasonably sure of.
    public func stageGrid(_ deck: DeckID) -> BeatGrid? {
        guard let grid = stageAnalysis(deck)?.grid, grid.bpm > 0, grid.bpm.isFinite, grid.confidence >= 0.5 else { return nil }
        return grid
    }

    /// The song's own tempo for the time scale: the grid's, else the readout's.
    public func stageSongBPM(_ deck: DeckID) -> Double? {
        if let grid = stageGrid(deck) { return grid.bpm }
        let shown = deckState(deck).displayBPM
        return shown > 0 ? shown : nil
    }

    public func stageTempo(_ deck: DeckID) -> StageTempoInput {
        let state = deckState(deck)
        return StageTempoInput(bpm: stageSongBPM(deck), rate: state.playbackRate, isPlaying: state.isPlaying)
    }

    /// The time scale both lanes share: the effective tempo of the reference deck.
    public var stageReferenceBPM: Double? {
        WaveformStageMath.referenceEffectiveBPM(a: stageTempo(.a), b: stageTempo(.b))
    }

    public func stageDuration(_ deck: DeckID) -> Double {
        let state = deckState(deck)
        return max(state.duration, telemetry.playhead(for: deck).duration, state.waveform?.duration ?? 0,
                   state.localOverview?.duration ?? 0)
    }

    /// The mix windows drawn on a deck's lane and overview: the AI DJ's plan merged with the user's own range, only
    /// when the Settings show them.
    public func stageMixWindows(_ deck: DeckID) -> [LaneMixWindow] {
        guard settings.waveform.showMixWindow else { return [] }
        let state = deckState(deck)
        let user = MixWindowPlanner.userWindows(range: state.songRange, duration: stageDuration(deck), bpm: stageSongBPM(deck),
                                                fallbackBeats: settings.autopilot.preferredLengthBeats)
        return MixWindowPlanner.merged(plan: waveformStage.planWindows[deck], user: user)
    }

    /// One lane's plain-data input.
    public func stageLaneInput(_ deck: DeckID, zoom: WaveformZoom? = nil, reference: Double?? = nil) -> StageLaneInput {
        let state = deckState(deck)
        let waveformSettings = settings.waveform
        let zoom = zoom ?? waveformStageZoom
        let reference = reference ?? stageReferenceBPM
        var input = StageLaneInput()
        input.deck = deck
        input.waveform = WaveformDataBox(data: state.waveform)
        input.style = waveformSettings.style
        input.tint = StageColors.rgb(colorTheme.accent(for: deck))
        input.visibleSongSeconds = WaveformStageMath.visibleSongSeconds(zoom: zoom, referenceEffectiveBPM: reference,
                                                                        rate: state.playbackRate)
        input.duration = stageDuration(deck)
        input.grid = stageGrid(deck)
        input.phrases = stageAnalysis(deck)?.phrases
        input.hotCues = state.hotCues.values.sorted { $0.slot < $1.slot }
        input.loop = waveformStage.loops[deck]
        input.mixWindows = stageMixWindows(deck)
        input.showBarNumbers = waveformSettings.showBarNumbers
        input.isPlaying = state.isPlaying
        input.isLocal = state.isLocalMode
        input.rate = state.playbackRate
        input.zoom = zoom
        return input
    }

    /// One overview's plain-data input.
    public func stageOverviewInput(_ deck: DeckID) -> StageOverviewInput {
        let state = deckState(deck)
        var input = StageOverviewInput()
        input.deck = deck
        input.waveform = WaveformDataBox(data: state.waveform)
        input.legacySlices = state.localOverview?.slices ?? (stageHasLearnedSlices(state) ? state.learnedWaveform : nil)
        input.style = settings.waveform.style
        input.tint = StageColors.rgb(colorTheme.accent(for: deck))
        input.duration = stageDuration(deck)
        input.grid = stageGrid(deck)
        input.phrases = stageAnalysis(deck)?.phrases
        input.hotCues = state.hotCues.values.sorted { $0.slot < $1.slot }
        input.mixWindows = stageMixWindows(deck)
        input.isPlaying = state.isPlaying
        input.isLocal = state.isLocalMode
        return input
    }

    private func stageHasLearnedSlices(_ state: DeckUIState) -> Bool {
        guard let learned = state.learnedWaveform else { return false }
        return learned.contains { $0.peak > 0.001 || $0.low > 0.001 || $0.mid > 0.001 || $0.high > 0.001 }
    }

    /// A short note while the full-resolution waveform is on its way (the old live lane shows meanwhile).
    public func stageLaneStatus(_ deck: DeckID, input: StageLaneInput) -> String? {
        let state = deckState(deck)
        guard state.track != nil, !input.hasUsableWaveform else { return nil }
        if state.isLocalMode { return "ANALYSING" }
        return state.isTapActive ? "LEARNING" : "STREAM"
    }

    /// The in-lane label's text for a deck.
    public func stageLaneLabel(_ deck: DeckID, input: StageLaneInput, dense: Bool) -> StageLaneLabelText {
        let state = deckState(deck)
        let hasTrack = state.track != nil && state.track?.source != .empty
        let bpm = stageSongBPM(deck).map { String(format: "%.1f BPM", state.displayBPM > 0 ? state.displayBPM : $0) }
        let key = stageAnalysis(deck)?.key.flatMap { $0.confidence >= 0.5 ? $0.camelot : nil }
        return StageLaneLabelText(deckLetter: deck.rawValue, title: state.track?.title ?? "", bpm: bpm, key: key,
                                  status: stageLaneStatus(deck, input: input), hasTrack: hasTrack, dense: dense)
    }

    /// What a lane can ask the app to do for `deck`.
    public func stageLaneActions(_ deck: DeckID) -> StageLaneActions {
        var actions = StageLaneActions()
        actions.seek = { [weak self] seconds in self?.seek(deck, to: seconds) }
        actions.setMixPoint = { [weak self] role, seconds in
            self?.setMixPoint(deck, role == .outgoing ? .mixOut : .mixIn, at: seconds)
        }
        actions.clearMixPoints = { [weak self] in self?.clearMixPoints(deck) }
        actions.setHotCue = { [weak self] slot, seconds in self?.setHotCue(deck, slot: slot, at: seconds) }
        actions.setZoom = { [weak self] zoom in self?.setWaveformZoom(zoom) }
        actions.setStyle = { [weak self] style in self?.setWaveformStyle(style) }
        actions.toggleBarNumbers = { [weak self] in self?.updateWaveformSettings { $0.showBarNumbers.toggle() } }
        actions.toggleMixWindow = { [weak self] in self?.updateWaveformSettings { $0.showMixWindow.toggle() } }
        actions.hover = { [weak self] text in self?.setWaveformHoverReadout(text) }
        let waveformSettings = settings.waveform
        actions.style = waveformSettings.style
        actions.showBarNumbers = waveformSettings.showBarNumbers
        actions.showMixWindow = waveformSettings.showMixWindow
        actions.hasMixPoints = !(deckState(deck).songRange?.isEmpty ?? true)
        return actions
    }

    /// A crate song dropped on a lane loads that deck.
    public func dropOnStageLane(_ drag: CrateTrackDrag, deck: DeckID) { loadCrateTrack(drag, on: deck) }
}

// MARK: - Settings ▸ Waveforms (Views/Settings/WaveformSettingsSection.swift)

extension StudioViewModel {
    /// The Default zoom choices Settings offers.
    public nonisolated static let waveformDefaultZoomChoices: [WaveformZoom] = [.bars4, .bars8, .bars16]

    /// A Default zoom choice: the new default applies at once (a zoom picked by scrolling is forgotten).
    public func chooseWaveformDefaultZoom(_ zoom: WaveformZoom) {
        updateWaveformSettings { $0.defaultZoom = zoom }
        setWaveformZoom(nil)
    }

    public func setWaveformShowBarNumbers(_ show: Bool) { updateWaveformSettings { $0.showBarNumbers = show } }
    public func setWaveformShowMixWindow(_ show: Bool) { updateWaveformSettings { $0.showMixWindow = show } }
}
