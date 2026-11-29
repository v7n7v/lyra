import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Synchronization
import LyraCore

/// The master real-time DJ audio engine.
///
/// Two `AVAudioEngine`s:
/// - `masterEngine` renders the 48 kHz stereo Master Bus from an
///   `AVAudioSourceNode` (both decks: local player or process-tap ring,
///   trim, isolator EQ, DJ filter, FX, analyzer, channel/cross faders,
///   soft-clipper limiter, recorder feed, cue feed) to the selected Master
///   device.
/// - `cueEngine` (only when a distinct Cue device is selected) plays a Cue
///   `SPSCRingBuffer` — written by the master callback, read by the cue
///   callback; a true single-producer/single-consumer hand-off — to the
///   selected headphone device.
///
/// All render-callback work uses pre-allocated scratch buffers and performs
/// no heap allocation, disk I/O, or blocking. Control-thread calls snapshot
/// parameters under a lock that the render callback only holds long enough
/// to copy value-type parameters out.
public final class DualDeckAudioEngine: @unchecked Sendable {

    private static let sampleRate: Double = 48000
    private static let scratchFrameCapacity = 4096

    // MARK: Per-deck chain

    private final class DeckChain: @unchecked Sendable {
        let eq: IsolatorEQ
        let filter: DJFilter
        let fx: DeckFXUnit
        let analyzer: LiveAnalyzer
        let localPlayer: LocalDeckPlayer
        let tapRing: SPSCRingBuffer
        let tapCapture: ProcessTapCapture

        init(deck: DeckID, sampleRate: Double) {
            eq = IsolatorEQ(sampleRate: sampleRate)
            filter = DJFilter(sampleRate: sampleRate)
            fx = DeckFXUnit(sampleRate: sampleRate)
            analyzer = LiveAnalyzer(sampleRate: sampleRate, fftSize: 2048)
            localPlayer = LocalDeckPlayer(targetSampleRate: sampleRate)
            tapRing = SPSCRingBuffer(capacityFrames: Int(sampleRate * 2))
            tapCapture = ProcessTapCapture(deck: deck, ringBuffer: tapRing)
        }
    }

    private let chainA: DeckChain
    private let chainB: DeckChain
    private let recorder = MixRecorder(sampleRate: sampleRate)
    private let cueRing = SPSCRingBuffer(capacityFrames: Int(sampleRate * 2))
    private let castRing = SPSCRingBuffer(capacityFrames: 48000 * 2)

    private let masterEngine = AVAudioEngine()
    private let cueEngine = AVAudioEngine()
    private var masterSourceNode: AVAudioSourceNode?
    private var cueSourceNode: AVAudioSourceNode?

    // Control state (guarded by stateLock; render copies it out briefly).
    private let stateLock = NSLock()
    private var paramsA = DeckChannelParams()
    private var paramsB = DeckChannelParams()
    private var masterParams = MasterMixerParams()
    private var deckAIsLocal = false
    private var deckBIsLocal = false
    private var bpmA: Double = 120
    private var bpmB: Double = 120
    private var tappedObjectsA: [AudioObjectID] = []
    private var tappedObjectsB: [AudioObjectID] = []
    private var masterDeviceID: AudioDeviceID?
    private var cueDeviceID: AudioDeviceID?
    private var engineRunning = false

    // Render-thread local snapshot cache so renderMaster never blocks on stateLock.
    private var rtParamsA = DeckChannelParams()
    private var rtParamsB = DeckChannelParams()
    private var rtMasterParams = MasterMixerParams()
    private var rtDeckAIsLocal = false
    private var rtDeckBIsLocal = false
    private var rtBPMA: Double = 120
    private var rtBPMB: Double = 120

    private let cueActive = Atomic<Bool>(false)
    /// Pre-scan gates (feature/prescan): while set, the deck's audio still feeds its live learners but its
    /// contribution to master, cue, recording and cast is forced to zero, whatever the faders, crossfader, cue
    /// buttons, effects or a running transition say. Lock-free; read once per render callback.
    private let preScanGateA = Atomic<Bool>(false)
    private let preScanGateB = Atomic<Bool>(false)
    /// Set by `discardTapBacklog`; the render thread (the tap ring's only reader) drops the queued tap audio.
    private let preScanDiscardA = Atomic<Bool>(false)
    private let preScanDiscardB = Atomic<Bool>(false)
    /// Render thread only: the gate's current gain. It drops to 0 at once when the gate goes on and rises back to 1
    /// over `gateReleaseSeconds` when it lifts, so the release never clicks.
    private var rtGateGainA: Float = 1
    private var rtGateGainB: Float = 1
    private static let gateReleaseSeconds: Double = 0.005
    private static let gateReleaseStep = Float(1 / (gateReleaseSeconds * sampleRate))
    private let masterPeakLeft = Atomic<Float>(0)
    private let masterPeakRight = Atomic<Float>(0)
    private let castStreamingActive = Atomic<Bool>(false)
    private let castMuteLocalSpeakers = Atomic<Bool>(false)

    // Transition scheduler state (WP3). `engineFrameCounter` is written only by the master
    // render callback; `transitions` is explained in TransitionScheduler.swift.
    private let engineFrameCounter = Atomic<UInt64>(0)
    let transitions = TransitionRuntime()

    // Pre-allocated render scratch (master render thread only, except
    // cueReadScratch which belongs to the cue render thread).
    private let deckALeft: UnsafeMutableBufferPointer<Float>
    private let deckARight: UnsafeMutableBufferPointer<Float>
    private let deckBLeft: UnsafeMutableBufferPointer<Float>
    private let deckBRight: UnsafeMutableBufferPointer<Float>
    private let masterLeft: UnsafeMutableBufferPointer<Float>
    private let masterRight: UnsafeMutableBufferPointer<Float>
    private let cueLeft: UnsafeMutableBufferPointer<Float>
    private let cueRight: UnsafeMutableBufferPointer<Float>
    private let tapInterleaved: UnsafeMutableBufferPointer<Float>
    private let cueInterleaved: UnsafeMutableBufferPointer<Float>
    private let cueReadScratch: UnsafeMutableBufferPointer<Float>
    private let castInterleaved: UnsafeMutableBufferPointer<Float>
    // Sound pads: the sampler and its render scratch (master part and cue-only part).
    let soundPlayer = SoundPadPlayer(sampleRate: DualDeckAudioEngine.sampleRate)
    private let soundLeft: UnsafeMutableBufferPointer<Float>
    private let soundRight: UnsafeMutableBufferPointer<Float>
    private let soundCueLeft: UnsafeMutableBufferPointer<Float>
    private let soundCueRight: UnsafeMutableBufferPointer<Float>

    public init() {
        chainA = DeckChain(deck: .a, sampleRate: Self.sampleRate)
        chainB = DeckChain(deck: .b, sampleRate: Self.sampleRate)
        let frames = Self.scratchFrameCapacity
        deckALeft = Self.makeBuffer(frames: frames)
        deckARight = Self.makeBuffer(frames: frames)
        deckBLeft = Self.makeBuffer(frames: frames)
        deckBRight = Self.makeBuffer(frames: frames)
        masterLeft = Self.makeBuffer(frames: frames)
        masterRight = Self.makeBuffer(frames: frames)
        cueLeft = Self.makeBuffer(frames: frames)
        cueRight = Self.makeBuffer(frames: frames)
        tapInterleaved = Self.makeBuffer(frames: frames * 2)
        cueInterleaved = Self.makeBuffer(frames: frames * 2)
        cueReadScratch = Self.makeBuffer(frames: frames * 2)
        castInterleaved = Self.makeBuffer(frames: frames * 2)
        soundLeft = Self.makeBuffer(frames: frames)
        soundRight = Self.makeBuffer(frames: frames)
        soundCueLeft = Self.makeBuffer(frames: frames)
        soundCueRight = Self.makeBuffer(frames: frames)
        liveKeyEnergyA.startPolling()
        liveKeyEnergyB.startPolling()
    }

    deinit {
        liveKeyEnergyA.stopPolling()
        liveKeyEnergyB.stopPolling()
        stop()
        chainA.tapCapture.stop()
        chainB.tapCapture.stop()
        for buffer in [deckALeft, deckARight, deckBLeft, deckBRight, masterLeft,
                       masterRight, cueLeft, cueRight, tapInterleaved,
                       cueInterleaved, cueReadScratch, castInterleaved,
                       soundLeft, soundRight, soundCueLeft, soundCueRight] {
            buffer.deallocate()
        }
    }

    private static func makeBuffer(frames: Int) -> UnsafeMutableBufferPointer<Float> {
        let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames)
        buffer.initialize(repeating: 0)
        return buffer
    }

    private func chain(for deck: DeckID) -> DeckChain {
        deck == .a ? chainA : chainB
    }

    // MARK: - Lifecycle

    public func start() throws {
        stateLock.lock()
        let alreadyRunning = engineRunning
        stateLock.unlock()
        guard !alreadyRunning else { return }

        installMasterSourceIfNeeded()
        installCueSourceIfNeeded()

        stateLock.lock()
        let masterDevice = masterDeviceID
        stateLock.unlock()
        if let masterDevice {
            try applyOutputDevice(masterDevice, to: masterEngine)
        }
        masterEngine.prepare()
        try masterEngine.start()

        stateLock.lock()
        engineRunning = true
        stateLock.unlock()

        startCueEngineIfNeeded()
        installInterruptionRecovery()
    }

    public func stop() {
        cueActive.store(false, ordering: .relaxed)
        if cueEngine.isRunning { cueEngine.stop() }
        if masterEngine.isRunning { masterEngine.stop() }
        stateLock.lock()
        engineRunning = false
        stateLock.unlock()
    }

    // MARK: - Output interruption recovery

    /// Called on the main queue after the engine restarted its output because the device was reset or
    /// the render clock stopped (a monitor or TV waking, a device re-plugged, a sample-rate change).
    /// The engine-frame clock paused during the gap: anything scheduled on it must be re-planned.
    public var onAudioClockInterrupted: (@Sendable () -> Void)?
    private var configurationObservers: [NSObjectProtocol] = []
    private var watchdog: DispatchSourceTimer?
    private var watchdogLastFrame: UInt64 = 0
    private var watchdogStalledTicks = 0
    private var lastRecoveryUptime: TimeInterval = 0

    /// AVAudioEngine stops itself on a device configuration change and expects the client to restart it;
    /// some resets (a DisplayPort/HDMI sink re-initialising) stop the render callback without a
    /// notification, so a once-a-second watchdog also restarts the output if the clock stops advancing.
    private func installInterruptionRecovery() {
        guard configurationObservers.isEmpty else { return }
        for engine in [masterEngine, cueEngine] {
            let token = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.recoverOutput() }
            }
            configurationObservers.append(token)
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
        timer.resume()
        watchdog = timer
    }

    #if DEBUG || LYRA_DEV_HOOKS
    /// Test hook: stops the master output without a configuration notification, the way a DisplayPort
    /// sink waking from sleep does, so the watchdog path can be exercised in the live app.
    public func simulateSilentOutputStallForTesting() {
        if masterEngine.isRunning { masterEngine.stop() }
    }
    #endif

    @MainActor
    private func watchdogTick() {
        stateLock.lock()
        let running = engineRunning
        stateLock.unlock()
        let frame = engineFrame
        defer { watchdogLastFrame = frame }
        guard running, frame == watchdogLastFrame else {
            watchdogStalledTicks = 0
            return
        }
        watchdogStalledTicks += 1
        // Two silent seconds, and at most one attempt every 5 s while the device stays away.
        if watchdogStalledTicks >= 2, ProcessInfo.processInfo.systemUptime - lastRecoveryUptime >= 5 {
            watchdogStalledTicks = 0
            recoverOutput()
        }
    }

    @MainActor
    private func recoverOutput() {
        stateLock.lock()
        let running = engineRunning
        let masterDevice = masterDeviceID
        stateLock.unlock()
        guard running else { return }
        lastRecoveryUptime = ProcessInfo.processInfo.systemUptime
        if masterEngine.isRunning { masterEngine.stop() }
        if let masterDevice {
            // The chosen device may have vanished; then the engine follows the system default.
            try? applyOutputDevice(masterDevice, to: masterEngine)
        }
        masterEngine.prepare()
        try? masterEngine.start()
        if cueEngine.isRunning { cueEngine.stop() }
        startCueEngineIfNeeded()
        onAudioClockInterrupted?()
    }

    // MARK: - Deck control

    /// Selects local-file (`true`) or process-tap stream (`false`) input.
    public func setDeckMode(_ deck: DeckID, isLocal: Bool) {
        stateLock.lock()
        if deck == .a { deckAIsLocal = isLocal } else { deckBIsLocal = isLocal }
        stateLock.unlock()
    }

    public func updateDeckParams(_ deck: DeckID, _ params: DeckChannelParams) {
        stateLock.lock()
        if deck == .a { paramsA = params } else { paramsB = params }
        stateLock.unlock()
    }

    public func updateMasterParams(_ params: MasterMixerParams) {
        stateLock.lock()
        masterParams = params
        stateLock.unlock()
    }

    // MARK: - Sound pads

    /// Decodes a sound file (any `AVAudioFile` format, resampled to the engine rate, stereo) off the calling thread
    /// and caches it under `id`. A sound already cached returns at once. Files longer than 35 s are refused.
    public func loadSound(id: String, url: URL) async throws {
        if soundPlayer.isLoaded(id: id) { return }
        let rate = Self.sampleRate
        let decoded = try await Task.detached(priority: .userInitiated) { () -> (left: [Float], right: [Float]) in
            let buffer = try LocalDeckPlayer.decodePCM(url: url, targetSampleRate: rate, maxDuration: 35)
            let frames = buffer.frameCount
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                left[i] = buffer.samples[2 * i]
                right[i] = buffer.samples[2 * i + 1]
            }
            return (left, right)
        }.value
        soundPlayer.install(id: id, left: decoded.left, right: decoded.right)
    }

    public func isSoundLoaded(id: String) -> Bool { soundPlayer.isLoaded(id: id) }

    /// Fires a loaded sound on `slot` (0-7). `loopWhileHeld`: loop until `releaseSound`; `loopStart`/`loopEnd` are
    /// the loop points in seconds (nil = the whole file). `startDelayFrames` > 0 delays the start (quantize).
    /// Returns false when the sound isn't loaded yet.
    @discardableResult
    public func triggerSound(id: String, slot: Int, loopWhileHeld: Bool, startDelayFrames: Int = 0,
                             loopStart: Double? = nil, loopEnd: Double? = nil) -> Bool {
        guard (0..<SoundPadPlayer.slotCount).contains(slot) else { return false }
        return soundPlayer.trigger(id: id, slot: slot, loopWhileHeld: loopWhileHeld, startDelayFrames: startDelayFrames,
                                   loopStart: loopStart, loopEnd: loopEnd)
    }

    /// The pad was let go (see `SoundPadPlayer`: the sound plays on to its natural end).
    public func releaseSound(slot: Int) {
        guard (0..<SoundPadPlayer.slotCount).contains(slot) else { return }
        soundPlayer.release(slot: slot)
    }

    public func stopAllSounds() { soundPlayer.stopAll() }

    public func setSoundsVolume(_ volume: Float) { soundPlayer.setVolume(volume) }

    /// Cheap and lock-free: the pad LEDs poll this.
    public func isSoundSlotPlaying(_ slot: Int) -> Bool { soundPlayer.isSlotPlaying(slot) }

    /// Level of a preview played on the master bus because no separate headphone output is active.
    static let previewMasterLevel: Float = 0.5

    /// Auditions a loaded sound: on the headphone (cue) bus when a cue output is active, otherwise on the master at
    /// half level. Starting another preview replaces it. Returns false when the sound isn't loaded.
    @discardableResult
    public func previewSound(id: String) -> Bool {
        let onCue = cueActive.load(ordering: .relaxed)
        return soundPlayer.trigger(id: id, slot: SoundPadPlayer.previewSlot, loopWhileHeld: false,
                                   gain: onCue ? 1 : Self.previewMasterLevel, cueOnly: onCue)
    }

    func installSoundForTesting(id: String, left: [Float], right: [Float]) {
        soundPlayer.install(id: id, left: left, right: right)
    }

    func setCueOutputActiveForTesting(_ active: Bool) { cueActive.store(active, ordering: .relaxed) }

    // MARK: - Process taps

    /// Resolves `rootPID`'s descendant tree to CoreAudio process objects and
    /// starts/refreshes that deck's tap. No-op (returning `true`) when the
    /// exact PID set is already tapped; `false` when nothing could be tapped.
    @discardableResult
    public func attachProcessTap(deck: DeckID, rootPID: Int32) -> Bool {
        let pids = ProcessTree.descendantPIDs(of: rootPID)
        guard !pids.isEmpty else { return false }
        let objectIDs = AudioDeviceManager.processObjectIDs(forPIDs: pids)
        return attachProcessTap(deck: deck, processObjectIDs: objectIDs, pids: pids)
    }

    /// Directly attaches a deck's CoreAudio Process Tap to explicit process
    /// object IDs (for example `com.apple.WebKit.GPU` XPC objects discovered via
    /// the deterministic audio handshake).
    @discardableResult
    public func attachProcessTap(deck: DeckID, processObjectIDs: [AudioObjectID], pids: [Int32]) -> Bool {
        let normalizedIDs = processObjectIDs.filter { $0 != AudioObjectID(kAudioObjectUnknown) }.sorted()
        guard !normalizedIDs.isEmpty else { return false }

        let chain = chain(for: deck)
        stateLock.lock()
        let currentObjects = deck == .a ? tappedObjectsA : tappedObjectsB
        stateLock.unlock()
        if currentObjects == normalizedIDs, chain.tapCapture.isRunning { return true }

        do {
            try chain.tapCapture.startTapping(processObjectIDs: normalizedIDs, pids: pids)
        } catch {
            return false
        }
        stateLock.lock()
        if deck == .a { tappedObjectsA = normalizedIDs } else { tappedObjectsB = normalizedIDs }
        stateLock.unlock()
        return true
    }

    public func tappedObjectIDs(for deck: DeckID) -> [AudioObjectID] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return deck == .a ? tappedObjectsA : tappedObjectsB
    }

    public func tappedPIDs(for deck: DeckID) -> [Int32] {
        chain(for: deck).tapCapture.tappedPIDs
    }

    public func isTapActive(for deck: DeckID) -> Bool {
        chain(for: deck).tapCapture.isRunning
    }

    public func detachProcessTap(deck: DeckID) {
        chain(for: deck).tapCapture.stop()
        stateLock.lock()
        if deck == .a { tappedObjectsA = [] } else { tappedObjectsB = [] }
        stateLock.unlock()
    }

    // MARK: - Local files

    /// Loads a local track into a deck and switches that deck to local mode. Synchronous: blocks for the whole
    /// decode. The app uses `decodeLocalTrack(url:)` off the main actor + `installLocalTrack(_:deck:)`.
    public func loadLocalTrack(deck: DeckID, url: URL) throws -> LocalTrackOverview {
        let overview = try chain(for: deck).localPlayer.load(url: url)
        markDeckLocal(deck, overview: overview)
        return overview
    }

    /// Decodes a local file for this engine's decks without touching any deck. Slow (full decode, resample
    /// and overview scan): call it from a detached task. Throws `LocalDeckPlayer.LoadError.tooLong` for a file
    /// over `LocalDeckPlayer.maximumTrackDuration`.
    public func decodeLocalTrack(url: URL) async throws -> PreparedLocalTrack {
        try await LocalDeckPlayer.decode(url: url, targetSampleRate: Self.sampleRate)
    }

    /// Installs a track decoded by `decodeLocalTrack(url:)` on a deck (stopped, at 0) and switches that deck to
    /// local mode. Cheap: a pointer swap; the previous track's memory is released in the background.
    @discardableResult
    public func installLocalTrack(_ prepared: PreparedLocalTrack, deck: DeckID) -> LocalTrackOverview {
        chain(for: deck).localPlayer.install(prepared)
        markDeckLocal(deck, overview: prepared.overview)
        return prepared.overview
    }

    private func markDeckLocal(_ deck: DeckID, overview: LocalTrackOverview) {
        stateLock.lock()
        if deck == .a {
            deckAIsLocal = true
            if overview.estimatedBPM > 0 { bpmA = overview.estimatedBPM }
        } else {
            deckBIsLocal = true
            if overview.estimatedBPM > 0 { bpmB = overview.estimatedBPM }
        }
        stateLock.unlock()
    }

    public func localPlayer(for deck: DeckID) -> LocalDeckPlayer {
        chain(for: deck).localPlayer
    }

    // MARK: - Output devices

    /// Routes the Master Bus to `deviceID`, restarting the master engine if
    /// it is currently running.
    public func setMasterOutputDevice(_ deviceID: AudioDeviceID) throws {
        stateLock.lock()
        masterDeviceID = deviceID
        let wasRunning = engineRunning
        let cueDevice = cueDeviceID
        stateLock.unlock()

        if wasRunning { masterEngine.stop() }
        do {
            try applyOutputDevice(deviceID, to: masterEngine)
            if wasRunning { try masterEngine.start() }
        } catch {
            if wasRunning { try? masterEngine.start() }
            throw error
        }
        // A cue device equal to the new master device is not distinct.
        if cueDevice == deviceID {
            try setCueOutputDevice(nil)
        } else if wasRunning {
            startCueEngineIfNeeded()
        }
    }

    /// Routes the Cue Bus to a distinct headphone device, or disables the
    /// separate cue output when passed `nil` (or the Master device).
    public func setCueOutputDevice(_ deviceID: AudioDeviceID?) throws {
        stateLock.lock()
        let masterDevice = masterDeviceID
        stateLock.unlock()

        guard let deviceID, deviceID != masterDevice else {
            cueActive.store(false, ordering: .relaxed)
            if cueEngine.isRunning { cueEngine.stop() }
            cueRing.clear()
            stateLock.lock()
            cueDeviceID = nil
            stateLock.unlock()
            return
        }

        stateLock.lock()
        cueDeviceID = deviceID
        stateLock.unlock()
        installCueSourceIfNeeded()
        try applyOutputDevice(deviceID, to: cueEngine)
        startCueEngineIfNeeded()
    }

    private func startCueEngineIfNeeded() {
        stateLock.lock()
        let cueDevice = cueDeviceID
        let masterDevice = masterDeviceID
        let running = engineRunning
        stateLock.unlock()
        guard running, let cueDevice, cueDevice != masterDevice else {
            cueActive.store(false, ordering: .relaxed)
            return
        }
        installCueSourceIfNeeded()
        if !cueEngine.isRunning {
            cueEngine.prepare()
            do {
                try cueEngine.start()
            } catch {
                cueActive.store(false, ordering: .relaxed)
                return
            }
        }
        cueActive.store(true, ordering: .relaxed)
    }

    private func applyOutputDevice(_ deviceID: AudioDeviceID, to engine: AVAudioEngine) throws {
        guard let audioUnit = engine.outputNode.audioUnit else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_Uninitialized), userInfo: [
                NSLocalizedDescriptionKey: "DualDeckAudioEngine: output audio unit unavailable"
            ])
        }
        var device = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "DualDeckAudioEngine: setting output device failed (OSStatus \(status))"
            ])
        }
    }

    // MARK: - Recording & Cast Tap

    public func startRecording() throws -> URL {
        try recorder.startRecording()
    }

    public func stopRecording() -> URL? {
        recorder.stopRecording()
    }

    /// The failure (e.g. disk full) that stopped a recording on its own; consumed once.
    public func takeRecordingFailure() -> MixRecorder.Failure? { recorder.takeFailure() }

    public func setCastStreaming(active: Bool, muteLocalSpeakers: Bool) {
        let wasActive = castStreamingActive.exchange(active, ordering: .acquiringAndReleasing)
        castMuteLocalSpeakers.store(active && muteLocalSpeakers, ordering: .releasing)
        if wasActive != active {
            castRing.clear()
        }
    }

    public func flushCastBuffer() {
        castRing.clear()
    }

    @discardableResult
    public func readCastInterleaved(into ptr: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        let avail = castRing.availableToReadFrames
        if avail > 2400 {
            castRing.discard(frames: avail - 1440)
        }
        return castRing.readInterleaved(into: ptr, frameCount: frameCount)
    }

    // MARK: - Telemetry

    public func telemetrySnapshot() -> EngineTelemetrySnapshot {
        stateLock.lock()
        let aIsLocal = deckAIsLocal
        let bIsLocal = deckBIsLocal
        stateLock.unlock()

        let snapshotA = chainA.analyzer.snapshot(isTapActive: !aIsLocal && chainA.tapCapture.isRunning)
        let snapshotB = chainB.analyzer.snapshot(isTapActive: !bIsLocal && chainB.tapCapture.isRunning)
        return EngineTelemetrySnapshot(
            deckA: snapshotA.meter,
            deckB: snapshotB.meter,
            masterPeakLeft: masterPeakLeft.load(ordering: .relaxed),
            masterPeakRight: masterPeakRight.load(ordering: .relaxed),
            latestSliceA: snapshotA.slice,
            latestSliceB: snapshotB.slice,
            isRecording: recorder.isRecording,
            recordingDuration: recorder.recordedDuration
        )
    }

    // MARK: - Source nodes

    private static var stereoFormat: AVAudioFormat {
        // Force-unwrap is safe: 48 kHz stereo Float32 is always constructible.
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
    }

    private func installMasterSourceIfNeeded() {
        guard masterSourceNode == nil else { return }
        let node = AVAudioSourceNode(format: Self.stereoFormat) { [weak self] _, _, frameCount, audioBufferList in
            guard let self else {
                Self.silence(audioBufferList)
                return noErr
            }
            self.renderMaster(frameCount: Int(frameCount), output: audioBufferList)
            return noErr
        }
        masterSourceNode = node
        masterEngine.attach(node)
        masterEngine.connect(node, to: masterEngine.mainMixerNode, format: Self.stereoFormat)
        masterEngine.mainMixerNode.outputVolume = 1
    }

    private func installCueSourceIfNeeded() {
        guard cueSourceNode == nil else { return }
        let node = AVAudioSourceNode(format: Self.stereoFormat) { [weak self] _, _, frameCount, audioBufferList in
            guard let self else {
                Self.silence(audioBufferList)
                return noErr
            }
            self.renderCue(frameCount: Int(frameCount), output: audioBufferList)
            return noErr
        }
        cueSourceNode = node
        cueEngine.attach(node)
        cueEngine.connect(node, to: cueEngine.mainMixerNode, format: Self.stereoFormat)
        cueEngine.mainMixerNode.outputVolume = 1
    }

    private static func silence(_ audioBufferList: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }

    // MARK: - Master render (real-time, no allocation)

    private func renderMaster(frameCount: Int, output: UnsafeMutablePointer<AudioBufferList>) {
        let outputBuffers = UnsafeMutableAudioBufferListPointer(output)
        guard outputBuffers.count >= 2,
              let outLeftRaw = outputBuffers[0].mData,
              let outRightRaw = outputBuffers[1].mData else { return }
        let outLeft = outLeftRaw.assumingMemoryBound(to: Float.self)
        let outRight = outRightRaw.assumingMemoryBound(to: Float.self)

        let frameBase = engineFrameCounter.load(ordering: .relaxed)
        if stateLock.try() {
            transitions.adoptPending()
            transitions.commitHold(a: &paramsA, b: &paramsB, master: &masterParams)
            rtParamsA = paramsA
            rtParamsB = paramsB
            rtMasterParams = masterParams
            rtDeckAIsLocal = deckAIsLocal
            rtDeckBIsLocal = deckBIsLocal
            rtBPMA = bpmA
            rtBPMB = bpmB
            stateLock.unlock()
        }
        let deckParamsA = rtParamsA
        let deckParamsB = rtParamsB
        let master = rtMasterParams
        let aIsLocal = rtDeckAIsLocal
        let bIsLocal = rtDeckBIsLocal
        let deckBPM_A = rtBPMA
        let deckBPM_B = rtBPMB

        let cueIsActive = cueActive.load(ordering: .relaxed)
        // A pending backlog discard is handled before the gate is read: the gate lifts only after it is requested.
        if preScanDiscardA.exchange(false, ordering: .acquiringAndReleasing) { discardTapBacklogOnRenderThread(chainA) }
        if preScanDiscardB.exchange(false, ordering: .acquiringAndReleasing) { discardTapBacklogOnRenderThread(chainB) }
        let gatedA = preScanGateA.load(ordering: .acquiring)
        let gatedB = preScanGateB.load(ordering: .acquiring)
        let passA: Float = gatedA ? 0 : 1
        let passB: Float = gatedB ? 0 : 1
        if gatedA { rtGateGainA = 0 }
        if gatedB { rtGateGainB = 0 }

        var rendered = 0
        while rendered < frameCount {
            let chunk = min(Self.scratchFrameCapacity, frameCount - rendered)

            var peakLeft: Float = 0
            var peakRight: Float = 0
            // Sound pads join the master bus ahead of master volume and the limiter (and so reach the recorder,
            // the cast and the headphone master mix). false = silent chunk, nothing to add.
            let soundsActive = soundPlayer.render(
                frameCount: chunk, masterLeft: soundLeft.baseAddress!, masterRight: soundRight.baseAddress!,
                cueLeft: soundCueLeft.baseAddress!, cueRight: soundCueRight.baseAddress!
            )
            // A chunk is rendered in pieces. Without a transition there is exactly one piece
            // (the whole chunk). While a transition runs, pieces are at most 128 frames and
            // split exactly at every automation breakpoint and event frame.
            var pos = 0
            while pos < chunk {
                let piece = transitions.nextPiece(
                    absFrame: frameBase &+ UInt64(rendered + pos), remaining: chunk - pos,
                    a: deckParamsA, b: deckParamsB, crossfader: master.crossfader,
                    isLocalA: aIsLocal, isLocalB: bIsLocal
                )
                let n = piece.frames
                let bpmA = piece.bpmOverride > 0 ? piece.bpmOverride : deckBPM_A
                let bpmB = piece.bpmOverride > 0 ? piece.bpmOverride : deckBPM_B

                fillDeck(
                    chain: chainA, isLocal: aIsLocal, params: piece.a, bpm: bpmA, gated: gatedA,
                    left: deckALeft.baseAddress! + pos, right: deckARight.baseAddress! + pos, frameCount: n
                )
                fillDeck(
                    chain: chainB, isLocal: bIsLocal, params: piece.b, bpm: bpmB, gated: gatedB,
                    left: deckBLeft.baseAddress! + pos, right: deckBRight.baseAddress! + pos, frameCount: n
                )
                if !gatedA, rtGateGainA < 1 {
                    Self.rampGateRelease(&rtGateGainA, left: deckALeft.baseAddress! + pos, right: deckARight.baseAddress! + pos, frameCount: n)
                }
                if !gatedB, rtGateGainB < 1 {
                    Self.rampGateRelease(&rtGateGainB, left: deckBLeft.baseAddress! + pos, right: deckBRight.baseAddress! + pos, frameCount: n)
                }

                // Crossfader and channel faders are interpolated per sample between the piece's
                // start and end values (constant when nothing is automated).
                let (crossA0, crossB0) = CrossfaderMath.gains(position: piece.crossStart, curve: master.crossfaderCurve)
                let (crossA1, crossB1) = CrossfaderMath.gains(position: piece.crossEnd, curve: master.crossfaderCurve)
                // A gated deck's buffer is already zero (`fillDeck`); its gain and cue are zeroed as well, so
                // nothing about the gate depends on one stage alone.
                let gainA0 = piece.a.channelFader * crossA0 * passA
                let gainB0 = piece.b.channelFader * crossB0 * passB
                let gainStepA = (piece.faderEndA * crossA1 * passA - gainA0) / Float(n)
                let gainStepB = (piece.faderEndB * crossB1 * passB - gainB0) / Float(n)
                let cueA = piece.a.cueEnabled && !gatedA
                let cueB = piece.b.cueEnabled && !gatedB

                for i in 0..<n {
                    let frame = pos + i
                    let gainA = gainA0 + gainStepA * Float(i)
                    let gainB = gainB0 + gainStepB * Float(i)
                    // Post-fader deck contributions -> Master Bus.
                    let aL = deckALeft[frame] * gainA
                    let aR = deckARight[frame] * gainA
                    let bL = deckBLeft[frame] * gainB
                    let bR = deckBRight[frame] * gainB
                    let sL = soundsActive ? soundLeft[frame] : 0
                    let sR = soundsActive ? soundRight[frame] : 0
                    let mL = Self.softLimit((aL + bL + sL) * master.masterVolume)
                    let mR = Self.softLimit((aR + bR + sR) * master.masterVolume)
                    masterLeft[frame] = mL
                    masterRight[frame] = mR
                    peakLeft = max(peakLeft, abs(mL))
                    peakRight = max(peakRight, abs(mR))

                    // Pre-fader cue blend with the Master Bus.
                    let cueBusL = (cueA ? deckALeft[frame] : 0) + (cueB ? deckBLeft[frame] : 0)
                    let cueBusR = (cueA ? deckARight[frame] : 0) + (cueB ? deckBRight[frame] : 0)
                    // A sound preview goes to the headphones only, on top of the cue mix.
                    let pL = soundsActive ? soundCueLeft[frame] : 0
                    let pR = soundsActive ? soundCueRight[frame] : 0
                    cueLeft[frame] = (cueBusL * (1 - master.cueMasterMix) + mL * master.cueMasterMix + pL) * master.cueVolume
                    cueRight[frame] = (cueBusR * (1 - master.cueMasterMix) + mR * master.cueMasterMix + pR) * master.cueVolume
                }
                pos += n
            }
            masterPeakLeft.store(peakLeft, ordering: .relaxed)
            masterPeakRight.store(peakRight, ordering: .relaxed)

            if recorder.isRecording {
                recorder.enqueueMasterFrames(
                    left: masterLeft.baseAddress!, right: masterRight.baseAddress!, frameCount: chunk
                )
            }
            if cueIsActive {
                if let cueBase = cueInterleaved.baseAddress {
                    for frame in 0..<chunk {
                        cueBase[frame * 2] = cueLeft[frame]
                        cueBase[frame * 2 + 1] = cueRight[frame]
                    }
                    _ = cueRing.writeInterleaved(cueBase, frameCount: chunk)
                }
            }

            if castStreamingActive.load(ordering: .relaxed), let castBase = castInterleaved.baseAddress {
                for frame in 0..<chunk {
                    castBase[frame * 2] = masterLeft[frame]
                    castBase[frame * 2 + 1] = masterRight[frame]
                }
                _ = castRing.writeInterleaved(castBase, frameCount: chunk)
            }

            // Copy this chunk to the output buffers (or mute local speakers while casting).
            if castMuteLocalSpeakers.load(ordering: .relaxed) {
                memset(outLeft + rendered, 0, chunk * MemoryLayout<Float>.size)
                memset(outRight + rendered, 0, chunk * MemoryLayout<Float>.size)
            } else if let masterBase = masterLeft.baseAddress, let masterRightBase = masterRight.baseAddress {
                (outLeft + rendered).update(from: masterBase, count: chunk)
                (outRight + rendered).update(from: masterRightBase, count: chunk)
            }
            rendered += chunk
        }
        engineFrameCounter.store(frameBase &+ UInt64(frameCount), ordering: .releasing)
    }

    /// Pulls one deck's input (local player or tap ring), then runs trim,
    /// isolator EQ, DJ filter, FX and the live analyzer into `left`/`right`.
    /// `gated` (pre-scan): the input still reaches the live learners, then the buffer is zeroed and the rest of
    /// the chain is skipped, so no EQ/filter/FX state (an echo tail, a reverb) can carry scanned audio past the gate.
    private func fillDeck(
        chain: DeckChain,
        isLocal: Bool,
        params: DeckChannelParams,
        bpm: Double,
        gated: Bool = false,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        if isLocal {
            chain.localPlayer.render(left: left, right: right, frameCount: frameCount)
        } else {
            // Tap stream (WP4): drift-compensated read keeps a steady ~20 ms backlog by
            // resampling within +-0.5 % instead of discarding audio, then the live beat
            // tracker sees the same post-reader signal the mixer does (pre trim/EQ/FX).
            tapReader(for: chain).read(ring: chain.tapRing, left: left, right: right, frameCount: frameCount)
            liveTracker(for: chain).process(left: left, right: right, frameCount: frameCount)
            liveLoudness(for: chain).process(left: left, right: right, frameCount: frameCount)
            liveKeyEnergy(for: chain).process(left: left, right: right, frameCount: frameCount)
            liveWaveform(for: chain).process(left: left, right: right, frameCount: frameCount)
        }
        if gated {
            memset(left, 0, frameCount * MemoryLayout<Float>.size)
            memset(right, 0, frameCount * MemoryLayout<Float>.size)
            return
        }

        let trimGain = powf(10, params.trimDB / 20)
        if trimGain != 1 {
            for frame in 0..<frameCount {
                left[frame] *= trimGain
                right[frame] *= trimGain
            }
        }

        chain.eq.processBuffer(
            left: left, right: right, frameCount: frameCount,
            lowGain: params.killLow ? 0 : params.eqLow,
            midGain: params.killMid ? 0 : params.eqMid,
            highGain: params.killHigh ? 0 : params.eqHigh
        )
        chain.filter.processBuffer(
            left: left, right: right, frameCount: frameCount,
            filterValue: params.filter, resonance: params.filterResonance
        )
        chain.fx.processBuffer(
            left: left, right: right, frameCount: frameCount,
            mode: params.fxMode, wet: params.fxWet, enabled: params.fxEnabled,
            bpm: bpm, beatFraction: params.fxBeatFraction
        )
        chain.analyzer.process(left: left, right: right, frameCount: frameCount)
    }

    /// Pre-scan gate release: scales the deck's buffer by a gain rising linearly to 1 (real-time safe).
    @inline(__always)
    private static func rampGateRelease(_ gain: inout Float, left: UnsafeMutablePointer<Float>,
                                        right: UnsafeMutablePointer<Float>, frameCount: Int) {
        var g = gain
        for i in 0..<frameCount {
            g = min(1, g + gateReleaseStep)
            left[i] *= g
            right[i] *= g
        }
        gain = g
    }

    /// Drops the tap audio queued for the deck and restarts its reader (render thread: the ring's only reader).
    private func discardTapBacklogOnRenderThread(_ chain: DeckChain) {
        chain.tapRing.discard(frames: chain.tapRing.availableToReadFrames)
        tapReader(for: chain).reset()
    }

    /// C1-continuous soft-clipper: linear up to ±0.85, smoothly saturates toward ±1.0 above.
    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let threshold: Float = 0.85
        let headroom: Float = 0.15
        if x > threshold {
            return threshold + headroom * tanhf((x - threshold) / headroom)
        }
        if x < -threshold {
            return -threshold - headroom * tanhf((-x - threshold) / headroom)
        }
        return x
    }

    // MARK: - Transitions (WP3)

    /// Monotonic count of frames rendered by the master engine.
    public var engineFrame: UInt64 { engineFrameCounter.load(ordering: .acquiring) }

    public typealias TransitionStatus = LyraDSP.TransitionStatus

    /// Compiles `recipe` on the calling thread and arms it. Returns false if a transition is
    /// already running (or the recipe/tempo is unusable).
    ///
    /// `startFrame` is the engine frame (see `engineFrame`) of transition beat 0 and
    /// `framesPerBeat` the length of one outgoing-deck beat in frames. The timeline begins
    /// acting at its earliest event (e.g. a pre-roll before beat 0) and captures the deck and
    /// master parameters at that moment as the baseline for every automated lane.
    /// A `startFrame` already in the past is not an error: the transition starts at once and
    /// lane values jump to where they would be at the current frame.
    ///
    /// While running, the scheduler also:
    /// - starts the incoming local deck's playback at `incomingStartBeat` (if not already playing),
    /// - applies `tempo.incomingRate` to the incoming deck from the start (unless a recipe
    ///   `playbackRate(.incoming)` lane overrides it) and glides it back to native over
    ///   `tempo.returnToNativeBeats` after completion; rates for tap decks are published through
    ///   `TransitionStatus.requestedRates` instead,
    /// - drives FX tempo from `framesPerBeat` so beat-fraction FX lock to the mix.
    @discardableResult
    public func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64,
                                framesPerBeat: Double) -> Bool {
        guard let compiled = CompiledTransition.compile(
            recipe, outgoing: outgoing, startFrame: startFrame,
            framesPerBeat: framesPerBeat, sampleRate: Self.sampleRate
        ) else { return false }
        stateLock.lock()
        defer { stateLock.unlock() }
        transitions.bind(playerA: chainA.localPlayer, playerB: chainB.localPlayer)
        return transitions.arm(compiled)
    }

    /// Stops the running transition. All automated parameters freeze at their current values
    /// (no jump) within one render callback; `transitionStatus().finalParams` then carries them
    /// with `isActive == false` and `finished == false`.
    public func cancelTransition() {
        stateLock.lock()
        transitions.requestCancel()
        stateLock.unlock()
    }

    /// Polled by the app (main thread) ~30 Hz.
    public func transitionStatus() -> TransitionStatus {
        stateLock.lock()
        defer { stateLock.unlock() }
        return transitions.status(engineFrame: engineFrame)
    }

    /// Renders `frames` of master output without an audio device, in callbacks of
    /// `callbackFrames` (default 512, like a typical hardware buffer). Test hook.
    func renderOfflineForTesting(frames: Int, callbackFrames: Int = 512) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: max(0, frames))
        var right = [Float](repeating: 0, count: max(0, frames))
        guard frames > 0, callbackFrames > 0 else { return (left, right) }
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var done = 0
                while done < frames {
                    let n = min(callbackFrames, frames - done)
                    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: l.baseAddress! + done)
                    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: r.baseAddress! + done)
                    renderMaster(frameCount: n, output: list.unsafeMutablePointer)
                    done += n
                }
            }
        }
        return (left, right)
    }

    /// Test hook: the cue bus (headphone mix, before the cue ring) of the last rendered chunk, `frames` from its start.
    func lastCueChunkForTesting(frames: Int) -> (left: [Float], right: [Float]) {
        let n = max(0, min(frames, cueLeft.count))
        return (Array(cueLeft[0..<n]), Array(cueRight[0..<n]))
    }

    /// Test hook: writes audio into a deck's tap ring as the process tap would.
    func pushTapAudioForTesting(_ deck: DeckID, left: [Float], right: [Float]) {
        let chain = deck == .a ? chainA : chainB
        var interleaved = [Float](repeating: 0, count: left.count * 2)
        for i in 0..<left.count { interleaved[2 * i] = left[i]; interleaved[2 * i + 1] = right[i] }
        _ = chain.tapRing.writeInterleaved(interleaved, frameCount: left.count)
    }

    /// Test hook: runs the deck's key/energy analysis drain now instead of waiting for its 0.5 s timer.
    func drainLiveKeyEnergyForTesting(_ deck: DeckID) {
        (deck == .a ? liveKeyEnergyA : liveKeyEnergyB).drain()
    }

    // MARK: - Cue render (real-time, no allocation)

    private func renderCue(frameCount: Int, output: UnsafeMutablePointer<AudioBufferList>) {
        let outputBuffers = UnsafeMutableAudioBufferListPointer(output)
        guard outputBuffers.count >= 2,
              let outLeftRaw = outputBuffers[0].mData,
              let outRightRaw = outputBuffers[1].mData,
              let readBase = cueReadScratch.baseAddress else {
            Self.silence(output)
            return
        }
        let outLeft = outLeftRaw.assumingMemoryBound(to: Float.self)
        let outRight = outRightRaw.assumingMemoryBound(to: Float.self)

        var rendered = 0
        while rendered < frameCount {
            let chunk = min(Self.scratchFrameCapacity, frameCount - rendered)
            let read = cueRing.readInterleaved(into: readBase, frameCount: chunk)
            for frame in 0..<chunk {
                if frame < read {
                    outLeft[rendered + frame] = readBase[frame * 2]
                    outRight[rendered + frame] = readBase[frame * 2 + 1]
                } else {
                    outLeft[rendered + frame] = 0
                    outRight[rendered + frame] = 0
                }
            }
            rendered += chunk
        }
    }

    // MARK: - Live analysis (WP4)

    /// Drift-compensated readers for the two tap rings (render thread only).
    private let tapReaderA = DriftCompensatedReader()
    private let tapReaderB = DriftCompensatedReader()
    /// Live tempo/phase trackers for the two tap decks (render thread feeds, background analyses).
    private let liveTrackerA = LiveBeatTracker()
    private let liveTrackerB = LiveBeatTracker()
    /// Streaming loudness meters (M6), fed the same post-reader signal as the beat trackers.
    private let liveLoudnessA = LiveLoudnessMeter(sampleRate: DualDeckAudioEngine.sampleRate)
    private let liveLoudnessB = LiveLoudnessMeter(sampleRate: DualDeckAudioEngine.sampleRate)

    /// Key and energy listeners (B6), fed the same pre-trim stream signal; stream decks only.
    private let liveKeyEnergyA = LiveKeyEnergyAnalyzer(sampleRate: DualDeckAudioEngine.sampleRate)
    private let liveKeyEnergyB = LiveKeyEnergyAnalyzer(sampleRate: DualDeckAudioEngine.sampleRate)

    /// Full-resolution waveform learners for the two tap decks (E3): the render thread measures, the main actor drains.
    private let liveWaveformA = LiveWaveformCapture(sampleRate: DualDeckAudioEngine.sampleRate)
    private let liveWaveformB = LiveWaveformCapture(sampleRate: DualDeckAudioEngine.sampleRate)

    @inline(__always)
    private func liveWaveform(for chain: DeckChain) -> LiveWaveformCapture {
        chain === chainA ? liveWaveformA : liveWaveformB
    }

    @inline(__always)
    private func tapReader(for chain: DeckChain) -> DriftCompensatedReader {
        chain === chainA ? tapReaderA : tapReaderB
    }

    @inline(__always)
    private func liveTracker(for chain: DeckChain) -> LiveBeatTracker {
        chain === chainA ? liveTrackerA : liveTrackerB
    }

    @inline(__always)
    private func liveLoudness(for chain: DeckChain) -> LiveLoudnessMeter {
        chain === chainA ? liveLoudnessA : liveLoudnessB
    }

    @inline(__always)
    private func liveKeyEnergy(for chain: DeckChain) -> LiveKeyEnergyAnalyzer {
        chain === chainA ? liveKeyEnergyA : liveKeyEnergyB
    }

    /// Key and energy heard on a streaming deck since its track loaded (B6), or `nil` until the first
    /// analysis checkpoint (about 30 s of audible audio).
    public func liveKeyEnergy(for deck: DeckID) -> LiveKeyEnergyResult? {
        (deck == .a ? liveKeyEnergyA : liveKeyEnergyB).result
    }

    /// Loudness measured on a streaming deck since its track loaded: gated integrated LUFS, sample peak (dBFS,
    /// pre-trim) and seconds of program material measured. `nil` until anything audible has been measured.
    public func liveLoudness(for deck: DeckID) -> (lufs: Double, peakDBFS: Double, seconds: Double)? {
        guard let snapshot = (deck == .a ? liveLoudnessA : liveLoudnessB).snapshot else { return nil }
        return (snapshot.lufs, snapshot.peakDBFS, snapshot.seconds)
    }

    /// Latest live tempo and beat-phase estimate for a tap deck, or `nil` when
    /// the deck is not streaming, has under ~4 s of audio, or has no usable beat.
    public func liveBeatEstimate(for deck: DeckID) -> LiveBeatEstimate? {
        (deck == .a ? liveTrackerA : liveTrackerB).estimate
    }

    /// The deck's live-analysis frame clock (frames pushed through the beat
    /// tracker). `LiveBeatEstimate.beatPhase(atFrame:)` is expressed in it.
    public func liveFrameCounter(for deck: DeckID) -> UInt64 {
        (deck == .a ? liveTrackerA : liveTrackerB).currentFrame
    }

    /// Discards a deck's live beat history, for example when a new track starts.
    public func resetLiveAnalysis(for deck: DeckID) {
        (deck == .a ? liveTrackerA : liveTrackerB).reset()
        (deck == .a ? liveLoudnessA : liveLoudnessB).reset()
        (deck == .a ? liveKeyEnergyA : liveKeyEnergyB).reset()
        resetLiveWaveform(for: deck)
    }

    /// Columns of a stream deck's waveform measured since the last call (oldest first, 150 per second of audio
    /// that went through the tap). Main actor; the render thread never waits for it.
    public func drainLiveWaveform(for deck: DeckID, limit: Int = Int.max) -> [WaveformColumn] {
        (deck == .a ? liveWaveformA : liveWaveformB).drain(limit: limit)
    }

    /// Pre-scan: drops what the deck's beat tracker and key/energy analyser heard (an ad played in the middle of the
    /// song), keeping the tracker's time scale. The waveform capture and loudness are left alone.
    public func restartLiveBeatAndKeyEnergy(for deck: DeckID) {
        (deck == .a ? liveTrackerA : liveTrackerB).reset()
        (deck == .a ? liveKeyEnergyA : liveKeyEnergyB).reset()
    }

    /// Starts the deck's live waveform measurement over (a new track is loading).
    public func resetLiveWaveform(for deck: DeckID) {
        (deck == .a ? liveWaveformA : liveWaveformB).reset()
    }

    // MARK: - Pre-scan (feature/prescan)

    /// Turns the deck's pre-scan gate on or off. On: the deck is silent on master, cue, recording and cast while its
    /// live learners keep hearing it. Any thread; the render thread picks it up on its next callback.
    public func setPreScanGate(_ deck: DeckID, silenced: Bool) {
        if deck == .a {
            preScanGateA.store(silenced, ordering: .releasing)
        } else {
            preScanGateB.store(silenced, ordering: .releasing)
        }
    }

    /// Drops the tap audio still queued between the deck's process tap and the mixer (the ~20 ms backlog), on the
    /// render thread's next callback. A pre-scan asks for it as its gate lifts on a paused helper, so none of the
    /// scan's 2x audio can follow the gate out. Any thread.
    public func discardTapBacklog(_ deck: DeckID) {
        if deck == .a {
            preScanDiscardA.store(true, ordering: .releasing)
        } else {
            preScanDiscardB.store(true, ordering: .releasing)
        }
    }

    public func isPreScanGated(_ deck: DeckID) -> Bool {
        deck == .a ? preScanGateA.load(ordering: .acquiring) : preScanGateB.load(ordering: .acquiring)
    }

    /// Restarts the deck's time-based live learners (beat tracker and waveform capture) for audio that plays
    /// `scale` song seconds per second (2 while a pre-scan plays the song at 2x, 1 otherwise). Key/energy and
    /// loudness do not depend on the time base and keep what they heard.
    public func setLiveAnalysisTimeScale(_ scale: Double, for deck: DeckID) {
        (deck == .a ? liveTrackerA : liveTrackerB).setTimeScale(scale)
        (deck == .a ? liveWaveformA : liveWaveformB).setTimeScale(scale)
    }

    /// Backlog, applied rate ratio, and resync/underrun counters of a tap deck's reader.
    public func tapStreamStats(for deck: DeckID) -> DriftCompensatedReader.Stats {
        (deck == .a ? tapReaderA : tapReaderB).stats
    }
}
