import Foundation

// U5: the Up next column as data (crate plan §3 "Up next (right), always visible"): the AI DJ card, the queue rows with
// BPM, key and fit light, a pin, the "When it ends" line. The queue itself (`QueueModel`) is unchanged; these are
// the values the view draws, so they can be tested without a view.

// MARK: - Rows

/// One queue row, ready to draw.
public struct UpNextRow: Identifiable, Sendable, Equatable {
    public var id: UUID
    /// 1-based among the songs still waiting.
    public var position: Int
    public var title: String
    public var artist: String
    public var artworkURL: String?
    public var durationSeconds: Double?
    public var isPinned: Bool
    /// Added by the AI DJ's continuation rather than by the user.
    public var isAutoAdded: Bool
    /// The deck this song is loaded on ("ON A" / "ON B").
    public var onDeck: DeckID?
    /// "129.0", or "–" while the tempo is unknown.
    public var bpmText: String
    /// "8B", or "–".
    public var keyText: String
    public var tempoLight: TempoFitLight
    public var keyLight: KeyFitLight
    public var source: QueueSource

    public init(id: UUID, position: Int, title: String, artist: String, artworkURL: String? = nil,
                durationSeconds: Double? = nil, isPinned: Bool = false, isAutoAdded: Bool = false, onDeck: DeckID? = nil,
                bpmText: String = "–", keyText: String = "–", tempoLight: TempoFitLight = .unknown,
                keyLight: KeyFitLight = .unknown, source: QueueSource) {
        self.id = id
        self.position = position
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.durationSeconds = durationSeconds
        self.isPinned = isPinned
        self.isAutoAdded = isAutoAdded
        self.onDeck = onDeck
        self.bpmText = bpmText
        self.keyText = keyText
        self.tempoLight = tempoLight
        self.keyLight = keyLight
        self.source = source
    }

    /// The one light shown before the numbers: the key's, and when the key is unknown the tempo's. `.unknown` draws
    /// nothing.
    public var fitLight: KeyFitLight {
        if keyLight != .unknown { return keyLight }
        switch tempoLight {
        case .green: return .fits
        case .amber: return .lifts
        case .grey: return .clashes
        case .unknown: return .unknown
        }
    }

    /// "129.0 · 8B", leaving out what is unknown.
    public var detailText: String {
        [bpmText, keyText].filter { $0 != "–" }.joined(separator: " · ")
    }
}

public enum UpNextBuilder {
    /// Only this many rows are built (the queue holds up to 2,000 songs; the column shows the first ones).
    public static let maxRows = 200

    /// The rows for the songs still waiting. `record(trackID)` gives what the index knows (tempo and key);
    /// `reference` is the playing song for the fit lights (nil: no lights).
    public static func rows(items: [QueueItem], playedIDs: Set<UUID>, autoAddedIDs: Set<UUID>,
                            deckTrackIDs: [DeckID: String], reference: MixFitTrack?, limit: Int = maxRows,
                            record: (String) -> TrackRecord?) -> [UpNextRow] {
        var rows: [UpNextRow] = []
        var position = 0
        let cap = min(max(0, limit), maxRows)
        for item in items where !playedIDs.contains(item.id) {
            position += 1
            if rows.count >= cap { break }
            let known = record(item.trackID)
            var tempoLight = TempoFitLight.unknown
            var keyLight = KeyFitLight.unknown
            if let known, let reference {
                let fit = MixFit.evaluate(MixFitTrack(bpm: known.bpm, key: known.key, energy: known.energy), against: reference)
                tempoLight = fit.tempoLight
                keyLight = fit.keyLight
            }
            let deck = DeckID.allCases.first { deckTrackIDs[$0] == item.trackID }
            rows.append(UpNextRow(
                id: item.id, position: position,
                title: item.title.isEmpty ? "Unknown Track" : item.title,
                artist: item.artist, artworkURL: item.artworkURL, durationSeconds: item.durationSeconds,
                isPinned: item.pinned, isAutoAdded: autoAddedIDs.contains(item.id), onDeck: deck,
                bpmText: known?.bpm.map { String(format: "%.1f", $0) } ?? "–",
                keyText: known?.key?.camelot ?? "–",
                tempoLight: tempoLight, keyLight: keyLight, source: item.source))
        }
        return rows
    }

    /// "6 · 31 min": how many songs wait and how long they play (a "+" when some lengths are unknown).
    public static func summary(upcoming: [QueueItem]) -> String {
        guard !upcoming.isEmpty else { return "Empty" }
        let seconds = upcoming.compactMap(\.durationSeconds).filter { $0.isFinite && $0 > 0 }.reduce(0, +)
        let unknown = upcoming.contains { $0.durationSeconds == nil }
        guard seconds >= 60 else { return "\(upcoming.count)" }
        return "\(upcoming.count) · \(durationText(seconds))\(unknown ? "+" : "")"
    }

    /// "31 min", "1 h 12 min".
    public static func durationText(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// The queue index (a position in `items`, played songs included) of the `visibleIndex`-th waiting row: where a
    /// song dropped between waiting rows goes. Nil appends (no index, or one past the last waiting row).
    public static func queueIndex(forVisibleIndex visibleIndex: Int?, items: [QueueItem], playedIDs: Set<UUID>) -> Int? {
        guard let visibleIndex, visibleIndex >= 0 else { return nil }
        var seen = 0
        for (index, item) in items.enumerated() where !playedIDs.contains(item.id) {
            if seen == visibleIndex { return index }
            seen += 1
        }
        return nil
    }
}

// MARK: - AI DJ card

/// The AI DJ card at the top of Up next: its light, the countdown and the planned transition
/// ("AI DJ · mix in 1:25" over "Echo out into Blue Nile Tizita").
public struct AIDJCardModel: Sendable, Equatable {
    public var isOn: Bool
    public var light: AIDJKeyStatus.LED
    /// "AI DJ" with the countdown after it when there is one ("AI DJ · mix in 1:25").
    public var headline: String
    /// "Mix in 1:25", nil when no mix is planned yet.
    public var countdown: String?
    /// The planned transition and the song it goes into, or the status line.
    public var detail: String

    public init(isOn: Bool, light: AIDJKeyStatus.LED, headline: String, countdown: String?, detail: String) {
        self.isOn = isOn
        self.light = light
        self.headline = headline
        self.countdown = countdown
        self.detail = detail
    }

    public static let off = AIDJCardModel(isOn: false, light: .off, headline: "AI DJ", countdown: nil,
                                          detail: "Off. Turn it on and it mixes the queue for you.")

    /// "1:25" for 85 seconds ("99:59" at most).
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let whole = Int(min(seconds, 99 * 60 + 59))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// Builds the card from what the key shows, the Autopilot phase, its plan text and the next song's title. Titles
    /// and the plan text are untrusted: cleaned and capped.
    public static func make(status: AIDJKeyStatus, phase: AutopilotPhase, planSummary: String?,
                            nextTitle: String?) -> AIDJCardModel {
        guard status.isOn else { return .off }
        let next = clean(nextTitle, max: 40)
        let transition = AIDJKeyStatus.transitionLabel(fromPlanSummary: planSummary).map(sentenceCase)
        func plan() -> String {
            switch (transition, next.isEmpty) {
            case (let t?, false): return "\(t) into \(next)"
            case (let t?, true): return t
            case (nil, false): return "Next: \(next)"
            case (nil, true): return status.detail
            }
        }
        // A failure or a warm-up says its own words.
        if status.led == .red { return AIDJCardModel(isOn: true, light: .red, headline: "AI DJ", countdown: nil, detail: status.detail) }
        switch phase {
        case .playing(let seconds):
            if let seconds, seconds.isFinite, seconds >= 0 {
                let text = "mix in \(clock(seconds))"
                return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ · \(text)", countdown: text, detail: plan())
            }
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ", countdown: nil, detail: plan())
        case .armed(let seconds):
            let text = "mixing in \(clock(seconds))"
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ · \(text)", countdown: text, detail: plan())
        case .transitioning:
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ · mixing", countdown: "mixing", detail: plan())
        case .preparing:
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ · loading next", countdown: nil, detail: plan())
        case .waitingForTracks:
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ", countdown: nil,
                                 detail: "Waiting for songs. Add some to Up next.")
        case .recovering(let reason):
            return AIDJCardModel(isOn: true, light: .amber, headline: "AI DJ", countdown: nil, detail: clean(reason, max: 60))
        case .off:
            return AIDJCardModel(isOn: true, light: status.led, headline: "AI DJ", countdown: nil, detail: status.detail)
        }
    }

    private static func sentenceCase(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func clean(_ text: String?, max limit: Int) -> String {
        guard let text else { return "" }
        let collapsed = text.unicodeScalars.map { scalar -> Character in
            let category = scalar.properties.generalCategory
            let blank = scalar.properties.isWhitespace || category == .control || category == .format
                || category == .lineSeparator || category == .paragraphSeparator
            return blank ? " " : Character(scalar)
        }
        let words = String(collapsed).split(separator: " ").joined(separator: " ")
        return String(words.prefix(limit))
    }
}

// MARK: - When it ends

/// "When it ends: keep going · Ethiopian" at the bottom of Up next (replaces "Keep playing").
public enum WhenItEndsLine {
    /// `genre` is the genre the continuation inferred or the session's request names; nil says "similar songs".
    public static func text(_ behavior: AIDJQueueEndBehavior, genre: String?) -> String {
        switch behavior {
        case .stop: return "When it ends: stop"
        case .keepGoing:
            let name = AIDJCardModel.clean(genre, max: 30)
            return "When it ends: keep going · \(name.isEmpty ? "similar songs" : name)"
        }
    }

    public static func help(_ behavior: AIDJQueueEndBehavior) -> String {
        switch behavior {
        case .keepGoing: return "When the queue ends the AI DJ keeps going with songs that sound like what was playing. Click to stop instead."
        case .stop: return "When the queue ends the music stops. Click to keep going with similar songs instead."
        }
    }

    public static func toggled(_ behavior: AIDJQueueEndBehavior) -> AIDJQueueEndBehavior {
        behavior == .keepGoing ? .stop : .keepGoing
    }
}
