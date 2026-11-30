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
//   --event-driven      with --seconds: do not force frames while nothing moves (idle CPU as a user sees it)
//   --settle S          with --seconds: skip the first S seconds (loading, analysis) before measuring
//   --isolated          use a throwaway data folder (settings, queue, cues) and the Advanced console; no deck helpers
//   --lite              with --isolated: the Lite console
//   --audio             with --isolated: start the audio output (meters move)
//   --version           print the version embedded in the executable and exit
//   --size WxH          window size in dp (default 1440x900)
//   --source youtube|sounds   open the YouTube Music source (or the Sounds pane) in the crate
//   --crate STATE       collapsed | browse | full
//   --compact           Compact Layout on
//   --load-a PATH --load-b PATH   load local audio files on the decks; --play-a / --play-b start them
//   --crossfader V      -1...1
//   --queue A,B,...     queue these local audio files (needs --isolated)
//   --autopilot [A,B]   with --isolated --audio: switch Autopilot on. With A,B (or --queue) those files are queued; A,B also asks
//                       for the mix (like Skip), a bare --autopilot leaves the mix to Autopilot itself. Prints
//                       `lyra: autopilot ...` lines (phase timeline, transition start vs the outgoing track's end, completion, the
//                       deck on air, output underruns)
//   --exit-after-transition   with --autopilot: print the summary and quit a few seconds after the first mix completed
//   --timeout S         with --exit-after-transition: give up after S seconds (default 900) and print the summary
//   --youtube-a ID      load this YouTube Music video on deck A (with deck helpers: not --isolated) and print the helper / player /
//                       tap-source state every 5 s (summary with --seconds)
//   --wait MS           let the app run this long before the screenshot (loading and analysis)
//   --choose lite|advanced   answer the first-launch choice (a fresh data folder shows it; this picks like a click)
//   --pad-mode          both decks in Sounds pad mode (the pads show the active set's sounds)
//   --fx-on             switch deck A's effect on (the effect key's LED)
//   --popup NAME        open a menu or popover before the screenshot: more, routing, aidj, curve, effect, effect-xy, bpm

struct Arguments {
    let raw = Array(CommandLine.arguments.dropFirst())
    func value(_ name: String) -> String? {
        guard let i = raw.firstIndex(of: name), i + 1 < raw.count else { return nil }
        return raw[i + 1]
    }
    func flag(_ name: String) -> Bool { raw.contains(name) }
    /// The value after `name`, unless the next argument is another flag (`--autopilot --queue ...`).
    func optionalValue(_ name: String) -> String? { value(name).flatMap { $0.hasPrefix("--") ? nil : $0 } }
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
if CommandLine.arguments.contains("--version") {
    print("Lyra for Windows \(AppVersion.ofRunningExecutable().map(String.init(describing:)) ?? "(no version resource)")")
    exit(0)
}
MainActor.assumeIsolated {
    let args = Arguments()
    let isolated = args.flag("--isolated")
    let screenshot = args.value("--screenshot")
    if !isolated, screenshot == nil, !claimSingleInstance() { exit(0) }

    let app = Application.shared
    let model: StudioViewModel
    if isolated {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-console-\(ProcessInfo.processInfo.processIdentifier)")
        var environment = StudioEnvironment.isolated(directory: dir, startsAudioOutput: args.flag("--audio"))
        // The bundled sounds (the sandbox has none of its own): the Sounds pane shows them.
        environment.usesBundledSounds()
        model = StudioViewModel(environment: environment)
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
    console.fillsSuperview = true   // follows the window through maximize, restore and drag-resize
    window.rootView.addSubview(console)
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
    model.openCrateForBrandNewInstall()
    if let c = args.value("--crate") {
        model.crateBrowseState = c == "browse" ? .browse : (c == "full" ? .full : .collapsed)
    }
    // Answers the first-launch question like a click would (screenshots of the tour offer and the first console).
    if let mode = args.value("--choose"), model.needsInterfaceModeChoice {
        let was = model.needsInterfaceModeChoice
        model.chooseInterfaceModeAtFirstLaunch(mode == "lite" ? .lite : .advanced)
        model.interfaceModeChoiceDidChange(from: was, to: model.needsInterfaceModeChoice)
    }
    if args.flag("--pad-mode") { for deck in DeckID.allCases { model.setPadMode(deck, .sounds) } }
    if args.flag("--fx-on"), !model.deckState(.a).params.fxEnabled { model.toggleDeckEffect(.a) }
    if args.value("--source") == "youtube" { model.selectCrateSource(.streaming(.youtubeMusic)) }
    if args.value("--source") == "sounds" { model.selectCrateSource(.sounds) }
    if let a = args.value("--load-a") { model.loadLocalFile(deck: .a, url: URL(fileURLWithPath: a), autoPlay: args.flag("--play-a")) }
    if let b = args.value("--load-b") { model.loadLocalFile(deck: .b, url: URL(fileURLWithPath: b), autoPlay: args.flag("--play-b")) }
    if let x = args.value("--crossfader").flatMap(Float.init) { model.updateMasterParams { $0.crossfader = x } }
    var autopilotLog: AutopilotRunLog?
    var streamLog: StreamRunLog?
    let queued = args.optionalValue("--queue").map { $0.split(separator: ",").map(String.init) } ?? []
    if args.flag("--autopilot") {
        // `--autopilot A,B` queues the files and asks for the mix (Skip); a bare `--autopilot` leaves it to Autopilot.
        let listed = args.optionalValue("--autopilot").map { $0.split(separator: ",").map(String.init) }
        let exitAfter = args.flag("--exit-after-transition")
        autopilotLog = AutopilotRunLog(model: model, paths: listed ?? queued, promptsSkips: listed != nil, exitAfterTransition: exitAfter) {
            Application.shared.quit()
        }
        if exitAfter {
            let limit = args.value("--timeout").flatMap(Double.init) ?? 900
            _ = Timer.scheduledTimer(withTimeInterval: limit, repeats: false) { _ in
                MainActor.assumeIsolated { print("lyra: timeout after \(Int(limit)) s"); autopilotLog?.finish() }
            }
        }
    } else if !queued.isEmpty {
        model.queue.append(queued.enumerated().map { index, path in
            QueueItem(source: .local(path: path), title: "queued \(index + 1)", artist: "lyra")
        })
    }
    if let id = args.optionalValue("--youtube-a") { streamLog = StreamRunLog(model: model, videoID: id) }
    // The portable zip's update note: at most once a day, quietly. Not in self-check runs.
    if !isolated, screenshot == nil, args.value("--seconds") == nil { model.startUpdateCheck() }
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
        var finished = false
        nonisolated(unsafe) let begin: () -> Void = {
            guard !started else { return }
            started = true
            startWall = monotonicSeconds()
            startCPU = processCPUSeconds()
            startStatic = window.staticRenderCount
            window.resetStats()
        }
        nonisolated(unsafe) let finish: () -> Void = {
            guard !finished, started else { return }
            finished = true
            let wall = monotonicSeconds() - startWall
            let cpu = processCPUSeconds() - startCPU
            let s = window.stats
            print(String(format: "lyra: %.1fs, %d frames, %.1f fps (avg interval %.2f ms, static re-renders %d, region repaints %d)", wall, s.frames,
                         s.framesPerSecond, s.averageIntervalMilliseconds, window.staticRenderCount - startStatic, window.staticRegionRenderCount))
            print(String(format: "lyra: avg CPU frame time %.3f ms (max %.3f ms), process CPU %.1f%% of one core, device: %@",
                         s.averageDrawMilliseconds, s.maxDrawSeconds * 1000, cpu / wall * 100, app.graphics.isWARP ? "WARP" : "hardware"))
            if let log = autopilotLog { print(log.summary) }
            if let log = streamLog { print(log.summary); log.stop() }
            Application.shared.quit()
        }
        window.onFrame = { dt in
            inner?(dt)
            // `--settle S` skips the first S seconds (loading and analysis) so the numbers are the steady state.
            if monotonicSeconds() - launched < settle { return }
            begin()
            if monotonicSeconds() - startWall >= seconds { finish() }
        }
        if args.flag("--event-driven") {
            // No forced frames: the clock decides when the window of measurement starts and ends.
            _ = Timer.scheduledTimer(withTimeInterval: settle, repeats: false) { _ in MainActor.assumeIsolated { begin() } }
            _ = Timer.scheduledTimer(withTimeInterval: settle + seconds, repeats: false) { _ in MainActor.assumeIsolated { finish() } }
        } else {
            // Keep frames flowing for the measurement even when nothing animates.
            console.keepFramesFlowing = true
        }
    }

    app.run()
    lifecycle.applicationWillTerminate()
}

