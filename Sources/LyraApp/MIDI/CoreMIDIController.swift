import Combine
import CoreMIDI
import Foundation
import LyraCore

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

// MARK: - Parsed message (crosses from the MIDI thread to the main actor)

private struct MIDIMessage: Sendable {
    var channel: UInt8
    var isNote: Bool
    var number: UInt8
    var value: UInt8
    var isNoteOn: Bool
}

// MARK: - Controller

@MainActor
public final class CoreMIDIController: ObservableObject {
    @Published public var connectedDevices: [String] = []
    @Published public var learningTarget: MIDIControlTarget? = nil
    @Published public var bindings: [MIDIControlTarget: MIDIBinding] = [:]
    @Published public var lastMIDIActivity: String = "No MIDI activity"

    public var onControlChange: ((MIDIControlTarget, Float) -> Void)?
    public var onTrigger: ((MIDIControlTarget) -> Void)?

    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var connectedSources = Set<MIDIEndpointRef>()

    public init() {
        loadBindings()

        var createdClient = MIDIClientRef()
        let clientStatus = MIDIClientCreateWithBlock(
            "Lyra MIDI" as CFString,
            &createdClient
        ) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            Task { @MainActor [weak self] in
                self?.refreshDevices()
            }
        }
        guard clientStatus == noErr else {
            lastMIDIActivity = "CoreMIDI client failed (OSStatus \(clientStatus))"
            return
        }
        client = createdClient

        var createdPort = MIDIPortRef()
        let portStatus = MIDIInputPortCreateWithProtocol(
            client,
            "Lyra Input" as CFString,
            ._1_0,
            &createdPort
        ) { [weak self] eventList, _ in
            let messages = Self.parseEventList(eventList)
            guard !messages.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                for message in messages {
                    self.handle(message)
                }
            }
        }
        guard portStatus == noErr else {
            lastMIDIActivity = "CoreMIDI input port failed (OSStatus \(portStatus))"
            return
        }
        inputPort = createdPort

        refreshDevices()
    }

    deinit {
        if inputPort != 0 { MIDIPortDispose(inputPort) }
        if client != 0 { MIDIClientDispose(client) }
    }

    // MARK: Devices

    public func refreshDevices() {
        guard inputPort != 0 else {
            connectedDevices = []
            return
        }

        var names: [String] = []
        let sourceCount = MIDIGetNumberOfSources()
        for index in 0..<sourceCount {
            let source = MIDIGetSource(index)
            guard source != 0 else { continue }
            names.append(Self.displayName(of: source) ?? "MIDI Source \(index + 1)")
            if !connectedSources.contains(source) {
                if MIDIPortConnectSource(inputPort, source, nil) == noErr {
                    connectedSources.insert(source)
                }
            }
        }

        // Drop sources that disappeared.
        let live = Set((0..<sourceCount).map { MIDIGetSource($0) })
        connectedSources = connectedSources.intersection(live)
        connectedDevices = names
    }

    private static func displayName(of endpoint: MIDIEndpointRef) -> String? {
        var unmanaged: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &unmanaged) == noErr,
              let unmanaged else { return nil }
        return unmanaged.takeRetainedValue() as String
    }

    // MARK: Learn mode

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
        saveBindings()
    }

    // MARK: Persistence

    private static var bindingsFileURL: URL {
        LyraPaths.applicationSupport.appendingPathComponent("midi_bindings.json")
    }

    private func loadBindings() {
        let url = Self.bindingsFileURL
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: MIDIBinding].self, from: data) else {
            return
        }
        var restored: [MIDIControlTarget: MIDIBinding] = [:]
        for (key, binding) in raw {
            if let target = MIDIControlTarget(rawValue: key) {
                restored[target] = binding
            }
        }
        bindings = restored
    }

    private func saveBindings() {
        let url = Self.bindingsFileURL
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Message handling (main actor)

    private func handle(_ message: MIDIMessage) {
        let kind = message.isNote ? "Note" : "CC"
        lastMIDIActivity = "\(kind) \(message.number) ch \(message.channel + 1) value \(message.value)"

        if let target = learningTarget {
            bindings[target] = MIDIBinding(
                channel: message.channel,
                isNote: message.isNote,
                number: message.number
            )
            learningTarget = nil
            saveBindings()
            lastMIDIActivity = "Bound \(target.displayName) → \(kind) \(message.number) ch \(message.channel + 1)"
            return
        }

        guard let target = bindings.first(where: {
            $0.value.channel == message.channel
                && $0.value.isNote == message.isNote
                && $0.value.number == message.number
        })?.key else { return }

        if message.isNote {
            if message.isNoteOn {
                onTrigger?(target)
            }
        } else {
            onControlChange?(target, Float(message.value) / 127.0)
        }
    }

    // MARK: UMP parsing (MIDI thread, non-isolated)

    /// Parses a MIDI 1.0-protocol `MIDIEventList` (UMP words) into plain
    /// channel-voice messages. Group/type filtering keeps sysex and utility
    /// messages out of the control path.
    nonisolated private static func parseEventList(_ eventList: UnsafePointer<MIDIEventList>) -> [MIDIMessage] {
        var messages: [MIDIMessage] = []
        let list = eventList.pointee
        guard list.protocol == ._1_0 else { return messages }

        guard let packetOffset = MemoryLayout<MIDIEventList>.offset(of: \.packet) else {
            return messages
        }
        var packet = UnsafeRawPointer(eventList)
            .advanced(by: packetOffset)
            .assumingMemoryBound(to: MIDIEventPacket.self)
        for _ in 0..<Int(list.numPackets) {
            let words = packet.pointee.words
            let wordCount = Int(packet.pointee.wordCount)
            if wordCount > 0 {
                withUnsafePointer(to: words) { tuplePointer in
                    tuplePointer.withMemoryRebound(to: UInt32.self, capacity: 64) { wordPointer in
                        for w in 0..<min(wordCount, 64) {
                            if let message = messageFromUMP(wordPointer[w]) {
                                messages.append(message)
                            }
                        }
                    }
                }
            }
            packet = UnsafePointer(MIDIEventPacketNext(packet))
        }
        return messages
    }

    /// Decodes one 32-bit UMP word holding a MIDI 1.0 channel-voice message:
    /// message type 0x2, status in bits 23–16, data bytes below it.
    nonisolated private static func messageFromUMP(_ word: UInt32) -> MIDIMessage? {
        guard (word >> 28) & 0xF == 0x2 else { return nil }
        let status = UInt8((word >> 16) & 0xFF)
        let data1 = UInt8((word >> 8) & 0xFF)
        let data2 = UInt8(word & 0xFF)
        let channel = status & 0x0F
        switch status & 0xF0 {
        case 0xB0: // Control change
            return MIDIMessage(channel: channel, isNote: false, number: data1, value: data2, isNoteOn: false)
        case 0x90: // Note on (velocity 0 = note off)
            return MIDIMessage(channel: channel, isNote: true, number: data1, value: data2, isNoteOn: data2 > 0)
        case 0x80: // Note off
            return MIDIMessage(channel: channel, isNote: true, number: data1, value: data2, isNoteOn: false)
        default:
            return nil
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
