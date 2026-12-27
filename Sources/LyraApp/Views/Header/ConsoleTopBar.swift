import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// The console's top bar: Lyra, one AI DJ key with its options, a line that says what is happening, what to do next or what
// the control under the pointer does, the volume, Help and the More menu. Recording and casting show here only while they
// run; they start from the More menu. LIGHT RULE: light stays inside the LED lens and the lit legend. Nothing here redraws
// per frame: the meter is drawn by the render server, the rest changes when its text does.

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

            HStack(spacing: 6) {
                AIDJKey(viewModel: viewModel, merge: viewModel.aiDJMerge)
                AIDJOptionsButton(viewModel: viewModel)
            }
            ConsoleStatusLine(viewModel: viewModel, status: viewModel.headerStatus, merge: viewModel.aiDJMerge,
                              session: viewModel.aiDJSession, results: viewModel.crateShell.results)
                .frame(maxWidth: .infinity, alignment: .leading)
            if viewModel.isRecording {
                RecordingKey(viewModel: viewModel, telemetry: viewModel.telemetry)
            }
            MasterVolume(viewModel: viewModel)
            HStack(spacing: 2) {
                FlatTextButton(title: "Help", symbol: "questionmark.circle") { TutorialEntry.openPicker(viewModel) }
                    .hint(ConsoleHints.help)
                    .tutorialAnchor(.learnButton)
                MoreMenu(viewModel: viewModel, castManager: viewModel.castManager)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: CGFloat(OneConsoleLayout.topBarHeight))
        .hardwarePanel(tint: nil, cornerRadius: 16, glowIntensity: 0.08)
    }
}

// MARK: - The AI DJ key

/// The one AI DJ button. It says what a press does: start the AI DJ (with the stored options) or stop it.
@MainActor
struct AIDJKey: View {
    @ObservedObject var viewModel: StudioViewModel
    /// The status store: the key redraws when the AI DJ's status changes.
    @ObservedObject var merge: AIDJMergeState

    var body: some View {
        let display = viewModel.aiDJKeyDisplay, light = viewModel.aiDJLight
        Button { viewModel.toggleAIDJ() } label: {
            HStack(spacing: 9) {
                HardwareLED(color: AIDJKeyLook.color(light), isOn: light != .off, width: 10, height: 10)
                    .frame(width: 10, height: 10)
                Text(ConsoleWords.aiDJKey(isOn: display.isOn))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
            }
            .offset(y: -1.5)
            .frame(width: 136, height: 38)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: display.isOn ? .latched : .rest, metrics: .small)
        .hint(ConsoleHints.aiDJ(isOn: display.isOn, picksSongs: viewModel.aiDJSetup.source == .pickForMe))
        .task { viewModel.checkAIDJConnection() }
        .accessibilityLabel(ConsoleWords.aiDJKey(isOn: display.isOn))
        .accessibilityValue(display.isOn ? viewModel.aiDJNow : "")
        .tutorialAnchor(.aiDJKey)
        .tutorialAnchor(.aiDJHeaderKey)
        .tutorialAnchor(.autopilotRow)
    }
}

/// What the AI DJ plays and how it mixes; while it runs, what it is doing.
@MainActor
private struct AIDJOptionsButton: View {
    @ObservedObject var viewModel: StudioViewModel
    @State private var isOpen = false

    var body: some View {
        FlatTextButton(title: "Options", symbol: "slider.horizontal.3", isOn: isOpen) { isOpen.toggle() }
            .hint(ConsoleHints.aiDJOptions)
            .tutorialAnchor(.aiDJSetup)
            .accessibilityLabel("AI DJ options")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                AIDJSetupPanel(viewModel: viewModel, dismiss: { isOpen = false },
                               initialTab: viewModel.aiDJKeyDisplay.isOn ? .live : .setup)
            }
            .onChange(of: isOpen) { _, isOpen in if isOpen { viewModel.checkAIDJConnection() } }
            .onChange(of: viewModel.tutorialShowsAIDJOptions) { _, shows in isOpen = shows }
            #if DEBUG || LYRA_DEV_HOOKS
            .task {
                guard ConsoleQAHooks.opensAIDJSetup else { return }
                try? await Task.sleep(for: .seconds(3))
                isOpen = true
            }
            #endif
    }
}

// MARK: - What is happening now

/// One line beside the AI DJ key: a song waiting for your decision, else what the control under the pointer does, what has
/// just happened, what the AI DJ does next, or the next step for you.
@MainActor
struct ConsoleStatusLine: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var status: HeaderStatusModel
    @ObservedObject var merge: AIDJMergeState
    @ObservedObject var session: AIDJSessionController
    @ObservedObject var results: CrateResultsModel
    @ObservedObject private var hints = ConsoleHintModel.shared

    private var decision: AIDJStripModel.Decision {
        AIDJStripModel(phase: session.phase, statusLine: session.statusLine, notes: session.notes,
                       proposals: session.proposals, swappingVideoID: session.swappingVideoID,
                       swapOptions: session.swapOptions, coPilotCountdown: session.coPilotCountdown,
                       isCoPilot: session.isCoPilot, isQueueDriven: session.isQueueDriven).decision
    }

    /// The explanation of the control under the pointer. What a press on it has just done goes first, for its few seconds.
    private var hint: String? {
        guard let text = hints.text, viewModel.activeStuntLabel == nil else { return nil }
        return status.message == nil || hints.enteredAt > status.postedAt ? text : nil
    }

    private var text: String? {
        if let running = viewModel.activeStuntLabel { return Self.plainMove(running) }
        if let message = status.message { return message }
        if viewModel.aiDJKeyDisplay.isOn { return viewModel.aiDJNow }
        return ConsoleWords.nextStep(a: step(.a), b: step(.b), isMixing: viewModel.isAutoTransitioning, hasSongs: hasSongs)
    }

    /// Whether there is a song to press A or B on. A service's own page and the sounds are no song list.
    private var hasSongs: Bool {
        let source = viewModel.crateShell.source
        return !results.hasRefreshed || !results.rows.isEmpty || source.streamingService != nil || source == .sounds
    }

    private func step(_ deck: DeckID) -> ConsoleWords.Deck {
        let state = viewModel.deckState(deck)
        let problem = viewModel.deckAdapterStatus[deck].flatMap { $0.staysWhilePlaying ? nil : $0.text }
        return .init(hasSong: (state.track?.source ?? .empty) != .empty, isPlaying: state.isPlaying, title: state.track?.title ?? "", problem: problem)
    }

    var body: some View {
        HStack(spacing: 10) {
            if decision != .none {
                AIDJDecisionView(session: session, decision: decision)
            } else {
                // Before the text: it must not move under the pointer when the text changes.
                if viewModel.aiDJKeyDisplay.isOn {
                    FlatTextButton(title: "Skip", symbol: "forward.fill") { viewModel.skipAIDJ() }
                        .hint(ConsoleHints.skip)
                        .tutorialAnchor(.aiDJSkip)
                }
                if let hint {
                    HStack(spacing: 7) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(StudioPalette.ledBlue)
                        line(hint, white: 0.92)
                    }
                    .accessibilityHidden(true)   // a screen reader has it from the control itself
                } else if let text {
                    line(text, white: 0.72)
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
            .background(StudioPalette.obsidian)
        }
    }

    private func line(_ text: String, white: Double) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.white.opacity(white))
            .lineLimit(2)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// "ECHO • DECK A" → "Echo on Deck A".
    private static func plainMove(_ label: String) -> String {
        guard let move = MixerMove.allCases.first(where: { label.contains($0.marker) }),
              let deck = MixerMove.runningDeck(in: label) else { return label }
        return "\(move.title) on Deck \(deck.rawValue)"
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
                    Label("Play it", systemImage: "checkmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                }
                .buttonStyle(FlatButtonStyle(isOn: true, prominent: true))
                .hint("This song plays next.")
                .fixedSize()
                FlatTextButton(title: "Show others") { session.requestSwap(song.videoID) }
                    .hint("Shows three other songs to choose from.")
                FlatTextButton(title: "Not this one") { session.remove(song.videoID) }
                    .hint("Drops this song. The AI DJ finds another one.")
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
        .hint(ConsoleHints.volume)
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
                Text("Stop \(DeckView.format(telemetry.recordingDuration))")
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
        .hint(ConsoleHints.recording)
        .accessibilityLabel("Stop recording")
    }
}

// MARK: - The More menu

/// Record, Cast, speakers and headphones, and Settings. Its name lights while the mix is cast.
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
        } label: {
            FlatMenuLabel(title: isCasting ? "Casting" : "More", symbol: isCasting ? "tv.and.hifispeaker.fill" : nil,
                          tint: isCasting ? StudioPalette.ledGreen : nil)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .hint(ConsoleHints.more(isCasting: isCasting))
        .accessibilityLabel(isCasting ? "Casting, more" : "More")
        .popover(isPresented: $showOutputs, arrowEdge: .bottom) { SoundPanel(viewModel: viewModel) }
        .popover(isPresented: $showCast, arrowEdge: .bottom) { GoogleCastPopover(viewModel: viewModel) }
        #if DEBUG || LYRA_DEV_HOOKS
        .task {
            guard ConsoleQAHooks.panel == "outputs" else { return }
            try? await Task.sleep(for: .seconds(3))
            showOutputs = true
        }
        #endif
        .tutorialAnchor(.headerMenu)
        .tutorialAnchor(.recordButton)
        .tutorialAnchor(.routingButton)
        .tutorialAnchor(.settingsButton)
    }

    /// Lets the menu finish closing before a panel opens on the same button.
    private func open(_ panel: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { panel() }
    }
}
