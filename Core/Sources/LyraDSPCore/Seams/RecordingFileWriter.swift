import Foundation

/// Creates the file a mix recording is written to: the platform half of `MixRecorder`.
///
/// - Mac: `AVAudioFileRecordingWriter` in the Mac package's `LyraDSP` (an `AVAudioFile`, 32-bit float WAV).
/// - Windows: the WAV writer in `Windows/`.
public protocol RecordingFileWriter: Sendable {
    /// Creates (or truncates) `url` for interleaved stereo Float32 at `sampleRate`. Throws when the file cannot be
    /// created.
    func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile
}

/// A recording file open for writing. `MixRecorder`'s writer queue is its only user.
public protocol RecordingFile: AnyObject {
    /// Appends `frameCount` interleaved stereo frames. Throws on a disk error (for example a full disk).
    func write(interleaved samples: UnsafePointer<Float>, frameCount: Int) throws
    /// Finishes the file (header and sizes) so everything written so far is a valid file. Called once; the file is
    /// not written after it.
    func close()
}

/// The writer an engine gets when its app supplies none: recording is unavailable and `startRecording` throws.
public struct UnavailableRecordingFileWriter: RecordingFileWriter {
    public struct Unavailable: LocalizedError {
        public var errorDescription: String? { "Recording is not available in this build." }
    }

    public init() {}

    public func createFile(at url: URL, sampleRate: Double) throws -> any RecordingFile {
        throw Unavailable()
    }
}
