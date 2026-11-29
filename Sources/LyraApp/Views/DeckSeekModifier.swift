import SwiftUI
import LyraCore

/// Makes a deck's progress bar seekable: click anywhere on it to jump there, or drag to scrub with a live time
/// readout. Hovering shows where a click would land. The hit area is taller than the thin bar (easier to grab)
/// but drawn as an overlay, so the deck layout never changes. Works for local and streaming decks alike
/// (`StudioViewModel.seek`).
struct DeckSeekModifier: ViewModifier {
    let duration: Double
    let accent: Color
    let onSeek: (Double) -> Void
    /// Hit area height around the bar.
    var hitHeight: CGFloat = 18
    /// A second tooltip sentence for bars with more behind them ("Right-click for mix points").
    var extraHelp: String = ""

    @State private var dragFraction: Double?
    @State private var hoverFraction: Double?

    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let shown = dragFraction ?? hoverFraction
                ZStack(alignment: .leading) {
                    Color.clear
                        .frame(width: width, height: hitHeight)
                        .contentShape(Rectangle())
                    if let shown, duration > 0 {
                        // A small thumb at the target, and the target time above it.
                        Circle()
                            .fill(Color.white)
                            .overlay(Circle().strokeBorder(accent, lineWidth: 1.5))
                            .frame(width: dragFraction == nil ? 8 : 11, height: dragFraction == nil ? 8 : 11)
                            .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
                            .position(x: width * shown, y: hitHeight / 2)
                            .allowsHitTesting(false)
                        Text(DeckSeekModifier.format(shown * duration))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.black.opacity(0.78)))
                            .overlay(Capsule().strokeBorder(accent.opacity(0.55), lineWidth: 0.75))
                            .fixedSize()
                            .position(x: min(max(width * shown, 22), width - 22), y: -6)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: width, height: hitHeight)
                .position(x: width / 2, y: geo.size.height / 2)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            dragFraction = Self.fraction(value.location.x, width: width)
                        }
                        .onEnded { value in
                            guard duration > 0 else { dragFraction = nil; return }
                            let f = Self.fraction(value.location.x, width: width)
                            dragFraction = nil
                            onSeek(f * duration)
                        }
                )
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hoverFraction = duration > 0 ? Self.fraction(point.x, width: width) : nil
                    case .ended: hoverFraction = nil
                    }
                }
            }
        }
        .help(duration > 0 ? "Click or drag to jump to a point in the song" + (extraHelp.isEmpty ? "" : " · \(extraHelp)") : "")
    }

    static func fraction(_ x: CGFloat, width: CGFloat) -> Double {
        min(1, max(0, Double(x / max(1, width))))
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension View {
    /// Click or drag on this progress bar to seek. `duration` 0 disables it.
    func deckSeekable(duration: Double, accent: Color, extraHelp: String = "", onSeek: @escaping (Double) -> Void) -> some View {
        modifier(DeckSeekModifier(duration: duration, accent: accent, onSeek: onSeek, extraHelp: extraHelp))
    }
}
