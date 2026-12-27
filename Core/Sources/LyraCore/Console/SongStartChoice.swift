import Foundation

/// What a song does when the user puts it on a deck: one choice in Settings, kept in two older switches
/// (`autoPlayOnLoad` and `songsWaitForPlay`), so a settings file still reads the same in every version.
public enum SongStartChoice: String, CaseIterable, Sendable {
    /// The first song starts with one click; the next one waits while another plays.
    case whenNothingPlays
    case always
    case never

    public init(_ settings: StudioSettings) {
        if settings.songsWaitForPlay {
            self = .never
        } else {
            self = settings.autoPlayOnLoad ? .always : .whenNothingPlays
        }
    }

    public func apply(to settings: inout StudioSettings) {
        settings.autoPlayOnLoad = self == .always
        settings.songsWaitForPlay = self == .never
    }

    public var title: String {
        switch self {
        case .whenNothingPlays: return "If nothing is playing"
        case .always: return "Always"
        case .never: return "Never"
        }
    }

    public var caption: String {
        switch self {
        case .whenNothingPlays: return "The first song starts at once. While a song plays, the next one waits on its deck until you play it or mix it in."
        case .always: return "Every song starts as soon as it is on a deck, also while another one plays."
        case .never: return "Every song waits on its deck until you press Play."
        }
    }
}
