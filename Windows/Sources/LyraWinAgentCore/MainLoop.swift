import CLyraWinWebView
import Foundation

/// The helper's main thread: a Win32 message loop (WebView2 needs one) that also runs the work Swift posts to
/// it and the timers. Replaces the Mac helper's `@MainActor` + `Timer` + `Task.sleep`. Everything in the
/// helper (except the IPC read thread and the parent-process wait) runs here, so no locking is needed.
public enum MainLoop {
    private final class PostBox {
        let work: @Sendable () -> Void
        init(_ work: @escaping @Sendable () -> Void) { self.work = work }
    }

    private final class TimerBox {
        let work: () -> Void
        let repeating: Bool
        var id: UInt64 = 0
        init(work: @escaping () -> Void, repeating: Bool) {
            self.work = work
            self.repeating = repeating
        }
    }

    // Touched only on the main thread (timers are created and fire there).
    nonisolated(unsafe) private static var timers: [UInt64: TimerBox] = [:]

    /// Initialises COM and the message window on the calling thread (which must then call `run`).
    @discardableResult
    public static func initialize() -> Bool {
        lyra_ui_init() == 0
    }

    /// Pumps messages until `quit`. Returns the quit code.
    public static func run() -> Int32 {
        lyra_ui_run()
    }

    /// Any thread.
    public static func quit(_ code: Int32 = 0) {
        lyra_ui_quit(code)
    }

    /// Any thread: runs `work` on the main thread, after what is already queued.
    public static func post(_ work: @escaping @Sendable () -> Void) {
        let box = Unmanaged.passRetained(PostBox(work))
        lyra_ui_post({ context in
            guard let context else { return }
            Unmanaged<PostBox>.fromOpaque(context).takeRetainedValue().work()
        }, box.toOpaque())
    }

    /// Main thread: runs `work` once after `milliseconds`.
    @discardableResult
    public static func after(milliseconds: Int, _ work: @escaping () -> Void) -> UInt64 {
        schedule(milliseconds: milliseconds, repeating: false, work)
    }

    /// Main thread: runs `work` every `milliseconds` until cancelled.
    @discardableResult
    public static func every(milliseconds: Int, _ work: @escaping () -> Void) -> UInt64 {
        schedule(milliseconds: milliseconds, repeating: true, work)
    }

    /// Main thread. Safe on an id that already fired or was cancelled (and on 0).
    public static func cancel(_ id: UInt64) {
        guard id != 0 else { return }
        lyra_ui_cancel_timer(id)
        timers.removeValue(forKey: id)
    }

    private static func schedule(milliseconds: Int, repeating: Bool, _ work: @escaping () -> Void) -> UInt64 {
        let box = TimerBox(work: work, repeating: repeating)
        let id = lyra_ui_timer(UInt32(clamping: max(1, milliseconds)), repeating ? 1 : 0, { context in
            guard let context else { return }
            let box = Unmanaged<TimerBox>.fromOpaque(context).takeUnretainedValue()
            if !box.repeating { MainLoop.timers.removeValue(forKey: box.id) }
            box.work()
        }, Unmanaged.passUnretained(box).toOpaque())
        guard id != 0 else { return 0 }
        box.id = id
        timers[id] = box
        return id
    }
}
