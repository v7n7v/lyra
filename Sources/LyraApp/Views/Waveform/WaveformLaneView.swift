import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). One deck's lane and overview cards (waveform plan §2 Layout): the lane is the tile lane
// with its markings (`StageLaneNSView`), the in-lane label (name, BPM, key in the deck colour) and the drop target for crate
// rows; the overview is the whole song with its markings below. The separate header and scrubber rows of the old lane are
// gone. See docs/plans/overhaul-ownership.md.

/// The in-lane label: "A · Flying Temple · 128.0 BPM · 8B", in the deck colour, top right.
struct StageLaneLabel: View {
    let deckLetter: String
    let title: String
    let bpm: String?
    let key: String?
    let status: String?
    let accent: Color
    let hasTrack: Bool
    /// Short lanes (the compact stage): a smaller, lower label that leaves most of the lane to the waveform.
    var dense: Bool = false

    /// The label's height and its inset from the lane's top-right corner.
    var height: CGFloat { dense ? 12 : 16 }
    var inset: CGFloat { dense ? 2 : 5 }

    var body: some View {
        HStack(spacing: 0) {
            Text(summary)
                .font(.system(size: dense ? 9 : 10.5, weight: .bold))
                .foregroundStyle(accent.opacity(hasTrack ? 1 : 0.6))
                .lineLimit(1)
                .truncationMode(.tail)
            if let status {
                Text("  ·  " + status)
                    .font(.system(size: dense ? 7.5 : 8.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, dense ? 5 : 7)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: dense ? 4 : 5, style: .continuous).fill(Color.black.opacity(0.5)))
        .frame(maxWidth: 440, alignment: .trailing)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }

    private var summary: String {
        guard hasTrack else { return "\(deckLetter) · No track loaded" }
        var parts = [deckLetter, title.isEmpty ? "Untitled" : String(title.prefix(80))]
        if let bpm { parts.append(bpm) }
        if let key { parts.append(key) }
        return parts.joined(separator: " · ")
    }

    private var accessibility: String {
        hasTrack ? "Deck \(deckLetter): \(title), \(bpm ?? "tempo unknown"), \(key.map { "key \($0)" } ?? "key unknown")"
                 : "Deck \(deckLetter): no track loaded"
    }
}

/// What a lane needs beyond its plain-data input: the label, the old live lane for decks with no waveform yet, the drop.
struct StageLaneCardContent {
    var label: StageLaneLabel
    var fallbackHistory: [WaveformSlice]
    var fallbackOverview: LocalTrackOverview?
    var currentTime: Double
    var expanded: Bool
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
        ZStack(alignment: .topTrailing) {
            if input.showsLiveFallback {
                // The full-resolution waveform is still being made (a local file) or never will be (a stream playing
                // without the tap): the previous live lane keeps the deck readable. A stream that is simply not
                // learned yet shows the placeholder line and the grid instead (`StageLaneInput.showsMarkings`).
                SmoothWaveformRepresentable(
                    deck: input.deck, telemetry: telemetry, fallbackHistory: content.fallbackHistory,
                    overview: content.fallbackOverview, currentTime: content.currentTime, duration: input.duration,
                    isPlaying: input.isPlaying, expandedMode: content.expanded
                )
                .opacity(0.9)
            }
            StageLaneRepresentable(input: input, telemetry: telemetry, actions: actions)
            content.label
                .padding(.top, content.label.inset)
                .padding(.trailing, content.label.inset + 2)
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
