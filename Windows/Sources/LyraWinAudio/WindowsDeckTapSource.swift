#if os(Windows)
import Foundation
import LyraCore
import LyraDSPCore

/// The two decks' capture of other apps' audio, each writing into its deck's tap ring (`DualDeckAudioEngine.tapRing(for:)`):
/// the in-page shared-memory stream of the deck helper when it publishes one, WASAPI process loopback of the helper's
/// tree otherwise (`ProcessTapCapture`). Owned by the engine as its `tapSource`; this is the Windows half of the
/// Mac's `ProcessTapPair`.
///
/// It also keeps the engine's master output host, because Core's engine keeps its hosts private and the Windows
/// diagnostics (`DualDeckAudioEngine.outputStats`) read the master stream's health from the host.
public final class WindowsDeckTapSource: DeckTapSource, @unchecked Sendable {
    private let captureA: ProcessTapCapture
    private let captureB: ProcessTapCapture
    let masterOutput: WASAPIOutputHost?
    private let lock = NSLock()
    private var tappedObjectsA: [AudioObjectID] = []
    private var tappedObjectsB: [AudioObjectID] = []

    public init(ringA: SPSCRingBuffer, ringB: SPSCRingBuffer, masterOutput: WASAPIOutputHost? = nil) {
        captureA = ProcessTapCapture(deck: .a, ringBuffer: ringA)
        captureB = ProcessTapCapture(deck: .b, ringBuffer: ringB)
        self.masterOutput = masterOutput
    }

    deinit { stopAll() }

    public func capture(for deck: DeckID) -> ProcessTapCapture {
        deck == .a ? captureA : captureB
    }

    /// Starts or refreshes the deck's capture. No-op (returning `true`) when the exact set is already tapped; `false`
    /// when nothing could be tapped.
    func attach(deck: DeckID, processObjectIDs: [AudioObjectID], pids: [Int32]) -> Bool {
        let normalizedIDs = processObjectIDs.filter { $0 != kAudioObjectUnknown }.sorted()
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

    public func isCapturing(_ deck: DeckID) -> Bool {
        capture(for: deck).isRunning
    }

    public func stopAll() {
        captureA.stop()
        captureB.stop()
    }
}
#endif
