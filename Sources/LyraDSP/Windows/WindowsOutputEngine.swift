#if os(Windows)
import Foundation
import Synchronization
import CLyraWinAudio

/// One WASAPI output stream behind the small surface `DualDeckAudioEngine` uses from `AVAudioEngine`.
///
/// The C layer calls `renderThunk` on its MMCSS thread with interleaved stereo float; the render handler
/// (the engine's unchanged `renderMaster` / `renderCue`) works on planar buffers, so the thunk renders into
/// pre-allocated planar scratch through a pre-built two-buffer `AudioBufferList` and interleaves. Nothing on
/// that path allocates or takes a lock.
///
/// Roles: the master engine follows the system default output when no device is chosen (and falls back to
/// it when the chosen device vanished, like the Mac); the cue (pre-listen) engine never does -- if its
/// headphone device cannot be opened it stays stopped rather than playing the cue out of the main speakers.
///
/// Lifetime: the render callback holds a strong reference while it runs, so the last reference being
/// dropped on the audio thread (a render handler releasing the last owner) only deinitialises the engine
/// after the callback finished, and the C layer defers freeing the stream until then. The event callbacks
/// do not retain: the C layer's `lyra_output_destroy` waits for them, so the engine outlives them.
///
/// Recovery events are coalesced: the first event for a stream (device lost, or the default changed)
/// raises its handler, the rest are dropped until `start()` opens a new stream.
public final class WindowsOutputEngine: @unchecked Sendable {

    public typealias RenderHandler = (_ frameCount: Int, _ output: UnsafeMutablePointer<AudioBufferList>) -> Void

    /// Device period to request, in frames at 48 kHz (480 = 10 ms). `LYRA_WASAPI_PERIOD_FRAMES` overrides it.
    public static var periodFramesHint: UInt32 {
        if let text = ProcessInfo.processInfo.environment["LYRA_WASAPI_PERIOD_FRAMES"], let value = UInt32(text), value > 0 {
            return value
        }
        return 480
    }

    private static let sampleRate: UInt32 = 48000

    /// Installed once, before the first `start()`; read from the render thread.
    public var renderHandler: RenderHandler?
    /// Called (on the stream thread) when the stream died on its own: the device went away or failed.
    /// Install before the first `start()`: the stream thread reads it without a lock. Must not call back into
    /// this engine synchronously (`isRunning`, `start()`, `stop()`): destroy holds the engine's lock while it waits
    /// for in-flight callbacks, so that would deadlock. Hop to another queue instead.
    public var onDeviceLost: (@Sendable () -> Void)?
    /// Called (on a system notification thread) when the system default output changed while this engine
    /// follows it (no device chosen). The stream then counts as dead, so the next `start()` reopens it on
    /// the new default. Install before the first `start()`. Same rule as `onDeviceLost`: never call back into
    /// this engine synchronously from here.
    public var onDefaultDeviceChanged: (@Sendable () -> Void)?

    /// `true` for the cue engine: it never falls back to (or follows) the system default device.
    public let isCue: Bool
    private var allowsDefaultFallback: Bool { !isCue }

    private let lock = NSLock()
    private var stream: OpaquePointer?
    private var running = false
    /// Set from the stream / notification threads, read under `lock`.
    private let streamDied = Atomic<Bool>(false)

    // Test seams (internal): replace `lyra_output_start`, and count stream creations.
    var startHook: ((OpaquePointer) -> Int32)?
    private(set) var streamsCreated = 0
    var hasStream: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stream != nil
    }
    private var deviceID: AudioDeviceID?
    private var lastUnderruns: UInt64 = 0
    private var lastRendered: UInt64 = 0
    private var lastPeriod = 0
    private var lastBuffer = 0

    // Render-thread state, allocated after the stream is created.
    private var scratchCapacity = 0
    private var scratchLeft: UnsafeMutablePointer<Float>?
    private var scratchRight: UnsafeMutablePointer<Float>?
    private var bufferList: UnsafeMutableAudioBufferListPointer?

    public init(isCue: Bool = false) {
        self.isCue = isCue
    }

    deinit {
        destroyStream()
        freeScratch()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && !streamDied.load(ordering: .acquiring)
    }

    public func prepare() {}

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        if running && !streamDied.load(ordering: .acquiring) { return }
        if streamDied.load(ordering: .acquiring) { destroyStreamLocked() }
        if stream == nil { try createStreamLocked() }
        guard let stream else { return }
        let hr = startHook?(stream) ?? lyra_output_start(stream)
        guard hr >= 0 else {
            // A stream that opened but cannot start (an HDMI/DisplayPort sink or a Bluetooth headset that is
            // flapping) is dead weight. Drop it so the next start() opens the device afresh; keeping it would
            // retry the same broken stream for ever and recovery could never succeed.
            destroyStreamLocked()
            throw lyraWinAudioError("WASAPI output could not start", hresult: hr)
        }
        running = true
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let stream else { running = false; return }
        lyra_output_stop(stream)
        captureStatsLocked()
        running = false
    }

    /// Chooses the output endpoint (`nil` = the system default). Takes effect on the next `start()`; a running
    /// stream is restarted on the new device.
    public func setDevice(_ id: AudioDeviceID?) throws {
        if let id, AudioDeviceManager.endpointID(for: id) == nil {
            // The registry only knows devices handed out by a listing; refresh once before giving up
            // (a device plugged in since the last listing).
            _ = AudioDeviceManager.outputDevices()
        }
        if let id, AudioDeviceManager.endpointID(for: id) == nil {
            throw NSError(domain: "LyraWinAudio", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Unknown output device \(id); list devices with AudioDeviceManager.outputDevices() first"
            ])
        }
        lock.lock()
        let wasRunning = running && !streamDied.load(ordering: .acquiring)
        let changed = deviceID != id
        deviceID = id
        if changed {
            if stream != nil { lyra_output_stop(stream) }
            destroyStreamLocked()
            running = false
        }
        lock.unlock()
        if changed && wasRunning { try start() }
    }

    // MARK: Statistics

    /// Periods in which the endpoint buffer had already run dry when the thread woke.
    public var underrunCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return lyra_output_underrun_count(stream) }
        return lastUnderruns
    }

    /// Frames delivered to the render handler since the stream was last started (the C layer restarts the
    /// count on every `start()`; after a stop it keeps the last run's value).
    public var renderedFrames: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return lyra_output_rendered_frames(stream) }
        return lastRendered
    }

    public var periodFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return Int(lyra_output_period_frames(stream)) }
        return lastPeriod
    }

    public var bufferFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        if let stream { return Int(lyra_output_buffer_frames(stream)) }
        return lastBuffer
    }

    // MARK: Stream management (lock held)

    private func createStreamLocked() throws {
        // Cleared before lyra_output_create registers the new stream for events, so an event that arrives
        // while it opens isn't swallowed by the previous stream's flag. The old stream's callbacks have
        // already drained (destroy waits for them).
        streamDied.store(false, ordering: .releasing)
        var hr: Int32 = 0
        let notFound = Int32(bitPattern: 0x8007_0490) // HRESULT_FROM_WIN32(ERROR_NOT_FOUND)
        func create(_ endpoint: String?) -> OpaquePointer? {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let endpoint {
                return endpoint.withCString { lyra_output_create($0, Self.sampleRate, Self.periodFramesHint, Self.renderThunk, Self.eventThunk, context, &hr) }
            }
            return lyra_output_create(nil, Self.sampleRate, Self.periodFramesHint, Self.renderThunk, Self.eventThunk, context, &hr)
        }
        var created: OpaquePointer?
        if let deviceID {
            if let endpoint = AudioDeviceManager.endpointID(for: deviceID) {
                created = create(endpoint)
            } else {
                hr = notFound
            }
            if created == nil {
                // The chosen device may have vanished (or be in use). Only the master falls back to the
                // system default; the cue engine stays stopped instead of leaking pre-listen to the speakers.
                guard allowsDefaultFallback else {
                    throw lyraWinAudioError("The cue output device could not be opened", hresult: hr)
                }
                created = create(nil)
            }
        } else {
            guard allowsDefaultFallback else {
                throw lyraWinAudioError("The cue output has no device", hresult: notFound)
            }
            created = create(nil)
        }
        guard let created else {
            throw lyraWinAudioError("WASAPI output could not be opened", hresult: hr)
        }
        let buffer = Int(lyra_output_buffer_frames(created))
        allocateScratch(frames: max(buffer, 512))
        stream = created
        streamsCreated += 1
    }

    private func destroyStreamLocked() {
        guard let stream else { return }
        lyra_output_destroy(stream)
        self.stream = nil
        running = false
    }

    private func destroyStream() {
        lock.lock()
        defer { lock.unlock() }
        destroyStreamLocked()
    }

    private func captureStatsLocked() {
        guard let stream else { return }
        lastUnderruns = lyra_output_underrun_count(stream)
        lastRendered = lyra_output_rendered_frames(stream)
        lastPeriod = Int(lyra_output_period_frames(stream))
        lastBuffer = Int(lyra_output_buffer_frames(stream))
    }

    private func allocateScratch(frames: Int) {
        guard frames > scratchCapacity else { return }
        // Only called while no stream is running, so the render thread is not reading these.
        freeScratch()
        scratchCapacity = frames
        scratchLeft = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        scratchRight = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        scratchLeft!.initialize(repeating: 0, count: frames)
        scratchRight!.initialize(repeating: 0, count: frames)
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: scratchLeft)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: scratchRight)
        bufferList = list
    }

    private func freeScratch() {
        if let bufferList { free(bufferList.unsafeMutablePointer) }
        bufferList = nil
        scratchLeft?.deallocate()
        scratchRight?.deallocate()
        scratchLeft = nil
        scratchRight = nil
        scratchCapacity = 0
    }

    // MARK: Audio thread

    // The render thunk holds a strong reference for the duration of the callback (an atomic retain, no
    // allocation): if the handler drops the last owner, deinit -- and with it the C stream's deferred
    // destruction and the scratch free -- happens after the callback has finished with the scratch, not
    // under it.
    private static let renderThunk: lyra_render_fn = { context, interleaved, frames in
        guard let context, let interleaved else { return }
        let engine = Unmanaged<WindowsOutputEngine>.fromOpaque(context).takeUnretainedValue()
        withExtendedLifetime(engine) {
            engine.render(into: interleaved, frames: Int(frames))
        }
    }

    // The event thunk must NOT retain the engine. If it did and the last other reference went away
    // meanwhile, the engine would deinit on the COM notification thread (or the stream thread) from inside
    // the callback and tear the stream down from there. Without a retain, deinit runs on whichever thread
    // dropped the last reference, and `lyra_output_destroy` there waits for this callback to return, so the
    // engine outlives the call.
    private static let eventThunk: lyra_event_fn = { context, event in
        guard let context else { return }
        Unmanaged<WindowsOutputEngine>.fromOpaque(context)._withUnsafeGuaranteedRef { engine in
            // The stream is dead from the first event on: further events (a removed default device raises
            // DEVICE_LOST and DEFAULT_CHANGED back to back) would only schedule the same recovery again.
            // The flag is cleared when the next `start()` opens a fresh stream.
            if engine.streamDied.exchange(true, ordering: .acquiringAndReleasing) { return }
            if event == Int32(LYRA_OUTPUT_EVENT_DEFAULT_CHANGED) {
                engine.onDefaultDeviceChanged?()
            } else {
                engine.onDeviceLost?()
            }
        }
    }

    private func render(into interleaved: UnsafeMutablePointer<Float>, frames: Int) {
        guard let left = scratchLeft, let right = scratchRight, let list = bufferList, let handler = renderHandler else {
            interleaved.update(repeating: 0, count: frames * 2)
            return
        }
        var done = 0
        while done < frames {
            let chunk = min(scratchCapacity, frames - done)
            let bytes = UInt32(chunk * 4)
            list[0].mDataByteSize = bytes
            list[1].mDataByteSize = bytes
            handler(chunk, list.unsafeMutablePointer)
            let out = interleaved + done * 2
            for frame in 0..<chunk {
                out[frame * 2] = left[frame]
                out[frame * 2 + 1] = right[frame]
            }
            done += chunk
        }
    }
}
#endif
