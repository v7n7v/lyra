import XCTest
@testable import LyraCore

/// B1: the AI DJ decision log (JSONL, retention, CSV) and offline session metrics. Writes only to temp folders.
@MainActor
final class AIDJDecisionLogTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-aidj-log-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func decision(_ kind: AIDJDecisionKind, _ n: Int = 0, detail: [String: String] = [:], score: Double? = nil,
                          features: RankerFeatures? = nil, videoID: String? = nil) -> AIDJDecision {
        AIDJDecision(at: t0.addingTimeInterval(Double(n)), kind: kind, videoID: videoID, detail: detail, features: features, score: score)
    }

    // MARK: - JSONL

    #if os(Windows)
    func testJSONLRoundTrip() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest(genre: .ethiopian, vibe: "wedding"))
        let features = RankerFeatures(popularity: 0.9, energyFit: 0.8, tempoFit: 0.7, keyFit: 0.6, novelty: 0.5,
                                      artistSpacing: 0.4, eraBalance: 0.3, feedback: 0.2)
        let written = [
            decision(.sessionStart, 0, detail: ["genre": "ethiopian"]),
            decision(.pickQueued, 1, detail: ["artist": "Tilahun", "title": "Song, with \"quotes\""], score: 0.83, features: features, videoID: "abcdefghijk"),
            decision(.error, 2, detail: ["reason": "timeout"])
        ]
        written.forEach(log.log)
        XCTAssertEqual(log.decisions, written)
        log.endSession()

        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        XCTAssertEqual(file.pathExtension, "jsonl")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 3, "one JSON line per decision")
        XCTAssertTrue(text.contains("\"at\":\"2027-01-15T08:00:00Z\""), "ISO-8601 dates")
        let read = try AIDJDecisionLog.readDecisions(from: file)
        XCTAssertEqual(read, written)
    }
    #else
    func testJSONLRoundTrip() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest(genre: .ethiopian, vibe: "wedding"))
        let features = RankerFeatures(popularity: 0.9, energyFit: 0.8, tempoFit: 0.7, keyFit: 0.6, novelty: 0.5,
                                      artistSpacing: 0.4, eraBalance: 0.3, feedback: 0.2)
        let written = [
            decision(.sessionStart, 0, detail: ["genre": "ethiopian"]),
            decision(.pickQueued, 1, detail: ["artist": "Tilahun", "title": "Song, with \"quotes\""], score: 0.83, features: features, videoID: "abcdefghijk"),
            decision(.error, 2, detail: ["reason": "timeout"])
        ]
        written.forEach(log.log)
        XCTAssertEqual(log.decisions, written)
        log.endSession()

        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        XCTAssertEqual(file.pathExtension, "jsonl")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 3, "one JSON line per decision")
        XCTAssertTrue(text.contains("\"at\":\"2027-01-15T08:00:00Z\""), "ISO-8601 dates")
        let read = try AIDJDecisionLog.readDecisions(from: file)
        XCTAssertEqual(read, written)
    }
    #endif

    #if os(Windows)
    func testFileNameFormatAndPermissions() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let url = try XCTUnwrap(log.currentFile)
        let name = url.deletingPathExtension().lastPathComponent
        XCTAssertNotNil(name.range(of: #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(-\d+)?$"#, options: .regularExpression), name)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        log.endSession()
        XCTAssertNil(log.currentFile)
    }
    #else
    func testFileNameFormatAndPermissions() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let url = try XCTUnwrap(log.currentFile)
        let name = url.deletingPathExtension().lastPathComponent
        XCTAssertNotNil(name.range(of: #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(-\d+)?$"#, options: .regularExpression), name)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        log.endSession()
        XCTAssertNil(log.currentFile)
    }
    #endif

    #if os(Windows)
    func testTwoSessionsInTheSameSecondGetDistinctFiles() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let first = log.currentFile
        log.beginSession(AIDJSessionRequest())
        let second = log.currentFile
        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(AIDJDecisionLog.sessionFiles(in: directory).count, 2)
    }
    #else
    func testTwoSessionsInTheSameSecondGetDistinctFiles() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let first = log.currentFile
        log.beginSession(AIDJSessionRequest())
        let second = log.currentFile
        XCTAssertNotNil(first)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(AIDJDecisionLog.sessionFiles(in: directory).count, 2)
    }
    #endif

    #if os(Windows)
    func testBeginSessionClearsMemoryAndNothingIsWrittenOutsideASession() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.log(decision(.error, 0))
        XCTAssertEqual(log.decisions.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "no session, no disk")
        log.beginSession(AIDJSessionRequest())
        XCTAssertTrue(log.decisions.isEmpty)
        log.log(decision(.pickQueued, 1))
        log.endSession()
        log.log(decision(.error, 2))
        XCTAssertEqual(log.decisions.count, 2, "still in memory after the session ends")
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 1, "but not on disk")
    }
    #else
    func testBeginSessionClearsMemoryAndNothingIsWrittenOutsideASession() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.log(decision(.error, 0))
        XCTAssertEqual(log.decisions.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "no session, no disk")
        log.beginSession(AIDJSessionRequest())
        XCTAssertTrue(log.decisions.isEmpty)
        log.log(decision(.pickQueued, 1))
        log.endSession()
        log.log(decision(.error, 2))
        XCTAssertEqual(log.decisions.count, 2, "still in memory after the session ends")
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 1, "but not on disk")
    }
    #endif

    #if os(Windows)
    func testBufferedWritesAreFlushedOnEndSessionAndEveryTen() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let file = try XCTUnwrap(log.currentFile)
        for i in 0..<25 { log.log(decision(.pickQueued, i)) }
        log.flush()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 25)
        for i in 25..<28 { log.log(decision(.pickQueued, i)) }
        log.endSession()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 28)
    }
    #else
    func testBufferedWritesAreFlushedOnEndSessionAndEveryTen() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let file = try XCTUnwrap(log.currentFile)
        for i in 0..<25 { log.log(decision(.pickQueued, i)) }
        log.flush()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 25)
        for i in 25..<28 { log.log(decision(.pickQueued, i)) }
        log.endSession()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 28)
    }
    #endif

    #if os(Windows)
    func testKeepsTheNewest50Files() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for i in 0..<60 {
            let name = String(format: "2026-01-01_00-00-%02d.jsonl", i)
            try Data().write(to: directory.appendingPathComponent(name))
        }
        try Data("not a session".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        log.endSession()
        let files = AIDJDecisionLog.sessionFiles(in: directory)
        XCTAssertEqual(files.count, AIDJDecisionLog.retainedSessions)
        // The new session sorts after the 2026 files, so the oldest ones went.
        XCTAssertFalse(files.contains { $0.lastPathComponent == "2026-01-01_00-00-00.jsonl" })
        XCTAssertTrue(files.contains { $0.lastPathComponent == "2026-01-01_00-00-59.jsonl" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.txt").path), "other files are left alone")
    }
    #else
    func testKeepsTheNewest50Files() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for i in 0..<60 {
            let name = String(format: "2026-01-01_00-00-%02d.jsonl", i)
            try Data().write(to: directory.appendingPathComponent(name))
        }
        try Data("not a session".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        log.endSession()
        let files = AIDJDecisionLog.sessionFiles(in: directory)
        XCTAssertEqual(files.count, AIDJDecisionLog.retainedSessions)
        // The new session sorts after the 2026 files, so the oldest ones went.
        XCTAssertFalse(files.contains { $0.lastPathComponent == "2026-01-01_00-00-00.jsonl" })
        XCTAssertTrue(files.contains { $0.lastPathComponent == "2026-01-01_00-00-59.jsonl" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.txt").path), "other files are left alone")
    }
    #endif

    #if os(Windows)
    func testReadSkipsCorruptLines() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        log.log(decision(.pickQueued, 1))
        log.endSession()
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n\n".utf8))
        try handle.close()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 1)
    }
    #else
    func testReadSkipsCorruptLines() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        log.log(decision(.pickQueued, 1))
        log.endSession()
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n\n".utf8))
        try handle.close()
        XCTAssertEqual(try AIDJDecisionLog.readDecisions(from: file).count, 1)
    }
    #endif

    func testSessionStartHelperRecordsTheRequest() {
        let request = AIDJSessionRequest(genre: .rnb, mode: .coPilot, vibe: "late night", lengthMinutes: 45)
        let d = AIDJDecision.sessionStart(for: request, at: t0)
        XCTAssertEqual(d.kind, .sessionStart)
        XCTAssertEqual(d.detail["genre"], "rnb")
        XCTAssertEqual(d.detail["mode"], "coPilot")
        XCTAssertEqual(d.detail["lengthMinutes"], "45")
    }

    // MARK: - CSV

    #if os(Windows)
    func testCSVExportHeaderRowsAndQuoting() async throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let features = RankerFeatures(popularity: 0.5, energyFit: 0.25, tempoFit: 1, keyFit: 0, novelty: 0.75, artistSpacing: 0.1, eraBalance: 0.2, feedback: 0.3)
        log.log(decision(.pickQueued, 1, detail: ["title": "A, B", "note": "say \"hi\"\nnext line"], score: 0.9, features: features, videoID: "vid00000001"))
        log.log(decision(.error, 2, detail: [:], videoID: "=SUM(A1)"))
        log.endSession()
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        let csv = directory.appendingPathComponent("out.csv")
        try AIDJDecisionLog.exportCSV(from: file, to: csv)

        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("\r\n"))
        let lines = text.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "at,kind,videoID,score,popularity,energyFit,tempoFit,keyFit,novelty,artistSpacing,eraBalance,feedback,detail")
        // Row 1: the detail JSON contains commas, quotes and a newline, so it is one quoted field with doubled quotes.
        XCTAssertTrue(lines[1].hasPrefix("2027-01-15T08:00:01Z,pickQueued,vid00000001,0.9,0.5,0.25,1.0,0.0,0.75,0.1,0.2,0.3,\"{"), lines[1])
        XCTAssertTrue(text.contains("\"\"title\"\":\"\"A, B\"\""))
        XCTAssertTrue(text.contains("say \\\"\"hi\\\"\""), "inner quotes: JSON escape then CSV doubling")
        // Row 2: no features, no detail; a leading = is neutralised.
        XCTAssertTrue(text.contains(",error,'=SUM(A1),,,,,,,,,,"), text)
        XCTAssertEqual(AIDJDecisionCSV.quote("plain"), "plain")
        XCTAssertEqual(AIDJDecisionCSV.quote("a,b"), "\"a,b\"")
        XCTAssertEqual(AIDJDecisionCSV.quote("say \"x\""), "\"say \"\"x\"\"\"")
        XCTAssertEqual(AIDJDecisionCSV.quote("line\nbreak"), "\"line\nbreak\"")
    }
    #else
    func testCSVExportHeaderRowsAndQuoting() throws {
        let log = AIDJDecisionLog(directory: directory)
        log.beginSession(AIDJSessionRequest())
        let features = RankerFeatures(popularity: 0.5, energyFit: 0.25, tempoFit: 1, keyFit: 0, novelty: 0.75, artistSpacing: 0.1, eraBalance: 0.2, feedback: 0.3)
        log.log(decision(.pickQueued, 1, detail: ["title": "A, B", "note": "say \"hi\"\nnext line"], score: 0.9, features: features, videoID: "vid00000001"))
        log.log(decision(.error, 2, detail: [:], videoID: "=SUM(A1)"))
        log.endSession()
        let file = try XCTUnwrap(AIDJDecisionLog.sessionFiles(in: directory).first)
        let csv = directory.appendingPathComponent("out.csv")
        try AIDJDecisionLog.exportCSV(from: file, to: csv)

        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("\r\n"))
        let lines = text.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "at,kind,videoID,score,popularity,energyFit,tempoFit,keyFit,novelty,artistSpacing,eraBalance,feedback,detail")
        // Row 1: the detail JSON contains commas, quotes and a newline, so it is one quoted field with doubled quotes.
        XCTAssertTrue(lines[1].hasPrefix("2027-01-15T08:00:01Z,pickQueued,vid00000001,0.9,0.5,0.25,1.0,0.0,0.75,0.1,0.2,0.3,\"{"), lines[1])
        XCTAssertTrue(text.contains("\"\"title\"\":\"\"A, B\"\""))
        XCTAssertTrue(text.contains("say \\\"\"hi\\\"\""), "inner quotes: JSON escape then CSV doubling")
        // Row 2: no features, no detail; a leading = is neutralised.
        XCTAssertTrue(text.contains(",error,'=SUM(A1),,,,,,,,,,"), text)
        XCTAssertEqual(AIDJDecisionCSV.quote("plain"), "plain")
        XCTAssertEqual(AIDJDecisionCSV.quote("a,b"), "\"a,b\"")
        XCTAssertEqual(AIDJDecisionCSV.quote("say \"x\""), "\"say \"\"x\"\"\"")
        XCTAssertEqual(AIDJDecisionCSV.quote("line\nbreak"), "\"line\nbreak\"")
    }
    #endif

    #if os(Windows)
    func testCSVParsesBackWithAnRFC4180Reader() async throws {
        let decisions = [decision(.pickQueued, 1, detail: ["a": "x,y", "b": "q\"r"], score: 0.5, videoID: "id1"),
                         decision(.fallback, 2, detail: ["reason": "slow"])]
        let rows = Self.parseCSV(AIDJDecisionCSV.render(decisions))
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.count == 13 }, "every row has the same number of fields")
        let detail = try XCTUnwrap(rows[1].last?.data(using: .utf8))
        let parsed = try JSONSerialization.jsonObject(with: detail) as? [String: String]
        XCTAssertEqual(parsed, ["a": "x,y", "b": "q\"r"])
    }
    #else
    func testCSVParsesBackWithAnRFC4180Reader() throws {
        let decisions = [decision(.pickQueued, 1, detail: ["a": "x,y", "b": "q\"r"], score: 0.5, videoID: "id1"),
                         decision(.fallback, 2, detail: ["reason": "slow"])]
        let rows = Self.parseCSV(AIDJDecisionCSV.render(decisions))
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { $0.count == 13 }, "every row has the same number of fields")
        let detail = try XCTUnwrap(rows[1].last?.data(using: .utf8))
        let parsed = try JSONSerialization.jsonObject(with: detail) as? [String: String]
        XCTAssertEqual(parsed, ["a": "x,y", "b": "q\"r"])
    }
    #endif

    /// Minimal RFC 4180 reader for the round-trip test.
    private static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\r\n" || c == "\n" { row.append(field); field = ""; rows.append(row); row = [] }
            else { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    // MARK: - Metrics

    func testMetrics() {
        let decisions: [AIDJDecision] = [
            decision(.sessionStart),
            decision(.pickQueued, 1, detail: ["artist": "Tilahun"], score: 0.8),
            decision(.pickQueued, 2, detail: ["artist": "tilahun "], score: 0.6),
            decision(.pickQueued, 3, detail: ["artist": "Mahmoud"], score: 0.7),
            decision(.pickQueued, 4, detail: ["artist": "Aster"], score: nil),
            decision(.feedback, 5, detail: ["feedback": "skip"]),
            decision(.feedback, 6, detail: ["feedback": "love"]),
            decision(.feedback, 7, detail: ["feedback": "love"]),
            decision(.feedback, 8, detail: ["feedback": "approve"]),
            decision(.feedback, 9, detail: ["feedback": "approve"]),
            decision(.feedback, 10, detail: ["feedback": "approve"]),
            decision(.feedback, 11, detail: ["feedback": "swap"]),
            decision(.feedback, 12, detail: ["feedback": "moreEnergy"]),
            decision(.fallback, 13, detail: ["reason": "budget"]),
            decision(.fallback, 14, detail: ["reason": "timeout"]),
            decision(.aiUsage, 15, detail: ["inputTokens": "1000", "outputTokens": "200"]),
            decision(.aiUsage, 16, detail: ["inputTokens": "500", "outputTokens": "oops"]),
            decision(.sessionEnd, 17)
        ]
        let m = AIDJSessionMetrics.compute(decisions)
        XCTAssertEqual(m.songsQueued, 4)
        XCTAssertEqual(m.skips, 1)
        XCTAssertEqual(m.loves, 2)
        XCTAssertEqual(m.skipRate, 0.25, accuracy: 1e-9)
        XCTAssertEqual(m.loveRate, 0.5, accuracy: 1e-9)
        XCTAssertEqual(m.coPilotApproved, 3)
        XCTAssertEqual(m.coPilotSwapped, 1)
        XCTAssertEqual(m.coPilotApproveRate, 0.75, accuracy: 1e-9)
        XCTAssertEqual(m.coPilotSwapRate, 0.25, accuracy: 1e-9)
        XCTAssertEqual(m.artistRepetition, 0.25, accuracy: 1e-9, "3 distinct artists in 4 picks")
        XCTAssertEqual(m.meanPickScore, 0.7, accuracy: 1e-9, "unscored picks are ignored")
        XCTAssertEqual(m.fallbackCount, 2)
        XCTAssertEqual(m.inputTokens, 1500)
        XCTAssertEqual(m.outputTokens, 200)
        XCTAssertEqual(m.totalTokens, 1700)
    }

    func testMetricsOfAnEmptySession() {
        let m = AIDJSessionMetrics.compute([])
        XCTAssertEqual(m, AIDJSessionMetrics())
        XCTAssertEqual(m.skipRate, 0)
        XCTAssertEqual(m.coPilotApproveRate, 0)
        XCTAssertEqual(m.meanPickScore, 0)
    }

    func testLogExposesLiveMetrics() {
        let log = AIDJDecisionLog(directory: directory)
        log.log(decision(.pickQueued, 1, detail: ["artist": "A"], score: 1))
        log.log(decision(.feedback, 2, detail: ["feedback": "skip"]))
        XCTAssertEqual(log.metrics.songsQueued, 1)
        XCTAssertEqual(log.metrics.skipRate, 1)
    }
}
