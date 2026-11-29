import Foundation

// STUB (feature/sound-ui): the sound pads' model types, so the UI branch compiles on its own. The real versions
// (feature/sound-engine) replace this file at merge time. Keep to exactly this contract.

public enum SoundCategory: String, CaseIterable, Codable, Sendable {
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

public enum SoundSource: Codable, Hashable, Sendable {
    case bundled(fileName: String)
    case imported(path: String)
}

public struct SoundItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var category: SoundCategory
    public var source: SoundSource
    public var durationSeconds: Double
    public var holdable: Bool

    public init(id: String, name: String, category: SoundCategory, source: SoundSource,
                durationSeconds: Double, holdable: Bool) {
        self.id = id
        self.name = name
        self.category = category
        self.source = source
        self.durationSeconds = durationSeconds
        self.holdable = holdable
    }
}

public struct SoundPadBank: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// Eight sound IDs (A1-A4, B1-B4); "" is an empty slot.
    public var slots: [String]

    public init(id: String, name: String, slots: [String]) {
        self.id = id
        self.name = name
        self.slots = slots
    }
}

public enum PadMode: String, Codable, Sendable {
    case cues, sounds
}
