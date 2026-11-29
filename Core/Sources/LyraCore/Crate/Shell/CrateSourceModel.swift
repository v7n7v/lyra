import Foundation

// U5: the sources sidebar as data (crate plan §3 "Sources (left)"): Find (Search everything, Up next, History,
// AI DJ picks), My music (Library, your crates, folders), Streaming (YouTube Music, Spotify, Apple Music). The
// selected source gets an LED dot, nothing else. The view draws what `CrateSidebarBuilder` returns.

extension CrateSource {
    /// A stable text form for the selection (a crate by ID, a folder by absolute path). The selection itself is not
    /// persisted across launches. Folder IDs assume "/" absolute paths (revisit for the Windows port).
    public var storageID: String {
        switch self {
        case .searchEverything: return "search"
        case .upNext: return "upNext"
        case .history: return "history"
        case .aiDJPicks: return "aiDJPicks"
        case .library: return "library"
        case .sounds: return "sounds"
        case .crate(let id): return "crate:" + id.uuidString
        case .folder(let path): return "folder:" + path
        case .streaming(let service): return "streaming:" + service.rawValue
        }
    }

    /// Reads `storageID`. Nil for anything unknown or malformed (a crate ID that is not a UUID, a relative folder).
    public init?(storageID: String) {
        switch storageID {
        case "search": self = .searchEverything
        case "upNext": self = .upNext
        case "history": self = .history
        case "aiDJPicks": self = .aiDJPicks
        case "library": self = .library
        case "sounds": self = .sounds
        default:
            if storageID.hasPrefix("crate:"), let id = UUID(uuidString: String(storageID.dropFirst(6))) {
                self = .crate(id)
            } else if storageID.hasPrefix("folder:") {
                let path = String(storageID.dropFirst(7))
                guard lyraIsAbsolutePath(path), path.count <= 4096, !path.contains("\0") else { return nil }
                self = .folder(path)
            } else if storageID.hasPrefix("streaming:"),
                      let service = StreamingService(rawValue: String(storageID.dropFirst(10))) {
                self = .streaming(service)
            } else {
                return nil
            }
        }
    }

    /// The streaming service whose site this source shows in the centre column.
    public var streamingService: StreamingService? {
        if case .streaming(let service) = self { return service }
        return nil
    }

    /// Sources that show songs in the table (everything except a streaming site).
    public var showsSongTable: Bool { streamingService == nil && self != .sounds }

    /// Sources whose songs come in an order of their own (the crate's order, newest first, the queue's order). The
    /// table keeps that order until the user sorts a column.
    public var keepsOwnOrder: Bool {
        switch self {
        case .history, .crate, .upNext, .aiDJPicks: return true
        case .searchEverything, .library, .folder, .streaming, .sounds: return false
        }
    }
}

/// How many songs each source holds (the numbers in the sidebar).
public struct CrateSourceCounts: Sendable, Equatable {
    public var everything: Int
    public var upNext: Int
    public var history: Int
    public var aiDJPicks: Int
    public var library: Int
    /// Crate ID to song count.
    public var crates: [UUID: Int]
    /// Folder path to song count.
    public var folders: [String: Int]

    public init(everything: Int = 0, upNext: Int = 0, history: Int = 0, aiDJPicks: Int = 0, library: Int = 0,
                crates: [UUID: Int] = [:], folders: [String: Int] = [:]) {
        self.everything = everything
        self.upNext = upNext
        self.history = history
        self.aiDJPicks = aiDJPicks
        self.library = library
        self.crates = crates
        self.folders = folders
    }

    public func count(for source: CrateSource) -> Int? {
        switch source {
        case .searchEverything: return everything
        case .upNext: return upNext
        case .history: return history
        case .aiDJPicks: return aiDJPicks
        case .library: return library
        case .crate(let id): return crates[id] ?? 0
        case .folder(let path): return folders[path] ?? 0
        case .streaming, .sounds: return nil
        }
    }
}

public struct CrateSidebarRow: Identifiable, Sendable, Equatable {
    public var id: String { source.storageID }
    public var source: CrateSource
    public var title: String
    /// nil for rows with no count (streaming sites).
    public var count: Int?

    public init(source: CrateSource, title: String, count: Int? = nil) {
        self.source = source
        self.title = title
        self.count = count
    }
}

public struct CrateSidebarSection: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case find, myMusic, streaming }

    public var id: String { kind.rawValue }
    public var kind: Kind
    public var title: String
    public var rows: [CrateSidebarRow]

    public init(kind: Kind, title: String, rows: [CrateSidebarRow]) {
        self.kind = kind
        self.title = title
        self.rows = rows
    }
}

public enum CrateSidebarBuilder {
    /// Folders shown at most (the biggest ones).
    public static let maxFolders = 6
    /// A folder needs this many songs to get a row of its own.
    public static let minFolderSongs = 3

    /// `includesSounds` adds the Sounds pane's row (the Advanced console's crate; the Lite list has no sound pads).
    public static func sections(crates: [Crate], folders: [String], counts: CrateSourceCounts,
                                enabledServices: [StreamingService], includesSounds: Bool = false) -> [CrateSidebarSection] {
        let find = CrateSidebarSection(kind: .find, title: "Find", rows: [
            CrateSidebarRow(source: .searchEverything, title: "Search everything"),
            CrateSidebarRow(source: .upNext, title: "Up next", count: counts.upNext),
            CrateSidebarRow(source: .history, title: "History", count: counts.history),
            CrateSidebarRow(source: .aiDJPicks, title: "AI DJ picks", count: counts.aiDJPicks),
        ])
        var mine = [CrateSidebarRow(source: .library, title: "Library", count: counts.library)]
        if includesSounds { mine.append(CrateSidebarRow(source: .sounds, title: "Sounds")) }
        for crate in crates {
            mine.append(CrateSidebarRow(source: .crate(crate.id), title: crate.name,
                                        count: counts.crates[crate.id] ?? crate.tracks.count))
        }
        for path in folders.prefix(maxFolders) {
            mine.append(CrateSidebarRow(source: .folder(path), title: folderTitle(path), count: counts.folders[path] ?? 0))
        }
        // The services in their usual order; YouTube Music is always there.
        let services = StreamingService.allCases.filter { $0 == .youtubeMusic || enabledServices.contains($0) }
        let streaming = CrateSidebarSection(kind: .streaming, title: "Streaming", rows: services.map {
            CrateSidebarRow(source: .streaming($0), title: $0.displayName)
        })
        return [find, CrateSidebarSection(kind: .myMusic, title: "My music", rows: mine), streaming]
    }

    /// The last path component of a folder ("/Users/me/Music/Warm-up" gives "Warm-up").
    public static func folderTitle(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : String(name.prefix(60))
    }

    /// The selection made valid: a crate that was deleted, a folder that is gone or a service that was removed fall
    /// back to Search everything. The Sounds pane only exists in the Advanced console: with `includesSounds` false (the
    /// Lite console, whose sidebar has no Sounds row) a Sounds selection falls back to Search everything too.
    public static func resolved(_ selected: CrateSource, crates: [Crate], folders: [String],
                                enabledServices: [StreamingService], includesSounds: Bool = true) -> CrateSource {
        switch selected {
        case .crate(let id):
            return crates.contains { $0.id == id } ? selected : .searchEverything
        case .folder(let path):
            return folders.contains(path) ? selected : .searchEverything
        case .streaming(let service):
            return service == .youtubeMusic || enabledServices.contains(service) ? selected : .searchEverything
        case .sounds:
            return includesSounds ? selected : .searchEverything
        case .searchEverything, .upNext, .history, .aiDJPicks, .library:
            return selected
        }
    }
}

/// Which folders deserve a sidebar row: the parent folders of the library's files, biggest first.
public enum CrateFolderGrouping {
    /// Folders that directly hold at least `minimumSongs` of `paths`, biggest first (ties by path). The count is what
    /// the folder source lists: every song under the folder, subfolders included (the index matches by path prefix).
    public static func folders(paths: [String], minimumSongs: Int = CrateSidebarBuilder.minFolderSongs,
                               limit: Int = CrateSidebarBuilder.maxFolders) -> [(path: String, count: Int)] {
        var direct: [String: Int] = [:]
        for path in paths where lyraIsAbsolutePath(path) {
            let parent = (path as NSString).deletingLastPathComponent
            if parent.count > 1 { direct[parent, default: 0] += 1 }
        }
        let candidates = direct.filter { $0.value >= max(1, minimumSongs) }
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .prefix(max(0, limit))
        return candidates.map { entry in
            let prefix = entry.key.hasSuffix("/") ? entry.key : entry.key + "/"
            return (path: entry.key, count: paths.reduce(0) { $0 + ($1.hasPrefix(prefix) ? 1 : 0) })
        }
    }
}
