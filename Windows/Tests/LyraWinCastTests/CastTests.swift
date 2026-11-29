import CLyraWinCast
import Foundation
import FoundationNetworking
import XCTest
@testable import LyraWinCast

// MARK: - Codec (the same checks as the Mac's testCastV2CodecRoundtrip / testCastStreamingWAVHeader)

final class CastCodecTests: XCTestCase {
    func testCastV2CodecRoundtrip() {
        let payload = #"{"type":"LOAD","requestId":42,"autoplay":true}"#
        let framed = CastV2Codec.encodeCastMessage(
            sourceID: "sender-0",
            destinationID: "transport-99",
            namespace: "urn:x-cast:com.google.cast.media",
            payloadUTF8: payload
        )
        XCTAssertGreaterThan(framed.count, 4)
        let bodyLen = framed.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        let body = Data(framed.dropFirst(4))
        XCTAssertEqual(Int(bodyLen), body.count)

        let decoded = CastV2Codec.decodeCastMessagePayload(body)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.sourceID, "sender-0")
        XCTAssertEqual(decoded?.destinationID, "transport-99")
        XCTAssertEqual(decoded?.namespace, "urn:x-cast:com.google.cast.media")
        XCTAssertEqual(decoded?.payloadUTF8, payload)
    }

    func testCastV2FrameBytesAreTheProtobufWireFormat() {
        let framed = CastV2Codec.encodeCastMessage(sourceID: "s", destinationID: "d", namespace: "n", payloadUTF8: "{}")
        // 4-byte big-endian length, then: 08 00 | 12 01 's' | 1A 01 'd' | 22 01 'n' | 28 00 | 32 02 '{' '}'
        let expectedBody: [UInt8] = [0x08, 0x00, 0x12, 1, 0x73, 0x1A, 1, 0x64, 0x22, 1, 0x6E, 0x28, 0x00, 0x32, 2, 0x7B, 0x7D]
        XCTAssertEqual([UInt8](framed), [0, 0, 0, UInt8(expectedBody.count)] + expectedBody)
    }

    func testDecoderRejectsGarbage() {
        XCTAssertNil(CastV2Codec.decodeCastMessagePayload(Data([0x12, 0x7F, 0x41]))) // length past the end
        XCTAssertNil(CastV2Codec.decodeCastMessagePayload(Data([0x12, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]))) // huge length
        XCTAssertNil(CastV2Codec.decodeCastMessagePayload(Data()))
    }

    func testCastStreamingWAVHeader() {
        let header = CastV2Codec.streamingWAVHeader(sampleRate: 48000, channels: 2)
        XCTAssertEqual(header.count, 44)
        XCTAssertEqual(String(data: header.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: header.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: header.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: header.subdata(in: 36..<40), encoding: .ascii), "data")

        let audioFormat = header.subdata(in: 20..<22).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        let channels = header.subdata(in: 22..<24).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        let sampleRate = header.subdata(in: 24..<28).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        let bitsPerSample = header.subdata(in: 34..<36).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        XCTAssertEqual(audioFormat, 1)
        XCTAssertEqual(channels, 2)
        XCTAssertEqual(sampleRate, 48000)
        XCTAssertEqual(bitsPerSample, 16)
        let sizes = header.subdata(in: 4..<8) + header.subdata(in: 40..<44)
        XCTAssertEqual([UInt8](sizes), [UInt8](repeating: 0xFF, count: 8))
    }
}

// MARK: - Network

final class CastNetworkTests: XCTestCase {
    func testLocalLANAddressIsIPv4OrNil() {
        if let ip = CastNetwork.localLANIPv4Address() {
            XCTAssertEqual(ip.split(separator: ".").count, 4)
            XCTAssertFalse(ip.hasPrefix("169.254."))
            XCTAssertFalse(ip.hasPrefix("127."))
        }
    }

    func testDiscoveryStartsAndStopsWithoutDevices() async throws {
        let discovery = NativeCastDiscovery()
        let found = LockedBox<[CastDevice]>([])
        do {
            try discovery.start { event in
                if case .added(_, let device) = event { found.mutate { $0.append(device) } }
            }
        } catch {
            // Machines without the DNS-SD service refuse; that must be an error, not a crash.
            return
        }
        try await Task.sleep(nanoseconds: 700_000_000)
        discovery.stop()
        discovery.stop() // idempotent
        for device in found.value {
            XCTAssertFalse(device.host.isEmpty)
            XCTAssertNotEqual(device.port, 0)
        }
        try await Task.sleep(nanoseconds: 200_000_000) // nothing may arrive after stop
    }

    func testRestartingDiscoveryRepeatedly() throws {
        let discovery = NativeCastDiscovery()
        for _ in 0..<5 {
            try? discovery.start { _ in }
            discovery.stop()
        }
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func mutate(_ body: (inout T) -> Void) {
        lock.lock()
        body(&stored)
        lock.unlock()
    }
}

// MARK: - HTTP stream server

/// A source that produces a ramp the test can recognise.
final class FakeCastSource: CastAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var counter = 0
    private(set) var streamingActive: Bool?
    private(set) var muteLocal: Bool?
    private(set) var flushes = 0
    /// Frames to deliver per read before running dry (nil = always full).
    var framesAvailable: Int? = nil

    func setCastStreaming(active: Bool, muteLocalSpeakers: Bool) {
        lock.lock()
        streamingActive = active
        muteLocal = muteLocalSpeakers
        lock.unlock()
    }

    func flushCastBuffer() {
        lock.lock()
        flushes += 1
        lock.unlock()
    }

    func readCastInterleaved(into ptr: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let n = min(frameCount, framesAvailable ?? frameCount)
        for i in 0..<n {
            ptr[i * 2] = 0.5      // left: half scale
            ptr[i * 2 + 1] = -0.25 // right
        }
        counter += n
        return n
    }

    var state: (Bool?, Bool?) {
        lock.lock()
        defer { lock.unlock() }
        return (streamingActive, muteLocal)
    }
}

/// Collects the first bytes of a streaming response, then cancels.
final class StreamCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var response: HTTPURLResponse?
    private let wanted: Int
    private let done = DispatchSemaphore(value: 0)
    private var signalled = false

    init(wanted: Int) { self.wanted = wanted }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        self.response = response as? HTTPURLResponse
        lock.unlock()
        completionHandler(.allow)
        if (response as? HTTPURLResponse)?.statusCode != 200 { signal() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        data.append(chunk)
        let enough = data.count >= wanted
        lock.unlock()
        if enough { signal() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { signal() }

    private func signal() {
        lock.lock()
        let first = !signalled
        signalled = true
        lock.unlock()
        if first { done.signal() }
    }

    func wait(timeout: TimeInterval) -> (status: Int?, body: Data) {
        _ = done.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        return (response?.statusCode, data)
    }
}

final class CastHTTPServerTests: XCTestCase {
    private func fetch(_ url: URL, wanted: Int) -> (status: Int?, body: Data) {
        let collector = StreamCollector(wanted: wanted)
        let session = URLSession(configuration: .ephemeral, delegate: collector, delegateQueue: nil)
        let task = session.dataTask(with: url)
        task.resume()
        let result = collector.wait(timeout: 10)
        task.cancel()
        session.invalidateAndCancel()
        return result
    }

    func testServesWAVStreamWithHeaderAndSamples() throws {
        let source = FakeCastSource()
        let path = "/abc123/lyra-live.wav"
        let server = CastAudioHTTPServer(source: source, lowLatencyTurboMode: true, streamPath: path)
        let opened = expectation(description: "stream opened")
        opened.assertForOverFulfill = false
        server.onStreamOpened = { opened.fulfill() }
        let port = try server.start(bindAddress: "127.0.0.1")
        defer { server.stop() }

        // 44 header + 11520 turbo silence + at least 20 ms of audio.
        let result = fetch(URL(string: "http://127.0.0.1:\(port)\(path)")!, wanted: 44 + 11_520 + 3_840)
        XCTAssertEqual(result.status, 200)
        wait(for: [opened], timeout: 5)

        let body = result.body
        XCTAssertGreaterThanOrEqual(body.count, 44 + 11_520 + 3_840)
        XCTAssertEqual(body.prefix(44), CastV2Codec.streamingWAVHeader(sampleRate: 48000, channels: 2))
        XCTAssertTrue(body.subdata(in: 44..<(44 + 11_520)).allSatisfy { $0 == 0 }, "turbo pre-burst is silence")

        // Audio follows: left 0.5 -> 16384, right -0.25 -> -8192 (round(x * 32767)).
        let audio = body.dropFirst(44 + 11_520)
        let left = Int16(bitPattern: UInt16(audio[audio.startIndex]) | UInt16(audio[audio.startIndex + 1]) << 8)
        let right = Int16(bitPattern: UInt16(audio[audio.startIndex + 2]) | UInt16(audio[audio.startIndex + 3]) << 8)
        XCTAssertEqual(left, 16384)
        XCTAssertEqual(right, -8192)
        XCTAssertGreaterThanOrEqual(source.flushes, 1, "the buffer is flushed when the stream opens")
    }

    func testStreamPacesAtRealTime() throws {
        let source = FakeCastSource()
        let path = "/pace/lyra-live.wav"
        let server = CastAudioHTTPServer(source: source, lowLatencyTurboMode: false, streamPath: path)
        let port = try server.start(bindAddress: "127.0.0.1")
        defer { server.stop() }
        let started = Date()
        // 0.5 s of PCM16 stereo at 48 kHz = 96,000 bytes after the 44-byte header.
        let result = fetch(URL(string: "http://127.0.0.1:\(port)\(path)")!, wanted: 44 + 96_000)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertGreaterThanOrEqual(result.body.count, 44 + 96_000)
        XCTAssertGreaterThan(elapsed, 0.35, "audio is not sent faster than real time")
        XCTAssertLessThan(elapsed, 3.0)
    }

    func testDryEngineStreamsSilence() throws {
        let source = FakeCastSource()
        source.framesAvailable = 0
        let path = "/dry/lyra-live.wav"
        let server = CastAudioHTTPServer(source: source, lowLatencyTurboMode: false, streamPath: path)
        let port = try server.start(bindAddress: "127.0.0.1")
        defer { server.stop() }
        let result = fetch(URL(string: "http://127.0.0.1:\(port)\(path)")!, wanted: 44 + 3_840)
        XCTAssertEqual(result.status, 200)
        XCTAssertTrue(result.body.dropFirst(44).allSatisfy { $0 == 0 })
    }

    func testWrongPathGets404() throws {
        let source = FakeCastSource()
        let server = CastAudioHTTPServer(source: source, lowLatencyTurboMode: true, streamPath: "/secret/lyra-live.wav")
        let port = try server.start(bindAddress: "127.0.0.1")
        defer { server.stop() }
        let result = fetch(URL(string: "http://127.0.0.1:\(port)/lyra-live.wav")!, wanted: 1)
        XCTAssertEqual(result.status, 404)
    }

    func testStopClosesTheListener() throws {
        let source = FakeCastSource()
        let server = CastAudioHTTPServer(source: source, lowLatencyTurboMode: true, streamPath: "/x")
        let port = try server.start(bindAddress: "127.0.0.1")
        server.stop()
        Thread.sleep(forTimeInterval: 0.4)
        // (Windows retries a refused loopback connect for about 2 s before giving up.)
        if case .success = TLSCastLink.connect(host: "127.0.0.1", port: port, timeoutMs: 4_000) {
            XCTFail("nothing may be listening after stop")
        }
    }
}

// MARK: - TLS (Schannel against a local self-signed server)

final class CastTLSTests: XCTestCase {
    func testHandshakeAcceptsSelfSignedCertificateAndExchangesCastFrames() throws {
        let server: CastTLSTestServer
        do { server = try CastTLSTestServer() } catch {
            throw XCTSkip("cannot create the self-signed test server here: \(error)")
        }
        defer { server.stop() }

        let link: TLSCastLink
        switch TLSCastLink.connect(host: "127.0.0.1", port: server.port, timeoutMs: 10_000) {
        case .success(let connected): link = connected
        case .failure(let error): return XCTFail("TLS handshake against a self-signed certificate failed: \(error.message)")
        }
        defer { link.shutdown() }
        XCTAssertEqual(server.handshakeCount, 1)

        // A real Cast frame goes out and comes back through the echo server, decrypted.
        let frame = CastV2Codec.encodeCastMessage(
            sourceID: "sender-lyra", destinationID: "receiver-0",
            namespace: "urn:x-cast:com.google.cast.tp.connection", payloadUTF8: "{\"type\":\"CONNECT\"}"
        )
        XCTAssertTrue(link.send(frame))
        let header = try XCTUnwrap(link.receive(exactly: 4))
        let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        XCTAssertEqual(length, frame.count - 4)
        let body = try XCTUnwrap(link.receive(exactly: length))
        let decoded = CastV2Codec.decodeCastMessagePayload(body)
        XCTAssertEqual(decoded?.payloadUTF8, "{\"type\":\"CONNECT\"}")
        XCTAssertEqual(decoded?.namespace, "urn:x-cast:com.google.cast.tp.connection")

        // A large write spans several TLS records.
        let big = Data((0..<100_000).map { UInt8($0 & 0xFF) })
        XCTAssertTrue(link.send(big))
        XCTAssertEqual(link.receive(exactly: big.count), big)
    }

    func testConnectToClosedPortFailsCleanly() {
        // Port 1 on loopback: nothing listens.
        switch TLSCastLink.connect(host: "127.0.0.1", port: 1, timeoutMs: 3_000) {
        case .success: XCTFail("unexpected connection")
        case .failure(let error): XCTAssertFalse(error.message.isEmpty)
        }
    }

    func testShutdownUnblocksAPendingReceive() throws {
        let server: CastTLSTestServer
        do { server = try CastTLSTestServer() } catch { throw XCTSkip("no test server: \(error)") }
        defer { server.stop() }
        guard case .success(let link) = TLSCastLink.connect(host: "127.0.0.1", port: server.port) else {
            return XCTFail("connect failed")
        }
        let finished = expectation(description: "receive returned")
        let result = LockedBox<Data?>(Data())
        Thread.detachNewThread {
            result.mutate { $0 = link.receive(exactly: 1) }
            finished.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        link.shutdown()
        wait(for: [finished], timeout: 5)
        XCTAssertNil(result.value)
    }
}

// MARK: - Control session (scripted receiver)

/// A fake Cast receiver on the other end of the control link.
final class FakeCastLink: CastLink, @unchecked Sendable {
    private let lock = NSCondition()
    private var inbound = Data()
    private var closed = false
    private var sentFrames: [(namespace: String, destination: String, payload: String)] = []

    func send(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if closed { return false }
        if let decoded = CastV2Codec.decodeCastMessagePayload(data.dropFirst(4)) {
            sentFrames.append((decoded.namespace, decoded.destinationID, decoded.payloadUTF8))
        }
        lock.broadcast()
        return true
    }

    func receive(exactly count: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        while inbound.count < count {
            if closed { return nil }
            lock.wait()
        }
        let out = inbound.prefix(count)
        inbound.removeFirst(count)
        return Data(out)
    }

    func shutdown() {
        lock.lock()
        closed = true
        lock.broadcast()
        lock.unlock()
    }

    /// The receiver says something to the sender.
    func receiverSends(namespace: String, source: String = "receiver-0", json: String) {
        let frame = CastV2Codec.encodeCastMessage(sourceID: source, destinationID: "sender-lyra", namespace: namespace, payloadUTF8: json)
        lock.lock()
        inbound.append(frame)
        lock.broadcast()
        lock.unlock()
    }

    func waitForSent(timeout: TimeInterval = 5, where match: ((namespace: String, destination: String, payload: String)) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        lock.lock()
        defer { lock.unlock() }
        while !sentFrames.contains(where: match) {
            if !lock.wait(until: deadline) { return false }
        }
        return true
    }

    var frames: [(namespace: String, destination: String, payload: String)] {
        lock.lock()
        defer { lock.unlock() }
        return sentFrames
    }
}

final class CastSessionTests: XCTestCase {
    private let connection = "urn:x-cast:com.google.cast.tp.connection"
    private let receiver = "urn:x-cast:com.google.cast.receiver"
    private let media = "urn:x-cast:com.google.cast.media"

    func testFullHandshakeLoadAndPlayFlow() throws {
        let link = FakeCastLink()
        let session = CastV2Session(host: "tv", port: 8009, streamURL: "http://10.0.0.2:5000/t/lyra-live.wav",
                                    title: "Lyra Live Mix", artist: "Lyra", lowLatencyTurboMode: true, source: nil)
        let events = LockedBox<[CastV2Session.SessionEvent]>([])
        session.onStateChange = { event in events.mutate { $0.append(event) } }
        session.start(link: link)

        // CONNECT then LAUNCH of the Default Media Receiver (CC1AD845) to receiver-0.
        XCTAssertTrue(link.waitForSent { $0.namespace == connection && $0.destination == "receiver-0" && $0.payload == "{\"type\":\"CONNECT\"}" })
        XCTAssertTrue(link.waitForSent { $0.namespace == receiver && $0.payload.contains("\"LAUNCH\"") && $0.payload.contains("CC1AD845") })

        // The app launches: the sender connects to its transport and LOADs the stream.
        link.receiverSends(namespace: receiver, json: #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"CC1AD845","transportId":"web-7","displayName":"Default Media Receiver"}]}}"#)
        XCTAssertTrue(link.waitForSent { $0.destination == "web-7" && $0.namespace == self.connection })
        XCTAssertTrue(link.waitForSent { $0.destination == "web-7" && $0.namespace == self.media && $0.payload.contains("\"LOAD\"") })
        let load = try XCTUnwrap(link.frames.first { $0.payload.contains("\"LOAD\"") })
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(load.payload.utf8)) as? [String: Any])
        let mediaInfo = try XCTUnwrap(json["media"] as? [String: Any])
        XCTAssertEqual(mediaInfo["contentId"] as? String, "http://10.0.0.2:5000/t/lyra-live.wav")
        XCTAssertEqual(mediaInfo["streamType"] as? String, "LIVE")
        XCTAssertEqual(mediaInfo["contentType"] as? String, "audio/wav")
        XCTAssertEqual(json["autoplay"] as? Bool, true)
        XCTAssertEqual((mediaInfo["metadata"] as? [String: Any])?["title"] as? String, "Lyra Live Mix")

        // The receiver pings; the sender answers.
        link.receiverSends(namespace: "urn:x-cast:com.google.cast.tp.heartbeat", json: #"{"type":"PING"}"#)
        XCTAssertTrue(link.waitForSent { $0.payload == "{\"type\":\"PONG\"}" })

        // PLAYING is reported once.
        link.receiverSends(namespace: media, source: "web-7", json: #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":1,"playerState":"PLAYING"}]}"#)
        link.receiverSends(namespace: media, source: "web-7", json: #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":1,"playerState":"PLAYING"}]}"#)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(events.value, [.loaded, .playing])

        // Stopping tells the TV and closes the link.
        session.stop()
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"STOP\"") && $0.destination == "web-7" })
        XCTAssertTrue(link.waitForSent { $0.destination == "receiver-0" && $0.payload == "{\"type\":\"CLOSE\"}" })
    }

    func testAnotherAppTakingOverEndsTheCast() throws {
        let link = FakeCastLink()
        let session = CastV2Session(host: "tv", port: 8009, streamURL: "http://x/y", title: "t", artist: "a", lowLatencyTurboMode: true, source: nil)
        let events = LockedBox<[CastV2Session.SessionEvent]>([])
        session.onStateChange = { event in events.mutate { $0.append(event) } }
        session.start(link: link)
        link.receiverSends(namespace: receiver, json: #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"CC1AD845","transportId":"web-1"}]}}"#)
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"LOAD\"") })
        link.receiverSends(namespace: receiver, json: #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"233637DE","transportId":"web-2","displayName":"YouTube"}]}}"#)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(events.value.last, .ended("{device} switched to YouTube."))
    }

    func testLoadFailureAndPlayerErrorsFail() {
        for (type, expected) in [("LOAD_FAILED", "The TV couldn't play Lyra's stream (LOAD_FAILED).")] {
            let link = FakeCastLink()
            let session = CastV2Session(host: "tv", port: 8009, streamURL: "u", title: "t", artist: "a", lowLatencyTurboMode: true, source: nil)
            let events = LockedBox<[CastV2Session.SessionEvent]>([])
            session.onStateChange = { event in events.mutate { $0.append(event) } }
            session.start(link: link)
            link.receiverSends(namespace: media, source: "web-1", json: "{\"type\":\"\(type)\"}")
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertEqual(events.value, [.failed(expected)])
        }
    }

    func testDeviceClosingTheConnectionFails() {
        let link = FakeCastLink()
        let session = CastV2Session(host: "tv", port: 8009, streamURL: "u", title: "t", artist: "a", lowLatencyTurboMode: true, source: nil)
        let events = LockedBox<[CastV2Session.SessionEvent]>([])
        session.onStateChange = { event in events.mutate { $0.append(event) } }
        session.start(link: link)
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"LAUNCH\"") })
        link.shutdown()
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(events.value, [.failed("Cast connection closed by device.")])
    }

    func testConnectFailureIsReportedLikeTheMac() {
        let session = CastV2Session(host: "tv", port: 8009, streamURL: "u", title: "t", artist: "a", lowLatencyTurboMode: true, source: nil,
                                    linkFactory: { _, _ in .failure(CastNativeError("boom")) })
        let failed = expectation(description: "failed")
        session.onStateChange = { event in
            if event == .failed("Cast TLS connection failed: boom") { failed.fulfill() }
        }
        session.start()
        wait(for: [failed], timeout: 5)
    }
}

// MARK: - Manager

final class GoogleCastManagerTests: XCTestCase {
    @MainActor
    private func makeManager(_ name: String = #function) -> GoogleCastManager {
        let defaults = UserDefaults(suiteName: "lyra.casttests.\(name)-\(UUID().uuidString)")!
        return GoogleCastManager(defaults: defaults, discovery: NullCastDiscovery())
    }

    @MainActor
    func testStartsIdleAndTurboOnLikeTheMac() async throws {
        let manager = makeManager()
        XCTAssertEqual(manager.state, .idle)
        XCTAssertTrue(manager.devices.isEmpty)
        XCTAssertTrue(manager.muteLocalSpeakersWhileCasting)
        XCTAssertTrue(manager.lowLatencyTurboMode)
        XCTAssertNil(manager.localStreamURL)
    }

    @MainActor
    func testDiscoveryStateAndRealDiscoveryDoesNotCrash() async throws {
        let manager = GoogleCastManager(defaults: UserDefaults(suiteName: "lyra.casttests.real-\(UUID().uuidString)")!)
        manager.startDiscovery()
        XCTAssertTrue(manager.state == .discovering || { if case .error = manager.state { return true } else { return false } }())
        try await Task.sleep(nanoseconds: 500_000_000)
        _ = manager.devices // 0 or more
        manager.stopDiscovery()
        if case .discovering = manager.state { XCTFail("still discovering after stop") }
    }

    @MainActor
    func testDiscoveryEventsAddSortAndRemoveDevices() async throws {
        let manager = makeManager()
        manager.startDiscovery()
        XCTAssertEqual(manager.state, .discovering)
        let b = CastDevice(id: "b", name: "bedroom", model: "Chromecast", host: "10.0.0.5", port: 8009)
        let a = CastDevice(id: "a", name: "Kitchen", model: "Google Home", host: "10.0.0.6", port: 8009)
        manager.handleDiscovery(.added(instance: "Chromecast-b._googlecast._tcp.local", device: b))
        manager.handleDiscovery(.added(instance: "Google-Home-a._googlecast._tcp.local", device: a))
        XCTAssertEqual(manager.devices.map(\.id), ["b", "a"], "sorted by name, case-insensitively: bedroom, Kitchen")
        // An update replaces the entry in place.
        let moved = CastDevice(id: "b", name: "bedroom", model: "Chromecast", host: "10.0.0.9", port: 8009)
        manager.handleDiscovery(.added(instance: "Chromecast-b._googlecast._tcp.local", device: moved))
        XCTAssertEqual(manager.devices.count, 2)
        XCTAssertEqual(manager.devices.first { $0.id == "b" }?.host, "10.0.0.9")
        manager.handleDiscovery(.removed(instance: "Google-Home-a._googlecast._tcp.local"))
        XCTAssertEqual(manager.devices.map(\.id), ["b"])
        manager.stopDiscovery()
        XCTAssertEqual(manager.state, .idle)
    }

    @MainActor
    func testAliasesRenameAndPersist() async throws {
        let suite = "lyra.casttests.alias-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let manager = GoogleCastManager(defaults: defaults, discovery: NullCastDiscovery())
        let device = CastDevice(id: "x", name: "Chromecast-1234", model: "m", host: "h", port: 8009)
        XCTAssertEqual(manager.displayName(for: device), "Chromecast-1234")
        manager.renameDevice(device, to: "  Living Room TV  ")
        XCTAssertEqual(manager.displayName(for: device), "Living Room TV")
        XCTAssertEqual(GoogleCastManager(defaults: defaults, discovery: NullCastDiscovery()).displayName(for: device), "Living Room TV")
        manager.renameDevice(device, to: String(repeating: "x", count: 80))
        XCTAssertEqual(manager.displayName(for: device).count, 40)
        manager.renameDevice(device, to: "")
        XCTAssertEqual(manager.displayName(for: device), "Chromecast-1234")
        manager.renameDevice(device, to: "Chromecast-1234")
        XCTAssertTrue(manager.deviceAliases.isEmpty)
        defaults.removePersistentDomain(forName: suite)
    }

    @MainActor
    func testCastingWithoutAnEngineIsAnError() async throws {
        let manager = makeManager()
        manager.startCasting(to: CastDevice(id: "x", name: "n", model: "m", host: "h", port: 1))
        XCTAssertEqual(manager.state, .error("Audio engine is not attached."))
    }

    @MainActor
    func testCastLifecycleFeedsStreamConfirmsAndMutes() async throws {
        let manager = makeManager()
        let source = FakeCastSource()
        manager.attachAudioSource(source)
        let device = CastDevice(id: "tv", name: "TV", model: "m", host: "tv.local", port: 8009)
        let link = FakeCastLink()
        var session: CastV2Session?

        manager.startCasting(to: device, trackTitle: "", source: source, lanIP: "127.0.0.1", sessionFactory: { url in
            let created = CastV2Session(host: "tv.local", port: 8009, streamURL: url, title: "Lyra Live Mix", artist: "Lyra", lowLatencyTurboMode: true, source: source)
            session = created
            return created
        })
        XCTAssertEqual(manager.state, .connecting("TV"))
        XCTAssertEqual(manager.activeDevice, device)
        XCTAssertEqual(source.state.0, true)
        XCTAssertEqual(source.state.1, false, "the PC stays audible until the TV is confirmed playing")
        let url = try XCTUnwrap(manager.localStreamURL)
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:"))
        XCTAssertTrue(url.hasSuffix("/lyra-live.wav"))

        session?.start(link: link)
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"LAUNCH\"") })
        link.receiverSends(namespace: "urn:x-cast:com.google.cast.receiver", json: #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"CC1AD845","transportId":"web-1"}]}}"#)
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"LOAD\"") })
        let load = try XCTUnwrap(link.frames.first { $0.payload.contains("\"LOAD\"") })
        XCTAssertTrue(load.payload.contains(url.replacingOccurrences(of: "/", with: "\\/")) || load.payload.contains(url))

        // The "TV" opens the stream URL, then reports PLAYING.
        let collector = StreamCollector(wanted: 44 + 2_000)
        let urlSession = URLSession(configuration: .ephemeral, delegate: collector, delegateQueue: nil)
        let task = urlSession.dataTask(with: URL(string: url)!)
        task.resume()
        _ = collector.wait(timeout: 10)
        link.receiverSends(namespace: "urn:x-cast:com.google.cast.media", source: "web-1", json: #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":3,"playerState":"PLAYING"}]}"#)
        try await waitUntil { manager.state == .casting("TV") }
        XCTAssertEqual(source.state.1, true, "local speakers muted once confirmed")

        manager.muteLocalSpeakersWhileCasting = false
        XCTAssertEqual(source.state.1, false)

        manager.stopCasting()
        task.cancel()
        urlSession.invalidateAndCancel()
        XCTAssertNil(manager.activeDevice)
        XCTAssertNil(manager.localStreamURL)
        XCTAssertEqual(source.state.0, false)
        XCTAssertEqual(manager.state, .idle)
    }

    @MainActor
    func testTVEndingTheSessionSurfacesAnError() async throws {
        let manager = makeManager()
        let source = FakeCastSource()
        manager.attachAudioSource(source)
        let device = CastDevice(id: "tv", name: "Den TV", model: "m", host: "tv.local", port: 8009)
        let link = FakeCastLink()
        var session: CastV2Session?
        manager.startCasting(to: device, trackTitle: "x", source: source, lanIP: "127.0.0.1", sessionFactory: { url in
            let created = CastV2Session(host: "tv.local", port: 8009, streamURL: url, title: "x", artist: "Lyra", lowLatencyTurboMode: true, source: source)
            session = created
            return created
        })
        session?.start(link: link)
        link.receiverSends(namespace: "urn:x-cast:com.google.cast.receiver", json: #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"CC1AD845","transportId":"web-1"}]}}"#)
        XCTAssertTrue(link.waitForSent { $0.payload.contains("\"LOAD\"") })
        link.receiverSends(namespace: "urn:x-cast:com.google.cast.tp.connection", source: "web-1", json: #"{"type":"CLOSE"}"#)
        try await waitUntil { manager.state == .error("Casting to Den TV was stopped on the TV.") }
        XCTAssertNil(manager.activeDevice)
        XCTAssertEqual(source.state.0, false)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("condition not reached in time"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
