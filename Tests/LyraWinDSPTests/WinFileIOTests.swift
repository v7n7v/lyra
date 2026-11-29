#if os(Windows)
import XCTest
import WinSDK
import CLyraWinAudio
import CLyraWinAudioTestSupport
@testable import LyraDSP

private func tempURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wintest-\(UUID().uuidString)-\(name)")
}

private func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

private func u32(_ d: Data, _ o: Int) -> UInt64 {
    UInt64(d[o]) | UInt64(d[o + 1]) << 8 | UInt64(d[o + 2]) << 16 | UInt64(d[o + 3]) << 24
}

private func u64(_ d: Data, _ o: Int) -> UInt64 { u32(d, o) | u32(d, o + 4) << 32 }

private func tag(_ d: Data, _ o: Int) -> String { String(decoding: d[o..<(o + 4)], as: UTF8.self) }

private func ramp(_ frames: Int, channels: Int, format: AVAudioFormat) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<channels {
        for frame in 0..<frames {
            let value = Float(frame % 1000) / 1000 - 0.5 + Float(channel) * 0.001
            if format.isInterleaved { buffer.floatChannelData![0][frame * channels + channel] = value } else { buffer.floatChannelData![channel][frame] = value }
        }
    }
    return buffer
}

// MARK: - WAV / RF64 writing

final class WinWAVWriterTests: XCTestCase {

    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!

    override func tearDown() {
        lyraWAVRF64ThresholdForTesting = nil
        lyraWAVPatchIntervalFramesForTesting = nil
        super.tearDown()
    }

    func testSmallFloatFileIsPlainRIFFWithAJunkPlaceholderFmtAndFact() throws {
        let url = tempURL("small.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: ramp(1000, channels: 2, format: format))
        file.close()

        let raw = try Data(contentsOf: url)
        XCTAssertEqual(tag(raw, 0), "RIFF")
        XCTAssertEqual(u32(raw, 4), UInt64(raw.count - 8), "RIFF size covers the file")
        XCTAssertEqual(tag(raw, 8), "WAVE")
        XCTAssertEqual(tag(raw, 12), "JUNK")
        XCTAssertEqual(u32(raw, 16), 28)
        XCTAssertEqual(tag(raw, 48), "fmt ")
        XCTAssertEqual(u32(raw, 52), 18, "float uses the 18-byte fmt with cbSize")
        XCTAssertEqual(u16(raw, 56), 3, "IEEE float")
        XCTAssertEqual(u16(raw, 72), 0, "cbSize")
        XCTAssertEqual(tag(raw, 74), "fact")
        XCTAssertEqual(u32(raw, 78), 4)
        XCTAssertEqual(u32(raw, 82), 1000, "fact sample count")
        XCTAssertEqual(tag(raw, 86), "data")
        XCTAssertEqual(u32(raw, 90), 8000)
        XCTAssertEqual(raw.count, 94 + 8000)

        let back = try AVAudioFile(forReading: url)
        XCTAssertEqual(back.length, 1000)
        XCTAssertEqual(back.fileFormat.commonFormat, .pcmFormatFloat32)
    }

    private func u16(_ d: Data, _ o: Int) -> UInt64 { UInt64(d[o]) | UInt64(d[o + 1]) << 8 }

    func testIntegerPCMKeepsThe16ByteFmtAndHasNoFactChunk() throws {
        let url = tempURL("i16.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: ramp(500, channels: 2, format: file.processingFormat))
        file.close()
        let raw = try Data(contentsOf: url)
        XCTAssertEqual(tag(raw, 48), "fmt ")
        XCTAssertEqual(u32(raw, 52), 16)
        XCTAssertEqual(tag(raw, 72), "data")
        XCTAssertEqual(u32(raw, 76), 2000)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 500)
    }

    func testDataBeyondTheLimitBecomesRF64AndReadsBackExactly() throws {
        lyraWAVRF64ThresholdForTesting = 4000 // bytes of audio; the real limit is ~4 GB
        let url = tempURL("big.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = 3000 // 24 000 bytes of float stereo
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let source = ramp(frames, channels: 2, format: format)
        try file.write(from: source)
        file.close()

        let raw = try Data(contentsOf: url)
        XCTAssertEqual(tag(raw, 0), "RF64")
        XCTAssertEqual(u32(raw, 4), 0xFFFF_FFFF)
        XCTAssertEqual(tag(raw, 12), "ds64")
        XCTAssertEqual(u32(raw, 16), 28)
        XCTAssertEqual(u64(raw, 20), UInt64(raw.count - 8), "ds64 riff size")
        XCTAssertEqual(u64(raw, 28), 24_000, "ds64 data size")
        XCTAssertEqual(u64(raw, 36), UInt64(frames), "ds64 sample count")
        XCTAssertEqual(tag(raw, 86), "data")
        XCTAssertEqual(u32(raw, 90), 0xFFFF_FFFF, "data size defers to ds64")
        XCTAssertEqual(u32(raw, 82), 0xFFFF_FFFF, "fact defers to ds64")

        let back = try AVAudioFile(forReading: url)
        XCTAssertEqual(back.length, Int64(frames))
        let into = AVAudioPCMBuffer(pcmFormat: back.processingFormat, frameCapacity: 4096)!
        var position = 0
        while position < frames {
            try back.read(into: into)
            for channel in 0..<2 {
                for frame in stride(from: 0, to: Int(into.frameLength), by: 211) {
                    XCTAssertEqual(into.floatChannelData![channel][frame], source.floatChannelData![channel][position + frame])
                }
            }
            position += Int(into.frameLength)
        }
        XCTAssertEqual(position, frames)
    }

    func testPeriodicHeaderRefreshLeavesAPlayableFileAfterACrash() throws {
        lyraWAVPatchIntervalFramesForTesting = 1000
        let url = tempURL("crash.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        for _ in 0..<5 { try file.write(from: ramp(500, channels: 2, format: format)) } // 2500 frames, never closed
        // The writer is still open (a crash): the header was refreshed at 1000 and 2000 frames.
        let snapshot = tempURL("crash-copy.wav")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        try FileManager.default.copyItem(at: url, to: snapshot)
        let recovered = try AVAudioFile(forReading: snapshot)
        XCTAssertEqual(recovered.length, 2000, "plays up to the last refresh")
        file.close()
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 2500, "an orderly close makes it exact")
    }

    func testPeriodicRefreshPromotesToRF64BeforeACrash() throws {
        lyraWAVRF64ThresholdForTesting = 4000
        lyraWAVPatchIntervalFramesForTesting = 500
        let url = tempURL("crash64.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        for _ in 0..<6 { try file.write(from: ramp(500, channels: 2, format: format)) } // 3000 frames
        let snapshot = tempURL("crash64-copy.wav")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        try FileManager.default.copyItem(at: url, to: snapshot)
        let raw = try Data(contentsOf: snapshot)
        XCTAssertEqual(tag(raw, 0), "RF64", "already promoted by a periodic refresh")
        XCTAssertEqual(try AVAudioFile(forReading: snapshot).length, 3000)
        file.close()
    }

    func testOddByteCountsArePaddedToAWord() throws {
        let url = tempURL("odd.wav")
        defer { try? FileManager.default.removeItem(at: url) }
        // 8-bit mono is not writable here; 24-bit mono with an odd frame count gives an odd data size.
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000.0, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: ramp(101, channels: 1, format: file.processingFormat)) // 303 bytes
        file.close()
        let raw = try Data(contentsOf: url)
        XCTAssertEqual(raw.count % 2, 0)
        XCTAssertEqual(u32(raw, 4), UInt64(raw.count - 8))
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 101)
    }
}

// MARK: - Decoder-backed files

private func decoderFrameCount(_ path: String) -> Int64 {
    var hr: Int32 = 0
    guard let decoder = wide(path).withUnsafeBufferPointer({ lyra_decoder_open_native_rate($0.baseAddress, &hr) }) else { return -1 }
    defer { lyra_decoder_close(decoder) }
    var buffer = [Float](repeating: 0, count: 2 * 4096)
    var total: Int64 = 0
    while true {
        let n = lyra_decoder_read(decoder, &buffer, 4096)
        if n <= 0 { break }
        total += n
    }
    return total
}

final class WinDecoderFileTests: XCTestCase {

    /// Reads a whole file with `AVAudioFile` the way a caller loops (until `framePosition` reaches `length`).
    private func readAll(_ file: AVAudioFile) throws -> Int {
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3000)!
        var total = 0
        var iterations = 0
        while file.framePosition < file.length {
            iterations += 1
            XCTAssertLessThan(iterations, 10_000, "read loop is not advancing")
            if iterations >= 10_000 { break }
            try file.read(into: buffer)
            total += Int(buffer.frameLength)
        }
        return total
    }

    private func encodeAAC(in dir: URL, frames: Int = 96000) throws -> URL {
        let wav = dir.appendingPathComponent("in.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
        let file = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000.0,
                                                               AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: ramp(frames, channels: 2, format: format))
        file.close()
        let out = dir.appendingPathComponent("a.m4a")
        let hr = wide(wav.path).withUnsafeBufferPointer { a in
            wide(out.path).withUnsafeBufferPointer { b in lyra_test_encode(a.baseAddress, b.baseAddress, Int32(LYRA_TEST_CODEC_AAC)) }
        }
        if hr != 0 { throw XCTSkip("no AAC encoder") }
        return out
    }

    func testAACIsReadToItsRealEndWhateverTheDurationEstimateSays() throws {
        let dir = tempURL("aac")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4a = try encodeAAC(in: dir)
        let truth = decoderFrameCount(m4a.path)
        XCTAssertGreaterThan(truth, 90_000)

        let file = try AVAudioFile(forReading: m4a)
        XCTAssertEqual(file.fileFormat.sampleRate, 48000)
        let total = try readAll(file)
        // MF reports 96255 frames of duration for 96256 decoded frames: the estimate is one short, and the
        // read must still deliver every frame, with `length` corrected to match.
        XCTAssertEqual(Int64(total), truth, "no truncation and no early stop")
        XCTAssertEqual(file.length, truth)
        XCTAssertEqual(file.framePosition, truth)
        XCTAssertThrowsError(try file.read(into: AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16)!), "EOF throws")
    }

    func testRandomAccessAcrossTheEstimatedEndIsConsistent() throws {
        let dir = tempURL("aac2")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4a = try encodeAAC(in: dir)
        let file = try AVAudioFile(forReading: m4a)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3000)!
        // Sequential pass: the whole file, channel 0.
        var all = [Float]()
        while file.framePosition < file.length {
            try file.read(into: buffer)
            all.append(contentsOf: (0..<Int(buffer.frameLength)).map { buffer.floatChannelData![0][$0] })
        }
        let end = file.length
        XCTAssertEqual(Int64(all.count), end)
        // Seek back and read the tail (decoded from the tail buffer past the first estimate), then the start,
        // then the tail again: every read agrees with the sequential pass.
        file.framePosition = end - 3000
        try file.read(into: buffer, frameCount: 3000)
        XCTAssertEqual((0..<3000).map { buffer.floatChannelData![0][$0] }, Array(all[(all.count - 3000)...]))
        file.framePosition = 0
        try file.read(into: buffer, frameCount: 100)
        XCTAssertEqual((0..<100).map { buffer.floatChannelData![0][$0] }, Array(all[0..<100]))
        file.framePosition = end - 1500
        try file.read(into: buffer, frameCount: 1500)
        XCTAssertEqual((0..<1500).map { buffer.floatChannelData![0][$0] }, Array(all[(all.count - 1500)...]))
        XCTAssertEqual(file.length, end, "length is stable once the end is known")
    }

    func testMP3WithALyingFrameCountStillReadsExactly() throws {
        // A Xing header that claims more frames than the file holds; whatever MF derives its duration from,
        // the read must end at the real end.
        let header: [UInt8] = [0xFF, 0xFB, 0x94, 0xC0]
        func frame(_ body: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
            var f = header + [UInt8](repeating: 0, count: 380)
            body(&f)
            return f
        }
        let actual = 50, claimed = 70
        let info = frame { f in
            f.replaceSubrange(21..<25, with: Array("Xing".utf8))
            f.replaceSubrange(25..<29, with: [0, 0, 0, 1])
            f.replaceSubrange(29..<33, with: [0, 0, 0, UInt8(claimed)])
        }
        var bytes = info
        for _ in 0..<actual { bytes += frame() }
        let url = tempURL("lying.mp3")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(bytes).write(to: url)
        let truth = decoderFrameCount(url.path)
        XCTAssertGreaterThan(truth, 40 * 1152)
        let file = try AVAudioFile(forReading: url)
        print("lying MP3: estimated length \(file.length), real \(truth)")
        let total = try readAll(file)
        XCTAssertEqual(Int64(total), truth)
        XCTAssertEqual(file.length, truth)
    }

    func testTaggedAACReportsTheDeclaredLengthUpFront() throws {
        // iTunSMPB in the file: the length is exact before anything is decoded, and the read ends on it.
        let dir = tempURL("aac3")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m4a = try encodeAAC(in: dir)
        var bytes = [UInt8](try Data(contentsOf: m4a))
        // Insert a '----' iTunSMPB item at the end of moov/udta/meta/ilst (the MF writer leaves an empty ilst).
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        func atom(_ type: String, _ body: [UInt8]) -> [UInt8] { be32(8 + body.count) + Array(type.utf8) + body }
        let text = " 00000000 00000400 000000E8 0000000000017318 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000"
        let item = atom("----", atom("mean", [0, 0, 0, 0] + Array("com.apple.iTunes".utf8)) + atom("name", [0, 0, 0, 0] + Array("iTunSMPB".utf8))
                        + atom("data", [0, 0, 0, 1, 0, 0, 0, 0] + Array(text.utf8)))
        func find(_ type: String, from: Int, to: Int) -> (Int, Int)? {
            var p = from
            while p + 8 <= to {
                let size = Int(bytes[p]) << 24 | Int(bytes[p + 1]) << 16 | Int(bytes[p + 2]) << 8 | Int(bytes[p + 3])
                if String(decoding: bytes[(p + 4)..<(p + 8)], as: UTF8.self) == type { return (p, size) }
                if size < 8 { return nil }
                p += size
            }
            return nil
        }
        let moov = try XCTUnwrap(find("moov", from: 0, to: bytes.count))
        let udta = try XCTUnwrap(find("udta", from: moov.0 + 8, to: moov.0 + moov.1))
        let meta = try XCTUnwrap(find("meta", from: udta.0 + 8, to: udta.0 + udta.1))
        let ilst = try XCTUnwrap(find("ilst", from: meta.0 + 12, to: meta.0 + meta.1))
        bytes.insert(contentsOf: item, at: ilst.0 + ilst.1)
        for atomRef in [moov, udta, meta, ilst] { bytes.replaceSubrange(atomRef.0..<(atomRef.0 + 4), with: be32(atomRef.1 + item.count)) }
        let tagged = dir.appendingPathComponent("tagged.m4a")
        try Data(bytes).write(to: tagged)

        let file = try AVAudioFile(forReading: tagged)
        XCTAssertEqual(file.length, 0x17318, "the declared original length")
        XCTAssertEqual(try readAll(file), 0x17318)
        XCTAssertEqual(file.length, 0x17318)
    }
}

// MARK: - Long paths

final class WinLongPathTests: XCTestCase {

    func testExtendedLengthPrefixRules() {
        let long = "C:\\" + String(repeating: "a\\", count: 130) + "file.wav"
        XCTAssertGreaterThanOrEqual(long.utf16.count, lyraExtendedPathThreshold)
        XCTAssertEqual(lyraExtendedLengthPath(long), "\\\\?\\" + long)
        XCTAssertEqual(lyraExtendedLengthPath("C:\\short\\file.wav"), "C:\\short\\file.wav")
        let unc = "\\\\server\\share\\" + String(repeating: "b\\", count: 130) + "file.wav"
        XCTAssertEqual(lyraExtendedLengthPath(unc), "\\\\?\\UNC\\server\\share\\" + String(repeating: "b\\", count: 130) + "file.wav")
        let prefixed = "\\\\?\\C:\\" + String(repeating: "c\\", count: 130)
        XCTAssertEqual(lyraExtendedLengthPath(prefixed), prefixed, "already prefixed")
        let relative = String(repeating: "d\\", count: 140)
        XCTAssertEqual(lyraExtendedLengthPath(relative), relative, "relative paths cannot take the prefix")
        let edge = "C:\\" + String(repeating: "e", count: lyraExtendedPathThreshold - 4)
        XCTAssertEqual(edge.utf16.count, lyraExtendedPathThreshold - 1)
        XCTAssertEqual(lyraExtendedLengthPath(edge), edge)
        XCTAssertEqual(lyraExtendedLengthPath(edge + "e"), "\\\\?\\" + edge + "e")
    }

    func testWidePathForADeepURLCarriesThePrefix() {
        let deep = "C:/" + String(repeating: "folder/", count: 40) + "track.mp3"
        let url = URL(fileURLWithPath: deep)
        let result: String = lyraWithWidePath(url) { pointer in
            var units = [UInt16]()
            var p = pointer
            while p.pointee != 0 { units.append(UInt16(p.pointee)); p += 1 }
            return String(decoding: units, as: UTF16.self)
        }
        XCTAssertTrue(result.hasPrefix("\\\\?\\C:\\folder\\"), result)
        XCTAssertFalse(result.contains("/"))
    }

    func testAVAudioFileReadsAFileInsideADeepDirectory() throws {
        var path = NSTemporaryDirectory().replacingOccurrences(of: "/", with: "\\")
        while path.hasSuffix("\\") { path.removeLast() }
        path += "\\lyra-long-\(UUID().uuidString)"
        var created = [String]()
        func make(_ p: String) throws {
            guard CreateDirectoryW(wide("\\\\?\\" + p), nil) else { throw NSError(domain: "lyra", code: Int(GetLastError())) }
            created.append(p)
        }
        try make(path)
        while path.utf16.count < 280 {
            path += "\\" + String(repeating: "d", count: 40)
            try make(path)
        }
        let file = path + "\\deep.aiff"
        defer {
            _ = DeleteFileW(wide("\\\\?\\" + file))
            for dir in created.reversed() { _ = RemoveDirectoryW(wide("\\\\?\\" + dir)) }
        }
        // A small 16-bit AIFF (read through the Media Foundation path, which needs the prefixed name).
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
        let frames = 4410
        var pcm = [UInt8]()
        for i in 0..<frames { pcm += be16(Int(Int16(8000 * sin(Double(i) * 0.05)) ) & 0xFFFF) }
        let rate: [UInt8] = be16(16383 + 15) + [0xAC, 0x44, 0, 0, 0, 0, 0, 0] // 44100 = 0xAC44 << 48 (extended 80-bit)
        let comm = be16(1) + be32(frames) + be16(16) + rate
        let body = Array("AIFF".utf8) + Array("COMM".utf8) + be32(comm.count) + comm + Array("SSND".utf8) + be32(pcm.count + 8) + [UInt8](repeating: 0, count: 8) + pcm
        let bytes = Array("FORM".utf8) + be32(body.count) + body
        let handle = CreateFileW(wide("\\\\?\\" + file), DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        var written: DWORD = 0
        XCTAssertTrue(bytes.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD(bytes.count), &written, nil) })
        CloseHandle(handle)

        let url = URL(fileURLWithPath: file.replacingOccurrences(of: "\\", with: "/"))
        let audio = try AVAudioFile(forReading: url)
        XCTAssertEqual(audio.fileFormat.sampleRate, 44100)
        XCTAssertEqual(audio.length, Int64(frames))
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8192)!
        try audio.read(into: buffer)
        XCTAssertEqual(Int(buffer.frameLength), frames)
    }
}
#endif
