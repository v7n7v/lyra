import AVFoundation
import AudioToolbox
import Foundation
import LyraCore
import LyraDSPCore

/// The Mac's `AudioFileDecoding`: everything `AVAudioFile` reads (MP3, WAV, FLAC, M4A, AIFF, ...), resampled with
/// `AVAudioConverter`; tags from `AVURLAsset` and AudioToolbox. The bodies are today's code from `LocalDeckPlayer`,
/// `AnalysisService` and `WaveformAnalyzer`, moved here unchanged when the portable part went to Core.
public struct AVFoundationAudioFileDecoder: AudioFileDecoding {
    public typealias MetadataTags = LocalDeckPlayer.MetadataTags
    public typealias LoadError = LocalDeckPlayer.LoadError

    public init() {}

    /// Decodes and resamples the whole file straight into one pre-sized buffer (audit #4: the PCM exists once,
    /// not as an array plus a copy). Refuses files longer than `maxDuration`. (Moved verbatim from
    /// `LocalDeckPlayer.decodePCM`.)
    public func decodeInterleavedStereo(url: URL, sampleRate targetSampleRate: Double,
                                        maxDuration: Double) throws -> DecodedInterleavedAudio {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let totalFrames = file.length
        let sourceSeconds = sourceFormat.sampleRate > 0 ? Double(totalFrames) / sourceFormat.sampleRate : 0
        if sourceSeconds > maxDuration {
            throw LoadError.tooLong(fileName: url.lastPathComponent, seconds: sourceSeconds, limitSeconds: maxDuration)
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: true
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot create 48kHz stereo converter"
            ])
        }

        // Decode + resample the whole file in chunks.
        let sourceChunkFrames: AVAudioFrameCount = 8192
        let ratio = targetSampleRate / sourceFormat.sampleRate
        let outputChunkFrames = AVAudioFrameCount((Double(sourceChunkFrames) * ratio).rounded(.up)) + 2048
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceChunkFrames),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputChunkFrames) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: cannot allocate decode buffers"
            ])
        }

        // Sized from the file length at the target rate plus room for the resampler tail; the real frame count
        // is recorded at the end. A file whose length was under-reported grows the buffer (rare), up to the cap.
        let chunk = Int(outputChunkFrames)
        let maxFrames = Int((maxDuration * targetSampleRate).rounded(.up)) + chunk
        var capacity = min(maxFrames, Int((Double(totalFrames) * ratio).rounded(.up)) + chunk + 4096)
        var storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        var written = 0
        var handedOff = false
        defer { if !handedOff { storage.deallocate() } }

        func appendOutput() throws {
            let frames = Int(outputBuffer.frameLength)
            guard frames > 0, let channel = outputBuffer.floatChannelData?[0] else { return }
            if written + frames > capacity {
                guard written + frames <= maxFrames else {
                    throw LoadError.tooLong(fileName: url.lastPathComponent,
                                            seconds: Double(written + frames) / targetSampleRate,
                                            limitSeconds: maxDuration)
                }
                let grown = min(maxFrames, max(written + frames, capacity + capacity / 4))
                let bigger = UnsafeMutablePointer<Float>.allocate(capacity: grown * 2)
                bigger.initialize(from: storage, count: written * 2)
                storage.deallocate()
                storage = bigger
                capacity = grown
            }
            (storage + written * 2).initialize(from: channel, count: frames * 2)
            written += frames
        }

        // Feed the converter one chunk per call. Between chunks the input block
        // reports `.noDataNow` (NOT `.endOfStream`, which would latch the
        // converter's end state and silently drop every later chunk when
        // resampling, e.g. 44.1 kHz MP3s). Reads are bounded by the file length
        // because `AVAudioFile.read` throws when asked to read at EOF.
        while file.framePosition < totalFrames {
            let remaining = totalFrames - file.framePosition
            try file.read(into: sourceBuffer, frameCount: AVAudioFrameCount(min(Int64(sourceChunkFrames), remaining)))
            if sourceBuffer.frameLength == 0 { break }

            var handedOver = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if handedOver {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                handedOver = true
                outStatus.pointee = .haveData
                return sourceBuffer
            }
            if status == .error, let conversionError { throw conversionError }
            try appendOutput()
        }

        // Drain the resampler tail.
        while true {
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error, let conversionError { throw conversionError }
            try appendOutput()
            if status == .endOfStream || outputBuffer.frameLength == 0 { break }
        }

        guard written > 0 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFileStreamError_UnsupportedFileType), userInfo: [
                NSLocalizedDescriptionKey: "LocalDeckPlayer: decoded zero frames from \(url.lastPathComponent)"
            ])
        }
        handedOff = true
        return DecodedInterleavedAudio(samples: storage, capacityFrames: capacity, frameCount: written)
    }

    public func openStream(url: URL, chunkFrames: Int) throws -> any AudioFileStream {
        try AVAudioFileStream(url: url, chunkFrames: chunkFrames)
    }

    /// Title/artist from AVAsset common metadata (ID3, iTunes, ...). (Moved verbatim from
    /// `LocalDeckPlayer.loadCommonTags`.)
    public func readTitleAndArtist(url: URL) async -> MetadataTags {
        var tags = MetadataTags()
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return tags }
        for item in items {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyTitle {
                tags.title = try? await item.load(.stringValue)
            } else if key == .commonKeyArtist {
                tags.artist = try? await item.load(.stringValue)
            }
        }
        return tags
    }

    /// Synchronous title/artist for the synchronous `load(url:)`: AudioToolbox's info dictionary (ID3 and the
    /// container's own tags), which reads the file directly instead of waiting on a task. (Moved verbatim from
    /// `LocalDeckPlayer.readMetadataSync`.)
    public func readTitleAndArtistSync(url: URL) -> MetadataTags {
        var fileID: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fileID else { return MetadataTags() }
        defer { AudioFileClose(fileID) }
        var info: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioFileGetProperty(fileID, kAudioFilePropertyInfoDictionary, &size, &info) == noErr,
              let dictionary = info?.takeRetainedValue() as? [String: Any] else { return MetadataTags() }
        return MetadataTags(title: dictionary[kAFInfoDictionary_Title] as? String,
                            artist: dictionary[kAFInfoDictionary_Artist] as? String)
    }

    /// The crate's tags (title, artist, genre, length) from `LocalTrackTagReader`.
    public func readTrackTags(url: URL) async -> LocalTrackTags {
        await LocalTrackTagReader.read(url)
    }
}

/// An `AVAudioFile` read front to back in the file's processing format (deinterleaved Float32 at the file's rate),
/// one `AVAudioPCMBuffer` of `chunkFrames` reused for every read: the read loop `AnalysisService` and
/// `WaveformAnalyzer` ran on `AVAudioFile` directly before the split.
final class AVAudioFileStream: AudioFileStream {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    let sampleRate: Double
    let channelCount: Int
    let lengthFrames: Int64

    init(url: URL, chunkFrames: Int) throws {
        file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        sampleRate = format.sampleRate
        channelCount = Int(format.channelCount)
        lengthFrames = file.length
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, chunkFrames))) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "AVAudioFileStream: cannot allocate a read buffer"
            ])
        }
        self.buffer = buffer
    }

    var framePosition: Int64 { file.framePosition }

    func read(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        // `AVAudioFile.read` throws when asked to read at the end, so the request is bounded by what is left (the
        // protocol's contract: 0 at the end).
        let remaining = max(0, file.length - file.framePosition)
        let want = AVAudioFrameCount(min(Int64(max(0, frameCount)), Int64(buffer.frameCapacity), remaining))
        guard want > 0 else { return 0 }
        try file.read(into: buffer, frameCount: want)
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        guard let data = buffer.floatChannelData else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioFormatUnsupportedDataFormatError), userInfo: [
                NSLocalizedDescriptionKey: "AVAudioFileStream: the file did not decode to Float32"
            ])
        }
        left.update(from: data[0], count: n)
        right.update(from: channelCount > 1 ? data[1] : data[0], count: n)
        return n
    }
}
