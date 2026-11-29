import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Why a sound file was not imported.
public enum SoundImportError: LocalizedError, Equatable {
    case unsupportedType(String)
    case unreadable(String)
    case tooLong(seconds: Double, limitSeconds: Double)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupportedType(let ext):
            return "Sounds can be WAV, AIFF, MP3 or M4A files (not \(ext.isEmpty ? "this kind of file" : ".\(ext)"))."
        case .unreadable(let name):
            return "Lyra couldn't read \(name) as audio."
        case .tooLong(let seconds, let limit):
            return String(format: "That file is %.0f seconds long; a sound can be at most %.0f seconds.", seconds, limit)
        case .empty:
            return "That file has no audio in it."
        }
    }
}

/// The library of one-shot sounds: the ones bundled with the app (`<resources>/Sounds/catalog.json`) plus the
/// user's imports (copied into Application Support/Lyra/Sounds, listed in `index.json` there).
public final class SoundCatalog: @unchecked Sendable {
    public static let maxImportSeconds: Double = 30
    public static let importExtensions: Set<String> = ["wav", "aiff", "aif", "mp3", "m4a"]

    public let resourcesDirectory: URL?
    public let importDirectory: URL
    /// Reads a file's length in seconds; nil when it isn't readable audio. Test seam.
    private let durationReader: @Sendable (URL) -> Double?

    private let lock = NSLock()
    private var bundledItems: [SoundItem] = []
    private var importedItems: [SoundItem] = []

    /// - Parameters:
    ///   - resourcesDirectory: the app's resources folder (the one containing `Sounds/`); nil = no bundled sounds.
    ///   - importDirectory: where imports live; default `Application Support/Lyra/Sounds`.
    public init(resourcesDirectory: URL? = Bundle.main.resourceURL,
                importDirectory: URL? = nil,
                durationReader: (@Sendable (URL) -> Double?)? = nil) {
        self.resourcesDirectory = resourcesDirectory
        self.importDirectory = importDirectory
            ?? LyraPaths.applicationSupport.appendingPathComponent("Sounds", isDirectory: true)
        self.durationReader = durationReader ?? { SoundCatalog.audioDuration(of: $0) }
        reload()
    }

    public var bundledCatalogURL: URL? { soundsFolder?.appendingPathComponent("catalog.json") }
    private var soundsFolder: URL? { resourcesDirectory?.appendingPathComponent("Sounds", isDirectory: true) }
    private var indexURL: URL { importDirectory.appendingPathComponent("index.json") }

    /// Bundled sounds first (catalog order), then imports (oldest first).
    public var all: [SoundItem] {
        lock.lock(); defer { lock.unlock() }
        return bundledItems + importedItems
    }

    public var imported: [SoundItem] {
        lock.lock(); defer { lock.unlock() }
        return importedItems
    }

    public func item(id: String) -> SoundItem? {
        lock.lock(); defer { lock.unlock() }
        return bundledItems.first { $0.id == id } ?? importedItems.first { $0.id == id }
    }

    /// The audio file for a sound (nil when it is missing on disk).
    public func url(for item: SoundItem) -> URL? {
        let url: URL?
        switch item.source {
        case .bundled(let fileName): url = soundsFolder?.appendingPathComponent(fileName)
        case .imported(let path): url = URL(fileURLWithPath: path)
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Reads both lists again from disk. A missing or damaged file gives an empty list, never an error.
    public func reload() {
        let bundled: [SoundItem]
        if let catalogURL = bundledCatalogURL, let data = try? Data(contentsOf: catalogURL) {
            let folder = catalogURL.deletingLastPathComponent()
            bundled = Self.decodeCatalog(data).filter {
                if case .bundled(let file) = $0.source {
                    return FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
                }
                return false
            }
        } else {
            bundled = []
        }
        let imports = loadImportIndex()
        lock.lock()
        bundledItems = bundled
        importedItems = imports
        lock.unlock()
    }

    // MARK: Catalog JSON

    private struct CatalogFile: Decodable {
        var sounds: [Lossy<Entry>]
    }

    private struct Entry: Decodable {
        var id: String
        var name: String
        var category: String?
        var file: String
        var durationSeconds: Double?
        var holdable: Bool?
        var loopStart: Double?
        var loopEnd: Double?
    }

    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Decodes `{"version":1,"sounds":[...]}`. Damaged JSON gives []; a damaged entry is skipped; an unknown category
    /// becomes `.voice`; a repeated ID keeps its first entry.
    public static func decodeCatalog(_ data: Data) -> [SoundItem] {
        guard let file = try? JSONDecoder().decode(CatalogFile.self, from: data) else { return [] }
        var seen = Set<String>()
        var items: [SoundItem] = []
        for entry in file.sounds.compactMap(\.value) {
            guard !entry.id.isEmpty, !entry.file.isEmpty, !seen.contains(entry.id) else { continue }
            seen.insert(entry.id)
            items.append(SoundItem(
                id: entry.id, name: entry.name,
                category: entry.category.flatMap(SoundCategory.init(rawValue:)) ?? .voice,
                source: .bundled(fileName: entry.file),
                durationSeconds: max(0, entry.durationSeconds ?? 0),
                holdable: entry.holdable ?? false,
                loopStart: entry.loopStart, loopEnd: entry.loopEnd
            ))
        }
        return items
    }

    // MARK: Imports

    private struct IndexFile: Codable {
        var version: Int
        var sounds: [IndexEntry]
    }

    private struct IndexEntry: Codable {
        var id: String
        var name: String
        var category: String
        var file: String
        var durationSeconds: Double
        var holdable: Bool
    }

    private func loadImportIndex() -> [SoundItem] {
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(IndexFile.self, from: data) else { return [] }
        var seen = Set<String>()
        return index.sounds.compactMap { entry in
            let path = importDirectory.appendingPathComponent(entry.file).path
            guard FileManager.default.fileExists(atPath: path), !seen.contains(entry.id) else { return nil }
            seen.insert(entry.id)
            return SoundItem(id: entry.id, name: entry.name,
                             category: SoundCategory(rawValue: entry.category) ?? .voice,
                             source: .imported(path: path), durationSeconds: entry.durationSeconds,
                             holdable: entry.holdable)
        }
    }

    private func saveImportIndex(_ items: [SoundItem]) throws {
        let entries = items.compactMap { item -> IndexEntry? in
            guard case .imported(let path) = item.source else { return nil }
            return IndexEntry(id: item.id, name: item.name, category: item.category.rawValue,
                              file: URL(fileURLWithPath: path).lastPathComponent,
                              durationSeconds: item.durationSeconds, holdable: item.holdable)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        try encoder.encode(IndexFile(version: 1, sounds: entries)).write(to: indexURL, options: .atomic)
    }

    /// Copies an audio file into the library. The sound is named after the file, filed under Voice, and not holdable
    /// (the Sounds tab can change both later).
    /// - Throws: `SoundImportError` for a type other than WAV/AIFF/MP3/M4A, an unreadable or empty file, or one longer
    ///   than `maxImportSeconds`.
    public func `import`(url: URL) throws -> SoundItem {
        let ext = url.pathExtension.lowercased()
        guard Self.importExtensions.contains(ext) else { throw SoundImportError.unsupportedType(ext) }
        guard let seconds = durationReader(url) else { throw SoundImportError.unreadable(url.lastPathComponent) }
        guard seconds > 0 else { throw SoundImportError.empty }
        guard seconds <= Self.maxImportSeconds else {
            throw SoundImportError.tooLong(seconds: seconds, limitSeconds: Self.maxImportSeconds)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: importDirectory, withIntermediateDirectories: true)
        let id = "user-" + UUID().uuidString.lowercased().prefix(8)
        let destination = importDirectory.appendingPathComponent("\(id).\(ext)")
        try fm.copyItem(at: url, to: destination)
        let item = SoundItem(id: id, name: url.deletingPathExtension().lastPathComponent, category: .voice,
                             source: .imported(path: destination.path), durationSeconds: seconds, holdable: false)
        lock.lock()
        let updated = importedItems + [item]
        lock.unlock()
        do { try saveImportIndex(updated) } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        lock.lock()
        importedItems = updated
        lock.unlock()
        return item
    }

    /// Deletes an imported sound and its file. Bundled sounds cannot be removed. Returns whether something was removed.
    @discardableResult
    public func remove(id: String) -> Bool {
        lock.lock()
        guard let item = importedItems.first(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        let updated = importedItems.filter { $0.id != id }
        importedItems = updated
        lock.unlock()
        if case .imported(let path) = item.source { try? FileManager.default.removeItem(atPath: path) }
        try? saveImportIndex(updated)
        return true
    }

    /// Length of an audio file in seconds, nil when `AVAudioFile` cannot open it.
    public static func audioDuration(of url: URL) -> Double? {
        #if canImport(AVFoundation)
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
        #else
        // No AVFoundation (Windows): read a WAV header here; the app injects a reader for other formats
        // through `init(durationReader:)`.
        return wavDuration(of: url)
        #endif
    }

    #if !canImport(AVFoundation)
    /// Length of a RIFF/WAVE file from its `fmt ` and `data` chunks, nil for anything else.
    static func wavDuration(of url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12), head.count == 12,
              head.prefix(4) == Data("RIFF".utf8), head.suffix(4) == Data("WAVE".utf8) else { return nil }
        func le32(_ d: Data, _ o: Int) -> UInt32 { d[d.startIndex + o..<d.startIndex + o + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) } }
        func le16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8 }
        var sampleRate = 0.0
        var blockAlign = 0
        var offset: UInt64 = 12
        while let chunk = try? handle.read(upToCount: 8), chunk.count == 8 {
            let size = UInt64(le32(chunk, 4))
            let id = String(decoding: chunk.prefix(4), as: UTF8.self)
            if id == "fmt ", size >= 16, let fmt = try? handle.read(upToCount: 16), fmt.count == 16 {
                sampleRate = Double(le32(fmt, 4))
                blockAlign = Int(le16(fmt, 12))
            } else if id == "data" {
                guard sampleRate > 0, blockAlign > 0 else { return nil }
                return Double(size / UInt64(blockAlign)) / sampleRate
            }
            offset += 8 + size + (size & 1)
            guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
        }
        return nil
    }
    #endif
}
