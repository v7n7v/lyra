import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// The console's top bar: Lyra, one AI DJ key, what is happening now, the volume and the ⋯ menu. Recording and casting
// show here only while they run; they start from the ⋯ menu. LIGHT RULE: light stays inside the LED lens and the lit
// legend. Nothing here redraws per frame: the meter is drawn by the render server, the rest changes when its text does.

@MainActor
struct ConsoleTopBar: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                LyraMark(size: 26)
                Text("Lyra")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
            }
            .fixedSize()
            .padding(.trailing, 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Lyra")

            AIDJKey(viewModel: viewModel, merge: viewModel.aiDJMerge)
            ConsoleStatusLine(viewModel: viewModel, status: viewModel.headerStatus, merge: viewModel.aiDJMerge,
                              session: viewModel.aiDJSession)
                .frame(maxWidth: .infinity, alignment: .leading)
            if viewModel.isRecording {
                RecordingKey(viewModel: viewModel, telemetry: viewModel.telemetry)
            }
            MasterVolume(viewModel: viewModel)
            MoreMenu(viewModel: viewModel, castManager: viewModel.castManager)
        }
        .padding(.horizontal, 14)
        .frame(height: CGFloat(OneConsoleLayout.topBarHeight))
        .hardwarePanel(tint: nil, cornerRadius: 16, glowIntensity: 0.08)
    }
}

// MARK: - The AI DJ key

/// The one AI DJ button. A click turns it on (with the stored setup) or off; the sliders at its right end, or a
/// right-click, open the setup.
@MainActor
struct AIDJKey: View {
    @ObservedObject var viewModel: StudioViewModel
    /// The status store: the key redraws when the AI DJ's status changes.
    @ObservedObject var merge: AIDJMergeState
    @State private var showSetup = false

    private static let size = CGSize(width: 148, height: 38)

    var body: some View {
        let display = viewModel.aiDJKeyDisplay
        Button { viewModel.toggleAIDJ() } label: {
            HStack(spacing: 9) {
                HardwareLED(color: AIDJKeyLook.color(display.tone), isOn: display.tone != .off, width: 10, height: 10)
                    .frame(width: 10, height: 10)
                Text("AI DJ")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.95))
                Spacer(minLength: 0)
                // Only a picture: the button for it lies on top (a button inside a button's label takes no clicks).
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            .padding(.horizontal, 13)
            .offset(y: -1.5)
            .frame(width: Self.size.width, height: Self.size.height)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: display.isOn ? .latched : .rest, metrics: .small)
        .help(display.isOn ? "Turn the AI DJ off. The songs on the decks keep playing."
                           : "The AI DJ picks songs and mixes them for you. Click to start.")
        .overlay(alignment: .trailing) {
            Button { showSetup.toggle() } label: {
                Color.clear.frame(width: 40, height: Self.size.height).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("What the AI DJ plays and how it mixes")
            .accessibilityLabel("AI DJ setup")
        }
        .contextMenu {
            Button(display.isOn ? "Turn AI DJ off" : "Turn AI DJ on") { viewModel.toggleAIDJ() }
            Button("AI DJ setup…") { showSetup = true }
        }
        .popover(isPresented: $showSetup, arrowEdge: .bottom) {
            AIDJSetupPanel(viewModel: viewModel, dismiss: { showSetup = false }, initialTab: display.isOn ? .live : .setup)
        }
        .onChange(of: showSetup) { _, isOpen in if isOpen { viewModel.checkAIDJConnection() } }
        .task {
            viewModel.checkAIDJConnection()
            #if DEBUG || LYRA_DEV_HOOKS
            if ConsoleQAHooks.opensAIDJSetup {
                try? await Task.sleep(for: .seconds(3))
                showSetup = true
            }
            #endif
        }
        .accessibilityLabel("AI DJ")
        .accessibilityValue(display.isOn ? "on, \(display.detail)" : "off")
        .accessibilityAction(named: "Open AI DJ setup") { showSetup = true }
        .tutorialAnchor(.aiDJKey)
        .tutorialAnchor(.aiDJHeaderKey)
        .tutorialAnchor(.autopilotRow)
    }
}

// MARK: - What is happening now

/// One line beside the AI DJ key: a song waiting for your decision, a short message, what the AI DJ does next, or how to
/// begin. Empty when there is nothing to say.
@MainActor
struct ConsoleStatusLine: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var status: HeaderStatusModel
    @ObservedObject var merge: AIDJMergeState
    @ObservedObject var session: AIDJSessionController

    private var decision: AIDJStripModel.Decision {
        AIDJStripModel(phase: session.phase, statusLine: session.statusLine, notes: session.notes,
                       proposals: session.proposals, swappingVideoID: session.swappingVideoID,
                       swapOptions: session.swapOptions, coPilotCountdown: session.coPilotCountdown,
                       isCoPilot: session.isCoPilot, isQueueDriven: session.isQueueDriven).decision
    }

    private var text: String? {
        if let running = viewModel.activeStuntLabel { return Self.plainMove(running) }
        if let message = status.message { return message }
        let display = viewModel.aiDJKeyDisplay
        if display.isOn { return display.detail }
        let isEmpty = DeckID.allCases.allSatisfy { (viewModel.deckState($0).track?.source ?? .empty) == .empty }
        return isEmpty ? "Press A or B on a song to play it" : nil
    }

    var body: some View {
        HStack(spacing: 10) {
            if decision != .none {
                AIDJDecisionView(session: session, decision: decision)
            } else {
                if let text {
                    Text(text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(text)
                }
                if viewModel.aiDJKeyDisplay.isOn {
                    FlatTextButton(title: "Skip", symbol: "forward.fill", help: "Mix into the next song now") { viewModel.skipAIDJ() }
                        .tutorialAnchor(.aiDJSkip)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .tutorialAnchor(.headerStatusStrip)
        .popover(isPresented: Binding(get: { status.updateTip != nil }, set: { if !$0 { viewModel.dismissConsoleTip() } }),
                 arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("What moved").font(.system(size: 14, weight: .semibold))
                Text(status.updateTip ?? "")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Got it") { viewModel.dismissConsoleTip() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(width: 340)
        }
    }

    /// "ECHO • DECK A" → "Echo on deck A".
    private static func plainMove(_ label: String) -> String {
        guard let move = MixerMove.allCases.first(where: { label.contains($0.marker) }),
              let deck = MixerMove.runningDeck(in: label) else { return label }
        return "\(move.title) on deck \(deck.rawValue)"
    }
}

/// A song the AI DJ proposes in co-pilot mode: approve it, swap it for another, or drop it, before the countdown ends.
@MainActor
private struct AIDJDecisionView: View {
    @ObservedObject var session: AIDJSessionController
    let decision: AIDJStripModel.Decision

    var body: some View {
        HStack(spacing: 6) {
            switch decision {
            case .none:
                EmptyView()
            case .proposal(let song):
                Text(song.artist.isEmpty ? "Next: \(song.title)" : "Next: \(song.title), \(song.artist)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(song.artist.isEmpty ? song.title : "\(song.title), \(song.artist)")
                countdown(song.countdownSeconds)
                Button { session.approve(song.videoID) } label: {
                    Label("Approve", systemImage: "checkmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(FlatButtonStyle(isOn: true, prominent: true))
                .help("Play this song next")
                .fixedSize()
                FlatTextButton(title: "Swap", symbol: "arrow.triangle.2.circlepath", help: "See three other songs") {
                    session.requestSwap(song.videoID)
                }
                FlatTextButton(title: "Remove", symbol: "xmark", help: "Drop this song and pick another") {
                    session.remove(song.videoID)
                }
            case .swapping(_, let options, let seconds):
                Text(options.isEmpty ? "Finding other songs…" : "Play instead:")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .fixedSize()
                countdown(seconds)
                ForEach(options) { option in
                    Button { session.chooseSwap(option.id) } label: {
                        Text(option.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 9)
                            .frame(maxWidth: 150, minHeight: 26, maxHeight: 26)
                    }
                    .buttonStyle(FlatButtonStyle(isOn: true))
                    .help(option.artist.isEmpty ? option.title : "\(option.title), \(option.artist)")
                }
                FlatIconButton(symbol: "xmark", help: "Keep the first song") { session.cancelSwap() }
            }
        }
    }

    @ViewBuilder
    private func countdown(_ seconds: Int?) -> some View {
        if let seconds {
            FlatTag(text: "\(seconds) s", tint: StudioPalette.amber)
                .help(session.coPilotTimeout == .playAIPick ? "At 0 the AI DJ plays its own pick" : "At 0 your own list plays")
                .accessibilityLabel("\(seconds) seconds left to decide")
        }
    }
}

// MARK: - Volume

@MainActor
private struct MasterVolume: View {
    @ObservedObject var viewModel: StudioViewModel
    /// The fader's value while it is being dragged. The view model publishes the volume only when the drag ends
    /// (publishing every tick re-renders the console), so the percent follows this instead, live.
    @State private var dragVolume: Float?

    var body: some View {
        let volume = viewModel.masterParams.masterVolume
        let percent = Int(((dragVolume ?? volume) * 100).rounded())
        HStack(spacing: 10) {
            LevelMeter(leftLevel: 0, rightLevel: 0, segmentCount: 8, accentColor: StudioPalette.ledGreen,
                       isHorizontal: false, telemetry: viewModel.telemetry)
                .frame(width: 20, height: 34)
                .accessibilityHidden(true)
            Text("Volume")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
                .fixedSize()
            HardwareLinearFader(orientation: .horizontal, value: volume, range: 0...1.25, defaultValue: 0.9,
                                enableCenterDetent: false) { value, isFinal in
                dragVolume = isFinal ? nil : value
                viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.masterVolume = value }
            }
            .frame(width: 124, height: 22)
            Text("\(percent)%")
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(percent > 100 ? StudioPalette.ledAmber : Color.white.opacity(0.88))
                .frame(width: 40, alignment: .trailing)
        }
        .help("The volume of everything you hear. Double-click the slider for 90%.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Volume, \(percent) percent")
        .tutorialAnchor(.masterVolume)
    }
}

// MARK: - Recording

/// Only while a recording runs: its time; a click stops it.
@MainActor
private struct RecordingKey: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var telemetry: TelemetryStore

    var body: some View {
        Button { viewModel.toggleRecording() } label: {
            HStack(spacing: 7) {
                HardwareLED(color: StudioPalette.ledRed, isOn: true, width: 9, height: 9).frame(width: 9, height: 9)
                Text(DeckView.format(telemetry.recordingDuration))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(StudioPalette.ledRed)
            }
            .padding(.horizontal, 12)
            .offset(y: -1.5)
            .frame(height: 38)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: .latched, metrics: .small)
        .fixedSize()
        .help("Recording the mix. Click to stop and save it.")
        .accessibilityLabel("Stop recording")
    }
}

// MARK: - The ⋯ menu

/// Record, Cast, speakers and headphones, Settings and Learn Lyra. The menu button lights while the mix is cast.
@MainActor
private struct MoreMenu: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var castManager: GoogleCastManager
    @State private var showOutputs = false
    @State private var showCast = false

    var body: some View {
        let isCasting = castManager.activeDevice != nil
        Menu {
            // The main menu owns the keys (⌘R, ⌘,): here they are only text, so each runs once.
            Button((viewModel.isRecording ? "Stop recording" : "Record the mix") + "   ⌘R") { viewModel.toggleRecording() }
            Button(isCasting ? "Casting…" : "Cast to a speaker or TV…") { open { showCast = true } }
            Button("Speakers and headphones…") { open { showOutputs = true } }
            Divider()
            Button("Settings…   ⌘,") { viewModel.openSettings() }
            Button("Learn Lyra…") { TutorialEntry.openPicker(viewModel) }
        } label: {
            Image(systemName: isCasting ? "tv.and.hifispeaker.fill" : "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isCasting ? StudioPalette.ledGreen : Color.white.opacity(0.8))
                .frame(width: 38, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatButtonStyle(isOn: false))
        .fixedSize()
        .help(isCasting ? "Casting the mix. Record, cast, speakers and headphones, settings and lessons." : "Record, cast, speakers and headphones, settings and lessons")
        .accessibilityLabel("More")
        .accessibilityValue(isCasting ? "Casting" : "")
        .popover(isPresented: $showOutputs, arrowEdge: .bottom) { SoundPanel(viewModel: viewModel) }
        .popover(isPresented: $showCast, arrowEdge: .bottom) { GoogleCastPopover(viewModel: viewModel) }
        .tutorialAnchor(.headerMenu)
        .tutorialAnchor(.recordButton)
        .tutorialAnchor(.routingButton)
        .tutorialAnchor(.settingsButton)
        .tutorialAnchor(.learnButton)
    }

    /// Lets the menu finish closing before a panel opens on the same button.
    private func open(_ panel: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { panel() }
    }
}
