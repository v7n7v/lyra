import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// App delegate that guarantees both LyraAgent helpers are shut down
/// synchronously before the process exits — zero orphaned agents.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var viewModel: StudioViewModel?
    private var signalSources: [DispatchSourceSignal] = []

    /// `kill`, logout and Ctrl-C deliver signals that would otherwise skip
    /// `applicationWillTerminate`; route them through a normal quit so the deck
    /// helpers are shut down too.
    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdown()
        viewModel = nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installTerminationSignalHandlers()
        #if DEBUG || LYRA_DEV_HOOKS
        startSnapshotHookIfRequested()
        #endif
    }

    #if DEBUG || LYRA_DEV_HOOKS
    private var snapshotTimer: Timer?

    /// Debug-only hook: LYRA_SNAPSHOT_DIR=<dir> writes a PNG of the main window
    /// every 2 s (self-rendered, so no Screen Recording permission needed).
    private func startSnapshotHookIfRequested() {
        // LYRA_WINDOW_SIZE=<w>x<h> sizes the main window (layout QA at small sizes).
        if let size = ProcessInfo.processInfo.environment["LYRA_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    if let window = NSApp.windows.first(where: { $0.isVisible }) {
                        var frame = window.frame
                        frame.size = NSSize(width: size[0], height: size[1])
                        window.setFrame(frame, display: true)
                    }
                }
            }
        }
        guard let dir = ProcessInfo.processInfo.environment["LYRA_SNAPSHOT_DIR"] else { return }
        var index = 0
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                      let view = window.contentView?.superview ?? window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "snap-%03d.png", index)))
                    index += 1
                }
            }
        }
    }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct LyraStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel: StudioViewModel

    init() {
        let viewModel = StudioViewModel()
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some Scene {
        WindowGroup {
            MainConsoleView(viewModel: viewModel)
                .frame(minWidth: 1320, minHeight: 820)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.viewModel = viewModel
                    viewModel.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1520, height: 940)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Studio Settings…") {
                    viewModel.showSettings = true
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            CommandMenu("Deck A") {
                Button("Play / Pause Deck A") { viewModel.togglePlayPause(.a) }
                Button("Cue Return Deck A") { viewModel.cueReturn(.a) }
                Button("Tap BPM Deck A") { viewModel.tapBPM(.a) }
                Divider()
                Button("Show / Hide Deck A Agent") { viewModel.toggleAgentWindow(.a) }
            }
            CommandMenu("Deck B") {
                Button("Play / Pause Deck B") { viewModel.togglePlayPause(.b) }
                Button("Cue Return Deck B") { viewModel.cueReturn(.b) }
                Button("Tap BPM Deck B") { viewModel.tapBPM(.b) }
                Divider()
                Button("Show / Hide Deck B Agent") { viewModel.toggleAgentWindow(.b) }
            }
            CommandMenu("Autopilot") {
                Button(viewModel.autopilotIsEnabled ? "Stop Autopilot" : "Start Autopilot") {
                    viewModel.toggleAutopilot()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Skip to Next Transition") { viewModel.skipAutopilot() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                    .disabled(!viewModel.autopilotIsEnabled)
                Divider()
                Picker("Style", selection: Binding(
                    get: { viewModel.settings.autopilot.style },
                    set: { style in viewModel.updateAutopilotSettings { $0.style = style } }
                )) {
                    Text("Classic").tag(TransitionStyle.classic)
                    Text("Variety").tag(TransitionStyle.variety)
                    Text("Smart").tag(TransitionStyle.smart)
                }
                Picker("Blend Length", selection: Binding(
                    get: { viewModel.settings.autopilot.preferredLengthBeats <= 24 ? 16.0 : 32.0 },
                    set: { beats in viewModel.updateAutopilotSettings { $0.preferredLengthBeats = beats } }
                )) {
                    Text("16 Beats").tag(16.0)
                    Text("32 Beats").tag(32.0)
                }
                Picker("Energy Arc", selection: Binding(
                    get: { viewModel.settings.autopilot.arc },
                    set: { arc in viewModel.updateAutopilotSettings { $0.arc = arc } }
                )) {
                    Text("Steady").tag(EnergyArc.steady)
                    Text("Build").tag(EnergyArc.build)
                    Text("Peak, Then Cool").tag(EnergyArc.peakThenCool)
                }
                Divider()
                Button("Show Queue") {
                    viewModel.selectedLibraryTab = .queue
                    viewModel.isLibraryExpanded = true
                }
                Button("Smart Order Queue") {
                    Task { @MainActor in
                        await viewModel.queue.smartOrder(using: viewModel.analysisService, arc: viewModel.settings.autopilot.arc)
                    }
                }
            }
            CommandMenu("Mixer") {
                Button("Nudge Crossfader Left") { viewModel.nudgeCrossfader(delta: -0.08) }
                Button("Nudge Crossfader Right") { viewModel.nudgeCrossfader(delta: 0.08) }
                Button("Smart Auto-Mix") { viewModel.triggerSmartAutoTransition() }
                Divider()
                Button(viewModel.isRecording ? "Stop Recording" : "Record Mix") {
                    viewModel.toggleRecording()
                }
                Button(viewModel.isLibraryExpanded ? "Hide Library" : "Show Library") {
                    viewModel.isLibraryExpanded.toggle()
                }
                Button("YouTube Music Sign-In Studio") {
                    viewModel.selectedLibraryTab = .youtubeMusic
                    viewModel.showFullLibrarySheet.toggle()
                }
                Button("Cycle Color Theme") {
                    viewModel.cycleColorTheme()
                }
                Divider()
                Button("Bass Drop (Deck A)") { viewModel.triggerBassDrop(.a) }
                Button("Echo Freeze (Deck A)") { viewModel.triggerEchoFreeze(.a) }
                Button("Vinyl Brake (Deck A)") { viewModel.triggerVinylBrake(.a) }
            }
        }
    }
}
