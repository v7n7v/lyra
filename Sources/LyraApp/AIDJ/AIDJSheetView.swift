import SwiftUI
import LyraCore

// The small pieces the AI DJ setup panel shares (status LED, connection line, section title). The top-bar key that
// lived here is now the header's `HeaderAIDJKey` (U2, Views/Header/TopBarControls.swift), which opens the same setup
// panel; the start card moved into the setup panel (AIDJSetupPanel, AIDJ/Setup/).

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
