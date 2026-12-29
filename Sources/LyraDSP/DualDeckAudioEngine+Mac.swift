import CoreAudio
import Foundation
import LyraCore
import LyraDSPCore

// The Mac half of `DualDeckAudioEngine`: its convenience initializer (two AVAudioEngine outputs, the AVFoundation
// decoder, the AVAudioFile recording writer, the CoreAudio process taps) and the process-tap API. The engine itself
// is in Core's `LyraDSPCore`.

public extension DualDeckAudioEngine {
    /// The Mac engine: master and cue on two `AVAudioEngine`s, local files read with AVFoundation, recordings
    /// written with `AVAudioFile`, and a CoreAudio process tap per deck writing into the deck's tap ring.
    convenience init() {
        self.init(
            master: AVAudioEngineOutputHost(),
            cue: AVAudioEngineOutputHost(),
            decoder: AVFoundationAudioFileDecoder(),
            recordingWriter: AVAudioFileRecordingWriter(),
            tapSource: { ringA, ringB in ProcessTapPair(ringA: ringA, ringB: ringB) }
        )
    }

    // MARK: - Process taps

    /// The engine's process taps; nil for an engine built without them (only `init()` adds them).
    private var processTaps: ProcessTapPair? { tapSource as? ProcessTapPair }

    /// Resolves `rootPID`'s descendant tree to CoreAudio process objects and
    /// starts/refreshes that deck's tap. No-op (returning `true`) when the
    /// exact PID set is already tapped; `false` when nothing could be tapped.
    @discardableResult
    func attachProcessTap(deck: DeckID, rootPID: Int32) -> Bool {
        let pids = ProcessTree.descendantPIDs(of: rootPID)
        guard !pids.isEmpty else { return false }
        let objectIDs = AudioDeviceManager.processObjectIDs(forPIDs: pids)
        return attachProcessTap(deck: deck, processObjectIDs: objectIDs, pids: pids)
    }

    /// Directly attaches a deck's CoreAudio Process Tap to explicit process
    /// object IDs (for example `com.apple.WebKit.GPU` XPC objects discovered via
    /// the deterministic audio handshake).
    @discardableResult
    func attachProcessTap(deck: DeckID, processObjectIDs: [AudioObjectID], pids: [Int32]) -> Bool {
        processTaps?.attach(deck: deck, processObjectIDs: processObjectIDs, pids: pids) ?? false
    }

    func tappedObjectIDs(for deck: DeckID) -> [AudioObjectID] {
        processTaps?.tappedObjectIDs(for: deck) ?? []
    }

    func tappedPIDs(for deck: DeckID) -> [Int32] {
        processTaps?.capture(for: deck).tappedPIDs ?? []
    }

    func isTapActive(for deck: DeckID) -> Bool {
        processTaps?.capture(for: deck).isRunning ?? false
    }

    /// A deck has heard its web player at least once in this run, so macOS lets Lyra capture audio.
    var hasHeardStream: Bool {
        guard let processTaps else { return false }
        return DeckID.allCases.contains { processTaps.capture(for: $0).hasHeardSound }
    }

    func detachProcessTap(deck: DeckID) {
        processTaps?.detach(deck: deck)
    }

    /// Seconds a web player's clock runs behind its own sound: it says what the speakers play, so it lags by the
    /// delay of the output device (a quarter of a second on Bluetooth headphones). Part of `captureLatencySeconds`.
    var playerLeadSeconds: Double {
        get { processTaps?.playerLeadSeconds ?? 0 }
        set { processTaps?.playerLeadSeconds = newValue.isFinite ? newValue : 0 }
    }
}

/// The two decks' CoreAudio process taps, each writing into its deck's tap ring. Owned by the engine (its
/// `tapSource`); this is the tap code that lived in `DualDeckAudioEngine` before the split.
final class ProcessTapPair: DeckTapSource, @unchecked Sendable {
    private let captureA: ProcessTapCapture
    private let captureB: ProcessTapCapture
    private let lock = NSLock()
    private var tappedObjectsA: [AudioObjectID] = []
    private var tappedObjectsB: [AudioObjectID] = []
    private var lead = 0.0

    init(ringA: SPSCRingBuffer, ringB: SPSCRingBuffer) {
        captureA = ProcessTapCapture(deck: .a, ringBuffer: ringA)
        captureB = ProcessTapCapture(deck: .b, ringBuffer: ringB)
    }

    func capture(for deck: DeckID) -> ProcessTapCapture {
        deck == .a ? captureA : captureB
    }

    func attach(deck: DeckID, processObjectIDs: [AudioObjectID], pids: [Int32]) -> Bool {
        let normalizedIDs = processObjectIDs.filter { $0 != AudioObjectID(kAudioObjectUnknown) }.sorted()
        guard !normalizedIDs.isEmpty else { return false }

        let capture = capture(for: deck)
        lock.lock()
        let currentObjects = deck == .a ? tappedObjectsA : tappedObjectsB
        lock.unlock()
        if currentObjects == normalizedIDs, capture.isRunning { return true }

        do {
            try capture.startTapping(processObjectIDs: normalizedIDs, pids: pids)
        } catch {
            return false
        }
        lock.lock()
        if deck == .a { tappedObjectsA = normalizedIDs } else { tappedObjectsB = normalizedIDs }
        lock.unlock()
        return true
    }

    func tappedObjectIDs(for deck: DeckID) -> [AudioObjectID] {
        lock.lock()
        defer { lock.unlock() }
        return deck == .a ? tappedObjectsA : tappedObjectsB
    }

    func detach(deck: DeckID) {
        capture(for: deck).stop()
        lock.lock()
        if deck == .a { tappedObjectsA = [] } else { tappedObjectsB = [] }
        lock.unlock()
    }

    // MARK: DeckTapSource

    func isCapturing(_ deck: DeckID) -> Bool {
        capture(for: deck).isRunning
    }

    func stopAll() {
        captureA.stop()
        captureB.stop()
    }

    var playerLeadSeconds: Double {
        get { lock.withLock { lead } }
        set { lock.withLock { lead = newValue } }
    }

    /// The process tap delivers the helper's audio one IO buffer after WebKit hands it to the HAL. Estimated at one
    /// 512-frame buffer at 48 kHz.
    static let upstreamLatencyEstimateSeconds = 512.0 / 48_000.0

    func upstreamLatencySeconds(_ deck: DeckID) -> Double {
        Self.upstreamLatencyEstimateSeconds - playerLeadSeconds
    }
}
