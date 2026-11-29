#if os(Windows)
import Foundation
import WinSDK
import CLyraWinAudio
import LyraCore

// Windows version of ProcessTapCapture.swift (excluded from the Windows build) with the same public API.
//
// Instead of a CoreAudio process tap + private aggregate device, this uses WASAPI per-process loopback
// (ActivateAudioInterfaceAsync on VAD\Process_Loopback, Windows 10 2004+; see lyra_loopback.c). The target
// process tree's rendered audio arrives on a capture thread as interleaved stereo Float32 at 48 kHz and is
// written straight into `ringBuffer` (no allocation, no locks on that thread), exactly what the Mac IOProc
// writes. One difference from the Mac: process loopback copies the audio, it does not mute the target's
// own output (the Mac tap uses `.mutedWhenTapped`), so a tapped helper stays audible on the default
// endpoint unless the app silences the helper another way.
//
// "Process object IDs" are PIDs on Windows (AudioDeviceManager.processObjectIDs(forPIDs:)).
//
// Root rule: a loopback capture of a PID with INCLUDE_TARGET_PROCESS_TREE already covers all of that
// process's descendants, so capturing every PID would record descendants twice. The distinct, live PIDs are
// reduced to the ones that have no ancestor among the others (the roots), and each root is captured as a
// tree. A WebView2 helper tree has a single root (the deck's helper). The ring is single-producer, so if the
// set holds several unrelated roots only the first root, in the order the caller gave them (the order
// ProcessTree.descendantPIDs produces: the root first), is captured, and the rest are ignored rather than
// being interleaved into the same ring.
public final class ProcessTapCapture: @unchecked Sendable {

    public let deck: DeckID
    public let ringBuffer: SPSCRingBuffer

    /// Capture health of the running (or most recently stopped) tap.
    public struct CaptureStats: Sendable, Equatable {
        public var frames: UInt64 = 0
        public var discontinuities: UInt64 = 0
        public var packets: UInt64 = 0
        public var maxPacketFrames: UInt32 = 0
        public var silentPackets: UInt64 = 0
    }

    /// What the capture callback needs: the ring, and a flag set when the stream died on its own.
    private final class Sink: @unchecked Sendable {
        let ring: SPSCRingBuffer
        private let lock = NSLock()
        private var deadFlag = false
        init(ring: SPSCRingBuffer) { self.ring = ring }
        var dead: Bool {
            get { lock.lock(); defer { lock.unlock() }; return deadFlag }
            set { lock.lock(); deadFlag = newValue; lock.unlock() }
        }
    }

    private let stateLock = NSLock()
    private var loopback: OpaquePointer?
    private var sink: Sink?
    private var sinkRef: Unmanaged<Sink>?
    private var running = false
    private var pids: [Int32] = []
    private var rootPID: Int32 = 0
    private var finalStats = CaptureStats()

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard running, let sink else { return false }
        return !sink.dead
    }

    public var tappedPIDs: [Int32] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pids
    }

    /// The root PID whose tree is being captured (0 when stopped).
    public var capturedRootPID: Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return rootPID
    }

    public var stats: CaptureStats {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let loopback else { return finalStats }
        return Self.readStats(loopback)
    }

    public init(deck: DeckID, ringBuffer: SPSCRingBuffer) {
        self.deck = deck
        self.ringBuffer = ringBuffer
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    /// Starts (or restarts) capturing the audio of the given processes (PIDs on Windows).
    ///
    /// - Throws: an `NSError` (domain `LyraProcessTap`) when there is nothing to tap, no PID is alive, or the
    ///   loopback activation fails (code = the HRESULT).
    public func startTapping(processObjectIDs: [AudioObjectID], pids newPIDs: [Int32]) throws {
        guard !processObjectIDs.isEmpty else {
            throw Self.error(code: Int(Int32(bitPattern: 0x7771_7273)), "ProcessTapCapture: no process objects to tap")
        }
        stop()

        let candidates = Self.roots(of: processObjectIDs.map { Int32(truncatingIfNeeded: $0) })
        guard let root = candidates.first else {
            throw Self.error(code: Int(Int32(bitPattern: 0x6F62_6A3F)), "ProcessTapCapture: none of the processes is running")
        }

        let sink = Sink(ring: ringBuffer)
        let ref = Unmanaged.passRetained(sink)
        var hr: Int32 = 0
        let created = lyra_loopback_start(UInt32(root), 1, { context, samples, frames in
            guard let context, let samples else { return }
            let sink = Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue()
            _ = sink.ring.writeInterleaved(samples, frameCount: Int(frames))
        }, { context, _ in
            guard let context else { return }
            let sink = Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue()
            sink.dead = true
        }, ref.toOpaque(), &hr)
        guard let created else {
            ref.release()
            throw Self.error(code: Int(hr), String(format: "ProcessTapCapture: process loopback for PID %d failed (HRESULT 0x%08X)", root, UInt32(bitPattern: hr)))
        }

        stateLock.lock()
        loopback = created
        self.sink = sink
        sinkRef = ref
        pids = newPIDs
        rootPID = root
        finalStats = CaptureStats()
        running = true
        stateLock.unlock()
    }

    /// Stops the capture (joins the capture thread) and clears the ring buffer. Safe to call when stopped.
    public func stop() {
        stateLock.lock()
        let oldLoopback = loopback
        let oldRef = sinkRef
        if let oldLoopback { finalStats = Self.readStats(oldLoopback) }
        loopback = nil
        sink = nil
        sinkRef = nil
        pids = []
        rootPID = 0
        running = false
        stateLock.unlock()

        if let oldLoopback { lyra_loopback_stop(oldLoopback) } // joins: no callback runs after this
        oldRef?.release()
        ringBuffer.clear()
    }

    // MARK: - Root selection

    /// The live PIDs among `pids` that have no live ancestor among them, in the caller's order. A PID is an
    /// ancestor of another when it appears in `ProcessTree.descendantPIDs(of:)` of that ancestor.
    static func roots(of pids: [Int32]) -> [Int32] {
        var seen = Set<Int32>()
        let live = pids.filter { $0 > 0 && ProcessTree.isProcessAlive($0) && seen.insert($0).inserted }
        guard live.count > 1 else { return live }
        // Fast path: the first PID's tree covers everything (the usual case: root first).
        let firstTree = Set(ProcessTree.descendantPIDs(of: live[0]))
        if live.allSatisfy({ firstTree.contains($0) }) { return [live[0]] }
        var dominated = Set<Int32>()
        for candidate in live {
            for descendant in ProcessTree.descendantPIDs(of: candidate) where descendant != candidate {
                dominated.insert(descendant)
            }
        }
        return live.filter { !dominated.contains($0) }
    }

    private static func readStats(_ loopback: OpaquePointer) -> CaptureStats {
        CaptureStats(
            frames: lyra_loopback_frames(loopback),
            discontinuities: lyra_loopback_discontinuities(loopback),
            packets: lyra_loopback_packets(loopback),
            maxPacketFrames: lyra_loopback_max_packet_frames(loopback),
            silentPackets: lyra_loopback_silent_packets(loopback)
        )
    }

    private static func error(code: Int, _ message: String) -> NSError {
        NSError(domain: "LyraProcessTap", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
#endif
