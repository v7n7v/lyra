import SwiftUI
import AppKit
import GlassDeckCore
import GlassDeckDSP

/// App delegate that guarantees both GlassDeckAgent helpers are shut down
/// synchronously before the process exits — zero orphaned agents.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var viewModel: StudioViewModel?

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdown()
        viewModel = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct GlassDeckApp: App {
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
