import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif
@testable import LyraCore

/// Shared helpers for the waveform renderer tests (E4): a synthetic song with kicks, off-beat hats and a pad,
/// column builders, and an optional PNG dump (set `LYRA_WAVEFORM_PNG_DIR`) so the look can be reviewed by eye.
enum WaveformRenderTestSupport {
    /// A column from linear band RMS levels (peaks are 1.8x the RMS, as for a typical transient).
    static func column(low: Float = 0, mid: Float = 0, high: Float = 0, full: Float? = nil, peakGain: Float = 1.8) -> WaveformColumn {
        let total = full ?? min(1, (low * low + mid * mid + high * high).squareRoot())
        func rms(_ v: Float) -> UInt8 { WaveformData.encode(v) }
        func peak(_ v: Float) -> UInt8 { WaveformData.encode(min(1, v * peakGain)) }
        return WaveformColumn(lowPeak: peak(low), lowRMS: rms(low), midPeak: peak(mid), midRMS: rms(mid),
                              highPeak: peak(high), highRMS: rms(high), peak: peak(total), rms: rms(total))
    }

    /// A house-style loop: kick on every beat (bass), a hat on every off-beat (highs), a mid pad that swells, and a
    /// breakdown without bass between bars 5 and 7. `seconds` of audio at the full column rate.
    static func syntheticSong(seconds: Double, bpm: Double = 128, jitter: Float = 0) -> WaveformData {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        let cps = WaveformData.columnsPerSecond
        let count = Int(seconds * cps)
        var columns: [WaveformColumn] = []
        columns.reserveCapacity(count)
        let beat = 60 / bpm
        for i in 0..<count {
            let t = Double(i) / cps
            let phase = (t / beat).truncatingRemainder(dividingBy: 1)
            let bar = Int(t / (beat * 4))
            let breakdown = bar >= 5 && bar < 7
            let kick = breakdown ? 0 : Float(0.55 * exp(-phase * 9))
            let hat = Float(0.12 * exp(-abs(phase - 0.5) * 38))
            let swell = Float(0.05 + 0.04 * (1 + sin(t * 0.9)) / 2) * (breakdown ? 2.6 : 1)
            let clap = (!breakdown && Int(t / beat) % 2 == 1) ? Float(0.20 * exp(-phase * 14)) : 0
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = 1 + jitter * (Float(seed >> 40) / Float(1 << 24) * 2 - 1)
            let low = (kick + 0.02) * noise
            let mid = (swell + clap) * noise
            let high = (hat + clap * 0.6) * noise
            columns.append(column(low: low, mid: mid, high: high, peakGain: jitter > 0 ? 1.5 + 0.8 * abs(noise - 1) / jitter : 1.8))
        }
        return WaveformData(duration: seconds, columns: columns)
    }

    /// Writes `bitmap` as a PNG into `LYRA_WAVEFORM_PNG_DIR` when that variable is set (otherwise nothing happens).
    static func dump(_ bitmap: WaveformBitmap, named name: String, over background: (UInt8, UInt8, UInt8) = (9, 11, 16)) {
        guard let dir = ProcessInfo.processInfo.environment["LYRA_WAVEFORM_PNG_DIR"], !dir.isEmpty else { return }
        // Composite over the lane background so the picture matches what the console shows.
        var out = bitmap.pixels
        for i in stride(from: 0, to: out.count, by: 4) {
            let a = Int(out[i + 3])
            out[i] = UInt8(min(255, Int(out[i]) + Int(background.0) * (255 - a) / 255))
            out[i + 1] = UInt8(min(255, Int(out[i + 1]) + Int(background.1) * (255 - a) / 255))
            out[i + 2] = UInt8(min(255, Int(out[i + 2]) + Int(background.2) * (255 - a) / 255))
            out[i + 3] = 255
        }
        let flat = WaveformBitmap(width: bitmap.width, height: bitmap.height, pixels: out)
#if canImport(ImageIO)
        guard let image = flat.cgImage else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
#endif
    }
}
