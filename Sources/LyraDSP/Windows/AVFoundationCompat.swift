#if !canImport(AVFoundation)
import Foundation
import CLyraWinAudio

// Windows stand-in for the slice of AVFoundation that MixRecorder, AnalysisService, the tests and the
// non-decoding parts of LocalDeckPlayer use: formats, PCM buffers and `AVAudioFile`. Compiles to nothing
// on macOS.
//
// - Writing produces RIFF/WAVE (integer PCM or IEEE float; WAVE_FORMAT_EXTENSIBLE above two channels),
//   promoted to RF64 when the data outgrows 4 GB (about 3.1 hours of 48 kHz stereo float).
// - Reading parses WAV and RF64 (PCM 8/16/24/32, float 32/64) directly with an exact `length`; any other file goes
//   through the Media Foundation decoder in the C layer, opened at the file's own rate so nothing is
//   resampled, and is read lazily.
// - The processing format is float32, deinterleaved unless asked otherwise (Apple's semantics).

public typealias AVAudioFrameCount = UInt32
public typealias AVAudioFramePosition = Int64
public typealias AVAudioChannelCount = UInt32

public let AVFormatIDKey = "AVFormatIDKey"
public let AVSampleRateKey = "AVSampleRateKey"
public let AVNumberOfChannelsKey = "AVNumberOfChannelsKey"
public let AVLinearPCMBitDepthKey = "AVLinearPCMBitDepthKey"
public let AVLinearPCMIsFloatKey = "AVLinearPCMIsFloatKey"
public let AVLinearPCMIsBigEndianKey = "AVLinearPCMIsBigEndianKey"
public let AVLinearPCMIsNonInterleaved = "AVLinearPCMIsNonInterleaved"

public typealias AudioFormatID = UInt32
public let kAudioFormatLinearPCM: AudioFormatID = 0x6C70_636D // 'lpcm'
public let kAudioFormatUnsupportedDataFormatError: OSStatus = 0x666D_743F // 'fmt?'
public let kAudioFileStreamError_UnsupportedFileType: OSStatus = 0x7479_703F // 'typ?'
public let NSOSStatusErrorDomain = "NSOSStatusErrorDomain"

private func osStatusError(_ status: OSStatus, _ message: String) -> NSError {
    NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: message])
}

// MARK: - AVAudioFormat

public enum AVAudioCommonFormat: UInt, Sendable {
    case otherFormat = 0
    case pcmFormatFloat32 = 1
    case pcmFormatFloat64 = 2
    case pcmFormatInt16 = 3
    case pcmFormatInt32 = 4
}

public final class AVAudioFormat: @unchecked Sendable {
    public let sampleRate: Double
    public let channelCount: AVAudioChannelCount
    public let isInterleaved: Bool
    public let commonFormat: AVAudioCommonFormat
    fileprivate let bitsPerSample: Int
    fileprivate let isFloat: Bool

    fileprivate init(bits: Int, isFloat: Bool, sampleRate: Double, channels: Int, interleaved: Bool) {
        self.sampleRate = sampleRate
        self.channelCount = AVAudioChannelCount(channels)
        self.isInterleaved = interleaved
        self.bitsPerSample = bits
        self.isFloat = isFloat
        switch (isFloat, bits) {
        case (true, 32): commonFormat = .pcmFormatFloat32
        case (true, 64): commonFormat = .pcmFormatFloat64
        case (false, 16): commonFormat = .pcmFormatInt16
        case (false, 32): commonFormat = .pcmFormatInt32
        default: commonFormat = .otherFormat
        }
    }

    public init?(commonFormat: AVAudioCommonFormat, sampleRate: Double, channels: AVAudioChannelCount, interleaved: Bool) {
        guard sampleRate > 0, channels > 0 else { return nil }
        let layout: (bits: Int, isFloat: Bool)
        switch commonFormat {
        case .pcmFormatFloat32: layout = (32, true)
        case .pcmFormatFloat64: layout = (64, true)
        case .pcmFormatInt16: layout = (16, false)
        case .pcmFormatInt32: layout = (32, false)
        case .otherFormat: return nil
        }
        self.sampleRate = sampleRate
        self.channelCount = channels
        self.isInterleaved = interleaved
        self.bitsPerSample = layout.bits
        self.isFloat = layout.isFloat
        self.commonFormat = commonFormat
    }

    /// Float32, deinterleaved.
    public convenience init?(standardFormatWithSampleRate sampleRate: Double, channels: AVAudioChannelCount) {
        self.init(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false)
    }

    public var isStandard: Bool { commonFormat == .pcmFormatFloat32 && !isInterleaved }

    public var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channelCount),
            AVLinearPCMBitDepthKey: bitsPerSample,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !isInterleaved
        ]
    }
}

// MARK: - AVAudioPCMBuffer

/// Float32 PCM. An interleaved format exposes one channel pointer holding the interleaved samples (like
/// Apple); a deinterleaved one exposes one pointer per channel.
public final class AVAudioPCMBuffer: @unchecked Sendable {
    public let format: AVAudioFormat
    public let frameCapacity: AVAudioFrameCount
    private var length: AVAudioFrameCount = 0
    private let storage: UnsafeMutablePointer<Float>
    private let channelPointers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>

    public init?(pcmFormat format: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        guard format.commonFormat == .pcmFormatFloat32 else { return nil }
        self.format = format
        self.frameCapacity = frameCapacity
        let channels = Int(format.channelCount)
        let samples = max(1, Int(frameCapacity) * channels)
        storage = UnsafeMutablePointer<Float>.allocate(capacity: samples)
        storage.initialize(repeating: 0, count: samples)
        let pointerCount = format.isInterleaved ? 1 : channels
        channelPointers = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: pointerCount)
        for index in 0..<pointerCount {
            (channelPointers + index).initialize(to: storage + (format.isInterleaved ? 0 : index * Int(frameCapacity)))
        }
    }

    deinit {
        storage.deallocate()
        channelPointers.deallocate()
    }

    public var frameLength: AVAudioFrameCount {
        get { length }
        set { length = min(newValue, frameCapacity) }
    }

    public var stride: Int { format.isInterleaved ? Int(format.channelCount) : 1 }

    public var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? {
        UnsafePointer(channelPointers)
    }
}

// MARK: - AVAudioFile

public final class AVAudioFile {
    public let url: URL
    public let processingFormat: AVAudioFormat
    public let fileFormat: AVAudioFormat

    private var source: FrameSource?
    private var writer: WAVWriter?
    private var position: Int64 = 0

    /// Frames in the file (for a file being written: frames written so far).
    public var length: AVAudioFramePosition { writer?.framesWritten ?? source?.length ?? 0 }

    public var framePosition: AVAudioFramePosition {
        get { position }
        set { position = max(0, newValue) }
    }

    // Reading

    public convenience init(forReading fileURL: URL) throws {
        try self.init(forReading: fileURL, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    public init(forReading fileURL: URL, commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        guard commonFormat == .pcmFormatFloat32 else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: only float32 processing is supported")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: fileURL])
        }
        let opened = try openFrameSource(fileURL)
        url = fileURL
        source = opened
        fileFormat = opened.fileFormat
        guard let processing = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: opened.fileFormat.sampleRate,
                                             channels: opened.fileFormat.channelCount, interleaved: interleaved) else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: bad format")
        }
        processingFormat = processing
    }

    // Writing

    public convenience init(forWriting fileURL: URL, settings: [String: Any]) throws {
        try self.init(forWriting: fileURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    public init(forWriting fileURL: URL, settings: [String: Any], commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        guard commonFormat == .pcmFormatFloat32 else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: only float32 processing is supported")
        }
        func number(_ key: String) -> Double? {
            switch settings[key] {
            case let v as Double: return v
            case let v as Float: return Double(v)
            case let v as Int: return Double(v)
            case let v as UInt32: return Double(v)
            case let v as Int32: return Double(v)
            case let v as Bool: return v ? 1 : 0
            case let v as NSNumber: return v.doubleValue
            default: return nil
            }
        }
        if let id = number(AVFormatIDKey), UInt32(exactly: id) != kAudioFormatLinearPCM {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: only linear PCM (WAV) can be written")
        }
        guard let rate = number(AVSampleRateKey), rate > 0, let channelValue = number(AVNumberOfChannelsKey), channelValue >= 1 else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: settings need a sample rate and channel count")
        }
        if (number(AVLinearPCMIsBigEndianKey) ?? 0) != 0 {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: big-endian PCM is not supported in WAV")
        }
        let channels = Int(channelValue)
        let isFloat = (number(AVLinearPCMIsFloatKey) ?? 0) != 0
        let bits = Int(number(AVLinearPCMBitDepthKey) ?? (isFloat ? 32 : 16))
        let validBits: Bool = isFloat ? (bits == 32 || bits == 64) : (bits == 16 || bits == 24 || bits == 32)
        guard validBits else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: unsupported bit depth \(bits)")
        }
        let file = AVAudioFormat(bits: bits, isFloat: isFloat, sampleRate: rate, channels: channels, interleaved: true)
        guard let processing = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                             channels: AVAudioChannelCount(channels), interleaved: interleaved) else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: bad format")
        }
        writer = try WAVWriter(url: fileURL, sampleRate: Int(rate.rounded()), channels: channels, bits: bits, isFloat: isFloat)
        url = fileURL
        fileFormat = file
        processingFormat = processing
    }

    deinit {
        writer?.finalize()
    }

    /// Finalises a file opened for writing (patches the WAV sizes and closes the handle); later writes throw.
    public func close() {
        writer?.finalize()
    }

    public func read(into buffer: AVAudioPCMBuffer) throws {
        try read(into: buffer, frameCount: buffer.frameCapacity)
    }

    /// Reads up to `frameCount` frames at `framePosition` and advances it. Throws at or past the end of the
    /// file (like Apple's), and when `frameCount` exceeds the buffer's capacity or its format differs.
    public func read(into buffer: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws {
        guard let source else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: not open for reading")
        }
        guard frameCount <= buffer.frameCapacity, buffer.format.channelCount == processingFormat.channelCount,
              buffer.format.isInterleaved == processingFormat.isInterleaved else {
            throw osStatusError(-50, "AVAudioFile: buffer does not match the file's processing format")
        }
        guard position < source.length else {
            throw osStatusError(-50, "AVAudioFile: read past the end of the file")
        }
        let channels = Int(processingFormat.channelCount)
        let wanted = Int(min(Int64(frameCount), source.length - position))
        var interleaved = [Float](repeating: 0, count: wanted * channels)
        let got = try interleaved.withUnsafeMutableBufferPointer {
            try source.readFrames(at: position, count: wanted, into: $0.baseAddress!)
        }
        guard let data = buffer.floatChannelData else { return }
        if buffer.format.isInterleaved {
            data[0].update(from: interleaved, count: got * channels)
        } else {
            for channel in 0..<channels {
                let destination = data[channel]
                for frame in 0..<got { destination[frame] = interleaved[frame * channels + channel] }
            }
        }
        buffer.frameLength = AVAudioFrameCount(got)
        position += Int64(got)
    }

    public func write(from buffer: AVAudioPCMBuffer) throws {
        guard let writer else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "AVAudioFile: not open for writing")
        }
        guard buffer.format.channelCount == processingFormat.channelCount, let data = buffer.floatChannelData else {
            throw osStatusError(-50, "AVAudioFile: buffer does not match the file's processing format")
        }
        try writer.write(data: data, frames: Int(buffer.frameLength), interleaved: buffer.format.isInterleaved)
        position = writer.framesWritten
    }
}

// MARK: - Frame sources (reading)

private protocol FrameSource: AnyObject {
    var fileFormat: AVAudioFormat { get }
    var length: Int64 { get }
    /// Reads up to `count` frames starting at `position` as interleaved float32 (`fileFormat.channelCount`
    /// channels); returns the frames delivered (fewer only if the data ends early).
    func readFrames(at position: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws -> Int
}

private func openFrameSource(_ url: URL) throws -> FrameSource {
    if let wav = try? WAVSource(url: url) { return wav }
    return try DecoderSource(url: url)
}

private final class WAVSource: FrameSource {
    let fileFormat: AVAudioFormat
    let length: Int64
    private let handle: FileHandle
    private let dataOffset: UInt64
    private let channels: Int
    private let bits: Int
    private let isFloat: Bool
    private let blockAlign: Int

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        self.handle = handle
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        func bytes(_ count: Int) throws -> Data {
            guard let data = try handle.read(upToCount: count), data.count == count else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
        func u16(_ d: Data, _ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ d: Data, _ o: Int) -> UInt32 { UInt32(u16(d, o)) | UInt32(u16(d, o + 2)) << 16 }

        let riff = try bytes(12)
        let magic = String(decoding: riff.prefix(4), as: UTF8.self)
        guard magic == "RIFF" || magic == "RF64",
              String(decoding: riff.suffix(4), as: UTF8.self) == "WAVE" else { throw CocoaError(.fileReadCorruptFile) }
        var ds64DataBytes: UInt64?

        var tag = 0, channels = 0, rate = 0, bits = 0, blockAlign = 0
        var haveFormat = false
        var dataOffset: UInt64 = 0
        var dataBytes: UInt64 = 0
        var position: UInt64 = 12
        while position + 8 <= fileSize {
            try handle.seek(toOffset: position)
            let header = try bytes(8)
            let id = String(decoding: header.prefix(4), as: UTF8.self)
            let size = UInt64(u32(header, 4))
            if id == "ds64" {
                // RF64: the 64-bit sizes (riff, data, sample count) that the 32-bit fields could not hold.
                let ds = try bytes(Int(min(size, 24)))
                if ds.count >= 16 { ds64DataBytes = UInt64(u32(ds, 8)) | UInt64(u32(ds, 12)) << 32 }
            } else if id == "fmt " {
                let fmt = try bytes(Int(min(size, 40)))
                guard fmt.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
                tag = u16(fmt, 0); channels = u16(fmt, 2); rate = Int(u32(fmt, 4))
                blockAlign = u16(fmt, 12); bits = u16(fmt, 14)
                if tag == 0xFFFE, fmt.count >= 26 { tag = u16(fmt, 24) } // EXTENSIBLE: sub-format's leading tag
                haveFormat = true
            } else if id == "data" {
                guard haveFormat else { throw CocoaError(.fileReadCorruptFile) }
                dataOffset = position + 8
                let remaining = fileSize - dataOffset
                // 0 or 0xFFFFFFFF: an unfinalised or streamed header; the data runs to the end of the file
                // (0xFFFFFFFF in an RF64 file means "see ds64").
                if size == 0xFFFF_FFFF, let ds64DataBytes {
                    dataBytes = min(ds64DataBytes, remaining)
                } else {
                    dataBytes = (size == 0 || size == 0xFFFF_FFFF || size > remaining) ? remaining : size
                }
                break
            }
            position += 8 + size + (size & 1)
        }
        guard haveFormat, dataOffset > 0, channels > 0, rate > 0, blockAlign > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let isFloat = tag == 3
        let supported = (tag == 1 && [8, 16, 24, 32].contains(bits)) || (tag == 3 && (bits == 32 || bits == 64))
        guard supported, blockAlign == channels * bits / 8 else {
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "WAV encoding not handled directly")
        }
        self.channels = channels
        self.bits = bits
        self.isFloat = isFloat
        self.blockAlign = blockAlign
        self.dataOffset = dataOffset
        self.length = Int64(dataBytes / UInt64(blockAlign))
        self.fileFormat = AVAudioFormat(bits: bits, isFloat: isFloat, sampleRate: Double(rate), channels: channels, interleaved: true)
    }

    deinit { try? handle.close() }

    func readFrames(at position: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws -> Int {
        let frames = Int(min(Int64(count), length - position))
        guard frames > 0 else { return 0 }
        try handle.seek(toOffset: dataOffset + UInt64(position) * UInt64(blockAlign))
        guard let data = try handle.read(upToCount: frames * blockAlign) else { return 0 }
        let got = data.count / blockAlign
        let samples = got * channels
        data.withUnsafeBytes { raw in
            switch (isFloat, bits) {
            case (true, 32):
                for i in 0..<samples { out[i] = raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self) }
            case (true, _):
                for i in 0..<samples { out[i] = Float(raw.loadUnaligned(fromByteOffset: i * 8, as: Double.self)) }
            case (false, 8):
                for i in 0..<samples { out[i] = (Float(raw[i]) - 128) / 128 }
            case (false, 16):
                for i in 0..<samples { out[i] = Float(raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768 }
            case (false, 24):
                for i in 0..<samples {
                    let v = Int32(raw[i * 3]) | Int32(raw[i * 3 + 1]) << 8 | Int32(Int8(bitPattern: raw[i * 3 + 2])) << 16
                    out[i] = Float(v) / 8_388_608
                }
            default:
                for i in 0..<samples { out[i] = Float(raw.loadUnaligned(fromByteOffset: i * 4, as: Int32.self)) / 2_147_483_648 }
            }
        }
        return got
    }
}

/// Any other file, decoded by the C layer at the file's own sample rate (so nothing is resampled), lazily.
///
/// Length: Media Foundation reports a duration, not a frame count, so `length` starts as an estimate --
/// exact when the container declares the original length (MP3 LAME tag, MP4 iTunSMPB / edit list; the C
/// layer then also trims encoder priming and padding), otherwise duration x rate. Decode-to-end probing is
/// avoided; instead the estimate is corrected where it is first contradicted, so `read` always stops
/// exactly at the real end of the stream:
/// - the stream ends before the estimate: `length` shrinks to the frames actually delivered;
/// - the stream continues past the estimate: when a read reaches the estimated end, the remaining frames
///   are decoded into a small tail buffer and appended to `length` (no truncation).
/// Channels: mono stays mono, anything wider is mixed down to stereo by Media Foundation (the engine is
/// stereo); `fileFormat.channelCount` is therefore at most 2.
private final class DecoderSource: FrameSource {
    let fileFormat: AVAudioFormat
    private(set) var length: Int64 = 0
    private let url: URL
    private let rate: UInt32
    private let channels: Int
    private var decoder: OpaquePointer?
    private var decoded: Int64 = 0
    private var stereo: [Float] = []
    /// `true` when the container declared the exact length (the estimate is not refined by a tail probe).
    private var lengthIsExact = false
    /// Frames beyond the estimated length (interleaved in the file's channel count); valid once `tailStart >= 0`.
    private var tail: [Float] = []
    /// Where the tail starts (= the end of the decoder-served region); -1 until the stream's end was located.
    private var tailStart: Int64 = -1

    init(url: URL) throws {
        self.url = url
        var hr: Int32 = 0
        // One open: the decoder is created at the file's own rate, which we learn from it.
        guard let first = lyraWithWidePath(url, { lyra_decoder_open_native_rate($0, &hr) }) else {
            throw lyraWinAudioError("Cannot decode \(url.lastPathComponent)", hresult: hr)
        }
        var sourceRate: UInt32 = 0, sourceChannels: UInt32 = 0
        var duration: Int64 = 0
        lyra_decoder_source_info(first, &sourceRate, &sourceChannels, &duration)
        rate = sourceRate > 0 ? sourceRate : 48_000
        channels = Int(min(max(sourceChannels, 1), 2))
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                         channels: AVAudioChannelCount(channels), interleaved: true) else {
            lyra_decoder_close(first)
            throw osStatusError(kAudioFormatUnsupportedDataFormatError, "bad format")
        }
        fileFormat = format
        decoder = first
        let exact = lyra_decoder_exact_frames(first)
        if exact >= 0 {
            length = exact
            lengthIsExact = true
        } else if duration > 0 {
            length = Int64((Double(duration) / 1e7 * Double(rate)).rounded())
        } else {
            // Unknown duration: count the frames with a throwaway pass.
            var total: Int64 = 0
            while true {
                let n = try pull(65_536)
                if n == 0 { break }
                total += Int64(n)
            }
            length = total
            tailStart = total
            try reopen()
        }
    }

    deinit {
        if let decoder { lyra_decoder_close(decoder) }
    }

    private func reopen() throws {
        if let decoder { lyra_decoder_close(decoder) }
        decoder = nil
        decoded = 0
        var hr: Int32 = 0
        guard let opened = lyraWithWidePath(url, { lyra_decoder_open($0, rate, &hr) }) else {
            throw lyraWinAudioError("Cannot decode \(url.lastPathComponent)", hresult: hr)
        }
        decoder = opened
    }

    /// Decodes up to `frames` stereo frames into `stereo`; returns the count (0 at the end of the stream).
    private func pull(_ frames: Int) throws -> Int {
        guard let decoder else { return 0 }
        if stereo.count < frames * 2 { stereo = [Float](repeating: 0, count: frames * 2) }
        let n = stereo.withUnsafeMutableBufferPointer { lyra_decoder_read(decoder, $0.baseAddress!, Int64(frames)) }
        if n < 0 { throw lyraWinAudioError("Decoding \(url.lastPathComponent) failed", hresult: Int32(truncatingIfNeeded: n)) }
        decoded += n
        return Int(n)
    }

    /// Copies the first `n` frames of `stereo` to `out` in the file's channel count.
    private func copyPulled(_ n: Int, to out: UnsafeMutablePointer<Float>) {
        if channels == 2 {
            out.update(from: stereo, count: n * 2)
        } else {
            for i in 0..<n { out[i] = stereo[i * 2] }
        }
    }

    /// The stream ended after `frames` frames: that is the real length.
    private func endLocated(at frames: Int64) {
        length = frames
        tailStart = frames
        tail = []
    }

    /// Called when the decoder has delivered exactly the estimated length: decodes whatever is left into
    /// `tail` and extends `length` to the true end.
    private func locateEnd() throws {
        tailStart = length
        var extra: [Float] = []
        while true {
            let n = try pull(16_384)
            if n == 0 { break }
            if channels == 2 {
                extra.append(contentsOf: stereo[0..<(n * 2)])
            } else {
                for i in 0..<n { extra.append(stereo[i * 2]) }
            }
        }
        tail = extra
        length += Int64(extra.count / channels)
    }

    func readFrames(at position: Int64, count: Int, into out: UnsafeMutablePointer<Float>) throws -> Int {
        var done = 0
        // 1. The part of the file the decoder stream serves (everything before the tail).
        let decoderEnd = tailStart >= 0 ? tailStart : Int64.max
        if position < decoderEnd {
            if position < decoded { try reopen() }
            while decoded < position {
                let n = try pull(Int(min(position - decoded, 65_536)))
                if n == 0 { endLocated(at: decoded); return 0 } // the stream ended before the estimate
            }
            let fromDecoder = decoderEnd == Int64.max ? count : Int(min(Int64(count), decoderEnd - position))
            while done < fromDecoder {
                let n = try pull(fromDecoder - done)
                if n == 0 { endLocated(at: decoded); break }
                copyPulled(n, to: out + done * channels)
                done += n
            }
            if tailStart < 0, !lengthIsExact, position + Int64(done) >= length { try locateEnd() }
        }
        // 2. Frames past the estimate, decoded earlier by locateEnd().
        if done < count, tailStart >= 0 {
            let tailPosition = Int(position + Int64(done) - tailStart)
            let available = tail.count / channels - tailPosition
            if tailPosition >= 0, available > 0 {
                let n = min(count - done, available)
                (out + done * channels).update(from: Array(tail[(tailPosition * channels)..<((tailPosition + n) * channels)]),
                                               count: n * channels)
                done += n
            }
        }
        return done
    }
}

// MARK: - WAV writer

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
private final class WAVWriter {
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

    func write(data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int, interleaved: Bool) throws {
        guard frames > 0 else { return }
        let bytesPerSample = bits / 8
        var out = Data(count: frames * channels * bytesPerSample)
        out.withUnsafeMutableBytes { raw in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let x = interleaved ? data[0][frame * channels + channel] : data[channel][frame]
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
