import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). One deck's lane: header, live renderer host, overview scrubber, cue pins and mix-point ticks. See docs/plans/overhaul-ownership.md.

@MainActor
struct DeckWaveformLane: View {
    var deck: DeckID
    var deckLabel: String
    var name: String
    var history: [WaveformSlice]
    var overview: LocalTrackOverview?
    var learnedOverview: [WaveformSlice]?
    var currentTime: Double
    var duration: Double
    var isPlaying: Bool
    var hotCues: [Int: HotCue]
    var songRange: SongRange? = nil
    var isTapActive: Bool
    var lowColor: Color
    var midColor: Color
    var emphasis: Double
    var expandedMode: Bool
    var telemetry: TelemetryStore?
    var onSeek: (Double) -> Void

    private var isLocal: Bool { overview != nil }
    private var hasLearnedWaveform: Bool {
        guard let learnedOverview else { return false }
        return learnedOverview.contains { $0.peak > 0.001 || $0.low > 0.001 || $0.mid > 0.001 || $0.high > 0.001 }
    }
    private var effectiveDuration: Double {
        let liveDur = telemetry?.playhead(for: deck).duration ?? 0
        return max(duration, max(overview?.duration ?? 0, liveDur))
    }

    var body: some View {
        VStack(spacing: expandedMode ? 3 : 2) {
            header
                .frame(height: 16)
            waveformCanvas
                .frame(height: expandedMode ? 74 : 28)
                .opacity(0.72 + emphasis * 0.28)
            scrubber
                .frame(height: expandedMode ? 20 : 11)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isPlaying ? StudioPalette.ledGreen : midColor.opacity(0.65))
                .frame(width: 6, height: 6)
                .shadow(color: isPlaying ? StudioPalette.ledGreen.opacity(0.85) : .clear, radius: 3)
            Text(deckLabel)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(midColor)
            Text(name.isEmpty ? "No track loaded" : name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if isTapActive {
                Text("TAP")
                    .font(.system(size: 8.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(StudioPalette.ledGreen)
            }
            Text(isLocal ? "HI-RES" : (hasLearnedWaveform ? "LEARNED" : "STREAM"))
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.84))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.45), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            DeckLaneTimeReadout(
                deck: deck,
                telemetry: telemetry,
                fallbackTime: currentTime,
                fallbackDuration: effectiveDuration,
                isPlaying: isPlaying,
                accent: midColor
            )
        }
    }

    private var waveformCanvas: some View {
        SmoothWaveformRepresentable(
            deck: deck,
            telemetry: telemetry,
            fallbackHistory: history,
            overview: overview,
            currentTime: currentTime,
            duration: effectiveDuration,
            isPlaying: isPlaying,
            expandedMode: expandedMode
        )
        .background(Color(red: 0.035, green: 0.043, blue: 0.063), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.black.opacity(0.85), Color.white.opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var scrubber: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let activeOverviewSlices = overview?.slices ?? (hasLearnedWaveform ? learnedOverview : nil)
            ZStack(alignment: .leading) {
                SmoothScrubberRepresentable(
                    deck: deck,
                    telemetry: telemetry,
                    overviewSlices: activeOverviewSlices,
                    fallbackTime: currentTime,
                    fallbackDuration: effectiveDuration,
                    isPlaying: isPlaying
                )
                ForEach(hotCues.values.sorted(by: { $0.slot < $1.slot })) { cue in
                    if effectiveDuration > 0 {
                        HotCuePin(cue: cue)
                            .position(x: width * CGFloat(min(max(cue.positionSeconds / effectiveDuration, 0), 1)), y: 5.5)
                    }
                }
                if let mixIn = songRange?.mixInSeconds,
                   let f = DeckControlMath.fraction(ofSeconds: mixIn, duration: effectiveDuration) {
                    MixPointTick(label: "IN", color: midColor, x: width * CGFloat(f), height: proxy.size.height, labelOnRight: true)
                }
                if let mixOut = songRange?.mixOutSeconds,
                   let f = DeckControlMath.fraction(ofSeconds: mixOut, duration: effectiveDuration) {
                    MixPointTick(label: "OUT", color: midColor, x: width * CGFloat(f), height: proxy.size.height, labelOnRight: false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { gesture in
                        let dur = effectiveDuration
                        guard dur > 0, width > 0 else { return }
                        onSeek(Double(min(max(gesture.location.x / width, 0), 1)) * dur)
                    }
            )
        }
    }
}

@MainActor
private struct DeckLaneTimeReadout: View {
    var deck: DeckID
    var telemetry: TelemetryStore?
    var fallbackTime: Double
    var fallbackDuration: Double
    var isPlaying: Bool
    var accent: Color

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                timeRow
            }
        } else {
            timeRow
        }
    }

    private var timeRow: some View {
        let live = telemetry?.playhead(for: deck)
        let cur = (live != nil && (live!.currentTime > 0 || live!.duration > 0)) ? live!.currentTime : fallbackTime
        let dur = max(fallbackDuration, live?.duration ?? 0)
        return HStack(spacing: 3) {
            Text(Self.format(cur))
                .foregroundStyle(.white.opacity(0.88))
            Text("/")
                .foregroundStyle(.white.opacity(0.35))
            Text(Self.format(dur))
                .foregroundStyle(.white.opacity(0.55))
            Text("-\(Self.format(max(dur - cur, 0)))")
                .fontWeight(.semibold)
                .foregroundStyle(accent)
                .padding(.leading, 4)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
    }

    private static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A static mix-in / mix-out tick on the overview scrubber (M7): a thin line in the deck colour with a tiny
/// legend at the bottom edge. It never redraws per frame: it only moves when the points are edited.
struct MixPointTick: View {
    var label: String
    var color: Color
    var x: CGFloat
    var height: CGFloat
    var labelOnRight: Bool

    var body: some View {
        ZStack {
            Rectangle()
                .fill(color)
                .frame(width: 1.5, height: height)
                .shadow(color: color.opacity(0.7), radius: 1.5)
                .position(x: x, y: height / 2)
            Text(label)
                .font(.system(size: 5, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 2)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .position(x: labelOnRight ? x + 7 : x - 9, y: height - 4)
        }
        .allowsHitTesting(false)
        .accessibilityLabel(label == "IN" ? "Mix-in point" : "Mix-out point")
    }
}

struct HotCuePin: View {
    var cue: HotCue

    var body: some View {
        let pinColor = Color(hexString: cue.colorHex)
        VStack(spacing: 0) {
            Text("\(cue.slot + 1)")
                .font(.system(size: 5.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 9, height: 7.5)
                .background(pinColor, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 5, y: 0))
                path.addLine(to: CGPoint(x: 2.5, y: 2.5))
                path.closeSubpath()
            }
            .fill(pinColor)
            .frame(width: 5, height: 2.5)
        }
        .help(cue.label)
        .accessibilityLabel("Hot cue \(cue.slot + 1), \(cue.label)")
    }
}

fileprivate extension Color {
    init(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let red, green, blue: Double
        if hex.count == 6 {
            red = Double((value >> 16) & 0xFF) / 255
            green = Double((value >> 8) & 0xFF) / 255
            blue = Double(value & 0xFF) / 255
        } else {
            red = 0.48; green = 0.72; blue = 0.98
        }
        self.init(red: red, green: green, blue: blue)
    }
}
