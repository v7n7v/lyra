import Foundation
import LyraCore
#if os(Windows)
import WinSDK
#endif

extension Notification.Name {
    /// Posted by `StudioAppLifecycle` right before the view model shuts down (the Mac's
    /// `NSApplication.willTerminateNotification`).
    public static let lyraWillTerminate = Notification.Name("LyraWin.willTerminate")
}

/// App start/shutdown wiring: the non-UI half of `LyraStudioApp.swift` (its AppDelegate) for the Windows host.
///
/// The Mac delegate (a) starts the view model when the first window appears, (b) turns SIGTERM / SIGINT /
/// SIGHUP into a normal quit so the deck helpers are never orphaned, (c) shuts the view model down in
/// `applicationWillTerminate` (stops autopilot, the helpers, the engine), and (d) quits when the last window
/// closes. The host (the Direct2D app) calls the matching members:
///
///   let lifecycle = StudioAppLifecycle(viewModel: model)
///   lifecycle.applicationDidFinishLaunching()      // once the window exists: start() + quit-signal handlers
///   ... message loop ...
///   lifecycle.lastWindowClosed()                   // -> quit, as `applicationShouldTerminateAfterLastWindowClosed`
///   lifecycle.applicationWillTerminate()           // before the process exits: notification + shutdown()
///
/// The host sets `StudioAppLifecycle.quitHandler` to the call that ends its message loop (PostQuitMessage);
/// a console Ctrl+C / Ctrl+Break / window close / logoff / shutdown event calls it on the main queue, so the
/// host's message loop must also drain the main dispatch queue (or `RunLoop.main`).
@MainActor
public final class StudioAppLifecycle {
    public let viewModel: StudioViewModel
    private var terminated = false
    #if os(Windows)
    private var handlerInstalled = false
    #endif
    /// Signalled when `applicationWillTerminate()` has finished; the console control handler waits on it, because
    /// Windows ends the process as soon as that handler returns.
    nonisolated(unsafe) static let shutdownFinished = DispatchSemaphore(value: 0)

    /// Ends the host's message loop. Set by the host; the dev hooks (showcase "quit when done") use it too.
    public nonisolated(unsafe) static var quitHandler: (@MainActor () -> Void)?

    /// Asks the host to quit (what `NSApp.terminate(nil)` did).
    public static func requestQuit() {
        if let quitHandler { quitHandler() } else { exit(0) }
    }

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    /// The first window is up: start the engine, the IPC servers and the helpers; route quit signals.
    public func applicationDidFinishLaunching() {
        installTerminationSignalHandlers()
        viewModel.start()
        // `LyraStudioApp`'s `.onAppear` does both: the header strip follows the status line, and (after a moment) the
        // one-time tip for users upgrading past the AI DJ merge is shown.
        viewModel.startHeaderStatus()
    }

    /// `applicationShouldTerminateAfterLastWindowClosed` returned true on the Mac.
    public func lastWindowClosed() {
        Self.requestQuit()
    }

    /// The process is about to exit: shut everything down synchronously (zero orphaned helpers). Idempotent.
    public func applicationWillTerminate() {
        guard !terminated else { return }
        terminated = true
        NotificationCenter.default.post(name: .lyraWillTerminate, object: nil)
        viewModel.shutdown()
        Self.shutdownFinished.signal()
    }

    // MARK: Termination signals

    /// Ctrl+C, Ctrl+Break, closing the console, logoff and shutdown go through a normal quit (so
    /// `applicationWillTerminate` runs) instead of killing the process with helpers still running.
    private func installTerminationSignalHandlers() {
        #if os(Windows)
        guard !handlerInstalled else { return }
        handlerInstalled = true
        SetConsoleCtrlHandler({ _ in
            // Runs on a thread the system creates; hop to the main queue.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { StudioAppLifecycle.requestQuit() }
            }
            // Windows terminates the process once this handler returns (close / logoff / shutdown events): hold it
            // until the shutdown has finished, for at most 4 s (the system's own patience is about 5 s).
            _ = StudioAppLifecycle.shutdownFinished.wait(timeout: .now() + 4)
            return true
        }, true)
        #endif
    }
}
