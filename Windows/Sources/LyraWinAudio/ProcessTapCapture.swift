#if os(Windows)
import Foundation
import WinSDK
import CLyraWinAudio
import LyraCore
import LyraDSPCore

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
/// Which decks' streaming players play outside Lyra's mixer, because the page reports protected media (DRM: Spotify,
/// Apple Music) that cannot be tapped in the page. For such a deck the capture does not start process loopback at
/// all: loopback would put a copy of the audio through the mixer while the player also plays directly, doubling it
/// (the earlier route that moved the player to a muted second endpoint cannot work in WebView2, which denies the
/// media permission). Faders, EQ and effects do not apply to that deck; the app says so.
public enum DirectAudioDecks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var direct: Set<DeckID> = []
    nonisolated(unsafe) private static var handler: (@Sendable (DeckID, Bool) -> Void)?

    public static func isDirect(_ deck: DeckID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return direct.contains(deck)
    }

    /// Called (on the capture supervisor's thread) when a deck starts or stops being direct-only.
    public static func setChangeHandler(_ newHandler: (@Sendable (DeckID, Bool) -> Void)?) {
        lock.lock(); handler = newHandler; lock.unlock()
    }

    static func set(_ deck: DeckID, _ isDirect: Bool) {
        lock.lock()
        let changed = isDirect ? direct.insert(deck).inserted : (direct.remove(deck) != nil)
        let callback = handler
        lock.unlock()
        if changed { callback?(deck, isDirect) }
    }
}

public final class ProcessTapCapture: @unchecked Sendable {

    public let deck: DeckID
    public let ringBuffer: SPSCRingBuffer

    /// Which source currently feeds the ring (diagnostics).
    public enum Source: String, Sendable {
        case none, inPage, loopback
    }

    /// How long a playing deck's in-page stream may be quiet before the capture falls back to loopback.
    public static let staleMilliseconds: UInt32 = 500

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
        /// Set (word store, no lock) once any non-zero sample has arrived: tells a silent root from a quiet one.
        let signal = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
        init(ring: SPSCRingBuffer) { self.ring = ring; signal.initialize(to: 0) }
        deinit { signal.deallocate() }
        var sawSignal: Bool { signal.pointee != 0 }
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

    // In-page source
    private var reader: OpaquePointer?
    private var readerRef: Unmanaged<Sink>?
    private var supervisor: Thread?
    private var supervisorStop: DispatchSemaphore?
    private var supervisorDone: DispatchSemaphore?
    private var source: Source = .none
    private var switchCount = 0
    private var lastSwitch = Date.distantPast
    private var lastLoopbackAttempt = Date.distantPast
    /// The root the running loopback is rooted at (rootPID is the root the caller's set reduces to).
    private var loopbackRoot: Int32 = 0
    private var loopbackStarted = Date.distantPast
    /// Set once a loopback at the set's own root delivered nothing but zeros while a descendant owned an audio
    /// session: from then on the capture is rooted at the descendant that owns the session.
    private var preferOwnerRoot = false
    private var lastOwnerCheck = Date.distantPast
    /// The page reports protected media: no loopback (see `DirectAudioDecks`).
    private var directOnly = false

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard running else { return false }
        if source == .inPage { return true }
        // Protected media plays outside the mixer: nothing is captured and nothing is wrong, so the tap counts as up
        // (and is not torn down and re-attached over and over).
        if directOnly { return true }
        guard let sink else { return false }
        return !sink.dead
    }

    /// Windows only (diagnostics): which source feeds the ring right now.
    public var activeSource: Source {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running ? source : .none
    }

    /// What feeds the ring, in the engine's terms (`DeckTapSource.captureStatus`).
    public var captureStatus: DeckCaptureStatus {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard running else { return .idle }
        if directOnly { return DeckCaptureStatus(source: .outsideMixer, mode: .active) }
        switch source {
        case .inPage: return DeckCaptureStatus(source: .inPage, mode: .active)
        case .loopback: return DeckCaptureStatus(source: .processTap, mode: (sink?.dead ?? true) ? .pending : .active)
        case .none: return DeckCaptureStatus(source: .processTap, mode: .pending)
        }
    }

    /// Test seam: reports as running on the in-page stream, so the latency model can be read without a helper.
    func simulateInPageForTesting() {
        stateLock.lock()
        running = true
        source = .inPage
        stateLock.unlock()
    }

    /// Windows only (diagnostics): how many times the source changed since `startTapping`.
    public var sourceSwitches: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return switchCount
    }

    /// Windows only (diagnostics): the in-page stream's health (nil while stopped).
    public var deckAudioStatus: DeckAudioStreamStatus? {
        stateLock.lock()
        let reader = self.reader
        stateLock.unlock()
        guard let reader else { return nil }
        return DeckAudioStreamStatus(reader: reader)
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
    /// The in-page stream is used when the helper already publishes a fresh one; otherwise process loopback
    /// starts, and the supervisor switches to the stream as soon as it is live.
    ///
    /// - Throws: an `NSError` (domain `LyraProcessTap`) when there is nothing to tap, no PID is alive, or the
    ///   loopback activation fails (code = the HRESULT) while no in-page stream is live either.
    public func startTapping(processObjectIDs: [AudioObjectID], pids newPIDs: [Int32]) throws {
        guard !processObjectIDs.isEmpty else {
            throw Self.error(code: Int(Int32(bitPattern: 0x7771_7273)), "ProcessTapCapture: no process objects to tap")
        }
        stop()

        let candidates = Self.roots(of: processObjectIDs.map { Int32(truncatingIfNeeded: $0) })
        guard let root = candidates.first else {
            throw Self.error(code: Int(Int32(bitPattern: 0x6F62_6A3F)), "ProcessTapCapture: none of the processes is running")
        }

        // The in-page source: a reader on the helper's named ring (it may not exist yet; the reader keeps looking).
        let readerSink = Sink(ring: ringBuffer)
        let readerRef = Unmanaged.passRetained(readerSink)
        var name = [CChar](repeating: 0, count: 128)
        lyra_deckaudio_mapping_name(deck == .b ? 66 : 65, UInt32(ProcessInfo.processInfo.processIdentifier), &name, Int32(name.count))
        let newReader = lyra_deckaudio_reader_start(name, { context, samples, frames in
            guard let context, let samples else { return }
            let sink = Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue()
            _ = sink.ring.writeInterleaved(samples, frameCount: Int(frames))
        }, readerRef.toOpaque())
        if newReader == nil { readerRef.release() }

        stateLock.lock()
        reader = newReader
        self.readerRef = newReader == nil ? nil : readerRef
        pids = newPIDs
        rootPID = root
        finalStats = CaptureStats()
        source = .none
        switchCount = 0
        lastSwitch = Date()
        running = true
        stateLock.unlock()

        // Give an existing stream a moment to be found (the reader attaches within a few milliseconds).
        if let newReader {
            let deadline = Date().addingTimeInterval(0.15)
            while Date() < deadline {
                var status = lyra_deckaudio_status()
                lyra_deckaudio_reader_status(newReader, &status)
                if status.attached != 0 { break }
                Thread.sleep(forTimeInterval: 0.005)
            }
            Thread.sleep(forTimeInterval: 0.01)
            var status = lyra_deckaudio_status()
            lyra_deckaudio_reader_status(newReader, &status)
            if Self.shouldAdopt(status) {
                useInPage()
            } else if Self.isProtectedMedia(status) {
                setDirectOnly(true)
            }
        }

        if activeSource != .inPage && !isDirectOnly {
            do {
                try startLoopback(root: root)
            } catch {
                if newReader == nil { stop(); throw error }
                // No loopback (older Windows, activation failure): the in-page source may still come up.
                if activeSource != .inPage {
                    stop()
                    throw error
                }
            }
        }
        if newReader != nil { startSupervisor() }
    }

    /// The deck's protected-media player plays outside the mixer (see `DirectAudioDecks`); nothing is captured.
    var isDirectOnly: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return directOnly
    }

    private func setDirectOnly(_ value: Bool) {
        stateLock.lock()
        let changed = directOnly != value
        directOnly = value
        stateLock.unlock()
        if changed { DirectAudioDecks.set(deck, value) }
    }

    /// The page says the media is protected (EME): it can only play directly.
    static func isProtectedMedia(_ status: lyra_deckaudio_status) -> Bool {
        status.attached != 0 && status.mode == 2   // LYRA_DECKAUDIO_MODE_DRM
    }

    /// Stops the capture (joins the capture, reader and supervisor threads) and clears the ring buffer. Safe to
    /// call when stopped.
    public func stop() {
        stateLock.lock()
        let stopSignal = supervisorStop
        let doneSignal = supervisorDone
        let oldSupervisor = supervisor
        supervisorStop = nil
        supervisorDone = nil
        supervisor = nil
        stateLock.unlock()
        stopSignal?.signal()
        // The supervisor no longer touches the sources once it has signalled. When the last reference to the tap
        // is dropped on the supervisor thread itself (its loop holds `self` while it supervises), `deinit` runs
        // there and must not wait for itself.
        if oldSupervisor !== Thread.current { doneSignal?.wait() }

        stateLock.lock()
        let oldLoopback = loopback
        let oldRef = sinkRef
        let oldReader = reader
        let oldReaderRef = readerRef
        if let oldLoopback { finalStats = Self.readStats(oldLoopback) }
        loopback = nil
        sink = nil
        sinkRef = nil
        reader = nil
        readerRef = nil
        pids = []
        rootPID = 0
        running = false
        source = .none
        let wasDirect = directOnly
        directOnly = false
        stateLock.unlock()
        if wasDirect { DirectAudioDecks.set(deck, false) }

        if let oldReader { lyra_deckaudio_reader_stop(oldReader) } // joins: no callback runs after this
        oldReaderRef?.release()
        if let oldLoopback { lyra_loopback_stop(oldLoopback) } // joins: no callback runs after this
        oldRef?.release()
        ringBuffer.clear()
    }

    // MARK: - Source switching

    /// Adopt the in-page stream: attached, in-page mode, and advancing steadily.
    static func shouldAdopt(_ status: lyra_deckaudio_status) -> Bool {
        status.attached != 0 && status.mode == 1 && status.ms_since_advance < 250 && status.advance_streak_ms >= 100
    }

    /// Drop the in-page stream: it went away, the page says it is not tapping any more, or it has been quiet
    /// for `staleMilliseconds` while the helper reports playing.
    static func isStale(_ status: lyra_deckaudio_status) -> Bool {
        if status.attached == 0 || status.mode != 1 { return true }
        let playing = status.flags & 1 != 0
        return playing && status.ms_since_advance > staleMilliseconds
    }

    private func startLoopback(root: Int32) throws {
        let sink = Sink(ring: ringBuffer)
        let ref = Unmanaged.passRetained(sink)
        var hr: Int32 = 0
        let created = lyra_loopback_start(UInt32(root), 1, { context, samples, frames in
            guard let context, let samples else { return }
            let sink = Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue()
            if sink.signal.pointee == 0 {
                for i in 0..<Int(frames) * 2 where samples[i] != 0 { sink.signal.pointee = 1; break }
            }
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
        loopbackRoot = root
        loopbackStarted = Date()
        if source != .loopback { switchCount += (source == .none ? 0 : 1) }
        source = .loopback
        lastSwitch = Date()
        stateLock.unlock()
    }

    /// Stops the loopback (joins its thread) and keeps its counters.
    private func stopLoopback() {
        stateLock.lock()
        let old = loopback
        let oldRef = sinkRef
        if let old { finalStats = Self.readStats(old) }
        loopback = nil
        sink = nil
        sinkRef = nil
        stateLock.unlock()
        if let old { lyra_loopback_stop(old) }
        oldRef?.release()
    }

    private func useInPage() {
        stateLock.lock()
        guard let reader else { stateLock.unlock(); return }
        if source != .inPage { switchCount += 1 }
        source = .inPage
        lastSwitch = Date()
        stateLock.unlock()
        // Loopback first (its thread is joined), then the reader: the two never write the ring together.
        stopLoopback()
        lyra_deckaudio_reader_set_enabled(reader, 1)
    }

    private func useLoopback(root: Int32) {
        stateLock.lock()
        let reader = self.reader
        stateLock.unlock()
        if let reader {
            lyra_deckaudio_reader_set_enabled(reader, 0)
            lyra_deckaudio_reader_quiesce(reader)   // the reader's last delivery is done before loopback starts writing
        }
        do { try startLoopback(root: root) } catch {
            stateLock.lock()
            if source == .inPage { switchCount += 1 }
            source = .none
            stateLock.unlock()
        }
    }

    /// Where the helper's audio really renders: the descendant that owns an audio session. A loopback rooted at a
    /// WebView2 helper itself captured silence (measured) while one rooted at the browser / audio descendant
    /// works, so when the capture at the set's own root stays all-zero although a descendant has a session, the
    /// capture moves to that descendant (and stays on session owners from then on). Returns true when it moved.
    private func retargetLoopbackIfNeeded() -> Bool {
        stateLock.lock()
        let tapped = pids
        let currentRoot = loopbackRoot
        let defaultRoot = rootPID
        let silent = !(sink?.sawSignal ?? true)
        let age = Date().timeIntervalSince(loopbackStarted)
        let prefer = preferOwnerRoot
        let lastCheck = lastOwnerCheck
        stateLock.unlock()
        guard prefer || (silent && age > 1.5) else { return false }
        guard Date().timeIntervalSince(lastCheck) > 0.5 else { return false }
        stateLock.lock()
        lastOwnerCheck = Date()
        stateLock.unlock()

        var owners = [UInt32](repeating: 0, count: 64)
        let count = Int(lyra_audio_session_pids(&owners, Int32(owners.count)))
        let ownerSet = Set(owners.prefix(count).map { Int32(bitPattern: $0) })
        let candidates = Self.roots(of: tapped.filter { ownerSet.contains($0) })
        guard let owner = candidates.first else {
            // No session owner in the set (yet): back on the set's own root once the preference has lapsed.
            return false
        }
        if !prefer {
            // Only a descendant counts: owner == the root means the root's own capture is simply quiet.
            guard owner != defaultRoot else { return false }
            stateLock.lock()
            preferOwnerRoot = true
            stateLock.unlock()
        }
        guard owner != currentRoot else { return false }
        stopLoopback()
        do { try startLoopback(root: owner) } catch { return false }
        stateLock.lock()
        rootPID = defaultRoot
        stateLock.unlock()
        return true
    }

    private func startSupervisor() {
        let stop = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            while stop.wait(timeout: .now() + .milliseconds(40)) == .timedOut {
                guard let self else { break }
                self.supervise()
            }
            done.signal()
        }
        thread.name = "LyraDeckTapSupervisor"
        stateLock.lock()
        supervisorStop = stop
        supervisorDone = done
        supervisor = thread
        stateLock.unlock()
        thread.start()
    }

    private func supervise() {
        stateLock.lock()
        let reader = self.reader
        let current = source
        let root = rootPID
        let loopbackDead = sink?.dead ?? (current == .loopback)
        let lastTry = lastLoopbackAttempt
        stateLock.unlock()
        guard let reader, root != 0 else { return }
        var status = lyra_deckaudio_status()
        lyra_deckaudio_reader_status(reader, &status)

        // Protected media: no capture at all (a loopback copy would double the player's own output).
        if Self.isProtectedMedia(status) {
            setDirectOnly(true)
            if current == .loopback {
                stopLoopback()
                stateLock.lock()
                source = .none
                switchCount += 1
                stateLock.unlock()
                ringBuffer.clear()
            } else if current == .inPage {
                lyra_deckaudio_reader_set_enabled(reader, 0)
                lyra_deckaudio_reader_quiesce(reader)
                stateLock.lock(); source = .none; switchCount += 1; stateLock.unlock()
            }
            return
        } else if isDirectOnly {
            setDirectOnly(false)
        }

        switch current {
        case .inPage:
            if Self.isStale(status) { useLoopback(root: root) }
        case .loopback, .none:
            if Self.shouldAdopt(status) {
                useInPage()
            } else if current == .loopback, !loopbackDead, retargetLoopbackIfNeeded() {
                return
            } else if current == .none || loopbackDead {
                // The loopback failed or died: try again (about once a second) while the tree lives.
                guard Date().timeIntervalSince(lastTry) > 1 else { return }
                stateLock.lock()
                lastLoopbackAttempt = Date()
                stateLock.unlock()
                if loopbackDead { stopLoopback() }
                if ProcessTree.isProcessAlive(root) { useLoopback(root: root) }
            }
        }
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
