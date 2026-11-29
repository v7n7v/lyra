import Foundation

// Overhaul ownership: E3 (wave 1). Where a streamed track's full-resolution learned waveform is kept: one `.lywf`
// file per track in its own folder (the library file keeps only the 360-slice summary, so it never grows by
// 290 KB per song). Files are named by a SHA-256 of the track ID, never by the ID itself. Only analysis columns
// are stored, never audio.

public final class LearnedWaveformStore: @unchecked Sendable {
    /// Size cap: least recently used waveforms go first.
    public static let maximumBytes: Int64 = 250 * 1024 * 1024

    /// Application Support/Lyra/LearnedWaveforms (computed, not created).
    public static var defaultDirectory: URL {
        LyraPaths.applicationSupport.appendingPathComponent("LearnedWaveforms", isDirectory: true)
    }

    public let directory: URL
    public let limitBytes: Int64
    private let files: WaveformFileStore

    public init(directory: URL, limitBytes: Int64 = LearnedWaveformStore.maximumBytes) {
        self.directory = directory
        self.limitBytes = max(0, limitBytes)
        self.files = WaveformFileStore(directory: directory)
    }

    /// The file a track's waveform is kept in (a hash of the ID, never the ID).
    public static func fileName(forTrackID trackID: String) -> String {
        "\(WaveformContentHash.fileStem(forTrackID: trackID))-v\(WaveformData.formatVersion).\(WaveformFileStore.fileExtension)"
    }

    /// The learned waveform of `trackID`, nil when none was stored (or it is unreadable). An upsampled 360-slice
    /// summary saved by an older build is removed on the way out (`LearnedWaveformMigration.removingLegacyUpsample`);
    /// a file holding nothing else reads as nil.
    public func waveform(forTrackID trackID: String) -> WaveformData? {
        guard !trackID.isEmpty, let stored = files.read(Self.fileName(forTrackID: trackID)) else { return nil }
        let cleaned = LearnedWaveformMigration.removingLegacyUpsample(from: stored)
        return LearnedWaveformMigration.hasMeasuredColumns(cleaned) ? cleaned : nil
    }

    public func hasWaveform(forTrackID trackID: String) -> Bool {
        !trackID.isEmpty && files.exists(Self.fileName(forTrackID: trackID))
    }

    /// Stores (replaces) the waveform. Returns false for an empty waveform or a refusing disk.
    @discardableResult
    public func store(_ waveform: WaveformData, forTrackID trackID: String) -> Bool {
        guard !trackID.isEmpty, !waveform.isEmpty else { return false }
        return files.write(waveform, name: Self.fileName(forTrackID: trackID), limitBytes: limitBytes)
    }

    public func remove(trackID: String) {
        guard !trackID.isEmpty else { return }
        files.remove(Self.fileName(forTrackID: trackID))
    }

    public func totalBytes() -> Int64 { files.totalBytes() }
}
