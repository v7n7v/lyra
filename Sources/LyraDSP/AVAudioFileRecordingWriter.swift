import AVFoundation
import Foundation
import LyraDSPCore

/// The Mac's `RecordingFileWriter`: an `AVAudioFile` with exactly the settings `MixRecorder` used before the split
/// (32-bit float little-endian interleaved linear PCM; `.wav` from the file name).
public struct AVAudioFileRecordingWriter: RecordingFileWriter {
    public init() {}

    public func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: true
        ) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "MixRecorder: cannot create stereo Float32 format"
            ])
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true
        )
        _ = format // format is embodied by `file.processingFormat`
        return AVAudioRecordingFile(file: file)
    }
}

/// An open `AVAudioFile`; each write copies one interleaved chunk into an `AVAudioPCMBuffer`.
final class AVAudioRecordingFile: RecordingFile {
    private var file: AVAudioFile?

    init(file: AVAudioFile) {
        self.file = file
    }

    /// Throws when the file is closed or no buffer can be made, so `MixRecorder` stops the recording (and counts no
    /// frames) instead of dropping audio while it shows REC.
    func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws {
        guard let file else {
            throw Self.error("the recording file is already closed")
        }
        guard frameCount > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let destination = buffer.floatChannelData?[0] else {
            throw Self.error("cannot allocate a \(frameCount)-frame write buffer")
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        destination.update(from: samples, count: frameCount * 2)
        try file.write(from: buffer)
    }

    /// Releasing the `AVAudioFile` closes it and finalises the header.
    func close() {
        file = nil
    }

    private static func error(_ text: String) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
            NSLocalizedDescriptionKey: "MixRecorder: \(text)"
        ])
    }
}
