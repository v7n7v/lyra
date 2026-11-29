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
    private var rateA = 1.0
    private var rateB = 1.0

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

    public func captureStatus(_ deck: DeckID) -> DeckCaptureStatus {
        capture(for: deck).captureStatus
    }

    /// Measured with `LyraWinLatencyProbe` (docs/prescan-windows.md section 11): the in-page chain delivers an element
    /// position into the tap ring about 31 ms later at 1x and 34 ms at 2x (8.5 / 14 ms to the ring plus the reader's
    /// 20 to 25 ms backlog), interpolated between the two rates. The process loopback figure has not been measured: 0.
    public func upstreamLatencySeconds(_ deck: DeckID) -> Double {
        guard capture(for: deck).captureStatus.source == .inPage else { return 0 }
        let rate = min(2, max(1, playbackRate(for: deck)))
        return 0.031 + 0.0034 * (rate - 1)
    }

    /// The deck's current playback rate (1 = normal); the app sets it from the player's reported rate, which the
    /// capture itself cannot see.
    public func setPlaybackRate(_ rate: Double, for deck: DeckID) {
        lock.lock()
        if deck == .a { rateA = rate } else { rateB = rate }
        lock.unlock()
    }

    func playbackRate(for deck: DeckID) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let value = deck == .a ? rateA : rateB
        return value.isFinite && value > 0 ? value : 1
    }
}
#endif
