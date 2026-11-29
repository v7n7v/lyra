import Foundation

// Overhaul ownership: E3 (wave 1). The per-file waveform cache (waveform plan §3 "Cache"): one `.lywf` file per
// analysed audio file in Application Support/Lyra/Waveforms, keyed by content fingerprint + size + modification
// time + format version, trimmed by least recent use past 500 MB. FROZEN: `WaveformDiskCache(directory:)`, the
// `WaveformCaching` conformance, `WaveformDiskCache.defaultDirectory`.

/// A folder of serialized waveforms with least-recently-used trimming. Used by `WaveformDiskCache` (keyed by
/// file) and `LearnedWaveformStore` (keyed by streamed track). "Last used" is the file's modification date,
/// refreshed on every read, so the order survives a restart.
final class WaveformFileStore: @unchecked Sendable {
    static let fileExtension = "lywf"

    let directory: URL
    private let ioLock = NSLock()
    private var knownBytes: Int64?

    init(directory: URL) {
        self.directory = directory
    }

    private func url(for name: String) -> URL { directory.appendingPathComponent(name, isDirectory: false) }

    /// The stored waveform, or nil (missing, unreadable, another format version). A corrupt file is deleted.
    /// Marks the file as just used.
    func read(_ name: String) -> WaveformData? {
        let fileURL = url(for: name)
        guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]) else { return nil }
        guard let waveform = WaveformData(serialized: data) else {
            ioLock.lock()
            if let size = Self.size(of: fileURL) { knownBytes = knownBytes.map { max(0, $0 - size) } }
            try? FileManager.default.removeItem(at: fileURL)
            ioLock.unlock()
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return waveform
    }

    /// Writes atomically (a crash never leaves a torn file). Returns false when the disk refused.
    @discardableResult
    func write(_ waveform: WaveformData, name: String, limitBytes: Int64) -> Bool {
        let data = waveform.serialized()
        ioLock.lock()
        defer { ioLock.unlock() }
        let fileURL = url(for: name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let replaced = Self.size(of: fileURL) ?? 0
            try data.write(to: fileURL, options: [.atomic])
            if knownBytes == nil { knownBytes = scanLocked().reduce(0) { $0 + $1.size } }
            else { knownBytes = (knownBytes ?? 0) + Int64(data.count) - replaced }
        } catch {
            return false
        }
        if let total = knownBytes, total > limitBytes { trimLocked(toBytes: limitBytes) }
        return true
    }

    func remove(_ name: String) {
        ioLock.lock()
        defer { ioLock.unlock() }
        let fileURL = url(for: name)
        if let size = Self.size(of: fileURL) { knownBytes = knownBytes.map { max(0, $0 - size) } }
        try? FileManager.default.removeItem(at: fileURL)
    }

    func removeAll() {
        ioLock.lock()
        defer { ioLock.unlock() }
        for entry in scanLocked() { try? FileManager.default.removeItem(at: entry.url) }
        knownBytes = 0
    }

    func trim(toBytes bytes: Int64) {
        ioLock.lock()
        defer { ioLock.unlock() }
        trimLocked(toBytes: max(0, bytes))
    }

    /// Total bytes of waveform files on disk.
    func totalBytes() -> Int64 {
        ioLock.lock()
        defer { ioLock.unlock() }
        let total = scanLocked().reduce(0) { $0 + $1.size }
        knownBytes = total
        return total
    }

    func fileNames() -> [String] {
        ioLock.lock()
        defer { ioLock.unlock() }
        return scanLocked().map { $0.url.lastPathComponent }.sorted()
    }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(for: name).path) }

    // MARK: Locked helpers

    private struct Entry { let url: URL; let size: Int64; let lastUsed: Date }

    private func scanLocked() -> [Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { fileURL in
            guard fileURL.pathExtension == Self.fileExtension,
                  let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            return Entry(url: fileURL, size: Int64(size), lastUsed: values.contentModificationDate ?? .distantPast)
        }
    }

    /// Entries of an older format version go first, then the least recently used.
    private func trimLocked(toBytes limit: Int64) {
        var entries = scanLocked()
        var total = entries.reduce(0) { $0 + $1.size }
        defer { knownBytes = total }
        guard total > limit else { return }
        let suffix = "-v\(WaveformData.formatVersion).\(Self.fileExtension)"
        entries.sort { a, b in
            let aOld = !a.url.lastPathComponent.hasSuffix(suffix), bOld = !b.url.lastPathComponent.hasSuffix(suffix)
            if aOld != bOld { return aOld }
            if a.lastUsed != b.lastUsed { return a.lastUsed < b.lastUsed }
            return a.url.lastPathComponent < b.url.lastPathComponent
        }
        for entry in entries where total > limit {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { total -= entry.size }
        }
    }

    private static func size(of url: URL) -> Int64? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return Int64(size)
    }
}

public final class WaveformDiskCache: WaveformCaching, @unchecked Sendable {
    public static let maximumBytes: Int64 = 500 * 1024 * 1024
    /// Recently used waveforms kept decoded in memory (a deck load right after an import analysis is instant).
    static let memoryEntries = 6

    /// Application Support/Lyra/Waveforms (computed, not created).
    public static var defaultDirectory: URL {
        LyraPaths.applicationSupport.appendingPathComponent("Waveforms", isDirectory: true)
    }

    public let directory: URL
    /// Size cap of this instance (`maximumBytes` unless a test asks for less).
    public let limitBytes: Int64
    private let files: WaveformFileStore
    private let lock = NSLock()
    private var recent: [(key: WaveformCacheKey, waveform: WaveformData)] = []

    /// The folder is created on the first store; reading from a missing folder just misses.
    public init(directory: URL, limitBytes: Int64 = WaveformDiskCache.maximumBytes) {
        self.directory = directory
        self.limitBytes = max(0, limitBytes)
        self.files = WaveformFileStore(directory: directory)
    }

    public func waveform(for key: WaveformCacheKey) -> WaveformData? {
        lock.lock()
        if let index = recent.firstIndex(where: { $0.key == key }) {
            let hit = recent.remove(at: index)
            recent.insert(hit, at: 0)
            lock.unlock()
            // Keep the on-disk "last used" in step so a busy session does not look idle to the trimmer.
            touch(key)
            return hit.waveform
        }
        lock.unlock()
        guard let waveform = files.read(key.fileName) else { return nil }
        remember(waveform, for: key)
        return waveform
    }

    public func store(_ waveform: WaveformData, for key: WaveformCacheKey) {
        guard !waveform.isEmpty else { return }
        remember(waveform, for: key)
        files.write(waveform, name: key.fileName, limitBytes: limitBytes)
    }

    public func trim(toBytes bytes: Int64) {
        files.trim(toBytes: bytes)
        if bytes <= 0 {
            lock.lock()
            recent.removeAll()
            lock.unlock()
        }
    }

    /// Forgets one file's waveform ("analyse again").
    public func remove(for key: WaveformCacheKey) {
        lock.lock()
        recent.removeAll { $0.key == key }
        lock.unlock()
        files.remove(key.fileName)
    }

    /// Bytes the cache files take on disk.
    public func totalBytes() -> Int64 { files.totalBytes() }

    /// The cached file names (sorted), for tests and diagnostics.
    public func cachedFileNames() -> [String] { files.fileNames() }

    private func remember(_ waveform: WaveformData, for key: WaveformCacheKey) {
        lock.lock()
        defer { lock.unlock() }
        recent.removeAll { $0.key == key }
        recent.insert((key, waveform), at: 0)
        if recent.count > Self.memoryEntries { recent.removeLast(recent.count - Self.memoryEntries) }
    }

    private func touch(_ key: WaveformCacheKey) {
        let path = directory.appendingPathComponent(key.fileName).path
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    }
}
