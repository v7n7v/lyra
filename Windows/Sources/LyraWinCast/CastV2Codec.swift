import Foundation

// Ported from Sources/LyraDSP/GoogleCastManager.swift (Mac), commit 1e54d79 (the codec is unchanged; the Mac file
// also holds Network/Security code, so it cannot be compiled on Windows as is).

/// Wire-format framing and WAV header helpers for Google Cast V2 over TLS.
public enum CastV2Codec: Sendable {
    public static func encodeCastMessage(
        sourceID: String,
        destinationID: String,
        namespace: String,
        payloadUTF8: String
    ) -> Data {
        var body = Data()
        // Field 1: protocol_version = CASTV2_1_0 (0), varint
        body.append(0x08)
        body.append(0x00)
        // Field 2: source_id (string)
        appendStringField(tag: 0x12, value: sourceID, to: &body)
        // Field 3: destination_id (string)
        appendStringField(tag: 0x1A, value: destinationID, to: &body)
        // Field 4: namespace (string)
        appendStringField(tag: 0x22, value: namespace, to: &body)
        // Field 5: payload_type = STRING (0), varint
        body.append(0x28)
        body.append(0x00)
        // Field 6: payload_utf8 (string)
        appendStringField(tag: 0x32, value: payloadUTF8, to: &body)

        var frame = Data(capacity: 4 + body.count)
        var bigLen = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &bigLen) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    public static func decodeCastMessagePayload(_ body: Data) -> (
        namespace: String,
        sourceID: String,
        destinationID: String,
        payloadUTF8: String
    )? {
        var offset = 0
        var namespace = ""
        var sourceID = ""
        var destinationID = ""
        var payloadUTF8 = ""

        while offset < body.count {
            guard let tag = readVarint(body, offset: &offset) else { return nil }
            let fieldNumber = tag >> 3
            let wireType = tag & 0x07

            switch wireType {
            case 0: // varint
                guard readVarint(body, offset: &offset) != nil else { return nil }
            case 2: // length-delimited
                guard let len = readVarint(body, offset: &offset) else { return nil }
                // (The Mac converts with Int(len), which traps on a hostile length; a bad frame is just rejected here.)
                guard len <= UInt64(body.count - offset) else { return nil }
                let byteCount = Int(len)
                let slice = body.subdata(in: (body.startIndex + offset)..<(body.startIndex + offset + byteCount))
                offset += byteCount
                let str = String(data: slice, encoding: .utf8) ?? ""
                switch fieldNumber {
                case 2: sourceID = str
                case 3: destinationID = str
                case 4: namespace = str
                case 6: payloadUTF8 = str
                default: break
                }
            case 1: // 64-bit
                guard offset + 8 <= body.count else { return nil }
                offset += 8
            case 5: // 32-bit
                guard offset + 4 <= body.count else { return nil }
                offset += 4
            default:
                return nil
            }
        }

        guard !namespace.isEmpty || !payloadUTF8.isEmpty else { return nil }
        return (namespace: namespace, sourceID: sourceID, destinationID: destinationID, payloadUTF8: payloadUTF8)
    }

    /// 44-byte RIFF/WAVE PCM16 header with `0xFFFFFFFF` streaming chunk sizes.
    public static func streamingWAVHeader(sampleRate: UInt32 = 48000, channels: UInt16 = 2) -> Data {
        var data = Data(capacity: 44)
        let bitsPerSample: UInt16 = 16
        let blockAlign: UInt16 = channels &* (bitsPerSample / 8)
        let byteRate: UInt32 = sampleRate &* UInt32(blockAlign)
        let unknownSize = UInt32(0xFFFFFFFF).littleEndian

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(unknownSize, to: &data)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16), to: &data)                   // PCM fmt chunk size
        appendLE(UInt16(1), to: &data)                    // AudioFormat = 1 (PCM)
        appendLE(channels, to: &data)
        appendLE(sampleRate, to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(bitsPerSample, to: &data)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(unknownSize, to: &data)
        return data
    }

    private static func appendStringField(tag: UInt8, value: String, to data: inout Data) {
        let utf8 = Data(value.utf8)
        data.append(tag)
        appendVarint(UInt64(utf8.count), to: &data)
        data.append(utf8)
    }

    private static func appendVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while true {
            if v < 0x80 {
                data.append(UInt8(v))
                return
            }
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    private static func readVarint(_ data: Data, offset: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < data.count {
            let byte = data[data.startIndex + offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
