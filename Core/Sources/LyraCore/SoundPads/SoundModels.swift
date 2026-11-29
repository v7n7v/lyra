import Foundation

/// The groups the Sounds library sorts one-shot DJ sounds into.
public enum SoundCategory: String, CaseIterable, Codable, Sendable, Hashable {
    case horns, sirens, risers, impacts, rewinds, lasers, whistles, percussion, voice, crowd

    public var displayName: String {
        switch self {
        case .horns: return "Horns"
        case .sirens: return "Sirens"
        case .risers: return "Risers"
        case .impacts: return "Impacts"
        case .rewinds: return "Rewinds"
        case .lasers: return "Lasers"
        case .whistles: return "Whistles"
        case .percussion: return "Percussion"
        case .voice: return "Voice"
        case .crowd: return "Crowd"
        }
    }
}

/// Where a sound's audio file lives.
public enum SoundSource: Codable, Sendable, Hashable {
    /// A file shipped in the app's `Sounds` resource folder.
    case bundled(fileName: String)
    /// A file the user imported (absolute path inside Application Support/Lyra/Sounds).
    case imported(path: String)

    public var isImported: Bool {
        if case .imported = self { return true }
        return false
    }
}

/// One playable sound in the library.
public struct SoundItem: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var category: SoundCategory
    public var source: SoundSource
    public var durationSeconds: Double
    /// A holdable sound (siren, horn) loops while its pad is held; a non-holdable one plays to its end.
    public var holdable: Bool
    /// Optional loop points in seconds for a holdable sound (the asset builder bakes a crossfade at the seam).
    /// Both nil: the whole file loops.
    public var loopStart: Double?
    public var loopEnd: Double?

    public init(id: String, name: String, category: SoundCategory, source: SoundSource,
                durationSeconds: Double, holdable: Bool, loopStart: Double? = nil, loopEnd: Double? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.source = source
        self.durationSeconds = durationSeconds
        self.holdable = holdable
        self.loopStart = loopStart
        self.loopEnd = loopEnd
    }

    public var isImported: Bool { source.isImported }
}

/// Which job a deck's four hot-cue pads do.
public enum PadMode: String, Codable, Sendable, CaseIterable, Hashable {
    case cues
    case sounds
}

/// A named set of eight sound slots: deck A's four pads fire slots 0-3, deck B's fire slots 4-7.
public struct SoundPadBank: Codable, Identifiable, Equatable, Sendable {
    public static let slotCount = 8

    public var id: String
    public var name: String
    /// Exactly eight sound IDs; "" is an empty slot.
    public var slots: [String]

    public init(id: String, name: String, slots: [String] = []) {
        self.id = id
        self.name = name
        self.slots = Self.normalized(slots)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        let slots = try c.decodeIfPresent([String].self, forKey: .slots) ?? []
        self.init(id: id, name: name, slots: slots)
    }

    /// Pads with "" or cuts to exactly eight entries.
    public static func normalized(_ slots: [String]) -> [String] {
        var result = Array(slots.prefix(slotCount))
        while result.count < slotCount { result.append("") }
        return result
    }

    public static let partyID = "party"
    public static let buildUpID = "build-up"
    public static let yourDropsID = "your-drops"

    /// The banks a fresh install starts with. IDs that are not in the catalog simply show empty.
    public static var defaultBanks: [SoundPadBank] {
        [
            SoundPadBank(id: partyID, name: "Party", slots: [
                "horn-classic", "siren-dub", "riser-white", "rewind-tape",
                "impact-boom", "laser-zap", "whistle-party", "crowd-cheer"
            ]),
            SoundPadBank(id: buildUpID, name: "Build-up", slots: [
                "riser-white", "sweep-up", "snare-roll", "impact-boom",
                "riser-tonal", "downlifter", "clap-stack", "impact-sub"
            ]),
            SoundPadBank(id: yourDropsID, name: "Your drops", slots: [])
        ]
    }
}

/// Which bank slot a deck's pad fires.
public enum SoundPadMapping {
    /// Deck A pads 0-3 -> slots 0-3; deck B pads 0-3 -> slots 4-7. nil for a pad index outside 0-3.
    public static func slot(deck: DeckID, index: Int) -> Int? {
        guard (0..<4).contains(index) else { return nil }
        return (deck == .a ? 0 : 4) + index
    }

    /// The deck and pad index a slot belongs to.
    public static func deckAndIndex(slot: Int) -> (deck: DeckID, index: Int)? {
        guard (0..<SoundPadBank.slotCount).contains(slot) else { return nil }
        return (slot < 4 ? .a : .b, slot % 4)
    }
}

/// Beat-quantize arithmetic for sound pads (pure: no clocks, no state).
public enum SoundQuantize {
    /// Seconds until the deck's next beat (0 when the deck has no confident grid or is on a beat).
    public static func delaySeconds(grid: BeatGrid?, positionSeconds: Double, rate: Double = 1) -> Double {
        StuntTiming.startDelay(grid: grid, positionSeconds: positionSeconds, rate: rate)
    }

    /// A delay in seconds as engine frames (rounded; 0 for a missing, negative or non-finite delay).
    public static func delayFrames(delaySeconds: Double, sampleRate: Double) -> Int {
        guard delaySeconds.isFinite, delaySeconds > 0, sampleRate.isFinite, sampleRate > 0 else { return 0 }
        return Int((delaySeconds * sampleRate).rounded())
    }

    /// The deck whose beat a quantized pad waits for, and the seconds to that beat: the pad's own deck when it has a
    /// usable beat position, else the other deck if it has one; nil (fire at once) when neither does. `delay` is a
    /// deck's seconds to its next beat (0 when on it), nil while the deck is stopped or has no confident grid.
    public static func choice(preferring pad: DeckID, delay: (DeckID) -> Double?) -> (deck: DeckID, delaySeconds: Double)? {
        let other: DeckID = pad == .a ? .b : .a
        for deck in [pad, other] {
            if let seconds = delay(deck) { return (deck, seconds) }
        }
        return nil
    }
}
