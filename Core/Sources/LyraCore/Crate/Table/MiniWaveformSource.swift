import Foundation

// Overhaul ownership: U6 (wave 2). Where the song table's mini waveform comes from (crate plan §3, Waveform column):
// the full-resolution waveform the app already stored, read off the main thread, never analysed here.
//
// The lookup goes by the SONG, never by the list the row came from:
//  - a local file is looked up in the app's one per-file cache by the file itself (content fingerprint + size +
//    modification time), whether the row is a library song, a history entry, a crate or a queue entry. A record's
//    `hasWaveform` flag only knows about import analysis and learned streams, so it is NOT a gate for local files:
//    a deck load or an earlier session fills the cache without touching the flag;
//  - a stream (YouTube Music, Spotify, Apple Music) is looked up in the learned store by its track ID: a song played
//    before shows what was learned while it played; one never played has nothing there.
// A miss shows the flat placeholder line and is asked again after `MiniWaveformRetry.interval`, or at once when the
// record starts saying a waveform exists (an import analysis or a deck load just finished).

/// Where one row's mini waveform is read from.
public enum MiniWaveformLookup: Sendable, Equatable {
    /// The app's per-file waveform cache, keyed by the file at `path`.
    case fileCache(path: String)
    /// The learned store (streams), keyed by `trackID`.
    case learned(trackID: String)

    /// The place to look for `record`'s waveform. Every song has one; whether anything is stored there is only known
    /// by reading it.
    public static func of(_ record: TrackRecord) -> MiniWaveformLookup {
        switch record.source {
        case .local(let path): return .fileCache(path: path)
        case .youtube, .stream: return .learned(trackID: record.source.trackID)
        }
    }
}

/// Reads a row's stored waveform. Thread-safe; it reads files, so call it on a background queue.
public struct MiniWaveformSource: Sendable {
    /// The content hash of a file is read once while the file stays the same (size and modification time).
    public static let sharedKeyMemo = WaveformKeyMemo()

    public let cache: any WaveformCaching
    public let learned: LearnedWaveformStore
    public let keyMemo: WaveformKeyMemo

    public init(cache: any WaveformCaching, learned: LearnedWaveformStore, keyMemo: WaveformKeyMemo = MiniWaveformSource.sharedKeyMemo) {
        self.cache = cache
        self.learned = learned
        self.keyMemo = keyMemo
    }

    /// The stored waveform of `record`'s song, nil when none is stored (or it is empty).
    public func waveform(for record: TrackRecord) -> WaveformData? {
        let data: WaveformData?
        switch MiniWaveformLookup.of(record) {
        case .fileCache(let path):
            guard let key = keyMemo.key(forPath: path, stat: Self.stat,
                                        compute: { WaveformContentHash.cacheKey(for: URL(fileURLWithPath: $0)) }) else { return nil }
            data = cache.waveform(for: key)
        case .learned(let trackID):
            guard learned.hasWaveform(forTrackID: trackID) else { return nil }
            data = learned.waveform(forTrackID: trackID)
        }
        guard let data, !data.isEmpty else { return nil }
        return data
    }

    /// Size and modification time of a file (cheap), nil when it is gone.
    static func stat(_ path: String) -> (size: Int64, modified: Double)? {
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        return (Int64(size), values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }
}

/// When a song whose waveform was not found is looked up again.
public enum MiniWaveformRetry {
    /// A miss is asked again after this long (a deck or the importer may have stored one meanwhile).
    public static let interval: TimeInterval = 30

    /// True when a song that missed at `missedAt` (its record then saying `flaggedThen`) should be read again now.
    /// A record that has started saying a waveform exists is read again at once.
    public static func shouldAskAgain(missedAt: Date, flaggedThen: Bool, flaggedNow: Bool, now: Date) -> Bool {
        if flaggedNow && !flaggedThen { return true }
        return now.timeIntervalSince(missedAt) >= interval
    }
}
