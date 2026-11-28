import SwiftUI
import LyraCore

// AI DJ entry points: the top-bar key (Overhaul U1: one wide keycap with its light and one status line, opening the
// setup panel) and the small pieces the setup panel shares (status LED, connection line, section title).
// The start card that lived here moved into the setup panel (AIDJSetupPanel, AIDJ/Setup/).

/// The top-bar AI DJ key, Lyra's headline feature: one wide keycap next to the Lyra name with its light and what it
/// does next ("Ethiopian · mix in 1:25 · echo out"). It is the same session as the mixer's key (both read the shared
/// status and drive `toggleAIDJ`). A click opens the AI DJ setup in a popover anchored to the key, so the console layout
/// never changes; the on / off switch is the setup's first button. Narrow windows show the icon and the light only.
struct AIDJTopBarButton: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var merge: AIDJMergeState
    /// Narrow windows show the icon and the LED only.
    var compact: Bool
    /// Key height (two text lines need room; the header lays out around it).
    var height: CGFloat = 44
    @State private var showPopover = false
    @State private var openTab: AIDJSetupPanel.Tab = .setup

    init(viewModel: StudioViewModel, compact: Bool = false, height: CGFloat = 44) {
        self.viewModel = viewModel
        self.merge = viewModel.aiDJMerge
        self.compact = compact
        self.height = height
    }

    var body: some View {
        let display = viewModel.mixerAIDJKeyDisplay
        let color = AIDJKeyLook.color(display.tone)
        let lit = display.tone != .off
        Button {
            openTab = .setup
            showPopover.toggle()
            if showPopover { viewModel.checkAIDJConnection() }
        } label: {
            HStack(spacing: 9) {
                if compact {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .ledLegend(color, isOn: display.isOn)
                    AIDJStatusLED(color: color, lit: lit, size: 8)
                } else {
                    AIDJStatusLED(color: color, lit: lit, size: 11)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(display.title)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                        Text(display.detail)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(display.isOn ? color : Color.white.opacity(0.52))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, compact ? 10 : 14)
            .frame(minWidth: compact ? nil : 200, maxWidth: compact ? nil : 280, alignment: .leading)
            .frame(height: height)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: display.isOn ? .latched : .rest)
        .help(display.tooltip)
        .accessibilityLabel("AI DJ")
        .accessibilityValue(display.detail)
        .task { viewModel.checkAIDJConnection() }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            AIDJSetupPanel(viewModel: viewModel, dismiss: { showPopover = false }, initialTab: openTab)
        }
        // The Live Strip's "Panel" button asks for the same popover, on the Live tab (only while the AI DJ runs).
        .onReceive(NotificationCenter.default.publisher(for: .lyraOpenAIDJPanel)) { _ in
            guard viewModel.aiDJSession.isActive else { return }
            openTab = .live
            showPopover = true
        }
    }
}

/// A small round status LED (the console's HardwareLED lens): lit in its colour inside the lens only, or dark when off.
struct AIDJStatusLED: View {
    let color: Color
    let lit: Bool
    var size: CGFloat = 8

    var body: some View {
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

/// The setup's connection line: an LED and what it means, with Retry / Open Settings when something is wrong.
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
        case .ready(_, let model): return model.isEmpty ? "The AI DJ will choose each transition." : "Model: \(model). The AI DJ will choose each transition."
        case .checking: return nil
        case .failed(let message): return message + " The AI DJ still works from the playbook and the ranking."
        case .notConfigured: return "Works from the playbook and the ranking. Add an AI key in Settings ▸ AI DJ for smarter picks and mixes."
        }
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
