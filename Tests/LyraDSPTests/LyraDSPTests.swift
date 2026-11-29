import XCTest
import LyraCore
@testable import LyraDSP

// The Google Cast tests (the Cast transport is Mac-only); the rest of LyraDSPTests is in Core's LyraDSPCoreTests.
final class LyraDSPTests: XCTestCase {
    // MARK: - Google Cast V2 Codec & WAV Header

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
    }
}
