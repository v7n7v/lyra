import Foundation
import CoreGraphics

// Overhaul ownership: E4 (wave 1). Scaffold placeholders for tile rasterization and colouring (waveform plan §2, §4).
// FROZEN: `WaveformTileRasterizer()` with its `WaveformTileRendering` conformance, and
// `WaveformColorMath.color(for:style:tint:)`. E4 implements the peak + RMS envelope, the three styles and the
// tile benchmark. Lives in LyraCore so tests (which cannot import LyraApp) can rasterize and time it.

public enum WaveformColorMath {
    /// The colour of one column (alpha carries loudness). Placeholder: an energy-weighted mix of the band colours.
    public static func color(for column: WaveformColumn, style: WaveformStyle, tint: WaveformRGB) -> (rgb: WaveformRGB, alpha: Float) {
        let low = WaveformData.decode(column.lowRMS)
        let mid = WaveformData.decode(column.midRMS)
        let high = WaveformData.decode(column.highRMS)
        let alpha = WaveformData.decode(column.peak)
        switch style {
        case .simple:
            return (tint, alpha)
        case .rgb, .threeBand:
            let total = max(low + mid + high, 0.0001)
            let rgb = WaveformRGB(
                r: (WaveformRGB.bass.r * low + WaveformRGB.mids.r * mid + WaveformRGB.highs.r * high) / total,
                g: (WaveformRGB.bass.g * low + WaveformRGB.mids.g * mid + WaveformRGB.highs.g * high) / total,
                b: (WaveformRGB.bass.b * low + WaveformRGB.mids.b * mid + WaveformRGB.highs.b * high) / total
            )
            return (rgb, alpha)
        }
    }
}

/// Rasterizes lane tiles. Placeholder: returns nil (nothing draws through it yet; the current lane renderer is
/// unchanged).
public struct WaveformTileRasterizer: WaveformTileRendering {
    public init() {}

    public func render(_ request: WaveformTileRequest, data: WaveformData) -> CGImage? { nil }
}
