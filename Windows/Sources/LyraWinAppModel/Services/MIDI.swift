import Foundation
import LyraCore

// MIDI (phase P4). The control targets, bindings and the Lite-mode action mapping are the Mac's, unchanged;
// the device side (CoreMIDI there) is behind `MIDIControlling`, with a no-op Windows stand-in until the
// Windows MIDI input exists.

// MARK: - Control targets

public enum MIDIControlTarget: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case crossfader
    case masterVolume
    case cueVolume
    case cueMasterMix
    case deckAFader
    case deckBFader
    case deckAEQLow
    case deckAEQMid
    case deckAEQHigh
    case deckAFilter
    case deckAFXWet
    case deckAPlay
    case deckACue
    case deckBEQLow
    case deckBEQMid
    case deckBEQHigh
    case deckBFilter
    case deckBFXWet
    case deckBPlay
    case deckBCue

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .crossfader: return "Crossfader"
        case .masterVolume: return "Master Volume"
        case .cueVolume: return "Cue Volume"
        case .cueMasterMix: return "Cue / Master Mix"
        case .deckAFader: return "Deck A Fader"
        case .deckBFader: return "Deck B Fader"
        case .deckAEQLow: return "Deck A EQ Low"
        case .deckAEQMid: return "Deck A EQ Mid"
        case .deckAEQHigh: return "Deck A EQ High"
        case .deckAFilter: return "Deck A Filter"
        case .deckAFXWet: return "Deck A FX Wet"
        case .deckAPlay: return "Deck A Play"
        case .deckACue: return "Deck A Cue"
        case .deckBEQLow: return "Deck B EQ Low"
        case .deckBEQMid: return "Deck B EQ Mid"
        case .deckBEQHigh: return "Deck B EQ High"
        case .deckBFilter: return "Deck B Filter"
        case .deckBFXWet: return "Deck B FX Wet"
        case .deckBPlay: return "Deck B Play"
        case .deckBCue: return "Deck B Cue"
        }
    }

    /// Momentary targets are fired through `onTrigger`; the rest are
    /// continuous controls fired through `onControlChange`.
    public var isTrigger: Bool {
        switch self {
        case .deckAPlay, .deckACue, .deckBPlay, .deckBCue: return true
        default: return false
        }
    }
}

extension MIDIControlTarget {
    /// The console action a mapped control performs, for the Lite check (`isActionAllowed`). nil for controls
    /// Lite shows or that are always allowed (crossfader, master volume, channel faders, play).
    var consoleAction: ConsoleAction? {
        switch self {
        case .deckAEQLow, .deckAEQMid, .deckAEQHigh, .deckAFilter,
             .deckBEQLow, .deckBEQMid, .deckBEQHigh, .deckBFilter:
            return .eqFilter
        case .deckAFXWet, .deckBFXWet:
            return .effects
        case .cueVolume, .cueMasterMix:
            return .headphoneCue
        case .deckACue, .deckBCue:
            return .cueReturn
        case .crossfader, .masterVolume, .deckAFader, .deckBFader, .deckAPlay, .deckBPlay:
            return nil
        }
    }
}

// MARK: - Binding

public struct MIDIBinding: Codable, Hashable, Sendable {
    public var channel: UInt8
    public var isNote: Bool
    public var number: UInt8

    public init(channel: UInt8, isNote: Bool, number: UInt8) {
        self.channel = channel
        self.isNote = isNote
        self.number = number
    }
}

// MARK: - Controller seam

/// What the view model needs from a MIDI input layer (the Mac's `CoreMIDIController` surface).
@MainActor
public protocol MIDIControlling: AnyObject {
    var connectedDevices: [String] { get }
    var learningTarget: MIDIControlTarget? { get }
    var bindings: [MIDIControlTarget: MIDIBinding] { get }
    var lastMIDIActivity: String { get }
    /// Continuous control moved: value 0...1.
    var onControlChange: ((MIDIControlTarget, Float) -> Void)? { get set }
    /// Momentary control pressed.
    var onTrigger: ((MIDIControlTarget) -> Void)? { get set }
    var objectWillChange: ObservableObjectPublisher { get }

    func refreshDevices()
    func beginLearn(target: MIDIControlTarget)
    func cancelLearn()
    func clearBinding(for target: MIDIControlTarget)
}

/// TODO(P4): the Windows MIDI input (winmm / Windows MIDI Services). This stand-in sees no devices and never
/// fires a callback; learn mode and bindings behave as on the Mac, so the UI can already show them.
@MainActor
public final class NullMIDIController: ObservableObject, MIDIControlling {
    @Published public var connectedDevices: [String] = []
    @Published public var learningTarget: MIDIControlTarget? = nil
    @Published public var bindings: [MIDIControlTarget: MIDIBinding] = [:]
    @Published public var lastMIDIActivity: String = "No MIDI activity"
    public var onControlChange: ((MIDIControlTarget, Float) -> Void)?
    public var onTrigger: ((MIDIControlTarget) -> Void)?

    public init() {}

    public func refreshDevices() {}

    public func beginLearn(target: MIDIControlTarget) {
        learningTarget = target
        lastMIDIActivity = "Learning \(target.displayName) — move a control…"
    }

    public func cancelLearn() {
        learningTarget = nil
    }

    public func clearBinding(for target: MIDIControlTarget) {
        bindings.removeValue(forKey: target)
        if learningTarget == target { learningTarget = nil }
    }
}
