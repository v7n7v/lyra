import Foundation

// Overhaul ownership: E2 (wave 1). Pure builders that turn what the app knows about a song (file tags, analysis,
// the CueStore memory, a history entry, a crate reference) into one `TrackRecord` for the index (crate plan §5).
// No I/O here: the app and the import analyzer read the files, these functions only combine and validate.

/// What a local file's tags say (read off the main thread by `LocalTrackTagReader` in LyraDSP). Untrusted text.
public struct LocalTrackTags: Sendable, Equatable {
    public var title: String?
    public var artist: String?
    /// The raw genre tag ("Hip-Hop/Rap", "Ethiopian Jazz").
    public var genre: String?
    public var durationSeconds: Double?

    public init(title: String? = nil, artist: String? = nil, genre: String? = nil, durationSeconds: Double? = nil) {
        self.title = title
        self.artist = artist
        self.genre = genre
        self.durationSeconds = durationSeconds
    }
}

public enum TrackRecordBuilder {
    // MARK: Local files

    /// "Artist - Title.mp3" gives (artist, title); anything else gives ("", file name). Same rule as the queue intake.
    public static func filenameParts(path: String) -> (artist: String, title: String) {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let parts = name.components(separatedBy: " - ")
        if parts.count >= 2, let first = parts.first, !first.trimmingCharacters(in: .whitespaces).isEmpty {
            let rest = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return (first.trimmingCharacters(in: .whitespaces), rest) }
        }
        return ("", name)
    }

    /// One local file: tags first, the file name where a tag is missing, tempo / key / energy from the analysis
    /// (as the user reads it: the half / double-time correction and an exact tempo override apply), and the
    /// play time from the memory.
    public static func localRecord(path: String, tags: LocalTrackTags? = nil, analysis: TrackAnalysis? = nil,
                                   memory: TrackMemory? = nil, hasWaveform: Bool = false) -> TrackRecord {
        let fallback = filenameParts(path: path)
        let title = clean(tags?.title) ?? fallback.title
        let artist = clean(tags?.artist) ?? fallback.artist
        let duration = tags?.durationSeconds ?? analysis?.durationSeconds
        return TrackRecord(source: .local(path: path), origin: .library, title: title, artist: artist,
                           durationSeconds: duration, bpm: bpm(analysis: analysis, memory: memory),
                           key: analysis?.key, energy: analysis?.energy.map { MixFit.energy(fromScore: $0.score) },
                           genreTags: genreTags(fileGenre: tags?.genre, title: title, artist: artist),
                           lastPlayedAt: playedAt(memory), hasWaveform: hasWaveform)
    }

    // MARK: History and crates

    /// A history entry as a record (origin `.history`). Nil for an empty deck or an unusable ID.
    public static func historyRecord(_ entry: MixHistoryEntry, memory: TrackMemory?) -> TrackRecord? {
        let track = entry.track
        let source: QueueSource
        switch track.source {
        case .empty:
            return nil
        case .localFile(let path):
            guard CrateStore.isValid(.local(path: path)) else { return nil }
            source = .local(path: path)
        case .youtubeMusic(let videoID, _):
            guard CrateStore.isValid(.youtube(videoID: videoID)) else { return nil }
            source = .youtube(videoID: videoID)
        case .stream(let service, let trackID, _):
            guard CrateStore.isValid(QueueSource.streaming(service, trackID: trackID)) else { return nil }
            source = .streaming(service, trackID: trackID)
        }
        let analysis = memory?.analysis
        let tempo = bpm(analysis: analysis, memory: memory) ?? track.detectedBPM ?? memory?.savedBPM
        return TrackRecord(source: source, origin: .history, title: clean(track.title) ?? filenameTitle(source),
                           artist: clean(track.artist) ?? "",
                           durationSeconds: track.duration > 0 ? track.duration : analysis?.durationSeconds,
                           bpm: tempo, key: analysis?.key,
                           energy: analysis?.energy.map { MixFit.energy(fromScore: $0.score) },
                           genreTags: genreTags(fileGenre: nil, title: track.title, artist: track.artist),
                           artworkURL: safeArtwork(track.artworkURL),
                           lastPlayedAt: entry.playedAt, hasWaveform: memory?.hasLearnedWaveform ?? false)
    }

    /// A crate reference as a record, for songs the index does not know yet (a streaming song saved to a crate).
    /// The origin follows the source: a local file is `.library`, a streaming song carries its service tag.
    public static func crateRecord(_ ref: CrateTrackRef, memory: TrackMemory? = nil) -> TrackRecord {
        let analysis = memory?.analysis
        return TrackRecord(source: ref.source, title: clean(ref.title) ?? filenameTitle(ref.source), artist: ref.artist,
                           durationSeconds: ref.durationSeconds ?? analysis?.durationSeconds,
                           bpm: bpm(analysis: analysis, memory: memory), key: analysis?.key,
                           energy: analysis?.energy.map { MixFit.energy(fromScore: $0.score) },
                           genreTags: genreTags(fileGenre: nil, title: ref.title, artist: ref.artist),
                           artworkURL: safeArtwork(ref.artworkURL), lastPlayedAt: playedAt(memory),
                           hasWaveform: memory?.hasLearnedWaveform ?? false)
    }

    /// The song a CueStore key stands for: an absolute path is a local file, "sp:" / "am:" prefixes are those
    /// services, a bare 11-character ID is YouTube. Nil for anything else (never guessed).
    public static func source(fromTrackID id: String) -> QueueSource? {
        if lyraIsAbsolutePath(id) {
            return CrateStore.isValid(.local(path: id)) ? .local(path: id) : nil
        }
        for service in [StreamingService.spotify, .appleMusic] where id.hasPrefix(service.keyPrefix) {
            let raw = String(id.dropFirst(service.keyPrefix.count))
            return service.isValidTrackID(raw) ? .stream(service: service, trackID: raw) : nil
        }
        return StreamingService.youtubeMusic.isValidTrackID(id) ? .youtube(videoID: id) : nil
    }

    /// A song the user has played (a CueStore memory) as a history record. Nil when the memory was never played
    /// (analysis alone creates one), has no title, or its key is not a song.
    public static func memoryRecord(_ memory: TrackMemory) -> TrackRecord? {
        guard let played = playedAt(memory), let source = source(fromTrackID: memory.trackID),
              let title = clean(memory.title) else { return nil }
        let analysis = memory.analysis
        return TrackRecord(source: source, origin: .history, title: title, artist: clean(memory.artist) ?? "",
                           durationSeconds: analysis?.durationSeconds,
                           bpm: bpm(analysis: analysis, memory: memory) ?? memory.savedBPM, key: analysis?.key,
                           energy: analysis?.energy.map { MixFit.energy(fromScore: $0.score) },
                           genreTags: genreTags(fileGenre: nil, title: title, artist: memory.artist),
                           lastPlayedAt: played, hasWaveform: memory.hasLearnedWaveform)
    }

    /// `record` with what is newly known: analysis (tempo, key, energy), the waveform flag and the play time.
    /// Fields the new data does not have keep their old value. `analysisIsCorrected` is true for an analysis that
    /// came from `AnalysisService` (it already has the user's half / double-time correction applied): its tempo is
    /// taken as it is, so the correction is not applied a second time. The memory then only supplies the exact
    /// override, the waveform flag and the play time.
    public static func refreshed(_ record: TrackRecord, analysis: TrackAnalysis?, memory: TrackMemory?,
                                 hasWaveform: Bool?, analysisIsCorrected: Bool = false) -> TrackRecord {
        var out = record
        let tempo = analysisIsCorrected ? bpm(correctedAnalysis: analysis, memory: memory)
                                        : bpm(analysis: analysis, memory: memory)
        if let tempo { out.bpm = tempo }
        if let key = analysis?.key { out.key = key }
        if let score = analysis?.energy?.score { out.energy = MixFit.energy(fromScore: score) }
        if out.durationSeconds == nil, let d = analysis?.durationSeconds, d > 0 { out.durationSeconds = d }
        if let hasWaveform { out.hasWaveform = out.hasWaveform || hasWaveform }
        if let memory, memory.hasLearnedWaveform { out.hasWaveform = true }
        if let played = playedAt(memory) { out.lastPlayedAt = played }
        return TrackRecord(source: out.source, origin: out.origin, title: out.title, artist: out.artist,
                           durationSeconds: out.durationSeconds, bpm: out.bpm, key: out.key, energy: out.energy,
                           genreTags: out.genreTags, artworkURL: out.artworkURL, lastPlayedAt: out.lastPlayedAt,
                           hasWaveform: out.hasWaveform)
    }

    // MARK: Merging

    /// Library beats history beats a streaming service (the Source column shows the strongest).
    private static func originRank(_ origin: TrackOrigin) -> Int {
        switch origin {
        case .library: return 3
        case .history: return 2
        case .youTubeMusic, .spotify, .appleMusic: return 1
        }
    }

    /// What the index should hold when `fresh` arrives for a song it may already know (history, a crate, a queue
    /// entry): the strongest origin wins, a library song keeps its tag text, missing facts (tempo, key, energy,
    /// length, artwork) are filled from whichever record has them, the newest play time and a waveform flag stay.
    public static func merging(_ existing: TrackRecord?, with fresh: TrackRecord) -> TrackRecord {
        guard let existing else { return fresh }
        let keepExisting = originRank(existing.origin) > originRank(fresh.origin)
        let base = keepExisting ? existing : fresh
        let other = keepExisting ? fresh : existing
        let played = [existing.lastPlayedAt, fresh.lastPlayedAt].compactMap { $0 }.max()
        return TrackRecord(source: base.source, origin: base.origin, title: base.title, artist: base.artist,
                           durationSeconds: base.durationSeconds ?? other.durationSeconds,
                           bpm: base.bpm ?? other.bpm, key: base.key ?? other.key, energy: base.energy ?? other.energy,
                           genreTags: base.genreTags.isEmpty ? other.genreTags : base.genreTags,
                           artworkURL: base.artworkURL ?? other.artworkURL, lastPlayedAt: played,
                           hasWaveform: existing.hasWaveform || fresh.hasWaveform)
    }

    // MARK: Facts

    /// The tempo as the user reads it: an exact override wins, then the grid with the half / double-time
    /// correction. Nil without either.
    public static func bpm(analysis: TrackAnalysis?, memory: TrackMemory?) -> Double? {
        if let override = memory?.bpmOverride, override.isFinite, override > 0 { return override }
        guard let grid = analysis?.grid, grid.bpm.isFinite, grid.bpm > 0 else { return nil }
        let multiplier = memory?.tempoMultiplier
        return multiplier == 2 || multiplier == 0.5 ? grid.bpm * (multiplier ?? 1) : grid.bpm
    }

    /// The tempo from an analysis that already carries the half / double-time correction (what `AnalysisService`
    /// hands out): an exact override wins, otherwise the grid tempo as it is.
    public static func bpm(correctedAnalysis analysis: TrackAnalysis?, memory: TrackMemory?) -> Double? {
        if let override = memory?.bpmOverride, override.isFinite, override > 0 { return override }
        guard let grid = analysis?.grid, grid.bpm.isFinite, grid.bpm > 0 else { return nil }
        return grid.bpm
    }

    /// Genre words for the genre chip: the file's genre tag split into words, "Ethiopian" when the title or
    /// artist is written in Ge'ez script, and the genre of an artist the AI DJ's genre guidance names (the gate's
    /// rule). At most 12 words, no repeats.
    public static func genreTags(fileGenre: String?, title: String, artist: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        func add(_ word: String) {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            guard !trimmed.isEmpty, trimmed.count <= 60 else { return }
            if trimmed.allSatisfy({ $0.isNumber || $0 == "(" || $0 == ")" }) { return }   // ID3v1 numeric codes
            if seen.insert(trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted {
                out.append(trimmed)
            }
        }
        if let fileGenre {
            for part in fileGenre.split(whereSeparator: { "/;,\u{0}".contains($0) }) { add(String(part)) }
        }
        if ResolverText.containsEthiopic(title) || ResolverText.containsEthiopic(artist) { add("Ethiopian") }
        let primary = RankerFeatureMath.primaryArtist(artist)
        if primary.count >= 4 {
            for entry in genreGuidance where entry.hints.contains(primary) { add(entry.label) }
        }
        return Array(out.prefix(12))
    }

    private static let genreGuidance: [(label: String, hints: String)] = AIDJGenre.allCases.map { genre in
        let label: String
        switch genre {
        case .ethiopian: label = "Ethiopian"
        case .pop: label = "Pop"
        case .hipHop: label = "Hip-Hop"
        case .rnb: label = "R&B"
        case .dance: label = "Dance"
        case .rock: label = "Rock"
        }
        return (label, RankerFeatureMath.normalizedArtist(GenreProfileCatalog.profile(for: genre).seedHints))
    }

    // MARK: Helpers

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let cleaned = ResolverText.cleanField(text, max: TrackRecord.maxTextLength)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func playedAt(_ memory: TrackMemory?) -> Date? {
        guard let played = memory?.lastPlayed, played.timeIntervalSince1970 > 1 else { return nil }
        return played
    }

    private static func filenameTitle(_ source: QueueSource) -> String {
        if case .local(let path) = source { return filenameParts(path: path).title }
        return "Unknown Track"
    }

    /// Artwork must be an https URL without spaces (page data is untrusted); anything else is dropped.
    static func safeArtwork(_ text: String?) -> String? {
        guard let text, text.count <= 2048, text.hasPrefix("https://"), !text.contains(where: { $0.isWhitespace }),
              URL(string: text) != nil else { return nil }
        return text
    }
}
