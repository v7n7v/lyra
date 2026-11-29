import Foundation
import LyraCore

/// Reads audio files for the engine and the analysis: the platform half of local-file loading.
///
/// - Mac: `AVFoundationAudioFileDecoder` in the Mac package's `LyraDSP` (AVAudioFile, AVAudioConverter, AVURLAsset,
///   AudioToolbox).
/// - Windows: the Media Foundation decoder in `Windows/`.
/// - Anywhere: `WAVAudioFileDecoder` (PCM and float WAV only), used by Core's tests.
///
/// Users: `LocalDeckPlayer` (deck loading), `DualDeckAudioEngine` (decks and sound pads), `AnalysisService`,
/// `WaveformAnalyzer` and `LibraryImportAnalyzer`.
public protocol AudioFileDecoding: Sendable {
    /// The whole file as interleaved stereo Float32, resampled to `sampleRate` (mono is copied to both channels).
    /// Throws `LocalDeckPlayer.LoadError.tooLong` when the source is longer than `maxDuration` seconds (checked from
    /// the header before decoding, and again while decoding), or the decoder's own error for an unreadable,
    /// undecodable or empty file. The caller owns the returned samples.
    func decodeInterleavedStereo(url: URL, sampleRate: Double, maxDuration: Double) throws -> DecodedInterleavedAudio

    /// Opens the file for reading front to back at its own sample rate, at most `chunkFrames` frames per read.
    /// Used where the analysis streams a song instead of holding all of it (`WaveformAnalyzer`), and for the
    /// native-rate decode of `AnalysisService`.
    func openStream(url: URL, chunkFrames: Int) throws -> any AudioFileStream

    /// Title and artist, asynchronously (may be slow; `LocalDeckPlayer.readMetadata` bounds the wait). Nil fields
    /// when absent.
    func readTitleAndArtist(url: URL) async -> LocalDeckPlayer.MetadataTags

    /// Title and artist, synchronously, for the synchronous `LocalDeckPlayer.load(url:)`.
    func readTitleAndArtistSync(url: URL) -> LocalDeckPlayer.MetadataTags

    /// The crate's tags (title, artist, genre, length) without decoding any audio. Never throws: missing or
    /// unreadable tags are nil. The text is untrusted; implementations clean and cap it.
    func readTrackTags(url: URL) async -> LocalTrackTags
}

/// Decoded audio handed from a decoder to its caller: `frameCount * 2` initialised interleaved floats (L, R) in a
/// block of `capacityFrames * 2` floats allocated with `UnsafeMutablePointer<Float>.allocate`. Ownership of the
/// block passes to the receiver, which deallocates it.
public struct DecodedInterleavedAudio: @unchecked Sendable {
    public let samples: UnsafeMutablePointer<Float>
    public let capacityFrames: Int
    public let frameCount: Int

    public init(samples: UnsafeMutablePointer<Float>, capacityFrames: Int, frameCount: Int) {
        self.samples = samples
        self.capacityFrames = capacityFrames
        self.frameCount = frameCount
    }
}

/// An audio file open for reading, front to back. Used by one thread at a time.
public protocol AudioFileStream: AnyObject {
    /// The file's own sample rate.
    var sampleRate: Double { get }
    /// Channels in the file (1 = mono).
    var channelCount: Int { get }
    /// Length in frames, from the header.
    var lengthFrames: Int64 { get }
    /// The next frame `read` returns.
    var framePosition: Int64 { get }
    /// Reads up to `frameCount` frames (at most the `chunkFrames` the stream was opened with) as two planar
    /// channels: the file's first two channels, or the mono channel in both. Returns the frames read; 0 at the end.
    func read(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int
}
