import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E4 (wave 1). The tile-based lane renderer (waveform plan §4): background-rasterized
// 512 px tiles as CALayer contents, only the strip's position moves per frame (render server), a played-part
// overlay whose edge follows the playhead, mip-level zoom with the old tiles kept until the new ones arrive.
// FROZEN: `WaveformTileLane(deck:data:style:tint:visibleSeconds:telemetry:playedDimming:)` and
// `WaveformTileLaneNSView.update(data:style:tint:visibleSeconds:playedDimming:)`. U4 composes lanes, markings and
// overviews around it. Scaffold placeholder: an empty, transparent view (nothing uses it yet).

@MainActor
struct WaveformTileLane: NSViewRepresentable {
    var deck: DeckID
    var data: WaveformData?
    var style: WaveformStyle
    /// The Simple style's colour (the deck colour).
    var tint: WaveformRGB
    /// Seconds across the lane width (from the zoom and the deck's tempo).
    var visibleSeconds: Double
    /// The playhead is read from telemetry on the display link, never through SwiftUI.
    var telemetry: TelemetryStore?
    /// Brightness of the played part (left of the playhead), 0.4 = dimmed to 40 %.
    var playedDimming: Double = 0.4

    func makeNSView(context: Context) -> WaveformTileLaneNSView {
        let view = WaveformTileLaneNSView(deck: deck, telemetry: telemetry)
        view.update(data: data, style: style, tint: tint, visibleSeconds: visibleSeconds, playedDimming: playedDimming)
        return view
    }

    func updateNSView(_ nsView: WaveformTileLaneNSView, context: Context) {
        nsView.update(data: data, style: style, tint: tint, visibleSeconds: visibleSeconds, playedDimming: playedDimming)
    }
}

@MainActor
final class WaveformTileLaneNSView: NSView {
    let deck: DeckID
    weak var telemetry: TelemetryStore?

    init(deck: DeckID, telemetry: TelemetryStore?) {
        self.deck = deck
        self.telemetry = telemetry
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// New inputs. Re-tiles in the background only when the data, style, tint or zoom change.
    func update(data: WaveformData?, style: WaveformStyle, tint: WaveformRGB, visibleSeconds: Double, playedDimming: Double) {}
}
