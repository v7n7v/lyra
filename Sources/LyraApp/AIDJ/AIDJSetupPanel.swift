import SwiftUI
import LyraCore

// Overhaul ownership: U1 (wave 2). The AI DJ setup panel (plan §3 Controls): What to play (My queue / Pick for me:
// genre, vibe, length, era, mode), Mixing (style, blend length, tempo handling, glide, energy), When the queue ends
// (keep going / stop) and the connection line. Opened by the header's AI DJ key (U2) and by the mixer's AI DJ key as
// popover content. While the AI DJ runs, a second tab holds the live panel (energy curve, notes, co-pilot card), which
// the live strip's "Panel" button opens.
// FROZEN: `AIDJSetupPanel(viewModel:dismiss:)` (the `initialTab` parameter has a default, so that call still compiles).
//
// Flat controls only; the one light is the status LED. Edits apply as you make them (they are stored settings), and the
// footer button starts or ends the AI DJ from this setup, the same session the mixer's key drives.

struct AIDJSetupPanel: View {
    enum Tab: Hashable {
        case setup
        case live
    }

    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var session: AIDJSessionController
    @ObservedObject var merge: AIDJMergeState
    let dismiss: () -> Void
    @State private var tab: Tab

    init(viewModel: StudioViewModel, dismiss: @escaping () -> Void, initialTab: Tab = .setup) {
        self.viewModel = viewModel
        self.session = viewModel.aiDJSession
        self.merge = viewModel.aiDJMerge
        self.dismiss = dismiss
        _tab = State(initialValue: initialTab == .live && viewModel.aiDJSession.isActive ? .live : .setup)
    }

    static let width: CGFloat = 460
    /// The scrolling part never grows past this, so the popover fits a 840 pt window with room to spare.
    static let maxBodyHeight: CGFloat = 520

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 12)

            if session.isActive {
                FlatTabGroup {
                    FlatTab(title: "Setup", isOn: tab == .setup) { tab = .setup }
                    FlatTab(title: "Live", isOn: tab == .live) { tab = .live }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            separator

            ScrollView {
                Group {
                    if tab == .live && session.isActive {
                        AIDJPanelView(viewModel: viewModel, session: session, showsTitle: false, inset: 0)
                    } else {
                        setupBody
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: Self.maxBodyHeight)

            separator

            AIDJConnectionLine(viewModel: viewModel) {
                dismiss()
                viewModel.showSettings = true
            }
            .padding(12)
        }
        .frame(width: Self.width)
        .background(StudioPalette.obsidian)
        .tutorialAnchor(.aiDJSetup)
        .onChange(of: session.isActive) { _, active in if !active { tab = .setup } }
        .task { viewModel.checkAIDJConnection() }
    }

    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }

    // MARK: Header

    private var display: AIDJKeyDisplay { viewModel.mixerAIDJKeyDisplay }

    private var header: some View {
        let display = display
        return HStack(alignment: .center, spacing: 10) {
            AIDJStatusLED(color: AIDJKeyLook.color(display.tone), lit: display.tone != .off, size: 10)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text("AI DJ")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                Text(display.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(display.isOn ? AIDJKeyLook.color(display.tone) : Color.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            primaryAction
        }
    }

    private var primaryAction: some View {
        let isOn = viewModel.isAIDJOn
        return Button {
            if isOn {
                viewModel.setAIDJ(on: false)
            } else {
                NotificationCenter.default.post(name: .lyraAIDJSetupWillStart, object: nil)
                viewModel.setAIDJ(on: true)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "stop.fill" : "play.fill").font(.system(size: 10.5, weight: .semibold))
                Text(AIDJSetupPanelModel.primaryActionTitle(isOn: isOn)).font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false, prominent: !isOn))
        .help(isOn ? "Turn the AI DJ off. The songs on the decks keep playing." : "Start the AI DJ from this setup")
    }

    // MARK: Setup

    private var setupBody: some View {
        VStack(alignment: .leading, spacing: 20) {
            AIDJWhatToPlaySection(viewModel: viewModel)
            if let note = AIDJSetupPanelModel.runningNote(isOn: viewModel.isAIDJOn, source: viewModel.aiDJSetup.source) {
                AIDJSetupCaption(note)
            }
            AIDJMixingSection(viewModel: viewModel)
            AIDJQueueEndSection(viewModel: viewModel, merge: merge, session: session)
        }
    }
}

/// The light colours of an AI DJ key's tone, shared by the mixer key, the header key and the panel.
enum AIDJKeyLook {
    static func color(_ tone: AIDJKeyDisplay.Tone) -> Color {
        switch tone {
        case .off: return StudioPalette.ledGreen
        case .green: return StudioPalette.ledGreen
        case .amber: return StudioPalette.ledAmber
        case .red: return StudioPalette.ledRed
        }
    }
}
