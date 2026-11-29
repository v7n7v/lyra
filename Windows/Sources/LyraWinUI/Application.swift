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

private let drainHook: @convention(c) (UnsafeMutableRawPointer?) -> Void = { _ in drainMainQueue() }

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
        var hooks = LWLoopHooks(user: nil, drain_main_queue: drainHook, main_queue_handle: _dispatch_get_main_queue_handle_4CF())
        lw_loop_run(&hooks)
    }

    /// One loop iteration: handles pending messages and main-queue work, then waits up to `timeoutMilliseconds`
    /// for more. Returns false once the loop has been asked to quit. Used by tests and embedders.
    @discardableResult
    public func pump(timeoutMilliseconds: Int = 0) -> Bool {
        var hooks = LWLoopHooks(user: nil, drain_main_queue: drainHook, main_queue_handle: _dispatch_get_main_queue_handle_4CF())
        return lw_loop_pump(&hooks, Int32(timeoutMilliseconds)) != 0
    }

    public func quit() { lw_loop_quit() }
}

func getenvFlag(_ name: String) -> Bool {
    guard let v = getenv(name) else { return false }
    return String(cString: v) == "1"
}

/// User + kernel CPU time consumed by this process so far, in seconds.
public func processCPUSeconds() -> Double { lw_process_cpu_seconds() }
/// Monotonic high-resolution clock in seconds.
public func monotonicSeconds() -> Double { lw_time_seconds() }
