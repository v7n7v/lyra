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
    private let masterPeakLeft = Atomic<Float>(0)
    private let masterPeakRight = Atomic<Float>(0)
    private let castStreamingActive = Atomic<Bool>(false)
    private let castMuteLocalSpeakers = Atomic<Bool>(false)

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
    }

    deinit {
        stop()
        chainA.tapCapture.stop()
        chainB.tapCapture.stop()
        for buffer in [deckALeft, deckARight, deckBLeft, deckBRight, masterLeft,
                       masterRight, cueLeft, cueRight, tapInterleaved,
                       cueInterleaved, cueReadScratch, castInterleaved] {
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
    }

    public func stop() {
        cueActive.store(false, ordering: .relaxed)
        if cueEngine.isRunning { cueEngine.stop() }
        if masterEngine.isRunning { masterEngine.stop() }
        stateLock.lock()
        engineRunning = false
        stateLock.unlock()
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

    /// Loads a local track into a deck and switches that deck to local mode.
    public func loadLocalTrack(deck: DeckID, url: URL) throws -> LocalTrackOverview {
        let overview = try chain(for: deck).localPlayer.load(url: url)
        stateLock.lock()
        if deck == .a {
            deckAIsLocal = true
            if overview.estimatedBPM > 0 { bpmA = overview.estimatedBPM }
        } else {
            deckBIsLocal = true
            if overview.estimatedBPM > 0 { bpmB = overview.estimatedBPM }
        }
        stateLock.unlock()
        return overview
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

        if stateLock.try() {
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

        let (crossGainA, crossGainB) = CrossfaderMath.gains(
            position: master.crossfader, curve: master.crossfaderCurve
        )
        let cueIsActive = cueActive.load(ordering: .relaxed)

        var rendered = 0
        while rendered < frameCount {
            let chunk = min(Self.scratchFrameCapacity, frameCount - rendered)

            fillDeck(
                chain: chainA, isLocal: aIsLocal, params: deckParamsA, bpm: deckBPM_A,
                left: deckALeft.baseAddress!, right: deckARight.baseAddress!, frameCount: chunk
            )
            fillDeck(
                chain: chainB, isLocal: bIsLocal, params: deckParamsB, bpm: deckBPM_B,
                left: deckBLeft.baseAddress!, right: deckBRight.baseAddress!, frameCount: chunk
            )

            var peakLeft: Float = 0
            var peakRight: Float = 0
            for frame in 0..<chunk {
                // Post-fader deck contributions -> Master Bus.
                let aL = deckALeft[frame] * deckParamsA.channelFader * crossGainA
                let aR = deckARight[frame] * deckParamsA.channelFader * crossGainA
                let bL = deckBLeft[frame] * deckParamsB.channelFader * crossGainB
                let bR = deckBRight[frame] * deckParamsB.channelFader * crossGainB
                let mL = Self.softLimit((aL + bL) * master.masterVolume)
                let mR = Self.softLimit((aR + bR) * master.masterVolume)
                masterLeft[frame] = mL
                masterRight[frame] = mR
                peakLeft = max(peakLeft, abs(mL))
                peakRight = max(peakRight, abs(mR))

                // Pre-fader cue blend with the Master Bus.
                let cueBusL = (deckParamsA.cueEnabled ? deckALeft[frame] : 0)
                    + (deckParamsB.cueEnabled ? deckBLeft[frame] : 0)
                let cueBusR = (deckParamsA.cueEnabled ? deckARight[frame] : 0)
                    + (deckParamsB.cueEnabled ? deckBRight[frame] : 0)
                cueLeft[frame] = (cueBusL * (1 - master.cueMasterMix) + mL * master.cueMasterMix) * master.cueVolume
                cueRight[frame] = (cueBusR * (1 - master.cueMasterMix) + mR * master.cueMasterMix) * master.cueVolume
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
    }

    /// Pulls one deck's input (local player or tap ring), then runs trim,
    /// isolator EQ, DJ filter, FX and the live analyzer into `left`/`right`.
    private func fillDeck(
        chain: DeckChain,
        isLocal: Bool,
        params: DeckChannelParams,
        bpm: Double,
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

    @inline(__always)
    private func tapReader(for chain: DeckChain) -> DriftCompensatedReader {
        chain === chainA ? tapReaderA : tapReaderB
    }

    @inline(__always)
    private func liveTracker(for chain: DeckChain) -> LiveBeatTracker {
        chain === chainA ? liveTrackerA : liveTrackerB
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
    }

    /// Backlog, applied rate ratio, and resync/underrun counters of a tap deck's reader.
    public func tapStreamStats(for deck: DeckID) -> DriftCompensatedReader.Stats {
        (deck == .a ? tapReaderA : tapReaderB).stats
    }
}
