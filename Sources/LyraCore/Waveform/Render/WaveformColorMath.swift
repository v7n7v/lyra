import Foundation

// Overhaul ownership: E4 (wave 1). Pure colour and height math for the waveform renderer (waveform plan §2).
// FROZEN: `WaveformColorMath.color(for:style:tint:)`. The rest is additive.
//
// Colour means frequency, height means loudness:
// - the hue is the three band colours (bass red, mids green, highs blue) mixed by squared energy, after a
//   fixed spectral-tilt compensation so a pad (mids) does not look as dim as its raw level suggests;
// - it turns white when all three bands are strong (a full-range hit);
// - brightness follows the column's loudness, so quiet passages fade and drops look bright.
// Colour components are the sRGB-encoded values of the hex colours in the plan (mixing happens in that space, as in
// the RGB views DJs know from Mixxx, Serato and rekordbox).

public enum WaveformColorMath {
    /// Fixed gain applied to each band's RMS before it is compared with the others. Music falls off with frequency
    /// (a typical mix has about 6 dB less energy in the mids and 11 dB less in the highs than in the bass); without
    /// this every column would be red.
    public static let bandTilt: (low: Float, mid: Float, high: Float) = (1.0, 2.0, 3.5)
    /// The smallest tilted band level (0…1) at which a column starts to turn white, and the level at which it is
    /// fully white.
    public static let whiteStart: Float = 0.30
    public static let whiteFull: Float = 0.62
    /// Brightness of the quietest visible column and the loudness range (on the stored perceptual curve, 0…1)
    /// over which it rises to 1.
    public static let minimumBrightness: Float = 0.32
    public static let loudnessRange: ClosedRange<Float> = 0.45...0.90
    /// Exponent that turns a linear amplitude into an envelope height (a gentle compression, so a pad's body is
    /// visible next to a kick's peak).
    public static let heightExponent: Float = 0.62
    /// How far toward white the outer (peak) envelope is lightened, and how opaque it is relative to the body.
    public static let outerLightening: Float = 0.30
    public static let outerOpacity: Float = 0.75
    /// The 3-band style compares band *heights*, which need a much milder tilt than the colour mix (bass stays the
    /// tallest band, as in the classic filtered view).
    public static let bandHeightTilt: (low: Float, mid: Float, high: Float) = (1.0, 1.4, 2.0)
    /// How much of the mixed hue is pushed to full chroma (1 = the strongest channel is always 1; brightness is
    /// carried separately by `alpha`). Without it a red-to-green mix goes muddy olive instead of orange / yellow.
    public static let chromaBoost: Float = 0.7

    public static let white = WaveformRGB(r: 1, g: 1, b: 1)

    // MARK: Primitives

    @inline(__always)
    public static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Linear blend of two colours (`t` 0 gives `a`, 1 gives `b`).
    @inline(__always)
    public static func mix(_ a: WaveformRGB, _ b: WaveformRGB, _ t: Float) -> WaveformRGB {
        let k = min(max(t, 0), 1)
        return WaveformRGB(r: a.r + (b.r - a.r) * k, g: a.g + (b.g - a.g) * k, b: a.b + (b.b - a.b) * k)
    }

    /// The lighter colour of the outer (peak) envelope.
    public static func outer(of rgb: WaveformRGB) -> WaveformRGB { mix(rgb, white, outerLightening) }

    /// A band's own colour (the 3-band style and the legend). `full` is white.
    public static func bandColor(_ band: WaveformBand) -> WaveformRGB {
        switch band {
        case .low: return .bass
        case .mid: return .mids
        case .high: return .highs
        case .full: return white
        }
    }

    // MARK: Energies, whiteness, brightness

    /// The tilt-compensated band levels of a column (0…1 each), from the bands' RMS.
    public static func tiltedLevels(for column: WaveformColumn) -> (low: Float, mid: Float, high: Float) {
        (min(1, WaveformData.decode(column.lowRMS) * bandTilt.low),
         min(1, WaveformData.decode(column.midRMS) * bandTilt.mid),
         min(1, WaveformData.decode(column.highRMS) * bandTilt.high))
    }

    /// How white a column is (0…1): the weakest band against the white thresholds. All three must be strong.
    public static func whiteness(low: Float, mid: Float, high: Float) -> Float {
        smoothstep(whiteStart, whiteFull, min(low, min(mid, high)))
    }

    /// Brightness 0…1 from the stored RMS byte (the perceptual curve's position, so it follows how loud the
    /// column sounds). Silence is 0; the quietest audible column is `minimumBrightness`.
    public static func brightness(forLoudness rms: UInt8) -> Float {
        guard rms > 0 else { return 0 }
        let position = Float(rms) / 255
        return minimumBrightness + (1 - minimumBrightness) * smoothstep(loudnessRange.lowerBound, loudnessRange.upperBound, position)
    }

    /// The envelope half-height (0…1 of the lane's half height) for a stored value: the perceptual byte back to a
    /// linear amplitude, then compressed by `heightExponent`.
    public static func envelopeHeight(_ value: UInt8) -> Float {
        envelopeHeight(linear: WaveformData.decode(value))
    }

    public static func envelopeHeight(linear: Float) -> Float {
        guard linear > 0 else { return 0 }
        return powf(min(linear, 1), heightExponent)
    }

    // MARK: Column colour

    /// The colour of one column. `alpha` is the column's brightness (0 for silence).
    /// - `rgb`, `threeBand`: the mixed band colour (squared energy, white when all bands are strong). The 3-band
    ///   rasterizer draws each band in its own colour and uses this only for the combined hue.
    /// - `simple`: the deck colour (`tint`), with a mild loudness brightness (0.8…1).
    public static func color(for column: WaveformColumn, style: WaveformStyle, tint: WaveformRGB) -> (rgb: WaveformRGB, alpha: Float) {
        let loud = brightness(forLoudness: column.rms)
        switch style {
        case .simple:
            return (tint, column.rms == 0 ? 0 : 0.8 + 0.2 * loud)
        case .rgb, .threeBand:
            guard column.rms > 0 || column.peak > 0 else { return (.bass, 0) }
            let (l, m, h) = tiltedLevels(for: column)
            let wl = l * l, wm = m * m, wh = h * h
            let total = wl + wm + wh
            let hue: WaveformRGB
            if total <= 1e-9 {
                // Nothing in any band's RMS (only a peak): a neutral mid-ish hit.
                hue = WaveformRGB.mids
            } else {
                let inv = 1 / total
                hue = WaveformRGB(
                    r: (WaveformRGB.bass.r * wl + WaveformRGB.mids.r * wm + WaveformRGB.highs.r * wh) * inv,
                    g: (WaveformRGB.bass.g * wl + WaveformRGB.mids.g * wm + WaveformRGB.highs.g * wh) * inv,
                    b: (WaveformRGB.bass.b * wl + WaveformRGB.mids.b * wm + WaveformRGB.highs.b * wh) * inv)
            }
            let peakChannel = max(hue.r, max(hue.g, hue.b))
            let vivid = peakChannel > 0.001
                ? mix(hue, WaveformRGB(r: hue.r / peakChannel, g: hue.g / peakChannel, b: hue.b / peakChannel), chromaBoost)
                : hue
            let rgb = mix(vivid, white, whiteness(low: l, mid: m, high: h))
            return (rgb, max(loud, column.rms == 0 ? 0 : minimumBrightness))
        }
    }
}
