import Foundation
import CLyraWinUI
import Dispatch

// swift-corelibs-libdispatch exports the hooks CoreFoundation's run loop uses to service the main queue on
// Windows: a HANDLE signalled whenever work is enqueued on DispatchQueue.main, and a drain function.
// Swift's MainActor executor is the main dispatch queue, so draining it also runs `Task { @MainActor in }`.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func _dispatch_get_main_queue_handle_4CF() -> UnsafeMutableRawPointer?
@_silgen_name("_dispatch_main_queue_callback_4CF")
private func _dispatch_main_queue_callback_4CF(_ msg: UnsafeMutableRawPointer?)

/// Runs everything currently queued on `DispatchQueue.main` (and therefore `@MainActor` tasks). Call from the
/// main thread; the Win32 run loop does this every iteration.
public func drainMainQueue() { _dispatch_main_queue_callback_4CF(nil) }

/// Runs the `RunLoop.main` work that is due now (Foundation `Timer`s scheduled on the main run loop: Autopilot's
/// and the AI DJ's ticks) and services the main queue. Call from the main thread.
public func serviceMainRunLoop() {
    _ = RunLoop.main.run(mode: .default, before: .distantPast)
    drainMainQueue()
}

/// Milliseconds until the main run loop's next timer fires (0 when due, -1 when none is scheduled).
public func millisecondsUntilNextRunLoopTimer() -> Int {
    guard let limit = RunLoop.main.limitDate(forMode: .default), limit < .distantFuture else { return -1 }
    let ms = limit.timeIntervalSinceNow * 1000
    return ms <= 0 ? 0 : Int(min(ms.rounded(.up), 60_000))
}

private let drainHook: @convention(c) (UnsafeMutableRawPointer?) -> Void = { _ in serviceMainRunLoop() }
private let wakeHook: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { _ in Int32(millisecondsUntilNextRunLoopTimer()) }

/// Process-wide application object: owns the GPU device and the Win32 message loop on the main thread.
public final class Application: @unchecked Sendable {
    public static let shared = Application()
    public private(set) var graphics: Graphics

    private init() {
        lw_init()
        // Hardware first; the host falls back to WARP by itself. LYRA_UI_WARP=1 forces the software rasteriser.
        let force = getenvFlag("LYRA_UI_WARP")
        graphics = Graphics(forceWARP: force) ?? Graphics(forceWARP: true)!
    }

    /// Runs the message loop (messages, main-queue draining, frame pacing) until `quit()` or the last window closes.
    public func run() {
        var hooks = LWLoopHooks(user: nil, drain_main_queue: drainHook, main_queue_handle: _dispatch_get_main_queue_handle_4CF(), next_wake_ms: wakeHook)
        lw_loop_run(&hooks)
    }

    /// One loop iteration: handles pending messages and main-queue work, then waits up to `timeoutMilliseconds`
    /// for more. Returns false once the loop has been asked to quit. Used by tests and embedders.
    @discardableResult
    public func pump(timeoutMilliseconds: Int = 0) -> Bool {
        var hooks = LWLoopHooks(user: nil, drain_main_queue: drainHook, main_queue_handle: _dispatch_get_main_queue_handle_4CF(), next_wake_ms: wakeHook)
        return lw_loop_pump(&hooks, Int32(timeoutMilliseconds)) != 0
    }

    public func quit() { lw_loop_quit() }
}

func getenvFlag(_ name: String) -> Bool {
    guard let v = getenv(name) else { return false }
    return String(cString: v) == "1"
}

/// Windowed-subsystem processes have no console: when launched from a shell with stdout/stderr not redirected, attach
/// to the shell's console so `print` output still shows. Call first thing in `main`.
public func attachParentConsole() { lw_attach_parent_console() }

/// User + kernel CPU time consumed by this process so far, in seconds.
public func processCPUSeconds() -> Double { lw_process_cpu_seconds() }
/// Monotonic high-resolution clock in seconds.
public func monotonicSeconds() -> Double { lw_time_seconds() }

/// Image decoding that needs no GPU and so runs on any thread.
public enum ImageDecoding {
    /// Decodes an encoded image and scales it to fill a `size` x `size` square (centre crop): premultiplied BGRA pixels,
    /// ready for `GPUBitmap(graphics:pixels:width:height:scale:rgba:false)` on the main thread. nil when the data is
    /// not a decodable image.
    public static func thumbnailPixels(from data: Data, size: Int) -> [UInt8]? {
        guard size > 0, size <= 4096, !data.isEmpty else { return nil }
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            return out.withUnsafeMutableBufferPointer { lw_decode_thumbnail(base, data.count, Int32(size), $0.baseAddress) != 0 }
        }
        return ok ? out : nil
    }

    /// Decodes an encoded image keeping its aspect ratio, scaled down (only) so the longer edge is at most `maxEdge`.
    /// Premultiplied BGRA pixels; thread-safe.
    public static func pixels(from data: Data, maxEdge: Int) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard maxEdge > 0, !data.isEmpty else { return nil }
        var w: Int32 = 0, h: Int32 = 0
        let buffer: UnsafeMutablePointer<UInt8>? = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return lw_decode_image(base, data.count, Int32(maxEdge), &w, &h)
        }
        guard let buffer else { return nil }
        defer { lw_free(buffer) }
        let count = Int(w) * Int(h) * 4
        return (Array(UnsafeBufferPointer(start: buffer, count: count)), Int(w), Int(h))
    }
}
