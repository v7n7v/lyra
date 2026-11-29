import CLyraWinMIDI
import Foundation
import LyraCore

// Ported from Sources/LyraApp/MIDI/CoreMIDIController.swift (Mac), commit 1e54d79.
// CoreMIDI's client + input port become WinMM `midiIn*` (CLyraWinMIDI); its setup-changed notification becomes a
// poll of the device list every 1.5 s on a background timer. The Mac has no MIDI output / LED feedback, so
// neither does this.

// MARK: - Parsed message (crosses from the MIDI thread to the main actor)

struct MIDIMessage: Sendable, Equatable {
    var channel: UInt8
    var isNote: Bool
    var number: UInt8
    var value: UInt8
    var isNoteOn: Bool

    /// Decodes one MIDI 1.0 short message (status + two data bytes). Only control change, note on and note off are
    /// control messages; everything else (pitch bend, program change, clock, ...) is ignored. The Mac decodes the
    /// same three from UMP words.
    static func parse(status: UInt8, data1: UInt8, data2: UInt8) -> MIDIMessage? {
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

/// What a message does once the bindings are applied.
enum MIDIAction: Equatable {
    case control(MIDIControlTarget, Float)
    case trigger(MIDIControlTarget)
}

enum MIDIMapping {
    /// The target bound to the message's control (channel + kind + number), nil when none.
    static func target(for message: MIDIMessage, bindings: [MIDIControlTarget: MIDIBinding]) -> MIDIControlTarget? {
        // allCases order keeps the answer stable if two targets were ever bound to one control.
        MIDIControlTarget.allCases.first { target in
            guard let binding = bindings[target] else { return false }
            return binding.channel == message.channel && binding.isNote == message.isNote && binding.number == message.number
        }
    }

    /// Notes trigger on note-on only; control changes become 0...1.
    static func action(for message: MIDIMessage, bindings: [MIDIControlTarget: MIDIBinding]) -> MIDIAction? {
        guard let target = target(for: message, bindings: bindings) else { return nil }
        if message.isNote {
            return message.isNoteOn ? .trigger(target) : nil
        }
        return .control(target, Float(message.value) / 127.0)
    }
}

// MARK: - WinMM devices

/// The MIDI input devices WinMM reports (works with zero devices).
public enum WinMMMIDIDevices {
    public static func inputNames() -> [String] {
        let count = Int(lyra_midi_in_count())
        var names: [String] = []
        for index in 0..<count {
            var buffer = [CChar](repeating: 0, count: 128)
            let ok = buffer.withUnsafeMutableBufferPointer { lyra_midi_in_name(UInt32(index), $0.baseAddress, $0.count) } == 0
            let name = ok ? String(cString: buffer) : ""
            names.append(name.isEmpty ? "MIDI Source \(index + 1)" : name)
        }
        return names
    }
}

/// Messages from one input's WinMM thread, handed to the main actor in order.
private final class MIDIInputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [MIDIMessage] = []
    private var drainScheduled = false
    private let sink: @MainActor @Sendable ([MIDIMessage]) -> Void

    init(sink: @escaping @MainActor @Sendable ([MIDIMessage]) -> Void) { self.sink = sink }

    /// Called on the WinMM thread. One main-actor hop per burst; it drains everything queued meanwhile, in order.
    func push(_ message: MIDIMessage) {
        lock.lock()
        pending.append(message)
        let schedule = !drainScheduled
        drainScheduled = true
        lock.unlock()
        if schedule {
            Task { @MainActor [self] in sink(takeAll()) }
        }
    }

    func takeAll() -> [MIDIMessage] {
        lock.lock()
        defer { lock.unlock() }
        let batch = pending
        pending = []
        drainScheduled = false
        return batch
    }
}

/// The open inputs; closes them all when released.
private final class MIDIInputSet: @unchecked Sendable {
    private struct Open {
        let input: OpaquePointer
        let box: Unmanaged<MIDIInputBox>
    }

    private let lock = NSLock()
    private var open: [Open] = []

    /// Opens input `index`; false when WinMM refuses (busy, unplugged meanwhile).
    func openInput(index: Int, box: MIDIInputBox) -> Bool {
        let retained = Unmanaged.passRetained(box)
        var status: Int32 = 0
        let input = lyra_midi_in_open(UInt32(index), { context, statusByte, data1, data2 in
            guard let context, let message = MIDIMessage.parse(status: statusByte, data1: data1, data2: data2) else { return }
            Unmanaged<MIDIInputBox>.fromOpaque(context).takeUnretainedValue().push(message)
        }, retained.toOpaque(), &status)
        guard let input else {
            retained.release()
            return false
        }
        lock.lock()
        open.append(Open(input: input, box: retained))
        lock.unlock()
        return true
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return open.count
    }

    func closeAll() {
        lock.lock()
        let doomed = open
        open = []
        lock.unlock()
        for item in doomed {
            lyra_midi_in_close(item.input) // no callback runs after this returns
            item.box.release()
        }
    }

    deinit { closeAll() }
}

/// Polls the device list on a background queue and reports when it changes (hot-plug).
private final class MIDIDevicePoller: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var lastSeen: [String]
    private let queue = DispatchQueue(label: "app.lyra.midi.poll", qos: .utility)

    init(initial: [String]) { lastSeen = initial }

    func start(interval: TimeInterval, onChange: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let names = WinMMMIDIDevices.inputNames()
            self.lock.lock()
            let changed = names != self.lastSeen
            self.lastSeen = names
            self.lock.unlock()
            if changed { onChange() }
        }
        lock.lock()
        self.timer = timer
        lock.unlock()
        timer.resume()
    }

    func noteSeen(_ names: [String]) {
        lock.lock()
        lastSeen = names
        lock.unlock()
    }

    deinit { timer?.cancel() }
}

// MARK: - Controller

/// The Windows MIDI input: opens every WinMM input device, learns and applies bindings (persisted to
/// `midi_bindings.json` next to the app's other data, as on the Mac) and fires `onControlChange` / `onTrigger`.
@MainActor
public final class WinMMMIDIController: ObservableObject, MIDIControlling {
    @Published public var connectedDevices: [String] = []
    @Published public var learningTarget: MIDIControlTarget? = nil
    @Published public var bindings: [MIDIControlTarget: MIDIBinding] = [:]
    @Published public var lastMIDIActivity: String = "No MIDI activity"

    public var onControlChange: ((MIDIControlTarget, Float) -> Void)?
    public var onTrigger: ((MIDIControlTarget) -> Void)?

    private let bindingsFileURL: URL
    private let inputs = MIDIInputSet()
    private var openNames: [String] = []
    private var poller: MIDIDevicePoller?

    /// `bindingsURL`: where bindings persist (the app's `midi_bindings.json` when nil).
    /// `monitorsDevices`: false skips opening devices and the hot-plug poll (tests).
    public init(bindingsURL: URL? = nil, monitorsDevices: Bool = true, pollInterval: TimeInterval = 1.5) {
        bindingsFileURL = bindingsURL ?? LyraPaths.applicationSupport.appendingPathComponent("midi_bindings.json")
        loadBindings()
        guard monitorsDevices else { return }

        refreshDevices()
        let poller = MIDIDevicePoller(initial: openNames)
        poller.start(interval: pollInterval) { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
            }
        }
        self.poller = poller
    }

    // MARK: Devices

    /// Lists the input devices and (re)opens them when the list changed.
    public func refreshDevices() {
        let names = WinMMMIDIDevices.inputNames()
        if names != openNames {
            // Device indexes shift when one disappears, so reopen the whole set.
            inputs.closeAll()
            var opened: [String] = []
            for (index, name) in names.enumerated() {
                let box = MIDIInputBox(sink: { [weak self] messages in
                    for message in messages { self?.handle(message) }
                })
                if inputs.openInput(index: index, box: box) { opened.append(name) }
            }
            // A device that WinMM refused (busy in another program) is not "connected", and the list is not marked as
            // handled: the next poll tries again instead of showing a dead device as connected until it is replugged.
            let allOpened = opened.count == names.count
            openNames = allOpened ? names : []
            poller?.noteSeen(allOpened ? names : [])
            connectedDevices = opened
            return
        }
        poller?.noteSeen(names)
        connectedDevices = names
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

    private func loadBindings() {
        guard let data = try? Data(contentsOf: bindingsFileURL),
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
        let directory = bindingsFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: bindingsFileURL, options: .atomic)
    }

    // MARK: Message handling (main actor)

    /// Test entry: a raw short message as WinMM delivers it.
    func handle(status: UInt8, data1: UInt8, data2: UInt8) {
        if let message = MIDIMessage.parse(status: status, data1: data1, data2: data2) { handle(message) }
    }

    func handle(_ message: MIDIMessage) {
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

        switch MIDIMapping.action(for: message, bindings: bindings) {
        case .trigger(let target)?: onTrigger?(target)
        case .control(let target, let value)?: onControlChange?(target, value)
        case nil: break
        }
    }
}
