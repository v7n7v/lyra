import Foundation
@testable import LyraDSPCore

/// Writes WAV test fixtures in pure Swift (no AVFoundation, so the tests can run on every system). Core's tests read
/// them back with `WAVAudioFileDecoder`.
enum WAVFixtureWriter {
    enum Encoding {
        /// IEEE float, 32 bit (what the Mac tests used to write with AVAudioFile).
        case float32
        /// Integer PCM, 16 bit.
        case int16
        /// Integer PCM, 24 bit.
        case int24
    }

    /// Writes `channels` (all the same length; one array per channel) at `sampleRate` to `url`.
    static func write(_ channels: [[Float]], sampleRate: Double, to url: URL, encoding: Encoding = .float32) throws {
        try data(channels, sampleRate: sampleRate, encoding: encoding).write(to: url)
    }

    /// Writes the same samples to both channels of a stereo file.
    static func writeStereo(mono: [Float], sampleRate: Double, to url: URL, encoding: Encoding = .float32) throws {
        try write([mono, mono], sampleRate: sampleRate, to: url, encoding: encoding)
    }

    /// Writes a stereo file whose sample at (`channel`, `frame`) is `sample(channel, frame)`, asked channel by channel
    /// (every frame of the left channel, then the right), as the AVAudioPCMBuffer fills the tests used to do.
    static func write(frames: Int, sampleRate: Double, to url: URL, _ sample: (Int, Int) -> Float) throws {
        var channels = [[Float]](repeating: [Float](repeating: 0, count: frames), count: 2)
        for channel in 0..<2 {
            for frame in 0..<frames { channels[channel][frame] = sample(channel, frame) }
        }
        try write(channels, sampleRate: sampleRate, to: url)
    }

    /// The bytes of the file.
    static func data(_ channels: [[Float]], sampleRate: Double, encoding: Encoding = .float32) -> Data {
        let channelCount = max(1, channels.count)
        let frames = channels.first?.count ?? 0
        let bytesPerSample: Int
        let formatTag: UInt16
        switch encoding {
        case .float32: bytesPerSample = 4; formatTag = 3
        case .int16: bytesPerSample = 2; formatTag = 1
        case .int24: bytesPerSample = 3; formatTag = 1
        }
        let blockAlign = channelCount * bytesPerSample
        let dataSize = frames * blockAlign

        var out = Data()
        out.reserveCapacity(44 + dataSize)
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataSize))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(formatTag); u16(UInt16(channelCount)); u32(UInt32(sampleRate))
        u32(UInt32(Int(sampleRate) * blockAlign)); u16(UInt16(blockAlign)); u16(UInt16(bytesPerSample * 8))
        out.append(contentsOf: Array("data".utf8)); u32(UInt32(dataSize))

        var body = [UInt8](repeating: 0, count: dataSize)
        var at = 0
        for frame in 0..<frames {
            for channel in 0..<channelCount {
                let value = channels.isEmpty ? 0 : channels[channel][frame]
                switch encoding {
                case .float32:
                    let bits = value.bitPattern.littleEndian
                    withUnsafeBytes(of: bits) { for b in $0 { body[at] = b; at += 1 } }
                case .int16:
                    let v = Int16(max(-32768, min(32767, (Double(value) * 32768).rounded())))
                    withUnsafeBytes(of: v.littleEndian) { for b in $0 { body[at] = b; at += 1 } }
                case .int24:
                    let v = Int32(max(-8_388_608, min(8_388_607, (Double(value) * 8_388_608).rounded())))
                    body[at] = UInt8(truncatingIfNeeded: v)
                    body[at + 1] = UInt8(truncatingIfNeeded: v >> 8)
                    body[at + 2] = UInt8(truncatingIfNeeded: v >> 16)
                    at += 3
                }
            }
        }
        out.append(contentsOf: body)
        return out
    }
}

/// A `RecordingFileWriter` for tests: 32-bit float stereo WAV, the header finished on `close()`. `beforeWrite` runs
/// before every chunk (tests make it throw to stand in for a full disk).
final class WAVRecordingFileWriter: RecordingFileWriter, @unchecked Sendable {
    private let beforeWrite: (@Sendable () throws -> Void)?

    init(beforeWrite: (@Sendable () throws -> Void)? = nil) {
        self.beforeWrite = beforeWrite
    }

    func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        let file = WAVRecordingFile(handle: handle, sampleRate: sampleRate, beforeWrite: beforeWrite)
        try file.writeHeader()
        return file
    }
}

final class WAVRecordingFile: RecordingFile {
    private let handle: FileHandle
    private let sampleRate: Double
    private let beforeWrite: (@Sendable () throws -> Void)?
    private var frames = 0
    private var closed = false

    init(handle: FileHandle, sampleRate: Double, beforeWrite: (@Sendable () throws -> Void)?) {
        self.handle = handle
        self.sampleRate = sampleRate
        self.beforeWrite = beforeWrite
    }

    func writeHeader() throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WAVFixtureWriter.data([[], []], sampleRate: sampleRate).prefix(36))
        var tail = Data(Array("data".utf8))
        withUnsafeBytes(of: UInt32(frames * 8).littleEndian) { tail.append(contentsOf: $0) }
        try handle.write(contentsOf: tail)
        // RIFF size
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: withUnsafeBytes(of: UInt32(36 + frames * 8).littleEndian) { Data($0) })
        try handle.seekToEnd()
    }

    func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws {
        try beforeWrite?()
        try handle.write(contentsOf: Data(bytes: samples, count: frameCount * 2 * MemoryLayout<Float>.size))
        frames += frameCount
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? writeHeader()
        try? handle.close()
    }
}
