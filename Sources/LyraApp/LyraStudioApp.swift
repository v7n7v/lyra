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
    private var unseenTimer: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) { stayOutOfSightIfRequested() }

    /// LYRA_QA_UNSEEN=1 keeps a test run out of the way of whoever works at this Mac: no Dock icon, and windows that can't
    /// be seen or clicked. Pictures of them and made-up events work as usual.
    private func stayOutOfSightIfRequested() {
        guard ProcessInfo.processInfo.environment["LYRA_QA_UNSEEN"] == "1" else { return }
        NSApp.setActivationPolicy(.accessory)
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                for window in NSApp.windows where window.alphaValue > 0.01 {
                    window.alphaValue = 0.005
                    window.ignoresMouseEvents = true
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        unseenTimer = timer
    }

    /// Debug-only hook: LYRA_SNAPSHOT_DIR=<dir> writes a PNG of the main window every 2 s, and one of each sheet or
    /// popover over it (self-rendered, so no Screen Recording permission needed).
    private func startSnapshotHookIfRequested() {
        // LYRA_WINDOW_SIZE=<w>x<h> sizes the main window (layout QA at small sizes).
        if let size = ProcessInfo.processInfo.environment["LYRA_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Double($0) }),
           size.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    if let window = NSApp.windows.first(where: { $0.isVisible && $0.alphaValue > 0 }) {
                        var frame = window.frame
                        frame.size = NSSize(width: size[0], height: size[1])
                        window.setFrame(frame, display: true)
                    }
                }
            }
        }
        guard let dir = ProcessInfo.processInfo.environment["LYRA_SNAPSHOT_DIR"] else { return }
        ConsoleQAHooks.keepMoving()
        var index = 0
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                let windows = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 && $0.contentView != nil }
                for (offset, window) in windows.enumerated() {
                    guard let view = window.contentView?.superview ?? window.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    ConsoleQAHooks.catchUp(view)
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let name = String(format: "snap-%03d", index) + (offset == 0 ? ".png" : "-over\(offset).png")
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                }
                if !windows.isEmpty { index += 1 }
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
            ZStack {
                MainConsoleView(viewModel: viewModel)
                // Learn Lyra: the tour, offered once on a new install.
                TutorialTourOfferHost(viewModel: viewModel)
            }
            // The Learn Lyra lesson list (a sheet) lives here, above the console.
            .tutorialPicker(viewModel: viewModel)
            .preferredColorScheme(.dark)
            .onAppear {
                appDelegate.viewModel = viewModel
                viewModel.start()
                viewModel.startHeaderStatus()
                viewModel.welcomeIfNew()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1520, height: 940)
        .commands { ConsoleCommands(viewModel: viewModel) }
    }
}

// MARK: - Menus

/// The menu bar. Everything that has a ⌘ key is here, so it can be found; the plain keys (Space, the crossfader, Esc, the
/// sound pads) belong to the console itself (`ConsoleShortcutButtons`).
private struct ConsoleCommands: Commands {
    @ObservedObject var viewModel: StudioViewModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { viewModel.openSettings() }
                .keyboardShortcut(ConsoleKeyTable.settings.keyEquivalent, modifiers: [.command])
        }
        // In place of New Window: a second window would show the same decks twice.
        CommandGroup(replacing: .newItem) {
            Button("Add Music…") { viewModel.chooseMusicToAdd() }
                .keyboardShortcut("o", modifiers: [.command])
            Button(viewModel.isRecording ? "Stop Recording" : "Record the Mix") { viewModel.toggleRecording() }
                .keyboardShortcut(ConsoleKeyTable.recording.keyEquivalent, modifiers: [.command])
        }
        CommandGroup(replacing: .help) {
            Button("Learn Lyra…") { TutorialEntry.openPicker(viewModel) }
            Button("Watch the Tour") { TutorialEntry.startTour(viewModel) }
            Divider()
            // For when a streaming site needs a look: a sign-in, a notice, a song it refuses to play.
            Toggle("Show Deck A\u{2019}s Web Page", isOn: webPage(.a))
            Toggle("Show Deck B\u{2019}s Web Page", isOn: webPage(.b))
        }
        CommandMenu("Songs") {
            Button("Search Songs") { viewModel.openCrateSearch() }
                .keyboardShortcut(ConsoleKeyTable.crateFind.keyEquivalent, modifiers: [.command])
            Button(viewModel.isListBig ? "Show Decks" : "Bigger List") { viewModel.setListBig(!viewModel.isListBig) }
                .keyboardShortcut(ConsoleKeyTable.library.keyEquivalent, modifiers: [.command])
            Divider()
            Button("Put Up Next in a Good Order") { Task { await viewModel.putUpNextInOrder() } }
                .disabled(viewModel.queue.upcoming.count < 2)
            Divider()
            Button("Open YouTube Music") { viewModel.selectCrateSource(.streaming(.youtubeMusic)) }
        }
        CommandMenu("Deck A") { deckItems(.a) }
        CommandMenu("Deck B") { deckItems(.b) }
        CommandMenu("Mix") {
            Button(viewModel.isAutoTransitioning ? "Stop the Mix" : "Mix Now") { viewModel.pressMixNow() }
                .keyboardShortcut(ConsoleKeyTable.mixNow.keyEquivalent, modifiers: [.command, .shift])
                .disabled(!viewModel.mixNowAvailable && !viewModel.isAutoTransitioning)
            Button("Move the Crossfader to A") { viewModel.nudgeCrossfader(delta: -0.08) }
            Button("Move the Crossfader to B") { viewModel.nudgeCrossfader(delta: 0.08) }
            Divider()
            Button(ConsoleWords.aiDJKey(isOn: viewModel.aiDJKeyDisplay.isOn)) { viewModel.toggleAIDJ() }
                .keyboardShortcut(ConsoleKeyTable.autopilot.keyEquivalent, modifiers: [.command, .shift])
            Button("Skip to the Next Song") { viewModel.skipAIDJ() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                .disabled(!viewModel.aiDJKeyDisplay.isOn)
            Divider()
            Button("Next Color Theme") { viewModel.cycleColorTheme() }
        }
    }

    @ViewBuilder
    private func deckItems(_ deck: DeckID) -> some View {
        Button("Play / Pause") { viewModel.togglePlayPause(deck) }
        Button("Back to Spot 1") { viewModel.cueReturn(deck) }
        Button("Tap the Beat") { viewModel.tapBPM(deck) }
        Divider()
        Button("Drop") { viewModel.triggerBassDrop(deck) }
        Button("Echo") { viewModel.triggerEchoFreeze(deck) }
        Button("Brake") { viewModel.triggerVinylBrake(deck) }
        Divider()
        Button(ConsoleWords.MixPlace.start.menuTitle) { viewModel.setMixPointHere(deck, .mixIn) }
        Button(ConsoleWords.MixPlace.leave.menuTitle) { viewModel.setMixPointHere(deck, .mixOut) }
        Button(ConsoleWords.MixPlace.automatic.menuTitle) { viewModel.clearMixPoints(deck) }
    }

    private func webPage(_ deck: DeckID) -> Binding<Bool> {
        Binding(get: { viewModel.deckState(deck).isShowingAgentWindow }, set: { _ in viewModel.toggleAgentWindow(deck) })
    }
}
