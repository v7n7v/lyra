#if os(Windows)
import XCTest
import Foundation
import WinSDK
import CLyraWinAudio
import CLyraWinAudioTestSupport

// Encoder priming / padding trimming (MP3 LAME tag, MP4 iTunSMPB and edit list), the extra AIFF encodings,
// long paths and the native-rate open.
//
// What Media Foundation does on its own (measured, see lyra_gapless.c): neither the MP3 LAME delay / padding
// nor the AAC priming is trimmed; the MP3 decoder drops the first 528 samples of the stream and the MP4
// source ignores edit lists. The C layer applies the container's declaration on top.

private func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

private func setEnv(_ name: String, _ value: String) { _ = _putenv_s(name, value) }

private func be32(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
private func be16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
private func le16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)] }
private func le32(_ v: Int) -> [UInt8] { le16(v) + le16(v >> 16) }

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-gapless-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private struct DecodeResult {
    var samples: [Float]        // interleaved stereo
    var frames: Int { samples.count / 2 }
    var exactFrames: Int64
    var duration100ns: Int64
    var sourceRate: UInt32
}

/// Decodes a whole file. `rate` 0 = the file's own rate; `gapless` false disables the trimming.
private func decodeAll(_ path: String, rate: UInt32 = 0, gapless: Bool = true) throws -> DecodeResult {
    // The environment is only touched to switch the trimming off (tests that decode concurrently leave it alone).
    if !gapless { setEnv("LYRA_GAPLESS", "0") }
    defer { if !gapless { setEnv("LYRA_GAPLESS", "") } }
    var hr: Int32 = 0
    let w = wide(path)
    let decoder: OpaquePointer? = rate == 0
        ? w.withUnsafeBufferPointer { lyra_decoder_open_native_rate($0.baseAddress, &hr) }
        : w.withUnsafeBufferPointer { lyra_decoder_open($0.baseAddress, rate, &hr) }
    guard let decoder else {
        throw NSError(domain: "lyra", code: Int(hr), userInfo: [NSLocalizedDescriptionKey: "open failed 0x\(String(UInt32(bitPattern: hr), radix: 16))"])
    }
    defer { lyra_decoder_close(decoder) }
    var result = DecodeResult(samples: [], exactFrames: lyra_decoder_exact_frames(decoder), duration100ns: 0, sourceRate: 0)
    var channels: UInt32 = 0
    lyra_decoder_source_info(decoder, &result.sourceRate, &channels, &result.duration100ns)
    var buffer = [Float](repeating: 0, count: 2 * 777) // odd size on purpose
    while true {
        let n = lyra_decoder_read(decoder, &buffer, 777)
        if n < 0 { throw NSError(domain: "lyra", code: Int(n), userInfo: [NSLocalizedDescriptionKey: "read failed"]) }
        if n == 0 { break }
        result.samples.append(contentsOf: buffer[0..<(2 * Int(n))])
    }
    return result
}

// MARK: - MP3 synthesis

/// MPEG-1 Layer III, 48 kHz, mono, 128 kbit/s: 384-byte frames; all-zero payload decodes to silence.
private let monoHeader: [UInt8] = [0xFF, 0xFB, 0x94, 0xC0]
private let silentFrameBytes = 384

private func silentFrame() -> [UInt8] { monoHeader + [UInt8](repeating: 0, count: silentFrameBytes - 4) }

/// The Xing/Info frame with a LAME extension that declares `delay` / `padding` and `frames` audio frames.
private func infoFrame(frames: Int, delay: Int, padding: Int, header: [UInt8] = monoHeader, frameBytes: Int = silentFrameBytes,
                       sideInfo: Int = 17) -> [UInt8] {
    var f = header + [UInt8](repeating: 0, count: frameBytes - 4)
    var p = 4 + sideInfo // MPEG-1 side information: 17 bytes mono, 32 stereo
    f.replaceSubrange(p..<(p + 4), with: Array("Info".utf8)); p += 4
    f.replaceSubrange(p..<(p + 4), with: be32(1)); p += 4          // flags: frame count present
    f.replaceSubrange(p..<(p + 4), with: be32(frames)); p += 4
    f.replaceSubrange(p..<(p + 9), with: Array("LAME3.100".utf8))
    f[p + 21] = UInt8(delay >> 4)
    f[p + 22] = UInt8(((delay & 15) << 4) | (padding >> 8))
    f[p + 23] = UInt8(padding & 255)
    return f
}

private func id3Header(payload: Int) -> [UInt8] {
    Array("ID3".utf8) + [3, 0, 0, UInt8((payload >> 21) & 0x7F), UInt8((payload >> 14) & 0x7F), UInt8((payload >> 7) & 0x7F), UInt8(payload & 0x7F)]
        + [UInt8](repeating: 0, count: payload)
}

final class WinGaplessMP3Tests: XCTestCase {

    func testMediaFoundationDropsTheMP3DecoderDelayItself() throws {
        // The assumption the LAME arithmetic rests on: frames * 1152 - 528 samples come out of the decoder.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = 40
        let url = dir.appendingPathComponent("plain.mp3")
        try Data(id3Header(payload: 64) + (0..<frames).flatMap { _ in silentFrame() }).write(to: url)
        let decoded = try decodeAll(url.path)
        XCTAssertEqual(decoded.frames, frames * 1152 - 528)
        XCTAssertEqual(decoded.exactFrames, -1, "no tag: no declared length")
        // Without a LAME / Xing tag nothing more is trimmed.
        XCTAssertEqual(try decodeAll(url.path, gapless: false).frames, decoded.frames)
    }

    func testLameTagTrimsEncoderDelayAndPaddingToTheDeclaredLength() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = 60, delay = 576, padding = 1200
        let url = dir.appendingPathComponent("tagged.mp3")
        try Data(id3Header(payload: 200) + infoFrame(frames: frames, delay: delay, padding: padding)
                 + (0..<frames).flatMap { _ in silentFrame() }).write(to: url)

        let declared = frames * 1152 - delay - padding
        let raw = try decodeAll(url.path, gapless: false)
        let trimmed = try decodeAll(url.path)
        print("MP3 gapless: raw=\(raw.frames) trimmed=\(trimmed.frames) declared=\(declared)")
        XCTAssertEqual(raw.frames, (frames + 1) * 1152 - 528, "MF decodes the Info frame as one silent frame")
        XCTAssertEqual(trimmed.frames, declared)
        XCTAssertEqual(trimmed.exactFrames, Int64(declared))
        XCTAssertEqual(Double(trimmed.duration100ns), Double(declared) / 48000 * 1e7, accuracy: 1)
        // At another target rate the length scales (resampled output).
        let at44 = try decodeAll(url.path, rate: 44100)
        XCTAssertEqual(Double(at44.frames), Double(declared) * 44100 / 48000, accuracy: 600)
    }

    func testLameTrimKeepsTheAudioAlignedWithTheUntrimmedDecode() throws {
        // Real MP3 audio (any VS Code accessibility sound) with a synthetic Info frame in front: the trimmed
        // decode must be exactly the audio-only decode shifted by delay + 1 (529 minus the 528 samples
        // Media Foundation drops itself; the Info frame's own silent frame is skipped on top).
        let media = "C:/Users/super/AppData/Local/Programs/Microsoft VS Code/e4c7e7b1d6/resources/app/out/vs/platform/accessibilitySignal/browser/media/break.mp3"
        guard FileManager.default.fileExists(atPath: media) else { throw XCTSkip("the VS Code sample MP3 is not installed") }
        var file = [UInt8](try Data(contentsOf: URL(fileURLWithPath: media)))
        if file.count > 10, Array(file[0..<3]) == Array("ID3".utf8) {
            let size = (Int(file[6] & 0x7F) << 21) | (Int(file[7] & 0x7F) << 14) | (Int(file[8] & 0x7F) << 7) | Int(file[9] & 0x7F)
            file.removeFirst(10 + size)
        }
        guard file.count > 4, file[0] == 0xFF, (file[1] & 0xE0) == 0xE0 else { throw XCTSkip("unexpected MP3 layout") }
        let header = Array(file[0..<4])
        guard header[1] & 0xFE == 0xFA else { throw XCTSkip("not MPEG-1 Layer III") }
        let sideInfo = header[3] & 0xC0 == 0xC0 ? 17 : 32
        let bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
        let rates = [44100, 48000, 32000]
        let bitrate = bitrates[Int(header[2] >> 4)] * 1000, rate = rates[Int((header[2] >> 2) & 3)]
        let frameBytes = 144 * bitrate / rate + Int((header[2] >> 1) & 1)
        // Count the frames by walking the file.
        var frames = 0, offset = 0
        while offset + 4 <= file.count, file[offset] == 0xFF, (file[offset + 1] & 0xE0) == 0xE0 {
            let br = bitrates[Int(file[offset + 2] >> 4)] * 1000
            let size = 144 * br / rate + Int((file[offset + 2] >> 1) & 1)
            guard size > 4 else { break }
            offset += size
            frames += 1
        }
        guard frames > 20, offset <= file.count else { throw XCTSkip("could not walk the frames") }
        file = Array(file[0..<offset])

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain.mp3")
        let tagged = dir.appendingPathComponent("tagged.mp3")
        try Data(file).write(to: plain)
        let delay = 700, padding = 900
        try Data(infoFrame(frames: frames, delay: delay, padding: padding, header: header, frameBytes: frameBytes, sideInfo: sideInfo) + file).write(to: tagged)

        let reference = try decodeAll(plain.path)
        XCTAssertEqual(reference.frames, frames * 1152 - 528)
        let trimmed = try decodeAll(tagged.path)
        XCTAssertEqual(trimmed.frames, frames * 1152 - delay - padding)
        // Sample-for-sample the reference shifted by delay + 1 (stereo-interleaved indices).
        let shift = delay + 1
        var worst: Float = 0
        for i in 0..<(trimmed.frames * 2) {
            worst = max(worst, abs(trimmed.samples[i] - reference.samples[2 * shift + i]))
        }
        XCTAssertLessThan(worst, 1e-4)
    }
}

// MARK: - MP4 / AAC

/// Walks the atoms along `path` (e.g. ["moov", "udta", "meta"]), inserts `atom` at the end of the last one
/// (or right after its child `after`), and grows every ancestor's size field. `moov` must come after `mdat`
/// so no chunk offset moves.
private func patchMP4(_ data: Data, path: [String], after: String? = nil, insert atom: [UInt8]) -> Data {
    var bytes = [UInt8](data)
    func u32(_ o: Int) -> Int { Int(bytes[o]) << 24 | Int(bytes[o + 1]) << 16 | Int(bytes[o + 2]) << 8 | Int(bytes[o + 3]) }
    func child(_ start: Int, _ end: Int, _ type: String) -> (Int, Int)? {
        var p = start
        while p + 8 <= end {
            let size = u32(p)
            if String(decoding: bytes[(p + 4)..<(p + 8)], as: UTF8.self) == type { return (p, size) }
            if size < 8 { return nil }
            p += size
        }
        return nil
    }
    var chain: [(Int, Int)] = []
    var start = 0, end = bytes.count
    for type in path {
        guard let c = child(start, end, type) else { XCTFail("no \(type) atom"); return data }
        chain.append(c)
        start = c.0 + 8 + (type == "meta" ? 4 : 0)
        end = c.0 + c.1
    }
    var at = end
    if let after, let c = child(start, end, after) { at = c.0 + c.1 }
    bytes.insert(contentsOf: atom, at: at)
    for c in chain {
        let size = c.1 + atom.count
        bytes.replaceSubrange(c.0..<(c.0 + 4), with: be32(size))
    }
    return Data(bytes)
}

private func atom(_ type: String, _ body: [UInt8]) -> [UInt8] { be32(8 + body.count) + Array(type.utf8) + body }

private func iTunSMPBAtom(priming: Int, padding: Int, length: Int) -> [UInt8] {
    func hex(_ v: Int, _ digits: Int) -> String {
        let text = String(v, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }
    let text = " 00000000 \(hex(priming, 8)) \(hex(padding, 8)) \(hex(length, 16)) 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000"
    let mean = atom("mean", [0, 0, 0, 0] + Array("com.apple.iTunes".utf8))
    let name = atom("name", [0, 0, 0, 0] + Array("iTunSMPB".utf8))
    let data = atom("data", [0, 0, 0, 1, 0, 0, 0, 0] + Array(text.utf8))
    return atom("----", mean + name + data)
}

final class WinGaplessAACTests: XCTestCase {

    /// A real MF-encoded AAC file (which carries no priming metadata) of a ramp-modulated sine.
    private func encodedM4A(in dir: URL) throws -> URL {
        let rate = 48000, frames = 96000
        var pcm = [UInt8]()
        for i in 0..<frames {
            let envelope = 0.2 + 0.6 * Double(i) / Double(frames)
            let v = Int16(12000 * envelope * sin(2 * Double.pi * 440 * Double(i) / Double(rate)) + 3000 * sin(2 * Double.pi * 3100 * Double(i) / Double(rate)))
            pcm += le16(Int(v)) + le16(Int(v))
        }
        let wav = Array("RIFF".utf8) + le32(36 + pcm.count) + Array("WAVEfmt ".utf8) + le32(16) + le16(1) + le16(2) + le32(rate)
            + le32(rate * 4) + le16(4) + le16(16) + Array("data".utf8) + le32(pcm.count) + pcm
        let wavURL = dir.appendingPathComponent("in.wav")
        try Data(wav).write(to: wavURL)
        let out = dir.appendingPathComponent("plain.m4a")
        let hr = wide(wavURL.path).withUnsafeBufferPointer { a in
            wide(out.path).withUnsafeBufferPointer { b in lyra_test_encode(a.baseAddress, b.baseAddress, Int32(LYRA_TEST_CODEC_AAC)) }
        }
        if hr != 0 { throw XCTSkip("no AAC encoder (0x\(String(UInt32(bitPattern: hr), radix: 16)))") }
        return out
    }

    func testITunSMPBTrimsPrimingAndPadding() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = try encodedM4A(in: dir)
        let raw = try decodeAll(plain.path)
        XCTAssertEqual(raw.exactFrames, -1, "the MF-encoded file declares nothing")

        let priming = 1024, length = 95000
        let tagged = dir.appendingPathComponent("tagged.m4a")
        try patchMP4(try Data(contentsOf: plain), path: ["moov", "udta", "meta", "ilst"],
                     insert: iTunSMPBAtom(priming: priming, padding: 232, length: length)).write(to: tagged)
        let trimmed = try decodeAll(tagged.path)
        XCTAssertEqual(trimmed.frames, length)
        XCTAssertEqual(trimmed.exactFrames, Int64(length))
        XCTAssertEqual(Array(trimmed.samples[0..<2000]), Array(raw.samples[(2 * priming)..<(2 * priming + 2000)]),
                       "the trimmed stream starts exactly `priming` frames into the raw one")
        XCTAssertEqual(trimmed.samples.last, raw.samples[2 * (priming + length) - 1])

        // Decoding at another rate scales the trim and the length.
        let at44 = try decodeAll(tagged.path, rate: 44100)
        XCTAssertEqual(Double(at44.frames), Double(length) * 44100 / 48000, accuracy: 700)
    }

    func testEditListTrimsWhenThereIsNoITunSMPB() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = try encodedM4A(in: dir)
        let raw = try decodeAll(plain.path)

        let data = try Data(contentsOf: plain)
        // Movie timescale from mvhd (version 0): ver/flags, created, modified, then the timescale.
        let mvhd = try XCTUnwrap(data.range(of: Data("mvhd".utf8)))
        let movieScale = data[(mvhd.upperBound + 12)..<(mvhd.upperBound + 16)].reduce(0) { $0 << 8 | Int($1) }
        XCTAssertGreaterThan(movieScale, 0)
        let priming = 2112
        let segment = Int((Double(94000) / 48000 * Double(movieScale)).rounded()) // 94000 frames
        let elst = atom("elst", [0, 0, 0, 0] + be32(1) + be32(segment) + be32(priming) + be32(0x0001_0000))
        let patched = dir.appendingPathComponent("edit.m4a")
        try patchMP4(data, path: ["moov", "trak"], after: "tkhd", insert: atom("edts", elst)).write(to: patched)

        let trimmed = try decodeAll(patched.path)
        let expected = Int((Double(segment) * 48000 / Double(movieScale) + 0.5).rounded(.down))
        XCTAssertEqual(trimmed.frames, expected)
        XCTAssertEqual(Array(trimmed.samples[0..<2000]), Array(raw.samples[(2 * priming)..<(2 * priming + 2000)]))
        // Setting LYRA_GAPLESS=0 gives the raw decode back (and shows Media Foundation ignores the edit list).
        XCTAssertEqual(try decodeAll(patched.path, gapless: false).frames, raw.frames)
    }

    func testAACWithoutMetadataIsLeftAlone() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = try encodedM4A(in: dir)
        let a = try decodeAll(plain.path), b = try decodeAll(plain.path, gapless: false)
        XCTAssertEqual(a.frames, b.frames)
        XCTAssertEqual(a.frames % 1024, 0, "whole AAC frames")
    }
}

// MARK: - AIFF encodings

private func writeAifc(to url: URL, compression: String, bits: Int, rate: Int, channels: Int, frames: Int, payload: [UInt8]) throws {
    // 80-bit extended sample rate
    let log2r = Int(floor(log2(Double(rate))))
    let mantissa = UInt64(rate) << UInt64(63 - log2r)
    var ext: [UInt8] = be16(16383 + log2r)
    for shift in stride(from: 56, through: 0, by: -8) { ext.append(UInt8(truncatingIfNeeded: mantissa >> UInt64(shift))) }
    let comm = be16(channels) + be32(frames) + be16(bits) + ext + Array(compression.utf8) + [0, 0]
    var body = Array("AIFC".utf8)
    body += Array("FVER".utf8) + be32(4) + be32(0xA280_5140)
    body += Array("COMM".utf8) + be32(comm.count) + comm
    body += Array("SSND".utf8) + be32(payload.count + 8) + [UInt8](repeating: 0, count: 8) + payload
    if payload.count % 2 == 1 { body.append(0) }
    try Data(Array("FORM".utf8) + be32(body.count) + body).write(to: url)
}

final class WinAIFFEncodingTests: XCTestCase {

    func testFloat64IsConvertedToFloat32() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = 4800
        var expected = [Float](), payload = [UInt8]()
        for i in 0..<frames {
            let l = 0.6 * sin(2 * Double.pi * 440 * Double(i) / 48000), r = -0.3 * sin(2 * Double.pi * 1000 * Double(i) / 48000)
            expected += [Float(l), Float(r)]
            for v in [l, r] { for shift in stride(from: 56, through: 0, by: -8) { payload.append(UInt8(truncatingIfNeeded: v.bitPattern >> UInt64(shift))) } }
        }
        let url = dir.appendingPathComponent("f64.aiff")
        try writeAifc(to: url, compression: "fl64", bits: 64, rate: 48000, channels: 2, frames: frames, payload: payload)
        let decoded = try decodeAll(url.path, rate: 48000)
        XCTAssertEqual(decoded.sourceRate, 48000)
        XCTAssertEqual(decoded.frames, frames)
        var worst: Float = 0
        for i in 0..<expected.count { worst = max(worst, abs(decoded.samples[i] - expected[i])) }
        XCTAssertLessThan(worst, 1e-6)
    }

    // Reference G.711 expansion, written from the ITU segment description (independent of the C tables).
    private func ulawReference(_ byte: UInt8) -> Int {
        let u = ~byte
        let sign = u & 0x80, exponent = Int((u >> 4) & 7), mantissa = Int(u & 15)
        let magnitude = ((mantissa << 3) + 0x84) << exponent
        return Int(sign != 0 ? 0x84 - magnitude : magnitude - 0x84)
    }

    private func alawReference(_ byte: UInt8) -> Int {
        let a = byte ^ 0x55
        let exponent = Int((a >> 4) & 7), mantissa = Int(a & 15)
        let magnitude = exponent == 0 ? (mantissa << 4) + 8 : ((mantissa << 4) + 0x108) << (exponent - 1)
        return (a & 0x80) != 0 ? magnitude : -magnitude
    }

    private func decodeG711(_ compression: String, reference: (UInt8) -> Int) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let codes = (0...255).map { UInt8($0) }
        let url = dir.appendingPathComponent("g711.aifc")
        try writeAifc(to: url, compression: compression, bits: 16, rate: 8000, channels: 1, frames: 256, payload: codes)
        let decoded = try decodeAll(url.path) // native rate: 8000 Hz
        XCTAssertEqual(decoded.sourceRate, 8000)
        XCTAssertEqual(decoded.frames, 256)
        for code in 0..<256 {
            XCTAssertEqual(Double(decoded.samples[2 * code]), Double(reference(UInt8(code))) / 32768, accuracy: 1e-6, "\(compression) code \(code)")
            XCTAssertEqual(decoded.samples[2 * code], decoded.samples[2 * code + 1], "mono is duplicated")
        }
    }

    func testMuLawIsExpandedTo16Bit() throws {
        try decodeG711("ulaw", reference: ulawReference)
        // Well-known points of the curve.
        XCTAssertEqual(ulawReference(0xFF), 0)
        XCTAssertEqual(ulawReference(0x00), -32124)
        XCTAssertEqual(ulawReference(0x80), 32124)
    }

    func testALawIsExpandedTo16Bit() throws {
        try decodeG711("alaw", reference: alawReference)
        XCTAssertEqual(alawReference(0xD5), 8)
        XCTAssertEqual(alawReference(0x55), -8)
        XCTAssertEqual(alawReference(0xAA), 32256)
    }

    func testMuLawSineSurvivesTheRoundTrip() throws {
        // Encode a sine with the textbook mu-law compressor, decode through the layer, compare.
        func encode(_ sample: Int) -> UInt8 {
            let bias = 0x84, clip = 32635
            var s = sample, sign: UInt8 = 0
            if s < 0 { s = -s; sign = 0x80 }
            s = min(s, clip) + bias
            var exponent = 7
            var mask = 0x4000
            while exponent > 0, s & mask == 0 { exponent -= 1; mask >>= 1 }
            let mantissa = (s >> (exponent + 3)) & 0x0F
            return ~(sign | UInt8(exponent << 4) | UInt8(mantissa))
        }
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = 8000
        let signal = (0..<frames).map { 0.5 * sin(2 * Double.pi * 440 * Double($0) / 8000) }
        let url = dir.appendingPathComponent("sine.aifc")
        try writeAifc(to: url, compression: "ulaw", bits: 16, rate: 8000, channels: 1, frames: frames,
                      payload: signal.map { encode(Int($0 * 32767)) })
        let decoded = try decodeAll(url.path)
        XCTAssertEqual(decoded.frames, frames)
        var worst = 0.0
        for i in 0..<frames { worst = max(worst, abs(Double(decoded.samples[2 * i]) - signal[i])) }
        XCTAssertLessThan(worst, 0.02, "G.711 keeps a half-scale sine within ~1 % of full scale")
    }

    func testIma4IsReportedAsUnsupported() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ima4.aifc")
        try writeAifc(to: url, compression: "ima4", bits: 16, rate: 44100, channels: 2, frames: 64, payload: [UInt8](repeating: 0, count: 68 * 2))
        var hr: Int32 = 0
        let decoder = wide(url.path).withUnsafeBufferPointer { lyra_decoder_open($0.baseAddress, 48000, &hr) }
        XCTAssertNil(decoder)
        XCTAssertEqual(UInt32(bitPattern: hr), 0xC00D_3E98, "MF_E_UNSUPPORTED_FORMAT")
    }
}

// MARK: - Native-rate open, Media Foundation lifetime, long paths

private func writeWav16(to url: URL, rate: Int, seconds: Double) throws {
    let frames = Int(Double(rate) * seconds)
    var pcm = [UInt8]()
    for i in 0..<frames {
        let v = Int(10000 * sin(2 * Double.pi * 330 * Double(i) / Double(rate)))
        pcm += le16(v)
    }
    let wav = Array("RIFF".utf8) + le32(36 + pcm.count) + Array("WAVEfmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(rate)
        + le32(rate * 2) + le16(2) + le16(16) + Array("data".utf8) + le32(pcm.count) + pcm
    try Data(wav).write(to: url)
}

private final class FailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class WinDecoderLifecycleTests: XCTestCase {

    func testNativeRateOpenNeedsNoResampling() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.wav")
        try writeWav16(to: url, rate: 22050, seconds: 0.5)
        let native = try decodeAll(url.path)
        XCTAssertEqual(native.sourceRate, 22050)
        XCTAssertEqual(native.frames, 11025)
        let resampled = try decodeAll(url.path, rate: 48000)
        XCTAssertEqual(Double(resampled.frames), 24000, accuracy: 200)
    }

    func testManyOpensAndClosesKeepWorkingWithMediaFoundationStartedOnce() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.wav")
        try writeWav16(to: url, rate: 44100, seconds: 0.1)
        // Concurrent open / close from several threads (the old refcounted MFShutdown could race here).
        let group = DispatchGroup()
        let failures = FailureCounter()
        let path = url.path
        for _ in 0..<6 {
            DispatchQueue.global().async(group: group) {
                for _ in 0..<15 {
                    if (try? decodeAll(path, rate: 44100))?.frames != 4410 { failures.add() }
                }
            }
        }
        group.wait()
        XCTAssertEqual(failures.count, 0)
    }

    /// Creates `<temp>\lyra-long-<uuid>\ddd...\ddd...` deeper than MAX_PATH using the extended-length prefix.
    private func makeLongDirectory() throws -> (path: String, created: [String]) {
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
        return (path, created)
    }

    func testDecoderAndTagReaderAcceptExtendedLengthPaths() throws {
        let made = try makeLongDirectory()
        let directory = made.path
        let file = directory + "\\long.m4a"
        defer {
            _ = DeleteFileW(wide("\\\\?\\" + file))
            for dir in made.created.reversed() { _ = RemoveDirectoryW(wide("\\\\?\\" + dir)) }
        }
        XCTAssertGreaterThanOrEqual(directory.utf16.count, 260)
        // A tagged AAC file made at a short path, then copied into the deep directory.
        let scratch = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let wav = scratch.appendingPathComponent("in.wav"), m4a = scratch.appendingPathComponent("short.m4a")
        try writeWav16(to: wav, rate: 44100, seconds: 0.5)
        let encoded = wide(wav.path).withUnsafeBufferPointer { a in
            wide(m4a.path).withUnsafeBufferPointer { b in lyra_test_encode(a.baseAddress, b.baseAddress, Int32(LYRA_TEST_CODEC_AAC)) }
        }
        if encoded != 0 { throw XCTSkip("no AAC encoder") }
        let tagged = wide(m4a.path).withUnsafeBufferPointer { lyra_test_write_tags($0.baseAddress, "Long Path Title", "Long Path Artist") }
        XCTAssertGreaterThanOrEqual(tagged, 0)
        XCTAssertTrue(CopyFileW(wide(m4a.path.replacingOccurrences(of: "/", with: "\\")), wide("\\\\?\\" + file), false))

        let decoded = try decodeAll("\\\\?\\" + file, rate: 44100)
        XCTAssertGreaterThan(decoded.frames, 20000)
        var title = [CChar](repeating: 0, count: 64), artist = [CChar](repeating: 0, count: 64)
        let hr = wide("\\\\?\\" + file).withUnsafeBufferPointer { lyra_read_tags($0.baseAddress, &title, 64, &artist, 64) }
        XCTAssertGreaterThanOrEqual(hr, 0, "tags readable through an extended-length path (hr 0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        XCTAssertEqual(String(cString: title), "Long Path Title")
        XCTAssertEqual(String(cString: artist), "Long Path Artist")
    }
}

// MARK: - Output: device format, default following, destroy from the callback

private struct CallbackState {
    var output: OpaquePointer?
    var renderCalls: Int32 = 0
    var events: Int32 = 0
    var lastEvent: Int32 = 0
    var startResultInCallback: Int32 = 1
    var destroyOnFirstRender: Bool = false
    var defaultChangedThreadIsAudioThread: Bool = false
}

final class WinOutputLifecycleTests: XCTestCase {

    private let render: lyra_render_fn = { context, buffer, frames in
        let state = context!.assumingMemoryBound(to: CallbackState.self)
        for i in 0..<(2 * Int(frames)) { buffer![i] = 0 }
        state.pointee.renderCalls += 1
        if state.pointee.renderCalls == 1 {
            // start must be refused from the callback; destroy must be safe from it.
            state.pointee.startResultInCallback = lyra_output_start(state.pointee.output)
            if state.pointee.destroyOnFirstRender { lyra_output_destroy(state.pointee.output) }
        }
    }

    private let event: lyra_event_fn = { context, kind in
        let state = context!.assumingMemoryBound(to: CallbackState.self)
        state.pointee.events += 1
        state.pointee.lastEvent = kind
    }

    func testDeviceFormatIsReported() throws {
        let count = lyra_device_count()
        guard count > 0 else { throw XCTSkip("no render endpoint") }
        for i in 0..<count {
            var channels: Int32 = 0, rate: Int32 = 0
            XCTAssertEqual(lyra_device_format(i, &channels, &rate), 0)
            print("device \(i): \(channels) channels at \(rate) Hz")
            XCTAssertGreaterThanOrEqual(channels, 1)
            XCTAssertLessThanOrEqual(channels, 32)
            XCTAssertGreaterThanOrEqual(rate, 8000)
            XCTAssertLessThanOrEqual(rate, 384_000)
        }
        var channels: Int32 = 99, rate: Int32 = 99
        XCTAssertEqual(lyra_device_format(count, &channels, &rate), -1)
        XCTAssertEqual(channels, 99, "outputs untouched for a bad index")
    }

    func testDefaultFollowingRegistersAndUnregistersTheNotificationClient() throws {
        guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
        XCTAssertEqual(lyra_output_default_followers(), 0)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 0)
        let state = UnsafeMutablePointer<CallbackState>.allocate(capacity: 1)
        state.initialize(to: CallbackState())
        defer { state.deallocate() }
        var hr: Int32 = 0
        let a = lyra_output_create(nil, 48000, 480, render, event, UnsafeMutableRawPointer(state), &hr)
        let b = lyra_output_create(nil, 48000, 480, render, event, UnsafeMutableRawPointer(state), &hr)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertEqual(lyra_output_default_followers(), 2)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 1, "one OS registration for all streams")

        lyra_output_simulate_default_changed()
        XCTAssertEqual(state.pointee.events, 2, "both streams are told")
        XCTAssertEqual(state.pointee.lastEvent, Int32(LYRA_OUTPUT_EVENT_DEFAULT_CHANGED))

        lyra_output_destroy(a)
        XCTAssertEqual(lyra_output_default_followers(), 1)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 1)
        lyra_output_destroy(b)
        XCTAssertEqual(lyra_output_default_followers(), 0)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 0, "unregistered with the last stream")
        state.pointee.events = 0
        lyra_output_simulate_default_changed()
        XCTAssertEqual(state.pointee.events, 0, "a destroyed stream hears nothing")
    }

    func testStreamsOnAnExplicitDeviceDoNotFollowTheDefault() throws {
        guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
        var id = [CChar](repeating: 0, count: 512), name = [CChar](repeating: 0, count: 256)
        var isDefault: Int32 = 0
        XCTAssertEqual(lyra_device_info(0, &id, 512, &name, 256, &isDefault), 0)
        let state = UnsafeMutablePointer<CallbackState>.allocate(capacity: 1)
        state.initialize(to: CallbackState())
        defer { state.deallocate() }
        var hr: Int32 = 0
        guard let out = lyra_output_create(id, 48000, 480, render, event, UnsafeMutableRawPointer(state), &hr) else {
            throw XCTSkip("the first endpoint cannot be opened (0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        }
        defer { lyra_output_destroy(out) }
        XCTAssertEqual(lyra_output_default_followers(), 0)
        XCTAssertEqual(lyra_output_default_notifications_registered(), 0)
        lyra_output_simulate_default_changed()
        XCTAssertEqual(state.pointee.events, 0)
    }

    func testDestroyFromTheRenderCallbackIsDeferredAndNeverCallsBackAgain() throws {
        guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
        let state = UnsafeMutablePointer<CallbackState>.allocate(capacity: 1)
        state.initialize(to: CallbackState(destroyOnFirstRender: true))
        defer { state.deallocate() }
        var hr: Int32 = 0
        guard let out = lyra_output_create(nil, 48000, 480, render, event, UnsafeMutableRawPointer(state), &hr) else {
            throw XCTSkip("cannot open the default endpoint (0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        }
        state.pointee.output = out
        XCTAssertEqual(lyra_output_start(out), 0)
        // The first period's callback destroys the stream from the stream thread. The pre-fill happens in
        // the thread before it signals the start, so the destroy runs while start() is still waiting; give
        // the thread time to wind down, then check nothing runs any more.
        Thread.sleep(forTimeInterval: 0.5)
        let calls = state.pointee.renderCalls
        XCTAssertGreaterThanOrEqual(calls, 1)
        XCTAssertEqual(state.pointee.startResultInCallback, Int32(bitPattern: 0x8000_000E), "start from the callback: E_ILLEGAL_METHOD_CALL")
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(state.pointee.renderCalls, calls, "no callback after the destroy")
        XCTAssertEqual(lyra_output_default_followers(), 0, "the stream left the follower list at destroy")
        // `out` is freed by the stream thread; it must not be touched here.
    }
}
#endif
