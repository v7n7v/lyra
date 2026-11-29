#if os(Windows)
import Foundation
import CLyraWinAudio
import LyraCore
import LyraDSPCore

/// The Windows `AudioFileDecoding`: Media Foundation (through `CLyraWinAudio`) reads whatever the system's codecs read
/// (MP3, AAC/M4A, FLAC, WAV, AIFF, WMA, ...). Encoder priming and padding the container declares (MP3 LAME/Xing,
/// MP4 iTunSMPB or edit list) is trimmed, so a decoded file has its original length (the CoreAudio convention).
///
/// - `decodeInterleavedStereo`: the whole file at the engine's rate, in one pre-sized block.
/// - `openStream`: front to back at the file's own rate (analysis and waveforms).
/// - tags: title and artist from the Media Foundation property store, the length from the container.
public struct MFAudioFileDecoder: AudioFileDecoding {
    public typealias LoadError = LocalDeckPlayer.LoadError

    public init() {}

    // MARK: Whole-file decode

    /// Decodes (and resamples, up- or down-mixing to stereo) the whole file straight into one pre-sized buffer, so the
    /// PCM exists once. Refuses files longer than `maxDuration` (from the container's header before decoding, and
    /// again while decoding, for a header that under-reports).
    public func decodeInterleavedStereo(url: URL, sampleRate targetSampleRate: Double,
                                        maxDuration: Double) throws -> DecodedInterleavedAudio {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        var hr: Int32 = 0
        let rate = UInt32(targetSampleRate.rounded())
        guard let decoder = lyraWithWidePath(url, { lyra_decoder_open($0, rate, &hr) }) else {
            throw lyraWinAudioError("Cannot decode \(url.lastPathComponent)", hresult: hr)
        }
        defer { lyra_decoder_close(decoder) }
        var sourceRate: UInt32 = 0, sourceChannels: UInt32 = 0
        var duration100ns: Int64 = 0
        lyra_decoder_source_info(decoder, &sourceRate, &sourceChannels, &duration100ns)
        let sourceSeconds = Double(duration100ns) / 10_000_000
        if sourceSeconds > maxDuration {
            throw LoadError.tooLong(fileName: url.lastPathComponent, seconds: sourceSeconds, limitSeconds: maxDuration)
        }

        // Sized from the duration plus slack; an unknown or under-reported duration grows the buffer by a
        // quarter at a time, up to the cap.
        let chunk = 8192
        let maxFrames = Int((maxDuration * targetSampleRate).rounded(.up)) + chunk
        var capacity = sourceSeconds > 0
            ? min(maxFrames, Int((sourceSeconds * targetSampleRate).rounded(.up)) + chunk + 4096)
            : min(maxFrames, Int(targetSampleRate * 60))
        var storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
        var written = 0
        var handedOff = false
        defer { if !handedOff { storage.deallocate() } }

        while true {
            if capacity - written < chunk, capacity < maxFrames {
                let grown = min(maxFrames, max(written + chunk, capacity + capacity / 4))
                let bigger = UnsafeMutablePointer<Float>.allocate(capacity: grown * 2)
                bigger.initialize(from: storage, count: written * 2)
                storage.deallocate()
                storage = bigger
                capacity = grown
            }
            let room = min(chunk, capacity - written)
            guard room > 0 else {
                throw LoadError.tooLong(fileName: url.lastPathComponent,
                                        seconds: Double(written) / targetSampleRate,
                                        limitSeconds: maxDuration)
            }
            let frames = lyra_decoder_read(decoder, storage + written * 2, Int64(room))
            if frames < 0 {
                throw lyraWinAudioError("Decoding \(url.lastPathComponent) failed", hresult: Int32(truncatingIfNeeded: frames))
            }
            if frames == 0 { break }
            written += Int(frames)
        }

        guard written > 0 else {
            throw lyraWinAudioError("Decoded zero frames from \(url.lastPathComponent)", hresult: Int32(bitPattern: 0x8000_4005))
        }
        handedOff = true
        return DecodedInterleavedAudio(samples: storage, capacityFrames: capacity, frameCount: written)
    }

    // MARK: Streaming

    public func openStream(url: URL, chunkFrames: Int) throws -> any AudioFileStream {
        try MFAudioFileStream(url: url, chunkFrames: chunkFrames)
    }

    // MARK: Tags

    public func readTitleAndArtist(url: URL) async -> LocalDeckPlayer.MetadataTags {
        readTitleAndArtistSync(url: url)
    }

    public func readTitleAndArtistSync(url: URL) -> LocalDeckPlayer.MetadataTags {
        let (title, artist) = Self.rawTags(url)
        return LocalDeckPlayer.MetadataTags(title: title.isEmpty ? nil : title, artist: artist.isEmpty ? nil : artist)
    }

    /// Title, artist, genre (`PKEY_Music_Genre`; several genres joined with ", ") and length.
    public func readTrackTags(url: URL) async -> LocalTrackTags {
        var tags = LocalTrackTags()
        let (title, artist) = Self.rawTags(url)
        let cleanTitle = ResolverText.cleanField(title, max: TrackRecord.maxTextLength)
        let cleanArtist = ResolverText.cleanField(artist, max: TrackRecord.maxTextLength)
        tags.title = cleanTitle.isEmpty ? nil : cleanTitle
        tags.artist = cleanArtist.isEmpty ? nil : cleanArtist
        let cleanGenre = ResolverText.cleanField(Self.rawGenre(url), max: TrackRecord.maxTextLength)
        tags.genre = cleanGenre.isEmpty ? nil : cleanGenre
        if let seconds = Self.durationSeconds(of: url), seconds < Self.maxReasonableSeconds { tags.durationSeconds = seconds }
        return tags
    }

    /// Longest file the tag reader reports a length for (the analysis refuses longer ones too).
    static let maxReasonableSeconds: Double = 24 * 3600

    private static func rawTags(_ url: URL) -> (title: String, artist: String) {
        var title = [CChar](repeating: 0, count: 1024)
        var artist = [CChar](repeating: 0, count: 1024)
        let status = lyraWithWidePath(url) { lyra_read_tags($0, &title, 1024, &artist, 1024) }
        guard status >= 0 else { return ("", "") }
        return (title.withUnsafeBufferPointer { String(cString: $0.baseAddress!) },
                artist.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }

    private static func rawGenre(_ url: URL) -> String {
        var genre = [CChar](repeating: 0, count: 1024)
        let status = lyraWithWidePath(url) { lyra_read_genre($0, &genre, 1024) }
        guard status >= 0 else { return "" }
        return genre.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    // MARK: Duration

    /// The file's length in seconds from the container (no decoding), nil when it cannot be opened or states none.
    /// The duration reader `SoundCatalog` and the queue's local items use on Windows.
    public static func durationSeconds(of url: URL) -> Double? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var hr: Int32 = 0
        guard let decoder = lyraWithWidePath(url, { lyra_decoder_open_native_rate($0, &hr) }) else { return nil }
        defer { lyra_decoder_close(decoder) }
        var rate: UInt32 = 0, channels: UInt32 = 0
        var duration100ns: Int64 = 0
        lyra_decoder_source_info(decoder, &rate, &channels, &duration100ns)
        let exact = lyra_decoder_exact_frames(decoder)
        let seconds: Double
        if exact >= 0, rate > 0 {
            seconds = Double(exact) / Double(rate)
        } else {
            seconds = Double(duration100ns) / 10_000_000
        }
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }
}

/// A file open for reading at its own sample rate through Media Foundation.
///
/// The container usually states the exact length (gapless metadata); otherwise `lengthFrames` starts as the duration's
/// estimate and is corrected as the stream ends: a stream that ends early shortens it, and when the position reaches
/// the estimate the rest of the stream is decoded into a tail buffer and the length grows to the true end (nothing is
/// truncated). When not even a duration is known, a throwaway pass counts the frames first.
///
/// Channels: mono stays mono, anything wider is mixed down to stereo by Media Foundation; `channelCount` is at most 2.
final class MFAudioFileStream: AudioFileStream {
    let sampleRate: Double
    let channelCount: Int
    private(set) var lengthFrames: Int64 = 0
    private(set) var framePosition: Int64 = 0

    private let url: URL
    private let rate: UInt32
    private let chunkFrames: Int
    private var decoder: OpaquePointer?
    private var lengthIsExact = false
    /// Interleaved stereo scratch for one decoder read.
    private var stereo: [Float]
    /// Frames beyond the estimated length (interleaved stereo); served once `tailStart >= 0` and the position got there.
    private var tail: [Float] = []
    private var tailStart: Int64 = -1

    init(url: URL, chunkFrames: Int) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        self.url = url
        self.chunkFrames = max(1, chunkFrames)
        stereo = [Float](repeating: 0, count: self.chunkFrames * 2)
        var hr: Int32 = 0
        // One open: the decoder is created at the file's own rate, which we learn from it.
        guard let first = lyraWithWidePath(url, { lyra_decoder_open_native_rate($0, &hr) }) else {
            throw lyraWinAudioError("Cannot decode \(url.lastPathComponent)", hresult: hr)
        }
        var sourceRate: UInt32 = 0, sourceChannels: UInt32 = 0
        var duration: Int64 = 0
        lyra_decoder_source_info(first, &sourceRate, &sourceChannels, &duration)
        rate = sourceRate > 0 ? sourceRate : 48_000
        sampleRate = Double(rate)
        channelCount = Int(min(max(sourceChannels, 1), 2))
        decoder = first
        let exact = lyra_decoder_exact_frames(first)
        if exact >= 0 {
            lengthFrames = exact
            lengthIsExact = true
        } else if duration > 0 {
            lengthFrames = Int64((Double(duration) / 1e7 * Double(rate)).rounded())
        } else {
            var total: Int64 = 0
            while true {
                let n = try pull(self.chunkFrames)
                if n == 0 { break }
                total += Int64(n)
            }
            lengthFrames = total
            tailStart = total
            try reopen()
        }
    }

    deinit {
        if let decoder { lyra_decoder_close(decoder) }
    }

    private func reopen() throws {
        if let decoder { lyra_decoder_close(decoder) }
        decoder = nil
        var hr: Int32 = 0
        guard let opened = lyraWithWidePath(url, { lyra_decoder_open($0, rate, &hr) }) else {
            throw lyraWinAudioError("Cannot decode \(url.lastPathComponent)", hresult: hr)
        }
        decoder = opened
    }

    /// Decodes up to `frames` stereo frames into `stereo`; returns the count (0 at the end of the stream).
    private func pull(_ frames: Int) throws -> Int {
        guard let decoder else { return 0 }
        if stereo.count < frames * 2 { stereo = [Float](repeating: 0, count: frames * 2) }
        let n = stereo.withUnsafeMutableBufferPointer { lyra_decoder_read(decoder, $0.baseAddress!, Int64(frames)) }
        if n < 0 { throw lyraWinAudioError("Decoding \(url.lastPathComponent) failed", hresult: Int32(truncatingIfNeeded: n)) }
        return Int(n)
    }

    /// Decodes whatever is left after the estimated length into `tail` and extends the length to the true end.
    private func locateEnd() throws {
        tailStart = lengthFrames
        var extra: [Float] = []
        while true {
            let n = try pull(16_384)
            if n == 0 { break }
            extra.append(contentsOf: stereo[0..<(n * 2)])
        }
        tail = extra
        lengthFrames += Int64(extra.count / 2)
    }

    func read(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        let wanted = min(max(0, frameCount), chunkFrames)
        guard wanted > 0 else { return 0 }
        // The part the decoder stream serves: up to the length (exact, or the estimate), or up to where the tail starts.
        if tailStart < 0, framePosition >= lengthFrames {
            if lengthIsExact { return 0 }
            try locateEnd()
        }
        let decoderEnd = tailStart >= 0 ? tailStart : lengthFrames
        if framePosition < decoderEnd {
            let fromDecoder = Int(min(Int64(wanted), decoderEnd - framePosition))
            let n = try pull(fromDecoder)
            if n == 0 {
                // The stream ended before the estimate: that is the real length.
                lengthFrames = framePosition
                tailStart = framePosition
                tail = []
                return 0
            }
            for i in 0..<n {
                left[i] = stereo[i * 2]
                right[i] = stereo[i * 2 + 1]
            }
            framePosition += Int64(n)
            if tailStart < 0, !lengthIsExact, framePosition >= lengthFrames { try locateEnd() }
            return n
        }
        // Frames past the estimate, decoded earlier by locateEnd().
        let available = Int(lengthFrames - framePosition)
        let n = min(wanted, available)
        guard n > 0 else { return 0 }
        let first = Int(framePosition - tailStart)
        for i in 0..<n {
            left[i] = tail[(first + i) * 2]
            right[i] = tail[(first + i) * 2 + 1]
        }
        framePosition += Int64(n)
        return n
    }
}
#endif
