import Foundation

// B1: the AI DJ decision log. One JSON line per decision in ai_sessions/<yyyy-MM-dd_HH-mm-ss>.jsonl (newest 50 kept),
// CSV export for notebooks, and offline session metrics. No audio, no keys, no account data: callers pass
// titles/IDs/scores only and values are capped at 500 characters by `AIDJDecision`.
//
// Writes happen on a private serial queue (batched, flushed every 10 entries and on `endSession`), never on the
// audio thread. Between `beginSession` and `endSession` decisions are written; outside a session they are kept
// in memory only (so tests and previews never touch disk).

@MainActor
public final class AIDJDecisionLog: AIDJDecisionLogging {
    /// How many session files are kept; older ones are deleted when a session begins.
    public nonisolated static let retainedSessions = 50
    /// Decisions kept in memory for the current session (oldest dropped beyond this).
    public nonisolated static let memoryLimit = 20_000
    private nonisolated static let flushEvery = 10

    /// ~/Library/Application Support/Lyra/ai_sessions
    public nonisolated static var defaultDirectory: URL {
        LyraPaths.applicationSupport.appendingPathComponent("ai_sessions", isDirectory: true)
    }

    public let directory: URL
    /// Decisions of the current (or last) session.
    public private(set) var decisions: [AIDJDecision] = []
    /// The JSONL file of the current session, nil when none is open.
    public private(set) var currentFile: URL?

    private let writer = AIDJLogWriter()

    /// Default: ~/Library/Application Support/Lyra/ai_sessions
    public init(directory: URL = AIDJDecisionLog.defaultDirectory) {
        self.directory = directory
    }

    // MARK: Session lifecycle

    /// Starts a new session file and clears the in-memory decisions. Ends any session still open.
    public func beginSession(_ request: AIDJSessionRequest) {
        endSession()
        decisions = []
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = Self.newSessionFileURL(in: directory, now: Date())
            guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
            writer.open(url)
            currentFile = url
            Self.prune(directory: directory, keep: Self.retainedSessions)
        } catch {
            currentFile = nil
        }
    }

    public func log(_ decision: AIDJDecision) {
        decisions.append(decision)
        if decisions.count > Self.memoryLimit { decisions.removeFirst(decisions.count - Self.memoryLimit) }
        guard currentFile != nil, let line = Self.encodeLine(decision) else { return }
        writer.append(line, flushEvery: Self.flushEvery)
    }

    /// Flushes and closes the current session file. Later decisions stay in memory only.
    public func endSession() {
        writer.close()
        currentFile = nil
    }

    /// Writes any buffered lines now (e.g. before reading the file back).
    public func flush() { writer.flush() }

    /// Metrics for the decisions of the current session.
    public var metrics: AIDJSessionMetrics { AIDJSessionMetrics.compute(decisions) }

    // MARK: Files and export (usable from any thread)

    /// Session files in `directory`, newest first.
    public nonisolated static func sessionFiles(in directory: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Reads a session file. Lines that cannot be decoded are skipped.
    public nonisolated static func readDecisions(from jsonl: URL) throws -> [AIDJDecision] {
        let data = try Data(contentsOf: jsonl)
        let decoder = AIDJDecisionCoding.decoder()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(AIDJDecision.self, from: Data($0)) }
    }

    /// Converts a session file to CSV (RFC 4180): at, kind, videoID, score, each ranker feature, detail as compact JSON.
    public nonisolated static func exportCSV(from jsonl: URL, to csv: URL) throws {
        let decisions = try readDecisions(from: jsonl)
        try AIDJDecisionCSV.render(decisions).write(to: csv, atomically: true, encoding: .utf8)
    }

    // MARK: Internals

    private nonisolated static func encodeLine(_ decision: AIDJDecision) -> Data? {
        guard let data = try? AIDJDecisionCoding.encoder().encode(decision) else { return nil }
        return data + Data([UInt8(ascii: "\n")])
    }

    private nonisolated static func newSessionFileURL(in directory: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stem = formatter.string(from: now)
        var url = directory.appendingPathComponent(stem + ".jsonl")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path), n < 100 {
            url = directory.appendingPathComponent("\(stem)-\(n).jsonl")
            n += 1
        }
        return url
    }

    private nonisolated static func prune(directory: URL, keep: Int) {
        let files = sessionFiles(in: directory)
        guard files.count > keep else { return }
        for old in files.dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
    }
}

extension AIDJDecision {
    /// The conventional first decision of a session, so every log records what was asked for.
    public static func sessionStart(for request: AIDJSessionRequest, at: Date = Date()) -> AIDJDecision {
        AIDJDecision(at: at, kind: .sessionStart, detail: [
            "genre": request.genre.rawValue,
            "mode": request.mode.rawValue,
            "vibe": request.vibe,
            "lengthMinutes": String(request.lengthMinutes)
        ])
    }
}

// MARK: - Coding and writer

enum AIDJDecisionCoding {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Appends lines to the session file on a private serial queue.
private final class AIDJLogWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lyra.aidj.decision-log", qos: .utility)
    // Confined to `queue`.
    private var url: URL?
    private var pending: [Data] = []

    func open(_ url: URL) {
        queue.sync {
            self.url = url
            pending.removeAll()
        }
    }

    func append(_ line: Data, flushEvery: Int) {
        queue.async { [self] in
            guard url != nil else { return }
            pending.append(line)
            if pending.count >= flushEvery { writePending() }
        }
    }

    func flush() { queue.sync { writePending() } }

    func close() {
        queue.sync {
            writePending()
            url = nil
        }
    }

    private func writePending() {
        guard let url, !pending.isEmpty else { return }
        let block = pending.reduce(into: Data()) { $0.append($1) }
        pending.removeAll(keepingCapacity: true)
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: block)
    }
}

// MARK: - CSV

enum AIDJDecisionCSV {
    static let header = ["at", "kind", "videoID", "score", "popularity", "energyFit", "tempoFit", "keyFit",
                         "novelty", "artistSpacing", "eraBalance", "feedback", "detail"]

    static func render(_ decisions: [AIDJDecision]) -> String {
        let stamp = ISO8601DateFormatter()
        var rows = [header.joined(separator: ",")]
        for d in decisions {
            let f = d.features
            let detail: String
            if d.detail.isEmpty {
                detail = ""
            } else if let data = try? AIDJDecisionCoding.encoder().encode(d.detail) {
                detail = String(decoding: data, as: UTF8.self)
            } else {
                detail = ""
            }
            let fields: [String] = [
                stamp.string(from: d.at),
                d.kind.rawValue,
                d.videoID ?? "",
                number(d.score),
                number(f?.popularity), number(f?.energyFit), number(f?.tempoFit), number(f?.keyFit),
                number(f?.novelty), number(f?.artistSpacing), number(f?.eraBalance), number(f?.feedback),
                detail
            ]
            rows.append(fields.map(quote).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(value)
    }

    /// RFC 4180: quote a field containing a comma, quote, CR or LF, doubling inner quotes. A leading = + @ is
    /// neutralised so a spreadsheet never treats a logged value as a formula.
    static func quote(_ field: String) -> String {
        var text = field
        if let first = text.first, "=+@".contains(first) { text = "'" + text }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

// MARK: - Metrics

/// Offline numbers for one session, computed from its decisions.
///
/// Conventions the producers follow: `pickQueued` is one queued song (optional detail "artist" for repetition,
/// `score` for the pick score); `feedback` carries `detail["feedback"]` = an `AIDJFeedback` raw value
/// (`skip`, `love`, `approve`, `swap`, `remove`, ...); `aiUsage` carries "inputTokens" and "outputTokens".
public struct AIDJSessionMetrics: Equatable, Sendable {
    public var songsQueued = 0
    public var skips = 0
    public var loves = 0
    /// skips / songsQueued (0 when nothing was queued).
    public var skipRate = 0.0
    public var loveRate = 0.0
    public var coPilotApproved = 0
    public var coPilotSwapped = 0
    public var coPilotRemoved = 0
    /// approved / (approved + swapped + removed); 0 when co-pilot made no decisions.
    public var coPilotApproveRate = 0.0
    public var coPilotSwapRate = 0.0
    /// 1 - distinct artists / picks that name an artist: 0 = every pick a different artist.
    public var artistRepetition = 0.0
    /// Mean `score` of the picks that have one.
    public var meanPickScore = 0.0
    public var fallbackCount = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var totalTokens: Int { inputTokens + outputTokens }

    public init() {}

    public static func compute(_ decisions: [AIDJDecision]) -> AIDJSessionMetrics {
        var m = AIDJSessionMetrics()
        var artists: [String] = []
        var scoreSum = 0.0
        var scored = 0
        for d in decisions {
            switch d.kind {
            case .pickQueued:
                m.songsQueued += 1
                if let artist = d.detail["artist"]?.trimmingCharacters(in: .whitespaces).lowercased(), !artist.isEmpty {
                    artists.append(artist)
                }
                if let score = d.score, score.isFinite {
                    scoreSum += score
                    scored += 1
                }
            case .feedback:
                switch (d.detail["feedback"] ?? d.detail["kind"] ?? d.detail["type"]) {
                case AIDJFeedback.skip.rawValue: m.skips += 1
                case AIDJFeedback.love.rawValue: m.loves += 1
                case AIDJFeedback.approve.rawValue: m.coPilotApproved += 1
                case AIDJFeedback.swap.rawValue: m.coPilotSwapped += 1
                case AIDJFeedback.remove.rawValue: m.coPilotRemoved += 1
                default: break
                }
            case .fallback:
                m.fallbackCount += 1
            case .aiUsage:
                m.inputTokens += max(0, Int(d.detail["inputTokens"] ?? "") ?? 0)
                m.outputTokens += max(0, Int(d.detail["outputTokens"] ?? "") ?? 0)
            default:
                break
            }
        }
        if m.songsQueued > 0 {
            m.skipRate = Double(m.skips) / Double(m.songsQueued)
            m.loveRate = Double(m.loves) / Double(m.songsQueued)
        }
        let decided = m.coPilotApproved + m.coPilotSwapped + m.coPilotRemoved
        if decided > 0 {
            m.coPilotApproveRate = Double(m.coPilotApproved) / Double(decided)
            m.coPilotSwapRate = Double(m.coPilotSwapped) / Double(decided)
        }
        if !artists.isEmpty { m.artistRepetition = 1 - Double(Set(artists).count) / Double(artists.count) }
        if scored > 0 { m.meanPickScore = scoreSum / Double(scored) }
        return m
    }
}
