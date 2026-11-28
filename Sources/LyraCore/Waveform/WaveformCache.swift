import Foundation

// Overhaul ownership: E3 (wave 1). Scaffold placeholder for the per-file waveform cache (waveform plan §3 "Cache").
// FROZEN: `WaveformDiskCache(directory:)`, the `WaveformCaching` conformance, `WaveformDiskCache.defaultDirectory`.
// E3 adds the files (`WaveformData.serialized()`), LRU trim past 500 MB and tests in a temp directory. The
// placeholder keeps entries in memory only and never touches the disk.

public final class WaveformDiskCache: WaveformCaching, @unchecked Sendable {
    public static let maximumBytes: Int64 = 500 * 1024 * 1024

    /// Application Support/Lyra/Waveforms (computed, not created).
    public static var defaultDirectory: URL {
        LyraPaths.applicationSupport.appendingPathComponent("Waveforms", isDirectory: true)
    }

    public let directory: URL
    private let lock = NSLock()
    private var memory: [WaveformCacheKey: WaveformData] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    public func waveform(for key: WaveformCacheKey) -> WaveformData? {
        lock.lock()
        defer { lock.unlock() }
        return memory[key]
    }

    public func store(_ waveform: WaveformData, for key: WaveformCacheKey) {
        lock.lock()
        defer { lock.unlock() }
        memory[key] = waveform
    }

    public func trim(toBytes bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        if bytes <= 0 { memory.removeAll() }
    }
}
