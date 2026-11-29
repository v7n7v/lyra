import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel
import LyraWinConsole
#if os(Windows)
import WinSDK
#endif

// Lyra for Windows: the app executable. Builds the model, the console window, and runs the Win32 loop.
//
// Flags (for self-checks; a normal launch needs none):
//   --screenshot PATH   draw the console once to a PNG (offscreen render of the same tree) and exit
//   --seconds N         run N seconds with live frames, print frame time and CPU use, then exit
//   --settle S          with --seconds: skip the first S seconds (loading, analysis) before measuring
//   --isolated          use a throwaway data folder (settings, queue, cues) and the Advanced console; no deck helpers
//   --lite              with --isolated: the Lite console
//   --audio             with --isolated: start the audio output (meters move)
//   --size WxH          window size in dp (default 1440x900)
//   --crate STATE       collapsed | browse | full
//   --compact           Compact Layout on
//   --load-a PATH --load-b PATH   load local audio files on the decks; --play-a / --play-b start them
//   --crossfader V      -1...1
//   --autopilot A,B     with --isolated --audio: queue these audio files, switch Autopilot on and ask for the mix; prints
//                       `lyra: autopilot ...` lines (phase changes, "transition started", "decks swapped") so a run proves the
//                       Autopilot timer (RunLoop.main) ticks inside the Win32 loop
//   --wait MS           let the app run this long before the screenshot (loading and analysis)
//   --popup NAME        open a menu or popover before the screenshot: more, routing, aidj, curve, effect, effect-xy, bpm

struct Arguments {
    let raw = Array(CommandLine.arguments.dropFirst())
    func value(_ name: String) -> String? {
        guard let i = raw.firstIndex(of: name), i + 1 < raw.count else { return nil }
        return raw[i + 1]
    }
    func flag(_ name: String) -> Bool { raw.contains(name) }
}

/// One Lyra at a time: the engine, the IPC sockets and the settings file are not meant to be shared. A second
/// launch brings the first window forward and exits (the Mac does the same through LaunchServices).
func claimSingleInstance() -> Bool {
    #if os(Windows)
    let handle = "Local\\Lyra.Console.SingleInstance".withCString(encodedAs: UTF16.self) { CreateMutexW(nil, true, $0) }
    if handle != nil, GetLastError() == DWORD(ERROR_ALREADY_EXISTS) {
        // The first instance may still be opening its window (the mutex is taken before the window exists): look for
        // it for a few seconds, by window class and title so an unrelated window called "Lyra" is never touched.
        for _ in 0..<30 {
            let hwnd = "LyraWinUIWindow".withCString(encodedAs: UTF16.self) { cls in
                "Lyra".withCString(encodedAs: UTF16.self) { FindWindowW(cls, $0) }
            }
            if let hwnd {
                if IsIconic(hwnd) { ShowWindow(hwnd, SW_RESTORE) } else if !IsWindowVisible(hwnd) { ShowWindow(hwnd, SW_SHOW) }
                var pid: DWORD = 0
                GetWindowThreadProcessId(hwnd, &pid)
                AllowSetForegroundWindow(pid)
                if !SetForegroundWindow(hwnd) { FlashWindow(hwnd, true) }   // foreground lock: at least flash it
                break
            }
            Sleep(100)
        }
        return false
    }
    #endif
    return true
}

attachParentConsole()   // windowed subsystem: reconnect stdout/stderr to the launching shell, if any
MainActor.assumeIsolated {
    let args = Arguments()
    let isolated = args.flag("--isolated")
    let screenshot = args.value("--screenshot")
    if !isolated, screenshot == nil, !claimSingleInstance() { exit(0) }

    let app = Application.shared
    let model: StudioViewModel
    if isolated {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-console-\(ProcessInfo.processInfo.processIdentifier)")
        model = StudioViewModel(environment: .isolated(directory: dir, startsAudioOutput: args.flag("--audio")))
        model.updateSettings {
            $0.interfaceModeChosen = true
            $0.interfaceMode = args.flag("--lite") ? .lite : .advanced
        }
    } else {
        model = StudioViewModel()
    }
    if let c = args.value("--crate") {
        model.crateBrowseState = c == "browse" ? .browse : (c == "full" ? .full : .collapsed)
    }
    if args.flag("--compact") { model.isCompactMode = true }

    var width = 1440.0, height = 900.0
    if let s = args.value("--size")?.split(separator: "x"), s.count == 2, let w = Double(s[0]), let h = Double(s[1]) { width = w; height = h }

    let lifecycle = StudioAppLifecycle(viewModel: model)
    StudioAppLifecycle.quitHandler = { Application.shared.quit() }
    guard let window = Window(graphics: app.graphics, title: "Lyra", size: Size(width, height)) else {
        print("Lyra: could not create the window"); exit(1)
    }
    let console = ConsoleRootView(model: model)
    window.rootView.addSubview(console)
    console.frame = window.rootView.bounds
    console.attach(to: window)
    window.onClose = {
        lifecycle.lastWindowClosed()
        return true
    }
    // Logoff / shutdown / restart: finalise the recording and save the stores before Windows ends the process.
    window.onEndSession = { lifecycle.applicationWillTerminate() }
    lifecycle.applicationDidFinishLaunching()
    // The model starts after the window exists; its first state arrives a turn later.
    model.applyConsoleLaunchState()
    if let c = args.value("--crate") {
        model.crateBrowseState = c == "browse" ? .browse : (c == "full" ? .full : .collapsed)
    }
    if let a = args.value("--load-a") { model.loadLocalFile(deck: .a, url: URL(fileURLWithPath: a), autoPlay: args.flag("--play-a")) }
    if let b = args.value("--load-b") { model.loadLocalFile(deck: .b, url: URL(fileURLWithPath: b), autoPlay: args.flag("--play-b")) }
    if let x = args.value("--crossfader").flatMap(Float.init) { model.updateMasterParams { $0.crossfader = x } }
    var autopilotLog: AutopilotRunLog?
    if let list = args.value("--autopilot") {
        autopilotLog = AutopilotRunLog(model: model, paths: list.split(separator: ",").map(String.init))
    }
    window.show()

    if let path = screenshot {
        let wait = args.value("--wait").flatMap(Double.init) ?? 400
        let deadline = Date().addingTimeInterval(wait / 1000)
        repeat { app.pump(timeoutMilliseconds: 20) } while Date() < deadline
        console.syncNow()
        if let name = args.value("--popup") { console.debugOpenPopup(name) }
        window.renderFrame()
        for _ in 0..<5 { app.pump(timeoutMilliseconds: 10) }
        console.frame = window.rootView.bounds
        window.renderFrame()
        if let bmp = window.renderToBitmap(), bmp.savePNG(path) {
            print("screenshot written to \(path)")
            lifecycle.applicationWillTerminate()
            exit(0)
        }
        print("screenshot failed")
        lifecycle.applicationWillTerminate()
        exit(2)
    }

    if let seconds = args.value("--seconds").flatMap(Double.init) {
        var started = false
        var startWall = 0.0, startCPU = 0.0, startStatic = 0
        let settle = args.value("--settle").flatMap(Double.init) ?? 0
        let launched = monotonicSeconds()
        let inner = window.onFrame
        window.onFrame = { dt in
            inner?(dt)
            // `--settle S` skips the first S seconds (loading and analysis) so the numbers are the steady state.
            if monotonicSeconds() - launched < settle { return }
            if !started {
                started = true
                startWall = monotonicSeconds()
                startCPU = processCPUSeconds()
                startStatic = window.staticRenderCount
                window.resetStats()
            }
            let wall = monotonicSeconds() - startWall
            if wall >= seconds {
                let cpu = processCPUSeconds() - startCPU
                let s = window.stats
                print(String(format: "lyra: %.1fs, %d frames, %.1f fps (avg interval %.2f ms, static re-renders %d)", wall, s.frames,
                             s.framesPerSecond, s.averageIntervalMilliseconds, window.staticRenderCount - startStatic))
                print(String(format: "lyra: avg CPU frame time %.3f ms (max %.3f ms), process CPU %.1f%% of one core, device: %@",
                             s.averageDrawMilliseconds, s.maxDrawSeconds * 1000, cpu / wall * 100, app.graphics.isWARP ? "WARP" : "hardware"))
                if let log = autopilotLog { print(log.summary) }
                Application.shared.quit()
            }
        }
        // Keep frames flowing for the measurement even when nothing animates.
        console.keepFramesFlowing = true
    }

    app.run()
    lifecycle.applicationWillTerminate()
}

/// `--autopilot A,B`: drives Autopilot between two files through the view model and records what it did.
@MainActor
final class AutopilotRunLog {
    private let model: StudioViewModel
    private var cancellable: AnyCancellable?
    private var skipTimer: Timer?
    private var heartbeatTimer: Timer?
    private(set) var phases: [String] = []
    private(set) var transitions = 0
    private var skipsSent = 0
    private var lastSkip = 0.0
    private let started = monotonicSeconds()

    init(model: StudioViewModel, paths: [String]) {
        self.model = model
        model.updateAutopilotSettings { $0.style = .crossfade; $0.preferredLengthBeats = 8 }
        model.queue.append(paths.enumerated().map { index, path in
            QueueItem(source: .local(path: path), title: "autopilot test \(index + 1)", artist: "lyra")
        })
        cancellable = model.autopilot.$phase.sink { [weak self] phase in
            MainActor.assumeIsolated { self?.note(phase) }
        }
        model.toggleAutopilot()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { print(self.heartbeat()) } }
        }
        // Ask for the mix as soon as the next track is ready (what the Skip button does), a few times if needed.
        skipTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Once, when the next track is on the idle deck: each Skip re-plans the mix a phrase ahead, so asking
                // again and again would keep pushing it out. A second ask only if the first one got lost.
                guard let self, self.transitions == 0, self.skipsSent < 3 else { return }
                let loaded = self.model.deckA.track != nil && self.model.deckB.track != nil
                guard loaded, monotonicSeconds() - self.lastSkip > 15 else { return }
                self.lastSkip = monotonicSeconds()
                self.skipsSent += 1
                self.model.skipAutopilot()
            }
        }
    }

    /// One line of what the model shows (every few seconds): which tracks are where, and the status line.
    func heartbeat() -> String {
        func deck(_ d: DeckUIState) -> String { "\(d.track?.title ?? "-")/\(d.isPlaying ? "playing" : "stopped")" }
        return "lyra: autopilot state \(String(describing: model.autopilot.phase)) A=\(deck(model.deckA)) B=\(deck(model.deckB)) status=\(model.statusMessage)"
    }

    private func note(_ phase: AutopilotPhase) {
        let name = String(describing: phase).split(separator: "(").first.map(String.init) ?? "?"
        guard phases.last != name else { return }
        phases.append(name)
        if name == "transitioning" { transitions += 1 }
        print(String(format: "lyra: autopilot %.1fs -> %@", monotonicSeconds() - started, name))
    }

    var summary: String {
        "lyra: autopilot phases=\(phases.joined(separator: ",")) transitions=\(transitions) skips=\(skipsSent) " +
            "decks: A playing=\(model.deckA.isPlaying) B playing=\(model.deckB.isPlaying)"
    }
}
