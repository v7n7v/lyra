import Foundation

// The silent scanner: a streamed song is listened to once, faster than real time and never through the speakers, so
// its whole waveform, beat grid, key and structure are known before it is mixed. The Mac app runs it in a helper of
// its own (LyraAgentScan), so nothing the user does on a deck interrupts it. This file holds the parts that are plain
// logic: which stretches of a song are known, which song comes next, how the page's clock maps to heard audio, and
// the messages between the app and the helper. No audio is ever written to disk.

/// A stretch of a song in song seconds.
public struct SongSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Double
    public var end: Double

    public init(_ start: Double, _ end: Double) {
        self.start = start
        self.end = end
    }

    public var length: Double { max(0, end - start) }
}

/// Stretches of a song, sorted, never touching or overlapping.
public struct SongSpans: Codable, Equatable, Sendable {
    public private(set) var spans: [SongSpan] = []

    public init() {}

    public init(_ spans: [SongSpan]) {
        for span in spans { insert(span) }
    }

    public var isEmpty: Bool { spans.isEmpty }
    public var total: Double { spans.reduce(0) { $0 + $1.length } }

    /// Adds a stretch, joining it with everything it touches (`slack`: gaps this small are closed).
    public mutating func insert(_ span: SongSpan, slack: Double = 0.005) {
        guard span.start.isFinite, span.end.isFinite, span.end > span.start else { return }
        var merged = span
        var kept: [SongSpan] = []
        for other in spans {
            if other.end + slack < merged.start || other.start - slack > merged.end {
                kept.append(other)
            } else {
                merged = SongSpan(min(merged.start, other.start), max(merged.end, other.end))
            }
        }
        kept.append(merged)
        spans = kept.sorted { $0.start < $1.start }
    }

    /// The stretches of `whole` that are not covered, leaving out holes shorter than `minimum`.
    public func missing(in whole: SongSpan, minimum: Double = 0) -> [SongSpan] {
        guard whole.length > 0 else { return [] }
        var out: [SongSpan] = []
        var position = whole.start
        for span in spans where span.end > whole.start && span.start < whole.end {
            if span.start > position { out.append(SongSpan(position, span.start)) }
            position = max(position, span.end)
        }
        if position < whole.end { out.append(SongSpan(position, whole.end)) }
        return out.filter { $0.length >= max(minimum, 1e-9) }
    }

    /// How far the song is covered without a hole from `position` on (`position` itself when it is not covered).
    /// A hole shorter than `slack` does not count.
    public func reach(from position: Double, slack: Double = 0.25) -> Double {
        var end = position
        for span in spans where span.end > end {
            if span.start > end + slack { break }
            end = span.end
        }
        return end
    }

    /// Covered seconds inside `whole` as a fraction of it.
    public func fraction(of whole: SongSpan) -> Double {
        guard whole.length > 0 else { return 0 }
        let holes = missing(in: whole).reduce(0) { $0 + $1.length }
        return min(1, max(0, 1 - holes / whole.length))
    }
}

/// The numbers of the scan, measured on YouTube Music through a process tap (2026-12-26): at 4x the page plays
/// without a gap, the low and mid bands match normal speed to 0.1 dB, and beats land within a millisecond.
public enum StreamScanRules {
    /// Song seconds per second. Pitch is left to rise, so no time stretching smears the drum hits.
    public static let rate: Double = 4
    /// Speeding up loses what lies above a quarter of the audible range; on average that costs the high band this
    /// much (dB) against normal speed. Added back so a scanned stretch looks like a played one.
    public static let highPeakCorrectionDB: Double = 4.3
    public static let highRMSCorrectionDB: Double = 2.3
    /// Output devices slower than this (a headset in call mode) carry too little of the sound at 4x: wait.
    public static let minimumOutputSampleRate: Double = 32_000
    /// Bumped when what a scan stores changes so much that old scans must be done again.
    public static let version = 1

    /// Songs longer than this get their waveform but no beat grid (the audio is kept in memory until the song ends).
    public static let maximumAnalysedSeconds: Double = 25 * 60
    /// Longest song scanned from the Up next list (a deck's own song may be longer).
    public static let maximumUpNextSeconds: Double = 15 * 60
    /// How many songs of the Up next list are read ahead.
    public static let upNextCount = 4
    /// Holes shorter than this are left alone (a filter's settling time, the last instant before the end).
    public static let smallestHole: Double = 0.6
    /// The last instant of a song is not waited for: the page is paused there so it never starts the next song.
    public static let endMargin: Double = 0.45

    /// The end of a song whose length is not known yet (the scanner stops at the real one).
    public static let unknownEnd: Double = 24 * 3600

    /// The part of a song a scan has to cover.
    public static func whole(duration: Double) -> SongSpan {
        SongSpan(0, max(0, duration - endMargin))
    }

    /// True when `spans` covers the song but for holes nobody would see.
    public static func isComplete(_ spans: SongSpans, duration: Double) -> Bool {
        duration > endMargin && spans.missing(in: whole(duration: duration), minimum: smallestHole).isEmpty
    }

    /// What is missing, in the order it is needed: from `position` to the end, then the part before it.
    /// `lead` (song seconds) is skipped ahead of a playing song: the scan would arrive too late for it anyway.
    public static func order(_ spans: SongSpans, duration: Double, from position: Double, isPlaying: Bool,
                             lead: Double = 6) -> [SongSpan] {
        let whole = whole(duration: duration)
        guard whole.length > 0 else { return [] }
        let start = min(whole.end, max(0, position) + (isPlaying ? max(0, lead) : 0))
        guard isPlaying || start > 1 else { return spans.missing(in: whole, minimum: smallestHole) }
        return spans.missing(in: SongSpan(start, whole.end), minimum: smallestHole)
            + spans.missing(in: SongSpan(0, start), minimum: smallestHole)
    }

    /// Two reports of one song's length that differ by more than this are not the same recording.
    public static let durationTolerance: Double = 1.5
}

// MARK: - Clock

/// Maps the Mac's clock to song time while the page plays at a steady rate. The page reports its position 25 times a
/// second, each to about a millisecond; the median over the last second and a half is what counts. A stall (the page
/// waiting for data) or a jump shows as reports that stop agreeing.
public struct ScanClock: Sendable {
    public enum Verdict: Equatable, Sendable {
        /// Not enough reports yet.
        case settling
        case steady
        /// The song stopped or jumped: what was heard since `steadyUntil` cannot be placed.
        case broke
    }

    public let rate: Double
    /// A report further than this (song seconds) from the median disagrees.
    let tolerance: Double
    private var offsets: [Double] = []
    private var disagreeing = 0
    /// Host time of the last report that agreed.
    public private(set) var steadyUntil: Double?

    static let window = 40
    static let settleCount = 6

    public init(rate: Double) {
        self.rate = rate
        self.tolerance = 0.012 * max(1, rate)
    }

    /// Adds a report: at `host` (seconds) the page said it was at `song`.
    public mutating func add(host: Double, song: Double) -> Verdict {
        guard host.isFinite, song.isFinite else { return offsets.count >= Self.settleCount ? .steady : .settling }
        let offset = song - rate * host
        if offsets.count < Self.settleCount {
            // Starting up: the first reports after play may still be moving. Start over until they agree.
            if let median = median, abs(offset - median) > tolerance { offsets.removeAll() }
            offsets.append(offset)
            if offsets.count >= Self.settleCount { steadyUntil = host; return .steady }
            return .settling
        }
        if let median, abs(offset - median) > tolerance {
            disagreeing += 1
            return disagreeing >= 2 ? .broke : .steady
        }
        disagreeing = 0
        steadyUntil = host
        offsets.append(offset)
        if offsets.count > Self.window { offsets.removeFirst(offsets.count - Self.window) }
        return .steady
    }

    private var median: Double? {
        guard !offsets.isEmpty else { return nil }
        let sorted = offsets.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Song time the page would report at `host`, nil until the clock is steady.
    public func song(atHost host: Double) -> Double? {
        guard offsets.count >= Self.settleCount, let median else { return nil }
        return median + rate * host
    }
}

/// How much earlier than the page's clock its sound is heard by the tap. The page's clock says what is coming out of
/// the speakers, so it runs behind by the output device's delay: a quarter of a second on Bluetooth headphones, a few
/// hundredths on wired ones. The device reports its delay, but only roughly, and every page's clock is a few ms off in
/// its own way. A stretch that starts in the middle of loud music measures the sum to a tenth of a millisecond; now and
/// then such a measurement is wrong (the player started a little early, the music was quiet there), so what counts is
/// what two of them agree on.
public struct ScanLead: Sendable {
    /// Measurements this close to each other agree (seconds).
    static let agreement: Double = 0.0012
    /// A measurement further than this from the reported delay is not a delay at all. Pages were seen 14 ms from it.
    static let plausible = 0.06

    private var device = ""
    private var reported: Double = 0
    private var onPage: [Double] = []
    /// What the pages opened on this device agreed on, newest last.
    private var pages: [Double] = []

    public init() {}

    /// The output device in use now and the delay it reports. A new device forgets the old one's measurements.
    public mutating func use(device: String, reported: Double) {
        let safe = reported.isFinite ? min(4, max(0, reported)) : 0
        if device != self.device || abs(safe - self.reported) > 0.003 {
            onPage.removeAll()
            pages.removeAll()
        }
        self.device = device
        self.reported = safe
    }

    public mutating func beginPage() {
        if let measuredOnPage { pages = pages.suffix(8) + [measuredOnPage] }
        onPage.removeAll()
    }

    public mutating func measure(_ seconds: Double) {
        guard seconds.isFinite, abs(seconds - reported) <= Self.plausible else { return }
        onPage = onPage.suffix(8) + [seconds]
    }

    /// What at least two measurements on the open page agree on.
    public var measuredOnPage: Double? {
        let groups = onPage.map { center in onPage.filter { abs($0 - center) <= Self.agreement } }
        guard let largest = groups.max(by: { $0.count < $1.count }), largest.count >= 2 else { return nil }
        return Self.median(largest)
    }

    /// The device's delay, as measured on any page (nil before the first).
    public var measured: Double? {
        let all = pages + [measuredOnPage].compactMap { $0 }
        return all.isEmpty ? nil : Self.median(all)
    }

    /// Seconds, the best known for the open page.
    public var seconds: Double { measuredOnPage ?? measured ?? reported }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

// MARK: - What comes next

/// A song the app would like to know in full.
public struct ScanWant: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// On a deck. `reach`: seconds of waveform known ahead of the playhead.
        case deck(isPlaying: Bool, reach: Double)
        /// In the Up next list (0 is the next song).
        case upNext(Int)
    }

    /// The library's ID of the song.
    public var trackID: String
    public var place: Place
    /// Stretches to listen to, most needed first. Empty when only the analysis is missing.
    public var missing: [SongSpan]

    public init(trackID: String, place: Place, missing: [SongSpan]) {
        self.trackID = trackID
        self.place = place
        self.missing = missing
    }

    /// Smaller is more urgent: the song that is about to run off its waveform, the cued deck, the rest of the
    /// playing song, then Up next in order.
    public var urgency: Int {
        switch place {
        case .deck(let isPlaying, let reach):
            if !isPlaying { return 1 }
            return reach < Self.shortReach ? 0 : 2
        case .upNext(let index):
            return 3 + max(0, index)
        }
    }

    /// A playing deck with less than this ahead of it goes first.
    static let shortReach: Double = 30
    /// A scan of a playing deck carries on until this much is known ahead, so two decks do not take turns every second.
    static let comfortableReach: Double = 100
}

public enum ScanPlanner {
    /// The song to scan now: the most urgent one that may be tried, except that the running scan is left alone while
    /// nothing more urgent waits (changing songs costs a page load).
    public static func next(_ wants: [ScanWant], current: String?) -> ScanWant? {
        guard let best = wants.enumerated().min(by: { ($0.element.urgency, $0.offset) < ($1.element.urgency, $1.offset) })?.element
        else { return nil }
        guard let current, best.trackID != current, let running = wants.first(where: { $0.trackID == current }) else { return best }
        if running.urgency <= best.urgency { return running }
        if case .deck(true, let reach) = running.place, reach < ScanWant.comfortableReach, best.urgency > 0 { return running }
        return best
    }
}

/// Waits longer after every failure of a song. After a few, the deck that plays the song has to read it itself, and the
/// scanner comes back to it only now and then.
public struct ScanRetry: Equatable, Sendable {
    public static let delays: [Double] = [8, 45, 240]
    public static let laterDelay: Double = 900
    public private(set) var failures = 0
    public private(set) var notBefore: Double = 0
    /// The service will not play this song to the scanner: never tried again in this run of the app.
    public private(set) var isRefused = false

    public init() {}

    public mutating func fail(now: Double) {
        notBefore = now + (failures < Self.delays.count ? Self.delays[failures] : Self.laterDelay)
        failures += 1
    }

    public mutating func refuse() { isRefused = true }

    public func mayTry(now: Double) -> Bool { !isRefused && now >= notBefore }

    /// Nobody should wait for the scanner any more.
    public var isGivenUp: Bool { isRefused || failures > Self.delays.count }
}

// MARK: - What was scanned

/// What the scanner knows about a song besides its waveform file.
public struct ScanRecord: Codable, Equatable, Sendable {
    public var version: Int
    public var duration: Double
    public var spans: SongSpans
    /// Beat grid, key, energy and structure were measured from the whole song.
    public var isAnalysed: Bool
    /// The decks play another recording under this ID than the scanner gets: it leaves the song to them. `duration` is
    /// the length of theirs.
    public var isLeftToDecks: Bool?

    public init(version: Int = StreamScanRules.version, duration: Double, spans: SongSpans = SongSpans(), isAnalysed: Bool = false) {
        self.version = version
        self.duration = duration
        self.spans = spans
        self.isAnalysed = isAnalysed
    }

    public static func leftToDecks(duration: Double) -> ScanRecord {
        var record = ScanRecord(duration: duration)
        record.isLeftToDecks = true
        return record
    }

    public var isComplete: Bool { StreamScanRules.isComplete(spans, duration: duration) }

    /// What a deck's own player says about a song the scanner knows.
    public enum Verdict: Equatable, Sendable {
        /// The same recording, as far as anybody can tell.
        case fits
        /// Another one: nothing that was read fits it.
        case drop
        /// The song was left to the decks, but by now they play yet another recording: the scanner may try again.
        case tryAgain
    }

    /// - Parameter seconds: how long the deck's player says the song is.
    public func verdict(deckPlays seconds: Double) -> Verdict {
        guard duration > 0, seconds > 0, abs(duration - seconds) > StreamScanRules.durationTolerance else { return .fits }
        return isLeftToDecks == true ? .tryAgain : .drop
    }
}

/// The scanned songs, one small file next to the learned waveforms. Songs are filed under a hash of their ID, like
/// the waveforms themselves. Not thread-safe: use it from one actor.
public final class ScanIndex {
    public static let fileName = "scans.json"
    /// The oldest entries go first beyond this many songs.
    static let capacity = 6000

    private struct Entry: Codable {
        var record: ScanRecord
        var order: Int
    }

    public let url: URL
    private var entries: [String: Entry]
    private var counter: Int
    public private(set) var hasChanges = false

    public init(directory: URL) {
        url = directory.appendingPathComponent(Self.fileName, isDirectory: false)
        entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        counter = entries.values.map(\.order).max() ?? 0
    }

    private static func key(_ trackID: String) -> String { WaveformContentHash.fileStem(forTrackID: trackID) }

    /// nil for a song never scanned, or scanned by a version whose results no longer count.
    public func record(for trackID: String) -> ScanRecord? {
        guard let record = entries[Self.key(trackID)]?.record, record.version == StreamScanRules.version else { return nil }
        return record
    }

    public func set(_ record: ScanRecord, for trackID: String) {
        counter += 1
        entries[Self.key(trackID)] = Entry(record: record, order: counter)
        if entries.count > Self.capacity {
            for old in entries.sorted(by: { $0.value.order < $1.value.order }).prefix(entries.count - Self.capacity) {
                entries[old.key] = nil
            }
        }
        hasChanges = true
    }

    public func remove(_ trackID: String) {
        if entries.removeValue(forKey: Self.key(trackID)) != nil { hasChanges = true }
    }

    /// The bytes to write, or nil when nothing changed since the last call. The caller writes them off the main actor.
    public func pendingData() -> Data? {
        guard hasChanges, let data = try? JSONEncoder().encode(entries) else { return nil }
        hasChanges = false
        return data
    }
}

// MARK: - Messages

/// App to scan helper, one JSON object per line on the helper's standard input. The helper ends when the pipe closes.
public enum ScanRequest: Codable, Equatable, Sendable {
    /// Listen to `spans` of a YouTube Music song, in that order, and analyse the whole song if `analyse`. Replaces the
    /// scan that is running. Every report about it carries `job`.
    case scan(job: Int, videoID: String, spans: [SongSpan], analyse: Bool)
    /// Stop listening; what was heard so far has been reported.
    case stop
    /// The user's YouTube Music session, sent only after the helper asked for it (`needsSession`).
    case session(cookies: [SerializableCookie])
    case quit
}

/// Scan helper to app, one JSON object per line on the helper's standard output.
public enum ScanReport: Codable, Equatable, Sendable {
    public enum Failure: String, Codable, Sendable, Error {
        /// The song never got ready (network, a changed page).
        case load
        /// The service refused to play it (removed, region, age).
        case refused
        /// The scanner cannot hear its own page (macOS audio permission).
        case deaf
        /// The output device is in a mode too poor to scan (a headset in a call).
        case poorOutput
        /// The song kept stalling or an advert would not end.
        case interrupted
    }

    case ready(pid: Int32)
    /// The process that plays the scanner's page: no deck may take it for its own.
    case audioProcess(pid: Int32)
    /// The page is on the song; its length as the page reports it.
    case song(job: Int, duration: Double, title: String)
    /// Waveform columns of the song (`WaveformColumn.bytes` order), the first at column `first` (150 per second).
    case columns(job: Int, first: Int, bytes: Data)
    case analysis(job: Int, TrackAnalysis)
    case finished(job: Int)
    case failed(job: Int, Failure)
    /// The page wants a signed-in user (an advert, an age check). The app may answer with `session`.
    case needsSession(job: Int)
    /// Seconds between the sound of a page and its clock on the output device in use now (`ScanLead`).
    case outputLead(seconds: Double)
}

/// Splits a byte stream into lines and drops lines that grow past `limit` (a misbehaving peer).
public struct LineSplitter: Sendable {
    private var buffer = Data()
    private var skipping = false
    public let limit: Int

    public init(limit: Int = 4 * 1024 * 1024) { self.limit = limit }

    public mutating func add(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            if skipping { skipping = false } else if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        if buffer.count > limit {
            buffer.removeAll()
            skipping = true
        }
        return lines
    }
}
