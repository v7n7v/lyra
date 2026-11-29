#if os(Windows)
import XCTest
import Foundation
import CLyraWinAudio

// MARK: - Helpers

private enum WavFormat {
    case pcm16, pcm24, float32
}

/// Writes a RIFF/WAVE file with the given interleaved Float samples (range -1...1).
private func writeWav(to url: URL, format: WavFormat, rate: Int, channels: Int, samples: [Float]) throws {
    let bytesPerSample: Int
    let tag: UInt16
    switch format {
    case .pcm16: bytesPerSample = 2; tag = 1
    case .pcm24: bytesPerSample = 3; tag = 1
    case .float32: bytesPerSample = 4; tag = 3
    }
    var data = Data()
    for s in samples {
        switch format {
        case .pcm16:
            let v = Int16(max(-32768, min(32767, (s * 32767).rounded())))
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        case .pcm24:
            let v = Int32(max(-8388608, min(8388607, (s * 8388607).rounded())))
            data.append(UInt8(truncatingIfNeeded: v))
            data.append(UInt8(truncatingIfNeeded: v >> 8))
            data.append(UInt8(truncatingIfNeeded: v >> 16))
        case .float32:
            withUnsafeBytes(of: s.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
    }
    func u32(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).littleEndian) { Array($0) } }
    func u16(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt16(v).littleEndian) { Array($0) } }
    var file = Data()
    file.append(contentsOf: Array("RIFF".utf8)); file.append(contentsOf: u32(36 + data.count))
    file.append(contentsOf: Array("WAVE".utf8))
    file.append(contentsOf: Array("fmt ".utf8)); file.append(contentsOf: u32(16))
    file.append(contentsOf: u16(Int(tag))); file.append(contentsOf: u16(channels))
    file.append(contentsOf: u32(rate)); file.append(contentsOf: u32(rate * channels * bytesPerSample))
    file.append(contentsOf: u16(channels * bytesPerSample)); file.append(contentsOf: u16(bytesPerSample * 8))
    file.append(contentsOf: Array("data".utf8)); file.append(contentsOf: u32(data.count))
    file.append(data)
    try file.write(to: url)
}

private func sine(frequency: Double, rate: Int, seconds: Double, amplitude: Double) -> [Float] {
    let n = Int(Double(rate) * seconds)
    return (0..<n).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / Double(rate))) }
}

private func cstr(_ a: [CChar]) -> String {
    String(decoding: a.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

private func wide(_ s: String) -> [UInt16] { Array(s.utf16) + [0] }

private struct Decoded {
    var left: [Float]
    var right: [Float]
    var sourceRate: UInt32
    var sourceChannels: UInt32
    var duration100ns: Int64
}

private func decode(_ url: URL, rate: UInt32 = 48000) throws -> Decoded {
    var hr: Int32 = 0
    let path = wide(url.path)
    guard let dec = path.withUnsafeBufferPointer({ lyra_decoder_open($0.baseAddress, rate, &hr) }) else {
        throw NSError(domain: "lyra", code: Int(hr), userInfo: [NSLocalizedDescriptionKey: "open failed 0x\(String(UInt32(bitPattern: hr), radix: 16))"])
    }
    defer { lyra_decoder_close(dec) }
    var out = Decoded(left: [], right: [], sourceRate: 0, sourceChannels: 0, duration100ns: 0)
    lyra_decoder_source_info(dec, &out.sourceRate, &out.sourceChannels, &out.duration100ns)
    // Odd-sized reads exercise the internal leftover buffer.
    let chunk = 1000
    var buf = [Float](repeating: 0, count: chunk * 2)
    while true {
        let n = lyra_decoder_read(dec, &buf, Int64(chunk))
        if n < 0 { throw NSError(domain: "lyra", code: Int(n), userInfo: [NSLocalizedDescriptionKey: "read failed"]) }
        if n == 0 { break }
        for i in 0..<Int(n) { out.left.append(buf[2 * i]); out.right.append(buf[2 * i + 1]) }
    }
    return out
}

private func positiveZeroCrossings(_ x: [Float]) -> Int {
    var c = 0
    for i in 1..<x.count where x[i - 1] < 0 && x[i] >= 0 { c += 1 }
    return c
}

private func rms(_ x: [Float], skip: Int = 0) -> Double {
    guard x.count > 2 * skip else { return 0 }
    var sum = 0.0
    for v in x[skip..<(x.count - skip)] { sum += Double(v) * Double(v) }
    return (sum / Double(x.count - 2 * skip)).squareRoot()
}

private func decibels(_ ratio: Double) -> Double { 20 * log10(ratio) }

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-winaudio-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Output callback state (plain memory, no Swift allocation on the audio thread)

private struct SineState {
    var phase: Double
    var increment: Double
    var amplitude: Float
    var events: Int32
}

// MARK: - Tests

final class WinAudioLayerTests: XCTestCase {
    func testDeviceEnumeration() throws {
        let count = lyra_device_count()
        XCTAssertGreaterThanOrEqual(count, 0, "enumeration failed: 0x\(String(UInt32(bitPattern: count), radix: 16))")
        if count <= 0 { throw XCTSkip("no active render endpoints") }
        var id = [CChar](repeating: 0, count: 512)
        var name = [CChar](repeating: 0, count: 256)
        var isDefault: Int32 = 0
        XCTAssertEqual(lyra_device_info(0, &id, 512, &name, 256, &isDefault), 0)
        XCTAssertFalse(cstr(id).isEmpty)
        XCTAssertFalse(cstr(name).isEmpty)
        var anyDefault = false
        for i in 0..<count {
            XCTAssertEqual(lyra_device_info(i, &id, 512, &name, 256, &isDefault), 0)
            print("device \(i): \(cstr(name)) default=\(isDefault)")
            if isDefault != 0 { anyDefault = true }
        }
        XCTAssertTrue(anyDefault, "one endpoint should be the default")
        XCTAssertEqual(lyra_device_info(count, &id, 512, &name, 256, &isDefault), -1)
        XCTAssertEqual(lyra_device_info(-1, &id, 512, &name, 256, &isDefault), -1)
    }

    func testDecodeMono16BitResampledTo48kStereo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("mono16.wav")
        let amp = 0.5
        try writeWav(to: url, format: .pcm16, rate: 44100, channels: 1,
                     samples: sine(frequency: 440, rate: 44100, seconds: 2, amplitude: amp))
        let d = try decode(url)
        XCTAssertEqual(d.sourceRate, 44100)
        XCTAssertEqual(d.sourceChannels, 1)
        XCTAssertEqual(Double(d.duration100ns) / 1e7, 2.0, accuracy: 0.01)
        XCTAssertEqual(Double(d.left.count), 96000, accuracy: 400)
        XCTAssertEqual(d.left.count, d.right.count)
        XCTAssertEqual(d.left, d.right, "mono must become identical L and R")
        let crossings = positiveZeroCrossings(d.left)
        XCTAssertEqual(Double(crossings), 880, accuracy: 3, "440 Hz for 2 s")
        let level = decibels(rms(d.left, skip: 2000) / (amp / 2.0.squareRoot()))
        XCTAssertEqual(level, 0, accuracy: 1.0, "amplitude within 1 dB")
    }

    func testDecode24BitStereo48k() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("stereo24.wav")
        let l = sine(frequency: 440, rate: 48000, seconds: 1, amplitude: 0.4)
        let r = sine(frequency: 880, rate: 48000, seconds: 1, amplitude: 0.4)
        var inter = [Float](); inter.reserveCapacity(l.count * 2)
        for i in 0..<l.count { inter.append(l[i]); inter.append(r[i]) }
        try writeWav(to: url, format: .pcm24, rate: 48000, channels: 2, samples: inter)
        let d = try decode(url)
        XCTAssertEqual(d.sourceRate, 48000)
        XCTAssertEqual(d.sourceChannels, 2)
        XCTAssertEqual(Double(d.left.count), 48000, accuracy: 300)
        XCTAssertEqual(Double(positiveZeroCrossings(d.left)), 440, accuracy: 2)
        XCTAssertEqual(Double(positiveZeroCrossings(d.right)), 880, accuracy: 3)
        let level = decibels(rms(d.left, skip: 1000) / (0.4 / 2.0.squareRoot()))
        XCTAssertEqual(level, 0, accuracy: 0.5)
        // 24-bit PCM at the native rate should be a faithful conversion.
        let n = min(d.left.count, l.count)
        var maxError: Float = 0
        for i in 0..<n { maxError = max(maxError, abs(d.left[i] - l[i]), abs(d.right[i] - r[i])) }
        XCTAssertLessThan(maxError, 1e-5)
    }

    func testDecodeFloat32StereoIsBitExact() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("float.wav")
        let l = sine(frequency: 330, rate: 48000, seconds: 1, amplitude: 0.7)
        let r = sine(frequency: 550, rate: 48000, seconds: 1, amplitude: 0.3)
        var inter = [Float](); inter.reserveCapacity(l.count * 2)
        for i in 0..<l.count { inter.append(l[i]); inter.append(r[i]) }
        try writeWav(to: url, format: .float32, rate: 48000, channels: 2, samples: inter)
        let d = try decode(url)
        XCTAssertEqual(d.left.count, l.count, "frame count at native rate must be exact")
        var maxError: Float = 0
        for i in 0..<min(d.left.count, l.count) { maxError = max(maxError, abs(d.left[i] - l[i]), abs(d.right[i] - r[i])) }
        XCTAssertLessThanOrEqual(maxError, 1e-6)
        print("float32 48k decode max error: \(maxError)")
    }

    func testDecodeAIFFIfSupported() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tone.aiff")
        let src = sine(frequency: 440, rate: 48000, seconds: 1, amplitude: 0.5)
        var pcm = Data()
        for s in src {
            let v = Int16(max(-32768, min(32767, (s * 32767).rounded())))
            withUnsafeBytes(of: v.bigEndian) { pcm.append(contentsOf: $0) }
        }
        func be32(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).bigEndian) { Array($0) } }
        var comm = Data()
        comm.append(contentsOf: [0, 1])                 // channels
        comm.append(contentsOf: be32(src.count))        // frames
        comm.append(contentsOf: [0, 16])                // bits
        comm.append(contentsOf: [0x40, 0x0E, 0xBB, 0x80, 0, 0, 0, 0, 0, 0]) // 48000 as 80-bit extended
        var body = Data(Array("AIFF".utf8))
        body.append(contentsOf: Array("COMM".utf8)); body.append(contentsOf: be32(comm.count)); body.append(comm)
        body.append(contentsOf: Array("SSND".utf8)); body.append(contentsOf: be32(pcm.count + 8))
        body.append(contentsOf: [UInt8](repeating: 0, count: 8)); body.append(pcm)
        var file = Data(Array("FORM".utf8)); file.append(contentsOf: be32(body.count)); file.append(body)
        try file.write(to: url)
        let d: Decoded
        do { d = try decode(url) } catch { throw XCTSkip("Media Foundation on this machine cannot open AIFF: \(error)") }
        print("AIFF decode: \(d.left.count) frames, source \(d.sourceRate) Hz / \(d.sourceChannels) ch")
        XCTAssertEqual(Double(d.left.count), 48000, accuracy: 300)
        XCTAssertEqual(Double(positiveZeroCrossings(d.left)), 440, accuracy: 2)
    }

    func testDecodeMissingFileFails() {
        var hr: Int32 = 0
        let path = wide("C:\\definitely\\not\\here.wav")
        let dec = path.withUnsafeBufferPointer { lyra_decoder_open($0.baseAddress, 48000, &hr) }
        XCTAssertNil(dec)
        XCTAssertLessThan(hr, 0)
        lyra_decoder_close(nil)
    }

    func testTagsOnUntaggedWav() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("plain.wav")
        try writeWav(to: url, format: .pcm16, rate: 48000, channels: 1,
                     samples: sine(frequency: 440, rate: 48000, seconds: 0.1, amplitude: 0.5))
        var title = [CChar](repeating: 1, count: 128)
        var artist = [CChar](repeating: 1, count: 128)
        let path = wide(url.path)
        let hr = path.withUnsafeBufferPointer { lyra_read_tags($0.baseAddress, &title, 128, &artist, 128) }
        XCTAssertEqual(hr, 0, "0x\(String(UInt32(bitPattern: hr), radix: 16))")
        XCTAssertEqual(cstr(title), "")
        XCTAssertEqual(cstr(artist), "")
    }

    func testOutputRendersSineAndRestarts() throws {
        guard lyra_device_count() > 0 else { throw XCTSkip("no render endpoint") }
        let state = UnsafeMutablePointer<SineState>.allocate(capacity: 1)
        state.initialize(to: SineState(phase: 0, increment: 2 * Double.pi * 440 / 48000, amplitude: 0.05, events: 0))
        defer { state.deallocate() }

        let render: lyra_render_fn = { ctx, buf, frames in
            let s = ctx!.assumingMemoryBound(to: SineState.self)
            let b = buf!
            var phase = s.pointee.phase
            let inc = s.pointee.increment
            let amp = s.pointee.amplitude
            for i in 0..<Int(frames) {
                let v = amp * Float(sin(phase))
                b[2 * i] = v
                b[2 * i + 1] = v
                phase += inc
                if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            }
            s.pointee.phase = phase
        }
        let event: lyra_event_fn = { ctx, _ in
            ctx!.assumingMemoryBound(to: SineState.self).pointee.events += 1
        }

        var hr: Int32 = 0
        guard let out = lyra_output_create(nil, 48000, 480, render, event, UnsafeMutableRawPointer(state), &hr) else {
            XCTFail("create failed 0x\(String(UInt32(bitPattern: hr), radix: 16))")
            return
        }
        defer { lyra_output_destroy(out) }
        let period = lyra_output_period_frames(out)
        let buffer = lyra_output_buffer_frames(out)
        print("output: period=\(period) frames, buffer=\(buffer) frames, lowLatencyPath=\(lyra_output_uses_low_latency_path(out)), endpointChannels=\(lyra_output_endpoint_channels(out))")
        XCTAssertGreaterThan(period, 0)
        XCTAssertGreaterThanOrEqual(buffer, period)

        XCTAssertEqual(lyra_output_start(out), 0)
        XCTAssertEqual(lyra_output_start(out), 0, "second start while running is a no-op")
        Thread.sleep(forTimeInterval: 3.0)
        lyra_output_stop(out)
        let rendered = lyra_output_rendered_frames(out)
        let underruns = lyra_output_underrun_count(out)
        print("output: rendered=\(rendered) frames in 3 s, underruns=\(underruns)")
        XCTAssertEqual(Double(rendered), 3 * 48000, accuracy: 0.15 * 48000)
        XCTAssertEqual(state.pointee.events, 0, "no device-lost / failure events expected")
        lyra_output_stop(out) // idempotent

        // stop -> start -> stop
        XCTAssertEqual(lyra_output_start(out), 0)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertGreaterThan(lyra_output_rendered_frames(out), 0)
        lyra_output_stop(out)
        lyra_output_stop(out)
    }

    func testDestroyNullIsSafe() {
        lyra_output_destroy(nil)
        lyra_output_stop(nil)
        XCTAssertEqual(lyra_output_period_frames(nil), 0)
        XCTAssertEqual(lyra_output_underrun_count(nil), 0)
    }
}
#endif
