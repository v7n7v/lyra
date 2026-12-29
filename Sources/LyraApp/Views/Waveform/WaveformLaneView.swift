import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). One deck's lane and overview cards (waveform plan §2 Layout): the lane is the tile lane
// with its markings (`StageLaneNSView`), the in-lane label (name, BPM, key in the deck colour) and the drop target for crate
// rows; the overview is the whole song with its markings below. The separate header and scrubber rows of the old lane are
// gone. See docs/plans/overhaul-ownership.md.

/// The in-lane label: "A  Flying Temple" in the deck's colour, and in plain words what is still missing ("Reading ahead
/// 45%"). It sits top left, over what has already played: the music that is coming stays clear.
struct StageLaneLabel: View {
    let deckLetter: String
    let title: String
    let status: String?
    let accent: Color
    let hasSong: Bool

    static let height: CGFloat = 17
    static let inset: CGFloat = 5

    var body: some View {
        HStack(spacing: 6) {
            Text(deckLetter)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .foregroundStyle(accent)
            Text(hasSong ? (title.isEmpty ? "Untitled" : String(title.prefix(80))) : "No song")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hasSong ? accent : Color.white.opacity(0.42))
                .lineLimit(1)
                .truncationMode(.tail)
            if let status {
                Text(status)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 7)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.55)))
        .frame(maxWidth: 440, alignment: .leading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }

    private var accessibility: String {
        guard hasSong else { return "Deck \(deckLetter): no song" }
        return "Deck \(deckLetter): \(title)" + (status.map { ", \($0)" } ?? "")
    }
}

/// What a lane needs beyond its plain-data input: the label, the old live lane for decks with no waveform yet.
struct StageLaneCardContent {
    var label: StageLaneLabel
    var fallbackHistory: [WaveformSlice]
    var fallbackOverview: LocalTrackOverview?
    var currentTime: Double
}

@MainActor
struct StageLaneCard: View {
    let input: StageLaneInput
    let content: StageLaneCardContent
    let telemetry: TelemetryStore
    let actions: StageLaneActions
    let accent: Color
    let onDrop: @MainActor (CrateTrackDrag) -> Void

    @State private var isTargeted = false
    private let corner: CGFloat = 10

    var body: some View {
        ZStack(alignment: .topLeading) {
            if input.showsLiveFallback {
                // The full-resolution waveform is still being made (a local file) or never will be (a stream playing
                // without the tap): the previous live lane keeps the deck readable. A stream that is simply not
                // learned yet shows the placeholder line and the grid instead (`StageLaneInput.showsMarkings`).
                SmoothWaveformRepresentable(
                    deck: input.deck, telemetry: telemetry, fallbackHistory: content.fallbackHistory,
                    overview: content.fallbackOverview, currentTime: content.currentTime, duration: input.duration,
                    isPlaying: input.isPlaying, expandedMode: false
                )
                .opacity(0.9)
            }
            StageLaneRepresentable(input: input, telemetry: telemetry, actions: actions)
            content.label
                .padding(.top, StageLaneLabel.inset)
                .padding(.leading, StageLaneLabel.inset + 2)
        }
        .background(StageColors.laneBackground)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(isTargeted ? accent : Color.white.opacity(0.10), lineWidth: isTargeted ? 2 : 1)
                .allowsHitTesting(false)
        }
        .onDrop(of: CrateDragItem.types, isTargeted: $isTargeted) { providers in
            CrateDragItem.read(providers) { drag in onDrop(drag) }
        }
    }
}

@MainActor
struct StageOverviewCard: View {
    let input: StageOverviewInput
    let telemetry: TelemetryStore
    let onSeek: @MainActor (Double) -> Void

    var body: some View {
        StageOverviewRepresentable(input: input, telemetry: telemetry, onSeek: onSeek)
            .background(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .tutorialAnchor(.waveformOverview(input.deck))
            .help(input.duration > 0 ? "Click or drag to jump to a point in the song" : "")
    }
}
