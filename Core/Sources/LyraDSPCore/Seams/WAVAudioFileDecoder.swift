import Foundation
import LyraCore

/// A pure-Swift `AudioFileDecoding` for RIFF WAVE files: integer PCM (16, 24 or 32 bit) and IEEE float (32 or
/// 64 bit), plain or `WAVE_FORMAT_EXTENSIBLE`, any channel count (the first two are used). Tags come from the
/// `LIST`/`INFO` chunk (`INAM`, `IART`, `IGNR`).
///
/// It needs nothing but Foundation, so it runs on every system. Core's tests read their fixtures with it; the apps
/// use their platform decoder (which reads every format the system knows) instead.
public struct WAVAudioFileDecoder: AudioFileDecoding {
    public enum DecodeError: Error, Equatable, Sendable {
        /// Not a RIFF WAVE file, or a chunk is cut short.
        case notWAV
        /// A WAVE file in a sample format this decoder does not read (for example compressed).
        case unsupportedFormat(formatTag: UInt16, bitsPerSample: UInt16)
        /// The file holds no audio.
        case empty
    }

    public init() {}

    // MARK: AudioFileDecoding

    public func decodeInterleavedStereo(url: URL, sampleRate: Double, maxDuration: Double) throws -> DecodedInterleavedAudio {
        let stream = try WAVFileStream(url: url, chunkFrames: 1 << 16)
        let sourceRate = stream.sampleRate
        let total = Int(stream.lengthFrames)
        let seconds = Double(total) / sourceRate
        if seconds > maxDuration {
            throw LocalDeckPlayer.LoadError.tooLong(fileName: url.lastPathComponent, seconds: seconds, limitSeconds: maxDuration)
        }
        guard total > 0, sampleRate > 0 else { throw DecodeError.empty }

        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)
        var read = 0
        try left.withUnsafeMutableBufferPointer { l in
            try right.withUnsafeMutableBufferPointer { r in
                while read < total {
                    let n = try stream.read(frameCount: min(stream.chunkFrames, total - read),
                                            left: l.baseAddress! + read, right: r.baseAddress! + read)
                    if n == 0 { break }
                    read += n
                }
            }
        }
        guard read > 0 else { throw DecodeError.empty }

        if sourceRate == sampleRate {
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: read * 2)
            for i in 0..<read {
                samples[2 * i] = left[i]
                samples[2 * i + 1] = right[i]
            }
            return DecodedInterleavedAudio(samples: samples, capacityFrames: read, frameCount: read)
        }

        let ratio = sampleRate / sourceRate
        let frames = max(1, Int((Double(read) * ratio).rounded()))
        if Double(frames) / sampleRate > maxDuration {
            throw LocalDeckPlayer.LoadError.tooLong(fileName: url.lastPathComponent,
                                                    seconds: Double(frames) / sampleRate, limitSeconds: maxDuration)
        }
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        let resampler = SincResampler(ratio: ratio)
        left.withUnsafeBufferPointer { l in
            resampler.resample(l, into: samples, stride: 2, frames: frames)
        }
        right.withUnsafeBufferPointer { r in
            resampler.resample(r, into: samples + 1, stride: 2, frames: frames)
        }
        return DecodedInterleavedAudio(samples: samples, capacityFrames: frames, frameCount: frames)
    }

    public func openStream(url: URL, chunkFrames: Int) throws -> any AudioFileStream {
        try WAVFileStream(url: url, chunkFrames: chunkFrames)
    }

    public func readTitleAndArtist(url: URL) async -> LocalDeckPlayer.MetadataTags {
        readTitleAndArtistSync(url: url)
    }

    public func readTitleAndArtistSync(url: URL) -> LocalDeckPlayer.MetadataTags {
        guard let info = try? WAVFileStream(url: url, chunkFrames: 1).info else { return LocalDeckPlayer.MetadataTags() }
        return LocalDeckPlayer.MetadataTags(title: info["INAM"], artist: info["IART"])
    }

    public func readTrackTags(url: URL) async -> LocalTrackTags {
        guard let stream = try? WAVFileStream(url: url, chunkFrames: 1) else { return LocalTrackTags() }
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let cleaned = ResolverText.cleanField(value, max: TrackRecord.maxTextLength)
            return cleaned.isEmpty ? nil : cleaned
        }
        var tags = LocalTrackTags(title: clean(stream.info["INAM"]), artist: clean(stream.info["IART"]),
                                  genre: clean(stream.info["IGNR"]))
        let seconds = Double(stream.lengthFrames) / stream.sampleRate
        if seconds.isFinite, seconds > 0, seconds < 24 * 3600 { tags.durationSeconds = seconds }
        return tags
    }
}

// MARK: - The file

/// An open WAVE file: the parsed header, then sample frames read from the `data` chunk on demand.
final class WAVFileStream: AudioFileStream {
    private enum Encoding {
        case int16, int24, int32, float32, float64
    }

    let sampleRate: Double
    let channelCount: Int
    let lengthFrames: Int64
    private(set) var framePosition: Int64 = 0
    let chunkFrames: Int
    /// `LIST`/`INFO` text fields by their four-letter id.
    let info: [String: String]

    private let handle: FileHandle
    private let encoding: Encoding
    private let blockAlign: Int
    private let dataOffset: UInt64

    init(url: URL, chunkFrames: Int) throws {
        let handle = try FileHandle(forReadingFrom: url)
        var ok = false
        defer { if !ok { try? handle.close() } }

        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let riff = try handle.read(upToCount: 12), riff.count == 12,
              riff.ascii(0, 4) == "RIFF", riff.ascii(8, 4) == "WAVE" else { throw WAVAudioFileDecoder.DecodeError.notWAV }

        var format: (tag: UInt16, channels: Int, rate: Double, block: Int, bits: UInt16)?
        var data: (offset: UInt64, size: UInt64)?
        var fields: [String: String] = [:]
        var offset: UInt64 = 12
        while offset + 8 <= fileSize, data == nil || format == nil || fields.isEmpty {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
            let id = header.ascii(0, 4)
            let size = UInt64(header.u32(4))
            let body = offset + 8
            switch id {
            case "fmt ":
                guard size >= 16, let chunk = try handle.read(upToCount: Int(min(size, 64))), chunk.count >= 16 else {
                    throw WAVAudioFileDecoder.DecodeError.notWAV
                }
                var tag = chunk.u16(0)
                if tag == 0xFFFE, chunk.count >= 26 { tag = chunk.u16(24) }   // extensible: the sub-format's first two bytes
                format = (tag, Int(chunk.u16(2)), Double(chunk.u32(4)), Int(chunk.u16(12)), chunk.u16(14))
            case "data":
                // A streamed header leaves the size at 0xFFFFFFFF, and a cut-off file declares more than it holds: then
                // the data runs to the end of the file. A size of 0 is an empty data chunk.
                let available = fileSize - body
                data = (body, size == 0xFFFF_FFFF ? available : min(size, available))
            case "LIST":
                if size >= 4, size < 1 << 20, let chunk = try handle.read(upToCount: Int(size)), chunk.ascii(0, 4) == "INFO" {
                    fields = Self.parseInfo(chunk)
                }
            default:
                break
            }
            if id == "data", size == 0xFFFF_FFFF { break }   // nothing can follow data that runs to the end
            offset = body + size + (size & 1)
        }

        guard let format, let data else { throw WAVAudioFileDecoder.DecodeError.notWAV }
        switch (format.tag, format.bits) {
        case (1, 16): encoding = .int16
        case (1, 24): encoding = .int24
        case (1, 32): encoding = .int32
        case (3, 32): encoding = .float32
        case (3, 64): encoding = .float64
        default: throw WAVAudioFileDecoder.DecodeError.unsupportedFormat(formatTag: format.tag, bitsPerSample: format.bits)
        }
        let bytesPerSample = Int(format.bits / 8)
        guard format.channels > 0, format.rate > 0, format.block >= format.channels * bytesPerSample else {
            throw WAVAudioFileDecoder.DecodeError.notWAV
        }
        sampleRate = format.rate
        channelCount = format.channels
        blockAlign = format.block
        dataOffset = data.offset
        lengthFrames = Int64(data.size / UInt64(format.block))
        self.chunkFrames = max(1, chunkFrames)
        info = fields
        try handle.seek(toOffset: dataOffset)
        self.handle = handle
        ok = true
    }

    deinit {
        try? handle.close()
    }

    func read(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        let wanted = Int(min(Int64(max(0, min(frameCount, chunkFrames))), lengthFrames - framePosition))
        guard wanted > 0 else { return 0 }
        guard let bytes = try handle.read(upToCount: wanted * blockAlign) else { return 0 }
        let frames = bytes.count / blockAlign
        guard frames > 0 else { return 0 }
        let stereo = channelCount > 1
        let width = blockAlign / channelCount
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // Fast path (the common fixture and recording format): little-endian float, 4-byte aligned frames.
            if encoding == .float32, UInt32(1).littleEndian == 1, blockAlign % 4 == 0,
               Int(bitPattern: raw.baseAddress) % 4 == 0 {
                let floats = raw.baseAddress!.assumingMemoryBound(to: Float.self)
                let step = blockAlign / 4
                for frame in 0..<frames {
                    left[frame] = floats[frame * step]
                    right[frame] = stereo ? floats[frame * step + 1] : floats[frame * step]
                }
                return
            }
            for frame in 0..<frames {
                let base = frame * blockAlign
                left[frame] = sample(raw, at: base)
                right[frame] = stereo ? sample(raw, at: base + width) : left[frame]
            }
        }
        framePosition += Int64(frames)
        return frames
    }

    @inline(__always)
    private func sample(_ raw: UnsafeRawBufferPointer, at offset: Int) -> Float {
        switch encoding {
        case .int16:
            return Float(Int16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8)) / 32_768
        case .int24:
            let value = Int32(raw[offset]) | Int32(raw[offset + 1]) << 8 | Int32(raw[offset + 2]) << 16
            return Float((value << 8) >> 8) / 8_388_608
        case .int32:
            return Float(Int32(bitPattern: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)) / 2_147_483_648
        case .float32:
            return Float(bitPattern: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
        case .float64:
            return Float(Double(bitPattern: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian))
        }
    }

    /// The text fields of a `LIST` chunk of type `INFO` (`chunk` starts with "INFO").
    private static func parseInfo(_ chunk: Data) -> [String: String] {
        var fields: [String: String] = [:]
        var at = 4
        while at + 8 <= chunk.count {
            let id = chunk.ascii(at, 4)
            let size = Int(chunk.u32(at + 4))
            let start = at + 8
            guard size >= 0, start + size <= chunk.count else { break }
            let bytes = chunk.subdata(in: chunk.startIndex + start ..< chunk.startIndex + start + size)
            let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            if !text.isEmpty { fields[id] = text }
            at = start + size + (size & 1)
        }
        return fields
    }
}

private extension Data {
    func ascii(_ offset: Int, _ count: Int) -> String {
        guard offset + count <= self.count else { return "" }
        return String(decoding: self[startIndex + offset ..< startIndex + offset + count], as: UTF8.self)
    }

    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}

// MARK: - Resampling

/// Band-limited resampling with a Kaiser-windowed sinc, interpolated between 512 phases. The cut-off sits at 90 % of
/// the lower of the two Nyquist frequencies, so nothing aliases when the rate goes down and no image survives when it
/// goes up; the kernel spans `zeroCrossings` lobes of that sinc on each side (it grows when the rate goes down).
/// Passband (to about 80 % of the lower Nyquist) is flat within 0.1 dB; the stopband is about 80 dB down.
struct SincResampler {
    static let zeroCrossings = 32
    static let phases = 512
    static let kaiserBeta = 8.0
    static let cutoffShare = 0.9

    let ratio: Double
    /// Source samples on each side of the output position that the kernel reaches.
    private let halfTaps: Int
    private let table: [Float]   // (phases + 1) rows of 2 * halfTaps coefficients

    init(ratio: Double) {
        self.ratio = ratio
        let cutoff = min(1, ratio) * Self.cutoffShare          // relative to the source Nyquist
        let reach = Double(Self.zeroCrossings) / cutoff         // in source samples
        let halfTaps = Int(reach.rounded(.up))
        self.halfTaps = halfTaps
        let taps = 2 * halfTaps
        var table = [Float](repeating: 0, count: (Self.phases + 1) * taps)
        let i0Beta = Self.besselI0(Self.kaiserBeta)
        var row = [Double](repeating: 0, count: taps)
        for phase in 0...Self.phases {
            let frac = Double(phase) / Double(Self.phases)
            var sum = 0.0
            for k in 0..<taps {
                // Tap k weighs source sample i0 + k - halfTaps + 1, at distance t from the output position.
                let t = Double(k - halfTaps + 1) - frac
                let x = Double.pi * cutoff * t
                let sinc = abs(x) < 1e-12 ? 1.0 : sin(x) / x
                let r = t / reach
                let window = abs(r) >= 1 ? 0 : Self.besselI0(Self.kaiserBeta * (1 - r * r).squareRoot()) / i0Beta
                row[k] = sinc * window
                sum += row[k]
            }
            // Unity gain at DC for every phase.
            for k in 0..<taps { table[phase * taps + k] = Float(sum != 0 ? row[k] / sum : 0) }
        }
        self.table = table
    }

    /// The zeroth-order modified Bessel function of the first kind (for the Kaiser window).
    static func besselI0(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0
        let half = x / 2
        for k in 1..<50 {
            term *= (half / Double(k)) * (half / Double(k))
            sum += term
            if term < sum * 1e-17 { break }
        }
        return sum
    }

    /// Writes `frames` output samples, `stride` floats apart, from `source`.
    func resample(_ source: UnsafeBufferPointer<Float>, into out: UnsafeMutablePointer<Float>, stride: Int, frames: Int) {
        let halfTaps = self.halfTaps
        let taps = 2 * halfTaps
        let count = source.count
        guard let src = source.baseAddress else {
            for j in 0..<frames { out[j * stride] = 0 }
            return
        }
        table.withUnsafeBufferPointer { table in
            let coefficients = table.baseAddress!
            for j in 0..<frames {
                let position = Double(j) / ratio
                let i0 = Int(position.rounded(.down))
                let phaseIndex = (position - Double(i0)) * Double(Self.phases)
                let p = min(Self.phases - 1, Int(phaseIndex))
                let blend = Float(phaseIndex - Double(p))
                let rowA = coefficients + p * taps, rowB = coefficients + (p + 1) * taps
                let first = i0 - halfTaps + 1
                let kStart = max(0, -first), kEnd = min(taps, count - first)
                var acc: Float = 0
                if kStart < kEnd {
                    for k in kStart..<kEnd {
                        let h = rowA[k] + (rowB[k] - rowA[k]) * blend
                        acc += src[first + k] * h
                    }
                }
                out[j * stride] = acc
            }
        }
    }
}
