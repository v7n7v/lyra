import SwiftUI
import LyraCore

// AI DJ (M8): the start card (genre, vibe, length, mode) and the top-bar entry button.
// Flat controls only: text and icons on soft fills, no blur, no glow.

/// The top-bar "AI DJ" keycap, Lyra's headline feature: it sits next to the Lyra name, says "AI DJ", and carries a
/// status LED (green: the AI answers and is ready; amber: checking; red: the provider refused; off: no key yet, the
/// set would run on the ranking alone). It opens the start card while no set runs and the live panel while one
/// does, in a popover anchored to the keycap, so the console layout never changes.
struct AIDJTopBarButton: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var session: AIDJSessionController
    /// Narrow windows show the icon and the LED only.
    var compact: Bool
    @State private var showPopover = false

    init(viewModel: StudioViewModel, compact: Bool = false) {
        self.viewModel = viewModel
        self.session = viewModel.aiDJSession
        self.compact = compact
    }

    var body: some View {
        let status = viewModel.aiDJConnection
        let led = AIDJStatusLED.color(for: status)
        let lit = AIDJStatusLED.isLit(status) || session.isActive
        Button {
            showPopover.toggle()
            if showPopover { viewModel.checkAIDJConnection() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                if !compact {
                    Text(session.isActive ? "AI DJ · Live" : "AI DJ")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .tracking(0.3)
                        .lineLimit(1)
                        .fixedSize()
                }
                AIDJStatusLED(color: session.isActive ? StudioPalette.ledGreen : led, lit: lit, size: 7)
            }
            .ledLegend(session.isActive ? StudioPalette.ledGreen : led, isOn: lit && (status.isReady || session.isActive))
            .padding(.horizontal, compact ? 10 : 13)
            .frame(height: 36)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: session.isActive ? StudioPalette.ledGreen : led, isActive: lit, cornerRadius: 11)
        .help(helpText(status))
        .accessibilityLabel("AI DJ")
        .accessibilityValue(AIDJConnectionLine.headline(status, active: session.isActive))
        .task { viewModel.checkAIDJConnection() }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            AIDJPopoverContent(viewModel: viewModel, session: session, dismiss: { showPopover = false })
        }
        // The Live Strip's "Panel" button asks for the same popover (only while a set runs).
        .onReceive(NotificationCenter.default.publisher(for: .lyraOpenAIDJPanel)) { _ in
            if session.isActive { showPopover = true }
        }
    }

    private func helpText(_ status: AIDJConnectionStatus) -> String {
        if session.isActive { return "AI DJ is playing a set: open the live panel" }
        switch status {
        case .ready(let provider, _): return "AI DJ: connected to \(provider) and ready. Let Lyra pick and mix a set"
        case .checking: return "AI DJ: checking the connection to your AI provider"
        case .failed(let message): return "AI DJ: the AI provider did not answer (\(message))"
        case .notConfigured: return "AI DJ: let Lyra pick and mix a set. Add an AI key in Settings ▸ AI DJ for smarter sets"
        }
    }
}

/// A small round status LED (the console's HardwareLED lens): lit in its colour with bloom, or dark when off.
struct AIDJStatusLED: View {
    let color: Color
    let lit: Bool
    var size: CGFloat = 8

    var body: some View {
        // The console's own LED lens (bloom, spill), round at this size; the bloom draws outside the layout box.
        HardwareLED(color: color, isOn: lit, width: size, height: size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    static func color(for status: AIDJConnectionStatus) -> Color {
        switch status {
        case .ready: return StudioPalette.ledGreen
        case .checking: return StudioPalette.ledAmber
        case .failed: return StudioPalette.ledRed
        case .notConfigured: return StudioPalette.ledGreen
        }
    }

    static func isLit(_ status: AIDJConnectionStatus) -> Bool {
        if case .notConfigured = status { return false }
        return true
    }
}

/// The start card's connection line: an LED and what it means, with Retry / Open Settings when something is wrong.
struct AIDJConnectionLine: View {
    @ObservedObject var viewModel: StudioViewModel
    let openSettings: () -> Void

    var body: some View {
        let status = viewModel.aiDJConnection
        HStack(alignment: .center, spacing: 9) {
            AIDJStatusLED(color: AIDJStatusLED.color(for: status), lit: AIDJStatusLED.isLit(status), size: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(status, active: false))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(status.isReady ? StudioPalette.ledGreen : Color.white.opacity(0.88))
                if let detail = Self.detail(status) {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            switch status {
            case .failed:
                FlatTextButton(title: "Retry", symbol: "arrow.clockwise", help: "Test the connection again") {
                    viewModel.checkAIDJConnection(force: true)
                }
                FlatTextButton(title: "Settings", symbol: "gearshape", help: "Open Settings ▸ AI DJ", action: openSettings)
            case .notConfigured:
                FlatTextButton(title: "Open Settings", symbol: "gearshape", help: "Open Settings ▸ AI DJ", action: openSettings)
            case .checking, .ready:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(status.isReady ? StudioPalette.ledGreen.opacity(0.35) : Color.white.opacity(0.06), lineWidth: 0.8)
        )
    }

    static func headline(_ status: AIDJConnectionStatus, active: Bool) -> String {
        if active { return "Playing a set" }
        switch status {
        case .ready(let provider, _): return "AI connected · \(provider) · Ready"
        case .checking: return "Checking the AI connection…"
        case .failed: return "AI not connected"
        case .notConfigured: return "No AI key yet"
        }
    }

    static func detail(_ status: AIDJConnectionStatus) -> String? {
        switch status {
        case .ready(_, let model): return model.isEmpty ? "The AI DJ will plan your set and choose each transition." : "Model: \(model). The AI DJ will plan your set and choose each transition."
        case .checking: return nil
        case .failed(let message): return message + " The set can still run on the ranking alone."
        case .notConfigured: return "Runs on the ranking only. Add an AI key in Settings ▸ AI DJ for smarter sets."
        }
    }
}

/// Start card or live panel, depending on whether a set is running.
struct AIDJPopoverContent: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var session: AIDJSessionController
    let dismiss: () -> Void

    var body: some View {
        Group {
            if session.isActive {
                AIDJPanelView(viewModel: viewModel, session: session)
            } else {
                AIDJSheetView(viewModel: viewModel, dismiss: dismiss)
            }
        }
        .frame(width: 440)
        .background(StudioPalette.obsidian)
    }
}

/// A small section title.
struct AIDJSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(Color.white.opacity(0.45))
    }
}

struct AIDJSheetView: View {
    @ObservedObject var viewModel: StudioViewModel
    let dismiss: () -> Void

    @State private var genre: AIDJGenre
    @State private var mode: AIDJMode
    @State private var vibe: String
    @State private var lengthMinutes: Int
    @State private var eraBias: Double
    @State private var styleBias: Double
    @State private var allowExplicit: Bool

    static let lengths: [(minutes: Int, label: String)] = [(30, "30 min"), (60, "60 min"), (90, "90 min"), (120, "120 min"), (0, "Endless")]

    init(viewModel: StudioViewModel, dismiss: @escaping () -> Void) {
        self.viewModel = viewModel
        self.dismiss = dismiss
        let last = viewModel.settings.aiDJ.lastRequest
        _genre = State(initialValue: last.genre)
        _mode = State(initialValue: last.mode)
        _vibe = State(initialValue: last.vibe)
        _lengthMinutes = State(initialValue: last.lengthMinutes)
        _eraBias = State(initialValue: last.eraBias)
        _styleBias = State(initialValue: last.styleBias)
        _allowExplicit = State(initialValue: last.allowExplicit)
    }

    private var request: AIDJSessionRequest {
        AIDJSessionRequest(genre: genre, mode: mode, vibe: vibe, lengthMinutes: lengthMinutes,
                           eraBias: eraBias, styleBias: genre == .ethiopian ? styleBias : 0, allowExplicit: allowExplicit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold))
                Text("AI DJ").font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Color.white.opacity(0.92))

            section("Genre") {
                let all = AIDJGenre.allCases
                VStack(alignment: .leading, spacing: 4) {
                    FlatTabGroup {
                        ForEach(all.prefix(3)) { g in FlatTab(title: g.displayName, isOn: genre == g) { genre = g } }
                    }
                    FlatTabGroup {
                        ForEach(all.dropFirst(3)) { g in FlatTab(title: g.displayName, isOn: genre == g) { genre = g } }
                    }
                }
            }

            section("Sound") {
                VStack(alignment: .leading, spacing: 8) {
                    biasSlider(left: "Classic", right: "Modern", value: $eraBias)
                    if genre == .ethiopian {
                        biasSlider(left: "Traditional", right: "Electronic", value: $styleBias)
                    }
                }
            }

            section("Vibe") {
                HStack(spacing: 6) {
                    TextField("e.g. wedding after-party, high energy", text: $vibe)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .onChange(of: vibe) { _, new in if new.count > 200 { vibe = String(new.prefix(200)) } }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
            }

            section("Length") {
                FlatTabGroup {
                    ForEach(Self.lengths, id: \.minutes) { option in
                        FlatTab(title: option.label, isOn: lengthMinutes == option.minutes) { lengthMinutes = option.minutes }
                    }
                }
            }

            section("Mode") {
                VStack(alignment: .leading, spacing: 5) {
                    FlatTabGroup {
                        FlatTab(title: "Hands-free", isOn: mode == .handsFree) { mode = .handsFree }
                        FlatTab(title: "Co-pilot", isOn: mode == .coPilot) { mode = .coPilot }
                    }
                    Text(mode == .handsFree
                         ? "Lyra picks and mixes everything."
                         : "Lyra proposes the next songs with reasons. You approve, swap or remove them.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle("Allow explicit lyrics", isOn: $allowExplicit)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.78))

            AIDJConnectionLine(viewModel: viewModel) {
                dismiss()
                viewModel.showSettings = true
            }

            HStack {
                Spacer()
                Button {
                    viewModel.startAIDJ(request)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 10.5, weight: .semibold))
                        Text("Start").font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Start the AI DJ set")
            }
        }
        .padding(16)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AIDJSectionTitle(title)
            content()
        }
    }

    private func biasSlider(left: String, right: String, value: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            Text(left).frame(width: 74, alignment: .trailing)
            Slider(value: value, in: -1...1)
                .controlSize(.small)
                .accessibilityLabel("\(left) to \(right)")
            Text(right).frame(width: 74, alignment: .leading)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color.white.opacity(0.7))
    }
}
