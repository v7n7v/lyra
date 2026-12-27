import SwiftUI
import LyraCore

// The AI DJ's options, as three questions: what should it play, how long should a mix last, what happens when your songs
// run out. The rest (the way of mixing, the songs' speed, the energy) is folded under "More about mixing". The Options
// button beside the AI DJ key opens it. While the AI DJ runs, a first tab shows what it is doing.
//
// Flat controls only; the one light is the status LED. Edits apply as you make them (they are stored settings), and the
// button at the top starts or stops the AI DJ, like the key.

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
    /// The scrolling part's own height: the popover grows with what is unfolded.
    @State private var bodyHeight: CGFloat = 320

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
                    FlatTab(title: "Now", isOn: tab == .live) { tab = .live }
                    FlatTab(title: "Options", isOn: tab == .setup) { tab = .setup }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            separator

            ScrollViewReader { scroller in
                ScrollView {
                    Group {
                        if tab == .live && session.isActive {
                            AIDJPanelView(viewModel: viewModel, session: session, showsTitle: false, inset: 0)
                        } else {
                            setupBody { unfolded in
                                guard unfolded else { return }
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(60))   // laid out by then
                                    scroller.scrollTo(Self.bodyID, anchor: .bottom)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(Self.bodyID)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
                }
                .scrollIndicators(.automatic)
                .frame(height: min(max(bodyHeight, 80), Self.maxBodyHeight))
            }

            separator

            AIDJConnectionLine(viewModel: viewModel) {
                dismiss()
                viewModel.openSettings(.aiDJ)
            }
            .padding(12)
        }
        .frame(width: Self.width)
        .background(StudioPalette.obsidian)
        .onChange(of: session.isActive) { _, active in if !active { tab = .setup } }
        .task { viewModel.checkAIDJConnection() }
    }

    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }

    // MARK: Header

    private var display: AIDJKeyDisplay { viewModel.aiDJKeyDisplay }

    private var header: some View {
        let display = display, light = viewModel.aiDJLight
        return HStack(alignment: .center, spacing: 10) {
            AIDJStatusLED(color: AIDJKeyLook.color(light), lit: light != .off, size: 10)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text("AI DJ")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                Text(display.isOn ? viewModel.aiDJNow : ConsoleWords.aiDJSummary(viewModel.aiDJSetup))
                    .font(.system(size: 12))
                    .foregroundStyle(light == .off || light == .green ? Color.white.opacity(0.62) : AIDJKeyLook.color(light))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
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
                Text(ConsoleWords.aiDJKey(isOn: isOn)).font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
        }
        .buttonStyle(FlatButtonStyle(isOn: false, prominent: !isOn))
        .hint(ConsoleHints.aiDJ(isOn: isOn, picksSongs: viewModel.aiDJSetup.source == .pickForMe))
    }

    // MARK: Setup

    private static let bodyID = "body"

    private func setupBody(moreUnfolded: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            AIDJWhatToPlaySection(viewModel: viewModel)
            if viewModel.isAIDJOn, viewModel.aiDJSetup.source == .pickForMe {
                AIDJSetupCaption("The kind of music and the choices under it count from the next start.")
            }
            AIDJMixLengthSection(viewModel: viewModel)
            AIDJQueueEndSection(viewModel: viewModel, merge: merge, session: session)
            AIDJMoreMixingSection(viewModel: viewModel, unfolded: moreUnfolded)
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
