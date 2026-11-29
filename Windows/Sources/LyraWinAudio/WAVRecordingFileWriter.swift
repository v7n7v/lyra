#if os(Windows)
import Foundation
import LyraDSPCore

/// The Windows `RecordingFileWriter`: RIFF/WAVE, 32-bit float interleaved stereo (what `MixRecorder` records on the
/// Mac), promoted to RF64 when the audio no longer fits a 32-bit size, with the sizes refreshed every few seconds so
/// a crash leaves a file that plays up to the last refresh.
public struct WAVRecordingFileWriter: RecordingFileWriter {
    public init() {}

    public func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile {
        guard sampleRate > 0, sampleRate < 1_000_000 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        return WAVRecordingFile(writer: try WAVWriter(url: url, sampleRate: Int(sampleRate.rounded()), channels: 2,
                                                       bits: 32, isFloat: true))
    }
}

/// An open WAV file; `MixRecorder`'s writer queue is its only user.
final class WAVRecordingFile: RecordingFile {
    private var writer: WAVWriter?

    init(writer: WAVWriter) {
        self.writer = writer
    }

    /// Throws when the file is closed, so `MixRecorder` stops the recording (and counts no frames) instead of
    /// dropping audio while it shows REC.
    func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws {
        guard let writer else {
            throw NSError(domain: "LyraWinAudio", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "MixRecorder: the recording file is already closed"
            ])
        }
        guard frameCount > 0 else { return }
        try writer.write(interleaved: samples, frames: frameCount)
    }

    /// Patches the header so the file is valid (RF64 when needed) and closes it.
    func close() {
        writer?.finalize()
        writer = nil
    }

    deinit { writer?.finalize() }
}

/// Test seams: the data size above which a written file becomes RF64 (default: when a 32-bit RIFF size no
/// longer fits), and how many frames pass between header refreshes (default: 5 seconds of audio).
nonisolated(unsafe) var lyraWAVRF64ThresholdForTesting: UInt64?
nonisolated(unsafe) var lyraWAVPatchIntervalFramesForTesting: Int64?

/// Writes RIFF/WAVE, promoting to RF64 when the audio no longer fits a 32-bit size.
///
/// Layout: `RIFF <size> WAVE`, a 28-byte `JUNK` chunk (the placeholder that becomes `ds64` on promotion),
/// `fmt ` (16 bytes for integer PCM, 18 with cbSize = 0 for float, 40 for WAVE_FORMAT_EXTENSIBLE), a `fact`
/// chunk for float, then `data`. The RIFF / data / fact sizes are refreshed every few seconds of written
/// audio (a seek and three small writes), so a crash leaves a file that plays up to the last refresh; at
/// the end they are exact. When the data exceeds what 32 bits can describe the header becomes `RF64`:
/// `JUNK` turns into `ds64` (64-bit RIFF / data / sample counts) and the 32-bit sizes become 0xFFFFFFFF.
final class WAVWriter {
    private let handle: FileHandle
    private let channels: Int
    private let bits: Int
    private let isFloat: Bool
    private let blockAlign: Int
    private let headerLength: Int
    private let dataSizeOffset: UInt64
    private let factOffset: UInt64?
    private let rf64Threshold: UInt64
    private let patchIntervalFrames: Int64
    private var framesSincePatch: Int64 = 0
    private(set) var framesWritten: Int64 = 0
    private var finished = false

    init(url: URL, sampleRate: Int, channels: Int, bits: Int, isFloat: Bool) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        handle = try FileHandle(forWritingTo: url)
        self.channels = channels
        self.bits = bits
        self.isFloat = isFloat
        blockAlign = channels * bits / 8

        func le(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let extensible = channels > 2
        var fmt: [UInt8] = []
        fmt += le(extensible ? 0xFFFE : (isFloat ? 3 : 1), 2)
        fmt += le(channels, 2)
        fmt += le(sampleRate, 4)
        fmt += le(sampleRate * blockAlign, 4)
        fmt += le(blockAlign, 2)
        fmt += le(bits, 2)
        if extensible {
            fmt += le(22, 2)       // cbSize
            fmt += le(bits, 2)     // valid bits
            fmt += le(0, 4)        // channel mask: unspecified
            fmt += le(isFloat ? 3 : 1, 2)
            fmt += [0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]
        } else if isFloat {
            fmt += le(0, 2)        // cbSize = 0: the 18-byte form non-PCM formats are supposed to use
        }
        var header: [UInt8] = Array("RIFF".utf8) + le(0, 4) + Array("WAVE".utf8)
        header += Array("JUNK".utf8) + le(28, 4) + [UInt8](repeating: 0, count: 28) // ds64 placeholder
        header += Array("fmt ".utf8) + le(fmt.count, 4) + fmt
        if isFloat {
            header += Array("fact".utf8) + le(4, 4)
            factOffset = UInt64(header.count)
            header += le(0, 4)
        } else {
            factOffset = nil
        }
        header += Array("data".utf8)
        dataSizeOffset = UInt64(header.count)
        header += le(0, 4)
        headerLength = header.count
        // A RIFF size covers everything after the first 8 bytes, plus the pad byte of an odd data chunk.
        let fitsRIFF = UInt64(0xFFFF_FFFF) - UInt64(header.count - 8) - 1
        rf64Threshold = lyraWAVRF64ThresholdForTesting ?? fitsRIFF
        patchIntervalFrames = lyraWAVPatchIntervalFramesForTesting ?? Int64(sampleRate) * 5
        try handle.write(contentsOf: Data(header))
    }

    func write(interleaved data: UnsafePointer<Float>, frames: Int) throws {
        guard frames > 0 else { return }
        let bytesPerSample = bits / 8
        var out = Data(count: frames * channels * bytesPerSample)
        out.withUnsafeMutableBytes { raw in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let x = data[frame * channels + channel]
                    let offset = (frame * channels + channel) * bytesPerSample
                    switch (isFloat, bits) {
                    case (true, 32): raw.storeBytes(of: x, toByteOffset: offset, as: Float.self)
                    case (true, _): raw.storeBytes(of: Double(x), toByteOffset: offset, as: Double.self)
                    case (false, 16):
                        raw.storeBytes(of: Int16(max(-32768, min(32767, (x * 32768).rounded()))), toByteOffset: offset, as: Int16.self)
                    case (false, 24):
                        let v = Int32(max(-8_388_608, min(8_388_607, (x * 8_388_608).rounded())))
                        raw.storeBytes(of: UInt8(truncatingIfNeeded: v), toByteOffset: offset, as: UInt8.self)
                        raw.storeBytes(of: UInt8(truncatingIfNeeded: v >> 8), toByteOffset: offset + 1, as: UInt8.self)
                        raw.storeBytes(of: UInt8(truncatingIfNeeded: v >> 16), toByteOffset: offset + 2, as: UInt8.self)
                    default:
                        raw.storeBytes(of: Int32(max(-2_147_483_648, min(2_147_483_647, (Double(x) * 2_147_483_648).rounded()))),
                                       toByteOffset: offset, as: Int32.self)
                    }
                }
            }
        }
        try handle.write(contentsOf: out)
        framesWritten += Int64(frames)
        framesSincePatch += Int64(frames)
        if framesSincePatch >= patchIntervalFrames {
            framesSincePatch = 0
            try? patchHeader(final: false) // best effort: the final patch reports failures by leaving the file as is
        }
    }

    /// Rewrites the size fields for the audio written so far (RIFF form, or RF64 once the data outgrew 32
    /// bits) and leaves the file position at the end, ready for more audio.
    private func patchHeader(final: Bool) throws {
        func le32(_ value: UInt64) -> Data { Data((0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        func le64(_ value: UInt64) -> Data { Data((0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        let dataBytes = UInt64(framesWritten) * UInt64(blockAlign)
        let pad: UInt64 = (final && dataBytes & 1 == 1) ? 1 : 0
        let riffBytes = UInt64(headerLength - 8) + dataBytes + pad
        defer { _ = try? handle.seekToEnd() }
        if dataBytes > rf64Threshold {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data("RF64".utf8) + le32(0xFFFF_FFFF))
            try handle.seek(toOffset: 12)
            try handle.write(contentsOf: Data("ds64".utf8) + le32(28) + le64(riffBytes) + le64(dataBytes) + le64(UInt64(framesWritten)) + le32(0))
            try handle.seek(toOffset: dataSizeOffset)
            try handle.write(contentsOf: le32(0xFFFF_FFFF))
            if let factOffset {
                try handle.seek(toOffset: factOffset)
                try handle.write(contentsOf: le32(0xFFFF_FFFF))
            }
        } else {
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: le32(riffBytes))
            try handle.seek(toOffset: dataSizeOffset)
            try handle.write(contentsOf: le32(dataBytes))
            if let factOffset {
                try handle.seek(toOffset: factOffset)
                try handle.write(contentsOf: le32(UInt64(framesWritten)))
            }
        }
    }

    /// Patches the header so the file is a valid WAV (RF64 when needed), and closes it.
    func finalize() {
        guard !finished else { return }
        finished = true
        do {
            if (UInt64(framesWritten) * UInt64(blockAlign)) & 1 == 1 {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([0])) // RIFF chunks are word aligned
            }
            try patchHeader(final: true)
            try handle.close()
        } catch {
            try? handle.close()
        }
    }
}
#endif
