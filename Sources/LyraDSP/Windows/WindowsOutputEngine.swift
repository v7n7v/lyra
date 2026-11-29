#if os(Windows)
import Foundation
import CLyraWinAudio

/// One WASAPI output stream behind the small surface `DualDeckAudioEngine` uses from `AVAudioEngine`.
///
/// The C layer calls `renderThunk` on its MMCSS thread with interleaved stereo float; the render handler
/// (the engine's unchanged `renderMaster` / `renderCue`) works on planar buffers, so the thunk renders into
/// pre-allocated planar scratch through a pre-built two-buffer `AudioBufferList` and interleaves. Nothing on
/// that path allocates or takes a lock.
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

    /// Installed once, before `start()`; read from the render thread.
    public var renderHandler: RenderHandler?
    /// Called (on the stream thread) when the stream died on its own: the device went away or failed.
    public var onDeviceLost: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var stream: OpaquePointer?
    private var running = false
    private var streamDied = false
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

    public init() {}

    deinit {
        destroyStream()
        freeScratch()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && !streamDied
    }

    public func prepare() {}

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        if running && !streamDied { return }
        if streamDied { destroyStreamLocked() }
        if stream == nil { try createStreamLocked() }
        let hr = lyra_output_start(stream)
        guard hr >= 0 else {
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
            throw NSError(domain: "LyraWinAudio", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Unknown output device \(id); list devices with AudioDeviceManager.outputDevices() first"
            ])
        }
        lock.lock()
        let wasRunning = running && !streamDied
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

    /// Frames delivered to the render handler since the stream was created.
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
        var hr: Int32 = 0
        func create(_ endpoint: String?) -> OpaquePointer? {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let endpoint {
                return endpoint.withCString { lyra_output_create($0, Self.sampleRate, Self.periodFramesHint, Self.renderThunk, Self.eventThunk, context, &hr) }
            }
            return lyra_output_create(nil, Self.sampleRate, Self.periodFramesHint, Self.renderThunk, Self.eventThunk, context, &hr)
        }
        var created: OpaquePointer?
        if let deviceID, let endpoint = AudioDeviceManager.endpointID(for: deviceID) {
            created = create(endpoint)
        }
        // The chosen device may have vanished; then the stream follows the system default.
        if created == nil { created = create(nil) }
        guard let created else {
            throw lyraWinAudioError("WASAPI output could not be opened", hresult: hr)
        }
        let buffer = Int(lyra_output_buffer_frames(created))
        allocateScratch(frames: max(buffer, 512))
        stream = created
        streamDied = false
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

    private static let renderThunk: lyra_render_fn = { context, interleaved, frames in
        guard let context, let interleaved else { return }
        Unmanaged<WindowsOutputEngine>.fromOpaque(context)._withUnsafeGuaranteedRef {
            $0.render(into: interleaved, frames: Int(frames))
        }
    }

    private static let eventThunk: lyra_event_fn = { context, _ in
        guard let context else { return }
        Unmanaged<WindowsOutputEngine>.fromOpaque(context)._withUnsafeGuaranteedRef {
            $0.streamDied = true
            $0.onDeviceLost?()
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
