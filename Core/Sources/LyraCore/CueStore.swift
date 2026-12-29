import Foundation

/// Thread-safe, JSON-file-backed store for per-track DJ memory and mix history.
///
/// Persists hot cues, saved BPM, and gain trim per track, plus a capped mix
/// history, to `~/Library/Application Support/Lyra/library_memory.json`
/// by default. Every mutation is written atomically (`.atomic`), so a crash
/// mid-write never leaves a torn file. All public API is serialized with an
/// `NSLock`; the store is safe to call from any thread or queue.
public final class CueStore: @unchecked Sendable {

    /// On-disk schema for `library_memory.json`.
    private struct LibraryFile: Codable {
        var tracks: [String: TrackMemory] = [:]
        var history: [MixHistoryEntry] = []
    }

    /// Maximum number of history entries retained on disk.
    private static let maxHistoryEntries = 500

    private let storageURL: URL
    private let lock = NSLock()
    private var file: LibraryFile

    /// Creates a store at `storageURL`, or at the default Lyra location when `nil`.
    ///
    /// The containing directory is created automatically. A missing or
    /// unreadable file starts empty; a corrupt file is left untouched until
    /// the first mutation overwrites it.
    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? Self.defaultStorageURL()

        let directory = self.storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: self.storageURL),
           let decoded = try? Self.makeDecoder().decode(LibraryFile.self, from: data) {
            self.file = decoded
        } else {
            self.file = LibraryFile()
        }
    }

    /// The default `~/Library/Application Support/Lyra/library_memory.json` location.
    public static func defaultStorageURL() -> URL {
        LyraPaths.applicationSupport.appendingPathComponent("library_memory.json")
    }

    // MARK: - Track memory

    /// Returns the stored memory for `trackID`, or `nil` if the track has none.
    public func memory(for trackID: String) -> TrackMemory? {
        lock.lock()
        defer { lock.unlock() }
        return file.tracks[trackID]
    }

    /// Stores (or replaces) the hot cue in `cue.slot` for a track, creating its memory if needed.
    public func setHotCue(trackID: String, title: String, artist: String, cue: HotCue) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        memory.hotCues[cue.slot] = cue
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Removes the hot cue in `slot` for a track. A no-op when the track or slot is unknown.
    public func clearHotCue(trackID: String, slot: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard var memory = file.tracks[trackID], memory.hotCues[slot] != nil else { return }
        memory.hotCues.removeValue(forKey: slot)
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Stores a user-confirmed BPM override for a track, creating its memory if needed.
    public func setSavedBPM(trackID: String, bpm: Double) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        memory.savedBPM = bpm
        memory.bpmIsUserSet = true
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// The user's half/double-time correction for a track (M1): 0.5, 1 or 2 (1 when never set).
    public func tempoMultiplier(for trackID: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let m = file.tracks[trackID]?.tempoMultiplier ?? 1
        return [0.5, 1, 2].contains(m) ? m : 1
    }

    /// Stores the user's half/double-time correction (0.5, 1 or 2; anything else is stored as 1).
    public func setTempoMultiplier(trackID: String, title: String, artist: String, multiplier: Double) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        memory.tempoMultiplier = [0.5, 2].contains(multiplier) ? multiplier : nil
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// The user's mix points for a track (M7), nil when none.
    public func songRange(for trackID: String) -> SongRange? {
        lock.lock()
        defer { lock.unlock() }
        guard let range = file.tracks[trackID]?.songRange, !range.isEmpty else { return nil }
        return range
    }

    /// Stores (or clears, with nil or an empty range) the user's mix points for a track.
    public func setSongRange(trackID: String, title: String, artist: String, range: SongRange?) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        memory.songRange = (range?.isEmpty ?? true) ? nil : range
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Forgets a tapped / saved tempo (M7: an exact BPM override replaces it).
    public func clearSavedBPM(trackID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var memory = file.tracks[trackID], memory.savedBPM != nil else { return }
        memory.savedBPM = nil
        memory.bpmIsUserSet = nil
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// The user's exact tempo for a track (M7 BPM nudge / whole number), nil when none.
    public func bpmOverride(for trackID: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let bpm = file.tracks[trackID]?.bpmOverride, bpm.isFinite, bpm >= 40, bpm <= 250 else { return nil }
        return bpm
    }

    /// Stores (or clears, with nil) the user's exact tempo for a track. Values outside 40...250 clear it.
    public func setBPMOverride(trackID: String, title: String, artist: String, bpm: Double?) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        if let bpm, bpm.isFinite, bpm >= 40, bpm <= 250 { memory.bpmOverride = bpm } else { memory.bpmOverride = nil }
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Stores a per-track gain trim (in dB) for a track, creating its memory if needed.
    public func setTrimDB(trackID: String, trimDB: Float) {
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        memory.trimDB = trimDB
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Stores a progressively learned waveform overview for a streamed track.
    public func setLearnedWaveform(trackID: String, title: String, artist: String, slices: [WaveformSlice]) {
        guard !trackID.isEmpty, !slices.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var memory = memoryLocked(for: trackID)
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        memory.learnedWaveform = slices
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// The stored autopilot analysis for `trackID`, or `nil` when none exists.
    ///
    /// Returned as stored: callers decide whether its `version` is still current.
    public func analysis(for trackID: String) -> TrackAnalysis? {
        lock.lock()
        defer { lock.unlock() }
        return file.tracks[trackID]?.analysis
    }

    /// Stores (or replaces) the autopilot analysis for a track, creating its memory if needed.
    ///
    /// Analysis is not playback, so a track created here is not stamped as just played
    /// (`lastPlayed` stays at the epoch until it really plays).
    public func setAnalysis(trackID: String, title: String, artist: String, analysis: TrackAnalysis) {
        guard !trackID.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var memory = file.tracks[trackID] ?? TrackMemory(trackID: trackID, lastPlayed: Date(timeIntervalSince1970: 0))
        if !title.isEmpty { memory.title = title }
        if !artist.isEmpty { memory.artist = artist }
        memory.analysis = analysis
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// Forgets how a track sounds (its analysis and its learned waveform): that was another recording. What the user did
    /// with it, such as saved spots, stays.
    public func forgetSound(trackID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var memory = file.tracks[trackID], memory.analysis != nil || memory.learnedWaveform != nil else { return }
        memory.analysis = nil
        memory.learnedWaveform = nil
        file.tracks[trackID] = memory
        saveLocked()
    }

    /// All stored track memories, most recently played first.
    public func allTrackMemories() -> [TrackMemory] {
        lock.lock()
        defer { lock.unlock() }
        return file.tracks.values.sorted { $0.lastPlayed > $1.lastPlayed }
    }

    // MARK: - Mix history

    /// Records that `track` played on `deck`, and refreshes that track's memory.
    ///
    /// History is capped at the most recent `maxHistoryEntries` entries.
    public func recordHistory(deck: DeckID, track: TrackMetadata) {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        file.history.append(MixHistoryEntry(deck: deck, track: track, playedAt: now))
        if file.history.count > Self.maxHistoryEntries {
            file.history.removeFirst(file.history.count - Self.maxHistoryEntries)
        }

        var memory = memoryLocked(for: track.id)
        if !track.title.isEmpty { memory.title = track.title }
        if !track.artist.isEmpty { memory.artist = track.artist }
        memory.lastPlayed = now
        file.tracks[track.id] = memory

        saveLocked()
    }

    /// A song that was played under a stand-in name (a bare link) has one now: its history and its memory get it too.
    /// Returns whether that changed anything.
    @discardableResult
    public func rename(_ trackID: String, title: String, artist: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var isChanged = false
        for index in file.history.indices where file.history[index].track.id == trackID {
            guard file.history[index].track.title != title || file.history[index].track.artist != artist else { continue }
            file.history[index].track.title = title
            file.history[index].track.artist = artist
            isChanged = true
        }
        if var memory = file.tracks[trackID], memory.title != title || memory.artist != artist {
            memory.title = title
            memory.artist = artist
            file.tracks[trackID] = memory
            isChanged = true
        }
        if isChanged { saveLocked() }
        return isChanged
    }

    /// Removes every history entry matching `shouldRemove` and returns how many went. Track memories (cues,
    /// tempo, analysis) stay. Writes to disk only when something was removed.
    @discardableResult
    public func removeHistory(where shouldRemove: (MixHistoryEntry) -> Bool) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let before = file.history.count
        file.history.removeAll(where: shouldRemove)
        let removed = before - file.history.count
        if removed > 0 { saveLocked() }
        return removed
    }

    /// The most recent history entries, newest first.
    public func recentHistory(limit: Int = 50) -> [MixHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = file.history.sorted { $0.playedAt > $1.playedAt }
        return Array(sorted.prefix(max(0, limit)))
    }

    // MARK: - Persistence (call with `lock` held)

    /// Returns the track's memory, inserting a fresh one when absent. Caller must hold `lock`.
    private func memoryLocked(for trackID: String) -> TrackMemory {
        if let existing = file.tracks[trackID] { return existing }
        return TrackMemory(trackID: trackID)
    }

    /// Atomically writes the current state to disk. Caller must hold `lock`.
    ///
    /// Write failures are swallowed: in-memory state stays authoritative and
    /// the next mutation retries the write.
    private func saveLocked() {
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try Self.makeEncoder().encode(file)
            try data.write(to: storageURL, options: [.atomic])
        } catch {
            // Non-fatal by design; see doc comment above.
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
