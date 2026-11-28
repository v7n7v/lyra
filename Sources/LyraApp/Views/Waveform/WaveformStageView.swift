import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The two-lane waveform stage layout. See docs/plans/overhaul-ownership.md.

@MainActor
public struct WaveformStageView: View {
    public var deckAName: String
    public var deckBName: String
    public var historyA: [WaveformSlice]
    public var historyB: [WaveformSlice]
    public var localOverviewA: LocalTrackOverview?
    public var localOverviewB: LocalTrackOverview?
    public var currentTimeA: Double
    public var durationA: Double
    public var isPlayingA: Bool
    public var hotCuesA: [Int: HotCue]
    public var isTapActiveA: Bool
    public var currentTimeB: Double
    public var durationB: Double
    public var isPlayingB: Bool
    public var hotCuesB: [Int: HotCue]
    public var isTapActiveB: Bool
    public var crossfader: Float
    public var onSeekA: (Double) -> Void
    public var onSeekB: (Double) -> Void
    public var theme: StudioColorTheme
    public var expandedMode: Bool
    public var telemetry: TelemetryStore?
    public var learnedOverviewA: [WaveformSlice]?
    public var learnedOverviewB: [WaveformSlice]?
    /// The user's mix points per deck (M7), drawn as static IN / OUT ticks on the overview.
    public var songRangeA: SongRange?
    public var songRangeB: SongRange?

    public init(
        deckAName: String, deckBName: String,
        historyA: [WaveformSlice], historyB: [WaveformSlice],
        localOverviewA: LocalTrackOverview?, localOverviewB: LocalTrackOverview?,
        currentTimeA: Double, durationA: Double, isPlayingA: Bool, hotCuesA: [Int: HotCue], isTapActiveA: Bool,
        currentTimeB: Double, durationB: Double, isPlayingB: Bool, hotCuesB: [Int: HotCue], isTapActiveB: Bool,
        crossfader: Float,
        onSeekA: @escaping (Double) -> Void, onSeekB: @escaping (Double) -> Void,
        theme: StudioColorTheme = .prismNeon,
        expandedMode: Bool = false,
        telemetry: TelemetryStore? = nil,
        learnedOverviewA: [WaveformSlice]? = nil,
        learnedOverviewB: [WaveformSlice]? = nil,
        songRangeA: SongRange? = nil,
        songRangeB: SongRange? = nil
    ) {
        self.deckAName = deckAName
        self.deckBName = deckBName
        self.historyA = historyA
        self.historyB = historyB
        self.localOverviewA = localOverviewA
        self.localOverviewB = localOverviewB
        self.currentTimeA = currentTimeA
        self.durationA = durationA
        self.isPlayingA = isPlayingA
        self.hotCuesA = hotCuesA
        self.isTapActiveA = isTapActiveA
        self.currentTimeB = currentTimeB
        self.durationB = durationB
        self.isPlayingB = isPlayingB
        self.hotCuesB = hotCuesB
        self.isTapActiveB = isTapActiveB
        self.crossfader = crossfader
        self.onSeekA = onSeekA
        self.onSeekB = onSeekB
        self.theme = theme
        self.expandedMode = expandedMode
        self.telemetry = telemetry
        self.learnedOverviewA = learnedOverviewA
        self.learnedOverviewB = learnedOverviewB
        self.songRangeA = songRangeA
        self.songRangeB = songRangeB
    }

    public var body: some View {
        VStack(spacing: expandedMode ? 6 : 4) {
            DeckWaveformLane(
                deck: .a,
                deckLabel: "DECK A",
                name: deckAName,
                history: historyA,
                overview: localOverviewA,
                learnedOverview: learnedOverviewA,
                currentTime: currentTimeA,
                duration: durationA,
                isPlaying: isPlayingA,
                hotCues: hotCuesA,
                songRange: songRangeA,
                isTapActive: isTapActiveA,
                lowColor: theme.deckASecondary,
                midColor: theme.deckA,
                emphasis: 1 - Double(max(crossfader, 0)) * 0.24,
                expandedMode: expandedMode,
                telemetry: telemetry,
                onSeek: onSeekA
            )
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.75)
            DeckWaveformLane(
                deck: .b,
                deckLabel: "DECK B",
                name: deckBName,
                history: historyB,
                overview: localOverviewB,
                learnedOverview: learnedOverviewB,
                currentTime: currentTimeB,
                duration: durationB,
                isPlaying: isPlayingB,
                hotCues: hotCuesB,
                songRange: songRangeB,
                isTapActive: isTapActiveB,
                lowColor: theme.deckBSecondary,
                midColor: theme.deckB,
                emphasis: 1 - Double(max(-crossfader, 0)) * 0.24,
                expandedMode: expandedMode,
                telemetry: telemetry,
                onSeek: onSeekB
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, expandedMode ? 8 : 5)
        .hardwarePanel(tint: nil, cornerRadius: 22)
        .tutorialAnchor(.waveformStage)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: expandedMode)
    }
}

@MainActor
struct WaveformStageHost: View {
    let telemetry: TelemetryStore
    @ObservedObject var viewModel: StudioViewModel
    var expandedMode: Bool = false
    /// FROZEN (overhaul): the crate (U5) asks for `.overviewsOnly` at its Full height. U4 implements it;
    /// the scaffold ignores it.
    var layout: WaveformStageLayout = .standard

    var body: some View {
        WaveformStageView(
            deckAName: viewModel.deckA.track?.title ?? "",
            deckBName: viewModel.deckB.track?.title ?? "",
            historyA: telemetry.waveformHistoryA,
            historyB: telemetry.waveformHistoryB,
            localOverviewA: viewModel.deckA.localOverview,
            localOverviewB: viewModel.deckB.localOverview,
            currentTimeA: viewModel.deckA.currentTime,
            durationA: viewModel.deckA.duration,
            isPlayingA: viewModel.deckA.isPlaying,
            hotCuesA: viewModel.deckA.hotCues,
            isTapActiveA: viewModel.deckA.isTapActive,
            currentTimeB: viewModel.deckB.currentTime,
            durationB: viewModel.deckB.duration,
            isPlayingB: viewModel.deckB.isPlaying,
            hotCuesB: viewModel.deckB.hotCues,
            isTapActiveB: viewModel.deckB.isTapActive,
            crossfader: viewModel.masterParams.crossfader,
            onSeekA: { viewModel.seek(.a, to: $0) },
            onSeekB: { viewModel.seek(.b, to: $0) },
            theme: viewModel.colorTheme,
            expandedMode: expandedMode,
            telemetry: telemetry,
            learnedOverviewA: viewModel.deckA.learnedWaveform,
            learnedOverviewB: viewModel.deckB.learnedWaveform,
            songRangeA: viewModel.deckA.songRange,
            songRangeB: viewModel.deckB.songRange
        )
    }
}
