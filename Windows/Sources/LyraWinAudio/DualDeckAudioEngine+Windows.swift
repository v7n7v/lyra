#if os(Windows)
import Foundation
import LyraCore
import LyraDSPCore

// The Windows half of `DualDeckAudioEngine`: its factory (two WASAPI outputs, the Media Foundation decoder, the WAV
// recording writer, the loopback / in-page capture per deck) and the process-tap API. The engine itself is Core's
// `LyraDSPCore`.

public extension DualDeckAudioEngine {
    /// The Windows engine: master and cue on two WASAPI shared-mode streams (the cue never follows the system default
    /// device), local files read with Media Foundation, recordings written as WAV (RF64 past 4 GB), and per deck the
    /// in-page stream or process loopback writing into the deck's tap ring.
    static func windows() -> DualDeckAudioEngine {
        DualDeckAudioEngine()
    }

    /// Same as `windows()`; keeps `DualDeckAudioEngine()` working for the app, the check programs and the tests.
    convenience init() {
        let master = WASAPIOutputHost()
        self.init(
            master: master,
            cue: WASAPIOutputHost(isCue: true),
            decoder: MFAudioFileDecoder(),
            recordingWriter: WAVRecordingFileWriter(),
            tapSource: { ringA, ringB in WindowsDeckTapSource(ringA: ringA, ringB: ringB, masterOutput: master) }
        )
    }

    // MARK: - Output health

    /// Output stream health for the master device.
    struct OutputStats: Sendable {
        /// Periods in which the endpoint buffer had already run dry.
        public let underruns: UInt64
        public let periodFrames: Int
        public let bufferFrames: Int
        /// Frames delivered to the master render callback since the stream was last started (restarts at 0
        /// on every start; after a stop it keeps the last run's value).
        public let renderedFrames: UInt64
    }

    var outputStats: OutputStats {
        guard let host = windowsTaps?.masterOutput else {
            return OutputStats(underruns: 0, periodFrames: 0, bufferFrames: 0, renderedFrames: 0)
        }
        return OutputStats(underruns: host.underrunCount, periodFrames: host.periodFrames,
                           bufferFrames: host.bufferFrames, renderedFrames: host.renderedFrames)
    }

    // MARK: - Process taps

    /// The engine's capture; nil for an engine built without it (only `windows()` adds it).
    internal var windowsTaps: WindowsDeckTapSource? { tapSource as? WindowsDeckTapSource }

    /// Tells the capture the deck's playback rate, so the in-page latency it reports follows it (31 ms at 1x, 34 ms at 2x).
    func setCapturePlaybackRate(_ rate: Double, for deck: DeckID) {
        windowsTaps?.setPlaybackRate(rate, for: deck)
    }

    /// The deck's capture object (diagnostics: active source, stats).
    func processTap(for deck: DeckID) -> ProcessTapCapture? {
        windowsTaps?.capture(for: deck)
    }

    /// Resolves `rootPID`'s descendant tree to PIDs and starts/refreshes that deck's capture. No-op (returning `true`)
    /// when the exact PID set is already tapped; `false` when nothing could be tapped.
    @discardableResult
    func attachProcessTap(deck: DeckID, rootPID: Int32) -> Bool {
        let pids = ProcessTree.descendantPIDs(of: rootPID)
        guard !pids.isEmpty else { return false }
        let objectIDs = AudioDeviceManager.processObjectIDs(forPIDs: pids)
        return attachProcessTap(deck: deck, processObjectIDs: objectIDs, pids: pids)
    }

    /// Directly attaches a deck's capture to explicit process objects (PIDs on Windows).
    @discardableResult
    func attachProcessTap(deck: DeckID, processObjectIDs: [AudioObjectID], pids: [Int32]) -> Bool {
        windowsTaps?.attach(deck: deck, processObjectIDs: processObjectIDs, pids: pids) ?? false
    }

    func tappedObjectIDs(for deck: DeckID) -> [AudioObjectID] {
        windowsTaps?.tappedObjectIDs(for: deck) ?? []
    }

    func tappedPIDs(for deck: DeckID) -> [Int32] {
        windowsTaps?.capture(for: deck).tappedPIDs ?? []
    }

    func isTapActive(for deck: DeckID) -> Bool {
        windowsTaps?.capture(for: deck).isRunning ?? false
    }

    func detachProcessTap(deck: DeckID) {
        windowsTaps?.detach(deck: deck)
    }
}
#endif
