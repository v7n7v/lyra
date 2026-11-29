import Foundation
import XCTest
import LyraCore
@testable import LyraDSPCore

/// `WAVAudioFileDecoder`, the portable decoder Core's tests (and any system without a platform decoder) read with:
/// every sample format, the extensible header, channel handling, chunk layout, damaged sizes, rejection of what it
/// cannot read, the duration limit, resampling quality and streamed reads.
final class WAVAudioFileDecoderTests: XCTestCase {

    // MARK: - Building files byte by byte

    private enum Sample {
        case pcm16, pcm24, pcm32, float32, float64
        /// 24 significant bits, left-justified in a 32-bit container (WAVE_FORMAT_EXTENSIBLE).
        case pcm24in32
        case pcm8

        var tag: UInt16 { self == .float32 || self == .float64 ? 3 : 1 }
        var containerBits: Int {
            switch self {
            case .pcm8: return 8
            case .pcm16: return 16
            case .pcm24: return 24
            case .pcm32, .float32, .pcm24in32: return 32
            case .float64: return 64
            }
        }
        var validBits: Int { self == .pcm24in32 ? 24 : containerBits }
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    /// A `fmt ` chunk body. `extensible`: the 40-byte WAVE_FORMAT_EXTENSIBLE form, whose sub-format GUID starts with
    /// `subFormat` (defaults to the sample's tag).
    private static func fmtBody(_ sample: Sample, channels: Int, rate: Int, extensible: Bool = false,
                                subFormat: UInt16? = nil, tag: UInt16? = nil, bits: Int? = nil) -> Data {
        let bitsPerSample = bits ?? sample.containerBits
        let block = channels * bitsPerSample / 8
        var d = Data()
        d += le16(extensible ? 0xFFFE : (tag ?? sample.tag))
        d += le16(UInt16(channels))
        d += le32(UInt32(rate))
        d += le32(UInt32(rate * block))
        d += le16(UInt16(block))
        d += le16(UInt16(bitsPerSample))
        if extensible {
            d += le16(22)                                   // cbSize
            d += le16(UInt16(sample.validBits))             // wValidBitsPerSample
            d += le32(channels == 2 ? 3 : 0)                // dwChannelMask
            d += le16(subFormat ?? sample.tag)              // sub-format GUID: first two bytes, then the fixed tail
            d += Data([0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71])
        }
        return d
    }

    /// One chunk: id, size (the body's, unless `declaredSize`), body, and a pad byte after an odd body.
    private static func chunk(_ id: String, _ body: Data, declaredSize: UInt32? = nil) -> Data {
        var d = Data(id.utf8)
        d += le32(declaredSize ?? UInt32(body.count))
        d += body
        if body.count % 2 == 1 { d.append(0) }
        return d
    }

    private static func riff(_ chunks: [Data]) -> Data {
        let body = chunks.reduce(Data(), +)
        return Data("RIFF".utf8) + le32(UInt32(4 + body.count)) + Data("WAVE".utf8) + body
    }

    /// Interleaved sample bytes for `channels` (one array per channel, values in -1...1).
    private static func samples(_ channels: [[Double]], _ sample: Sample) -> Data {
        var d = Data()
        let frames = channels.first?.count ?? 0
        for f in 0..<frames {
            for c in channels {
                let v = max(-1, min(1, c[f]))
                switch sample {
                case .pcm8: d.append(UInt8(Int((v * 127).rounded()) + 128))
                case .pcm16: d += le16(UInt16(bitPattern: Int16(max(-32768, min(32767, (v * 32768).rounded())))))
                case .pcm24:
                    let i = Int32(max(-8_388_608, min(8_388_607, (v * 8_388_608).rounded())))
                    d += Data([UInt8(truncatingIfNeeded: i), UInt8(truncatingIfNeeded: i >> 8), UInt8(truncatingIfNeeded: i >> 16)])
                case .pcm24in32:
                    let i = Int32(max(-8_388_608, min(8_388_607, (v * 8_388_608).rounded())))
                    d += le32(UInt32(bitPattern: i << 8))
                case .pcm32: d += le32(UInt32(bitPattern: Int32(max(-2_147_483_648, min(2_147_483_647, (v * 2_147_483_648).rounded())))))
                case .float32: d += le32(Float(v).bitPattern)
                case .float64: d += withUnsafeBytes(of: v.bitPattern.littleEndian) { Data($0) }
                }
            }
        }
        return d
    }

    private static func info(_ fields: [(String, String)]) -> Data {
        var d = Data("INFO".utf8)
        for (id, text) in fields { d += chunk(id, Data(text.utf8) + Data([0])) }
        return d
    }

    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        tempFiles = []
        super.tearDown()
    }

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wavdec-\(UUID().uuidString).wav")
        tempFiles.append(url)
        try data.write(to: url)
        return url
    }

    private func standardFile(_ sample: Sample, channels: [[Double]], rate: Int = 44_100, extensible: Bool = false) throws -> URL {
        try write(Self.riff([Self.chunk("fmt ", Self.fmtBody(sample, channels: channels.count, rate: rate, extensible: extensible)),
                             Self.chunk("data", Self.samples(channels, sample))]))
    }

    /// Reads the whole stream in `chunk`-frame reads.
    private func readAll(_ url: URL, chunk: Int = 4096) throws -> (left: [Float], right: [Float], stream: any AudioFileStream) {
        let stream = try WAVAudioFileDecoder().openStream(url: url, chunkFrames: chunk)
        var left: [Float] = [], right: [Float] = []
        var l = [Float](repeating: 0, count: chunk), r = l
        while true {
            let n = try l.withUnsafeMutableBufferPointer { lp in
                try r.withUnsafeMutableBufferPointer { rp in try stream.read(frameCount: chunk, left: lp.baseAddress!, right: rp.baseAddress!) }
            }
            if n == 0 { break }
            left += l[0..<n]
            right += r[0..<n]
        }
        return (left, right, stream)
    }

    private static func signal(frames: Int, seed: Double) -> [Double] {
        (0..<frames).map { 0.8 * sin(Double($0) * 0.031 + seed) * cos(Double($0) * 0.0071) }
    }

    private func assertDecodeError(_ url: URL, _ expected: WAVAudioFileDecoder.DecodeError,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try WAVAudioFileDecoder().openStream(url: url, chunkFrames: 64), file: file, line: line) {
            XCTAssertEqual($0 as? WAVAudioFileDecoder.DecodeError, expected, file: file, line: line)
        }
    }

    // MARK: - Sample formats

    func testEverySampleFormatDecodesTheSameSignal() throws {
        let frames = 700
        let left = Self.signal(frames: frames, seed: 0), right = Self.signal(frames: frames, seed: 1.3)
        let cases: [(Sample, Float)] = [(.pcm16, 1.0 / 32768), (.pcm24, 1.0 / 8_388_608), (.pcm32, 1e-7),
                                        (.float32, 0), (.float64, 1e-7)]
        for (sample, tolerance) in cases {
            let url = try standardFile(sample, channels: [left, right])
            let read = try readAll(url, chunk: 256)
            XCTAssertEqual(read.stream.lengthFrames, Int64(frames), "\(sample)")
            XCTAssertEqual(read.stream.channelCount, 2)
            XCTAssertEqual(read.stream.sampleRate, 44_100)
            XCTAssertEqual(read.left.count, frames)
            for i in 0..<frames {
                XCTAssertEqual(read.left[i], Float(left[i]), accuracy: tolerance, "\(sample) L \(i)")
                XCTAssertEqual(read.right[i], Float(right[i]), accuracy: tolerance, "\(sample) R \(i)")
            }
        }
    }

    func testExtensibleHeadersIncluding24BitsInA32BitContainer() throws {
        let frames = 300
        let left = Self.signal(frames: frames, seed: 0.4), right = Self.signal(frames: frames, seed: 2)
        for (sample, tolerance) in [(Sample.pcm16, Float(1.0 / 32768)), (.pcm24in32, Float(1.0 / 8_388_608)), (.float32, Float(0))] {
            let url = try standardFile(sample, channels: [left, right], extensible: true)
            let read = try readAll(url)
            XCTAssertEqual(read.left.count, frames, "\(sample)")
            for i in 0..<frames {
                XCTAssertEqual(read.left[i], Float(left[i]), accuracy: tolerance, "\(sample) L \(i)")
                XCTAssertEqual(read.right[i], Float(right[i]), accuracy: tolerance, "\(sample) R \(i)")
            }
        }
    }

    // MARK: - Channels

    func testMonoGoesToBothChannelsAndSixChannelsUseTheFirstTwo() throws {
        let frames = 400
        let mono = Self.signal(frames: frames, seed: 0.2)
        let monoURL = try standardFile(.float32, channels: [mono], rate: 48_000)
        let decoded = try WAVAudioFileDecoder().decodeInterleavedStereo(url: monoURL, sampleRate: 48_000, maxDuration: 10)
        defer { decoded.samples.deallocate() }
        XCTAssertEqual(decoded.frameCount, frames)
        for i in 0..<frames {
            XCTAssertEqual(decoded.samples[2 * i], Float(mono[i]))
            XCTAssertEqual(decoded.samples[2 * i + 1], Float(mono[i]))
        }

        let six = (0..<6).map { Self.signal(frames: frames, seed: Double($0)) }
        let sixURL = try standardFile(.pcm24, channels: six)
        let read = try readAll(sixURL, chunk: 128)
        XCTAssertEqual(read.stream.channelCount, 6)
        XCTAssertEqual(read.left.count, frames)
        for i in 0..<frames {
            XCTAssertEqual(read.left[i], Float(six[0][i]), accuracy: 1.0 / 8_388_608)
            XCTAssertEqual(read.right[i], Float(six[1][i]), accuracy: 1.0 / 8_388_608)
        }
    }

    // MARK: - Chunk layout

    func testOddSizedChunksBeforeDataAndInfoBeforeAndAfterData() async throws {
        let frames = 200
        let mono = Self.signal(frames: frames, seed: 0.7)
        let fmt = Self.chunk("fmt ", Self.fmtBody(.pcm16, channels: 1, rate: 22_050))
        let data = Self.chunk("data", Self.samples([mono], .pcm16))

        // Odd-sized chunks (padded) before fmt and between fmt and data, and the INFO list before data.
        let before = try write(Self.riff([Self.chunk("junk", Data([1, 2, 3])), fmt, Self.chunk("bext", Data([9, 9, 9, 9, 9])),
                                          Self.chunk("LIST", Self.info([("INAM", "Title Before"), ("IART", "Artist Before")])),
                                          data]))
        let a = try readAll(before)
        XCTAssertEqual(a.left.count, frames)
        XCTAssertEqual(a.left[57], Float(mono[57]), accuracy: 1.0 / 32768)
        let decoder = WAVAudioFileDecoder()
        XCTAssertEqual(decoder.readTitleAndArtistSync(url: before), LocalDeckPlayer.MetadataTags(title: "Title Before", artist: "Artist Before"))

        // The INFO list after the data, behind an odd-sized (padded) chunk.
        let after = try write(Self.riff([fmt, data, Self.chunk("junk", Data([7])),
                                         Self.chunk("LIST", Self.info([("INAM", "Title After"), ("IART", "Artist After"),
                                                                       ("IGNR", "Ethiopian Jazz")]))]))
        let b = try readAll(after)
        XCTAssertEqual(b.left.count, frames, "the data stops where its chunk does")
        XCTAssertEqual(b.left[frames - 1], Float(mono[frames - 1]), accuracy: 1.0 / 32768)
        let asyncTags = await decoder.readTitleAndArtist(url: after)
        XCTAssertEqual(asyncTags, LocalDeckPlayer.MetadataTags(title: "Title After", artist: "Artist After"))
        let tags = await decoder.readTrackTags(url: after)
        XCTAssertEqual(tags.title, "Title After")
        XCTAssertEqual(tags.artist, "Artist After")
        XCTAssertEqual(tags.genre, "Ethiopian Jazz")
        XCTAssertEqual(tags.durationSeconds ?? 0, Double(frames) / 22_050, accuracy: 1e-12)
    }

    // MARK: - Damaged sizes

    func testDataSizeZeroIsEmptyAndOnlyAStreamedOrCutOffSizeRunsToTheEnd() async throws {
        let frames = 100
        let mono = Self.signal(frames: frames, seed: 0.1)
        let fmt = Self.chunk("fmt ", Self.fmtBody(.pcm16, channels: 1, rate: 8_000))
        let body = Self.samples([mono], .pcm16)

        // Size 0: an empty data chunk, even though bytes follow it.
        var zero = Self.riff([fmt])
        zero += Data("data".utf8) + Self.le32(0) + body
        let zeroURL = try write(zero)
        let z = try readAll(zeroURL)
        XCTAssertEqual(z.stream.lengthFrames, 0)
        XCTAssertTrue(z.left.isEmpty)
        XCTAssertThrowsError(try WAVAudioFileDecoder().decodeInterleavedStereo(url: zeroURL, sampleRate: 8_000, maxDuration: 10)) {
            XCTAssertEqual($0 as? WAVAudioFileDecoder.DecodeError, .empty)
        }
        let zeroTags = await WAVAudioFileDecoder().readTrackTags(url: zeroURL)
        XCTAssertNil(zeroTags.durationSeconds)

        // 0xFFFFFFFF (a streamed header): the data runs to the end of the file.
        var streamed = Self.riff([fmt])
        streamed += Data("data".utf8) + Self.le32(0xFFFF_FFFF) + body
        let s = try readAll(try write(streamed))
        XCTAssertEqual(s.left.count, frames)
        XCTAssertEqual(s.left[frames - 1], Float(mono[frames - 1]), accuracy: 1.0 / 32768)

        // Cut off: the chunk declares 1000 bytes, the file holds 100 frames and half of another; whole frames only.
        var cut = Self.riff([fmt])
        cut += Data("data".utf8) + Self.le32(1000) + body + Data([0x12])
        let c = try readAll(try write(cut))
        XCTAssertEqual(c.stream.lengthFrames, Int64(frames))
        XCTAssertEqual(c.left.count, frames)
    }

    // MARK: - Rejection

    func testAMissingFmtChunkAndUnreadableFormatsAreRejected() throws {
        let mono = Self.signal(frames: 50, seed: 0)
        assertDecodeError(try write(Self.riff([Self.chunk("data", Self.samples([mono], .pcm16))])), .notWAV)
        assertDecodeError(try write(Data("hello, this is not a wave file".utf8)), .notWAV)
        assertDecodeError(try write(Data("RIFF".utf8) + Self.le32(4) + Data("AVI ".utf8)), .notWAV)
        // 8-bit PCM and a compressed format (IMA ADPCM, tag 0x11, 4 bits).
        assertDecodeError(try standardFile(.pcm8, channels: [mono]), .unsupportedFormat(formatTag: 1, bitsPerSample: 8))
        let adpcm = Self.riff([Self.chunk("fmt ", Self.fmtBody(.pcm16, channels: 1, rate: 8_000, tag: 0x11, bits: 4)),
                               Self.chunk("data", Data(repeating: 0, count: 64))])
        assertDecodeError(try write(adpcm), .unsupportedFormat(formatTag: 0x11, bitsPerSample: 4))
        // Extensible with a compressed sub-format.
        let ext = Self.riff([Self.chunk("fmt ", Self.fmtBody(.pcm16, channels: 2, rate: 8_000, extensible: true, subFormat: 0x11)),
                             Self.chunk("data", Data(repeating: 0, count: 64))])
        assertDecodeError(try write(ext), .unsupportedFormat(formatTag: 0x11, bitsPerSample: 16))
    }

    // MARK: - Duration limit

    func testTooLongIsThrownFromTheHeader() throws {
        // 2 s at 1 kHz; the error carries the header's length (a decode-time check would report what it had decoded).
        let url = try standardFile(.pcm16, channels: [[Double](repeating: 0.1, count: 2000)], rate: 1_000)
        XCTAssertThrowsError(try WAVAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: 48_000, maxDuration: 1.5)) { error in
            guard case LocalDeckPlayer.LoadError.tooLong(let name, let seconds, let limit)? = error as? LocalDeckPlayer.LoadError else {
                return XCTFail("expected tooLong, got \(error)")
            }
            XCTAssertEqual(name, url.lastPathComponent)
            XCTAssertEqual(seconds, 2.0, accuracy: 1e-12)
            XCTAssertEqual(limit, 1.5)
        }
    }

    // MARK: - Resampling

    /// Amplitude of the `hz` component of `x` (sample rate `rate`), Hann-windowed over the middle of the signal.
    private static func amplitude(_ x: UnsafePointer<Float>, stride: Int, count: Int, hz: Double, rate: Double) -> Double {
        let n = min(32_768, count - 2000)
        let start = (count - n) / 2
        var i = 0.0, q = 0.0, w = 0.0
        for k in 0..<n {
            let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(k) / Double(n - 1))
            let phase = 2 * Double.pi * hz * Double(start + k) / rate
            let v = Double(x[(start + k) * stride]) * window
            i += v * sin(phase)
            q += v * cos(phase)
            w += window
        }
        return 2 * (i * i + q * q).squareRoot() / w
    }

    private func resample(tone hz: Double, from source: Int, to target: Double, amplitude: Double = 0.5) throws -> DecodedInterleavedAudio {
        let tone = (0..<source).map { amplitude * sin(2 * Double.pi * hz * Double($0) / Double(source)) }
        let url = try standardFile(.float32, channels: [tone, tone], rate: source)
        return try WAVAudioFileDecoder().decodeInterleavedStereo(url: url, sampleRate: target, maxDuration: 10)
    }

    private func dB(_ ratio: Double) -> Double { 20 * log10(ratio) }

    func testResampling44100To48000KeepsTheLevelAndLeavesNoImage() throws {
        let pass = try resample(tone: 1_000, from: 44_100, to: 48_000)
        defer { pass.samples.deallocate() }
        XCTAssertEqual(pass.frameCount, 48_000)
        let level = Self.amplitude(pass.samples, stride: 2, count: pass.frameCount, hz: 1_000, rate: 48_000)
        XCTAssertEqual(dB(level / 0.5), 0, accuracy: 0.5, "1 kHz passes at its level")

        // A 21 kHz tone's image sits at 44.1 - 21 = 23.1 kHz, inside the new 24 kHz band: it must be filtered out.
        let high = try resample(tone: 21_000, from: 44_100, to: 48_000)
        defer { high.samples.deallocate() }
        let image = Self.amplitude(high.samples, stride: 2, count: high.frameCount, hz: 23_100, rate: 48_000)
        XCTAssertLessThan(dB(image / 0.5), -40, "image of a near-Nyquist tone")
    }

    func testResampling96000To48000KeepsTheLevelAndDoesNotAlias() throws {
        let pass = try resample(tone: 1_000, from: 96_000, to: 48_000)
        defer { pass.samples.deallocate() }
        XCTAssertEqual(pass.frameCount, 48_000)
        let level = Self.amplitude(pass.samples, stride: 2, count: pass.frameCount, hz: 1_000, rate: 48_000)
        XCTAssertEqual(dB(level / 0.5), 0, accuracy: 0.5)

        // 30 kHz is above the new Nyquist (24 kHz); unfiltered it would fold to 48 - 30 = 18 kHz.
        let high = try resample(tone: 30_000, from: 96_000, to: 48_000)
        defer { high.samples.deallocate() }
        let alias = Self.amplitude(high.samples, stride: 2, count: high.frameCount, hz: 18_000, rate: 48_000)
        XCTAssertLessThan(dB(alias / 0.5), -40, "alias of a tone above the new Nyquist")
        // A tone just under the new Nyquist band edge folds the same way if the cut-off is too high.
        let edge = try resample(tone: 25_000, from: 96_000, to: 48_000)
        defer { edge.samples.deallocate() }
        let edgeAlias = Self.amplitude(edge.samples, stride: 2, count: edge.frameCount, hz: 23_000, rate: 48_000)
        XCTAssertLessThan(dB(edgeAlias / 0.5), -40)
    }

    func testEqualRatesPassThroughBitExact() throws {
        let frames = 1000
        let left = Self.signal(frames: frames, seed: 0.9), right = Self.signal(frames: frames, seed: 0.3)
        let floatURL = try standardFile(.float32, channels: [left, right], rate: 48_000)
        let decoded = try WAVAudioFileDecoder().decodeInterleavedStereo(url: floatURL, sampleRate: 48_000, maxDuration: 10)
        defer { decoded.samples.deallocate() }
        XCTAssertEqual(decoded.frameCount, frames)
        for i in 0..<frames {
            XCTAssertEqual(decoded.samples[2 * i].bitPattern, Float(left[i]).bitPattern)
            XCTAssertEqual(decoded.samples[2 * i + 1].bitPattern, Float(right[i]).bitPattern)
        }

        let intURL = try standardFile(.pcm16, channels: [left, right], rate: 48_000)
        let ints = try WAVAudioFileDecoder().decodeInterleavedStereo(url: intURL, sampleRate: 48_000, maxDuration: 10)
        defer { ints.samples.deallocate() }
        let streamed = try readAll(intURL)
        for i in 0..<frames {
            XCTAssertEqual(ints.samples[2 * i].bitPattern, streamed.left[i].bitPattern, "same values as a streamed read")
            XCTAssertEqual(ints.samples[2 * i + 1].bitPattern, streamed.right[i].bitPattern)
        }
    }

    // MARK: - Streaming

    func testStreamedReadsEndExactlyAtTheLength() throws {
        let url = try standardFile(.pcm16, channels: [Self.signal(frames: 1000, seed: 0)], rate: 8_000)
        let stream = try WAVAudioFileDecoder().openStream(url: url, chunkFrames: 300)
        var l = [Float](repeating: 0, count: 500), r = l
        func read(_ n: Int) throws -> Int {
            try l.withUnsafeMutableBufferPointer { lp in
                try r.withUnsafeMutableBufferPointer { rp in try stream.read(frameCount: n, left: lp.baseAddress!, right: rp.baseAddress!) }
            }
        }
        XCTAssertEqual(try read(500), 300, "a read never exceeds the chunk size it was opened with")
        XCTAssertEqual(try read(300), 300)
        XCTAssertEqual(try read(300), 300)
        XCTAssertEqual(stream.framePosition, 900)
        XCTAssertEqual(try read(300), 100, "the last read stops at the length")
        XCTAssertEqual(stream.framePosition, 1000)
        XCTAssertEqual(stream.framePosition, stream.lengthFrames)
        XCTAssertEqual(try read(300), 0)
        XCTAssertEqual(try read(0), 0)
    }
}
