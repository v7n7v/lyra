#if !canImport(AVFoundation)
import Foundation
import CLyraWinAudio

// Windows stand-in for the subset of `AVAudioConverter` that the Mac tests use as their reference decode:
// float32 PCM in (any rate, mono or stereo, interleaved or not) to interleaved float32 stereo out at another
// rate, fed through the pull-style `convert(to:error:withInputFrom:)`.
//
// It is built on the same Media Foundation decoder and resampler `LocalDeckPlayer` uses on Windows, so a
// reference decode and a direct decode of the same file agree sample for sample. Because that resampler works
// on a file, the converter keeps the input it is given and produces all of its output once the input block
// reports `.endOfStream`; until then each call returns `.inputRanDry` with an empty output buffer.
// Compiles to nothing on macOS.

public typealias AVAudioPacketCount = UInt32

public enum AVAudioConverterInputStatus: Int, Sendable {
    case haveData = 0
    case noDataNow = 1
    case endOfStream = 2
}

public enum AVAudioConverterOutputStatus: Int, Sendable {
    case haveData = 0
    case inputRanDry = 1
    case endOfStream = 2
    case error = 3
}

public typealias AVAudioConverterInputBlock = (AVAudioPacketCount, UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer?

public final class AVAudioConverter {
    public let inputFormat: AVAudioFormat
    public let outputFormat: AVAudioFormat

    private var inputFrames: [Float] = []        // interleaved, inputFormat.channelCount channels
    private var inputEnded = false
    private var decoded: [Float]?                // interleaved stereo at the output rate, once produced
    private var delivered = 0                    // frames of `decoded` already handed out
    private var failure: NSError?

    /// Float32 in; interleaved float32 stereo out.
    public init?(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
        guard inputFormat.commonFormat == .pcmFormatFloat32, outputFormat.commonFormat == .pcmFormatFloat32,
              outputFormat.isInterleaved, outputFormat.channelCount == 2,
              inputFormat.channelCount >= 1, inputFormat.channelCount <= 2 else { return nil }
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
    }

    public func reset() {
        inputFrames = []
        inputEnded = false
        decoded = nil
        delivered = 0
        failure = nil
    }

    public func convert(to outputBuffer: AVAudioPCMBuffer, error outError: UnsafeMutablePointer<NSError?>?,
                        withInputFrom inputBlock: AVAudioConverterInputBlock) -> AVAudioConverterOutputStatus {
        outputBuffer.frameLength = 0
        guard outputBuffer.format.isInterleaved, outputBuffer.format.channelCount == 2 else {
            outError?.pointee = NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError),
                                        userInfo: [NSLocalizedDescriptionKey: "AVAudioConverter: output buffer must be interleaved stereo"])
            return .error
        }

        if !inputEnded {
            var status = AVAudioConverterInputStatus.haveData
            let buffer = inputBlock(outputBuffer.frameCapacity, &status)
            if status == .haveData, let buffer { append(buffer) }
            if status == .endOfStream { inputEnded = true }
            if !inputEnded { return .inputRanDry }
        }

        if decoded == nil { decoded = produce() }
        if let failure {
            outError?.pointee = failure
            return .error
        }
        guard let decoded, let destination = outputBuffer.floatChannelData?[0] else { return .endOfStream }
        let total = decoded.count / 2
        let frames = min(Int(outputBuffer.frameCapacity), total - delivered)
        if frames > 0 {
            decoded.withUnsafeBufferPointer { destination.update(from: $0.baseAddress! + delivered * 2, count: frames * 2) }
            delivered += frames
        }
        outputBuffer.frameLength = AVAudioFrameCount(frames)
        return delivered >= total ? .endOfStream : .haveData
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        let channels = Int(inputFormat.channelCount)
        let frames = Int(buffer.frameLength)
        guard frames > 0, buffer.format.channelCount == inputFormat.channelCount,
              let data = buffer.floatChannelData else { return }
        if buffer.format.isInterleaved {
            inputFrames.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames * channels))
        } else {
            for frame in 0..<frames {
                for channel in 0..<channels { inputFrames.append(data[channel][frame]) }
            }
        }
    }

    /// Writes the input as a float32 WAV at the input rate and decodes it, resampled, at the output rate.
    private func produce() -> [Float] {
        let channels = Int(inputFormat.channelCount)
        let totalFrames = inputFrames.count / channels
        guard totalFrames > 0 else { return [] }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-converter-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            guard let writeFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate,
                                                  channels: inputFormat.channelCount, interleaved: true),
                  let buffer = AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: AVAudioFrameCount(totalFrames)),
                  let data = buffer.floatChannelData else {
                failure = Self.error("cannot allocate the conversion buffer")
                return []
            }
            inputFrames.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: totalFrames * channels) }
            buffer.frameLength = AVAudioFrameCount(totalFrames)
            do {   // the file is finalised when it goes out of scope
                let file = try AVAudioFile(forWriting: url, settings: writeFormat.settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: true)
                try file.write(from: buffer)
            }
        } catch {
            failure = error as NSError
            return []
        }

        var hr: Int32 = 0
        let rate = UInt32(outputFormat.sampleRate.rounded())
        guard let decoder = lyraWithWidePath(url, { lyra_decoder_open($0, rate, &hr) }) else {
            failure = Self.error("cannot resample (HRESULT 0x\(String(UInt32(bitPattern: hr), radix: 16, uppercase: true)))")
            return []
        }
        defer { lyra_decoder_close(decoder) }
        var out: [Float] = []
        let chunk = 16_384
        var scratch = [Float](repeating: 0, count: chunk * 2)
        while true {
            let frames = scratch.withUnsafeMutableBufferPointer { lyra_decoder_read(decoder, $0.baseAddress!, Int64(chunk)) }
            if frames < 0 {
                failure = Self.error("resampling failed (HRESULT 0x\(String(UInt32(bitPattern: Int32(truncatingIfNeeded: frames)), radix: 16, uppercase: true)))")
                return []
            }
            if frames == 0 { break }
            out.append(contentsOf: scratch[0..<Int(frames) * 2])
        }
        return out
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError),
                userInfo: [NSLocalizedDescriptionKey: "AVAudioConverter: \(message)"])
    }
}
#endif
