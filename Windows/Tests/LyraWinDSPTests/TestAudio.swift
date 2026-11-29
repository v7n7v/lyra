#if os(Windows)
import XCTest
import Foundation
@testable import LyraWinAudio

// Shared helpers of the Windows engine tests: temp files, interleaved test signals, WAV files written with the app's own
// writer, and an independent RIFF / RF64 reader (so the writer is checked against a parser that is not the decoder).

func tempURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wintest-\(UUID().uuidString)-\(name)")
}

/// A deterministic interleaved ramp (`frames * channels` floats in about -0.5...0.5, a different offset per channel).
func rampSamples(_ frames: Int, channels: Int) -> [Float] {
    var out = [Float](repeating: 0, count: frames * channels)
    for frame in 0..<frames {
        for channel in 0..<channels {
            out[frame * channels + channel] = Float(frame % 1000) / 1000 - 0.5 + Float(channel) * 0.001
        }
    }
    return out
}

/// A sine of `hz` at 48 kHz, the same on both channels, interleaved.
func sineStereo(hz: Double, seconds: Double, level: Double = 0.5) -> [Float] {
    let frames = Int(seconds * 48000)
    var out = [Float](repeating: 0, count: frames * 2)
    for frame in 0..<frames {
        let value = Float(level * sin(2 * Double.pi * hz * Double(frame) / 48000))
        out[frame * 2] = value
        out[frame * 2 + 1] = value
    }
    return out
}

/// Writes `samples` (interleaved) as a WAV through the app's `WAVWriter`.
@discardableResult
func writeWAV(_ samples: [Float], channels: Int = 2, rate: Int = 48000, bits: Int = 32, isFloat: Bool = true, to url: URL) throws -> URL {
    let writer = try WAVWriter(url: url, sampleRate: rate, channels: channels, bits: bits, isFloat: isFloat)
    try samples.withUnsafeBufferPointer { try writer.write(interleaved: $0.baseAddress!, frames: samples.count / channels) }
    writer.finalize()
    return url
}

struct WAVInfo {
    var magic: String
    var formatTag: Int
    var channels: Int
    var sampleRate: Int
    var bits: Int
    /// Frames the header declares (and the file holds).
    var frames: Int64
    var samples: [Float]
}

private func le(_ d: Data, _ o: Int, _ n: Int) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<n { v |= UInt64(d[d.startIndex + o + i]) << (8 * UInt64(i)) }
    return v
}

private func fourCC(_ d: Data, _ o: Int) -> String { String(decoding: d[(d.startIndex + o)..<(d.startIndex + o + 4)], as: UTF8.self) }

/// Parses a RIFF or RF64 WAV the way a strict player would: sizes from the header (ds64 for RF64), clamped to the file.
func readWAVFile(_ url: URL, maxSamples: Int = 1 << 20) throws -> WAVInfo {
    let raw = try Data(contentsOf: url)
    guard raw.count >= 12, ["RIFF", "RF64"].contains(fourCC(raw, 0)), fourCC(raw, 8) == "WAVE" else {
        throw NSError(domain: "WAVInfo", code: 1)
    }
    var ds64DataSize: UInt64?
    var format: (tag: Int, channels: Int, rate: Int, bits: Int, block: Int)?
    var offset = 12
    while offset + 8 <= raw.count {
        let id = fourCC(raw, offset)
        let size = Int(le(raw, offset + 4, 4))
        let body = offset + 8
        switch id {
        case "ds64": ds64DataSize = le(raw, body + 8, 8)
        case "fmt ": format = (Int(le(raw, body, 2)), Int(le(raw, body + 2, 2)), Int(le(raw, body + 4, 4)), Int(le(raw, body + 14, 2)), Int(le(raw, body + 12, 2)))
        case "data":
            guard let format else { throw NSError(domain: "WAVInfo", code: 2) }
            let declared = (size == 0xFFFF_FFFF ? ds64DataSize : nil) ?? UInt64(size)
            let available = UInt64(raw.count - body)
            let dataBytes = min(declared, available)
            let frames = Int64(dataBytes) / Int64(format.block)
            var samples = [Float]()
            let count = min(Int(frames) * format.channels, maxSamples)
            samples.reserveCapacity(count)
            let width = format.bits / 8
            for i in 0..<count {
                let at = body + i * width
                switch (format.tag, format.bits) {
                case (3, 32): samples.append(Float(bitPattern: UInt32(le(raw, at, 4))))
                case (1, 16): samples.append(Float(Int16(bitPattern: UInt16(le(raw, at, 2)))) / 32768)
                case (1, 24):
                    let v = Int32(truncatingIfNeeded: le(raw, at, 3))
                    samples.append(Float((v << 8) >> 8) / 8_388_608)
                default: break
                }
            }
            return WAVInfo(magic: fourCC(raw, 0), formatTag: format.tag, channels: format.channels, sampleRate: format.rate,
                           bits: format.bits, frames: frames, samples: samples)
        default: break
        }
        offset = body + size + (size & 1)
    }
    throw NSError(domain: "WAVInfo", code: 3)
}
#endif
