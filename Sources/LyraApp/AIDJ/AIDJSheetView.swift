import SwiftUI
import LyraCore

// The small pieces the AI DJ setup panel shares (connection line, section title).

/// The setup's connection line: a dot and what it means, with Retry / Open Settings when something is wrong.
struct AIDJConnectionLine: View {
    @ObservedObject var viewModel: StudioViewModel
    let openSettings: () -> Void

    var body: some View {
        let status = viewModel.aiDJConnection
        HStack(alignment: .center, spacing: 9) {
            StatusDot(color: Self.color(status), isOn: status != .notConfigured, size: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(status, active: false))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(status.isReady ? StudioPalette.green : Color.white.opacity(0.88))
                if let detail = Self.detail(status, picksSongs: viewModel.aiDJSetup.source == .pickForMe) {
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

    private static func color(_ status: AIDJConnectionStatus) -> Color {
        switch status {
        case .ready, .notConfigured: return StudioPalette.green
        case .checking: return StudioPalette.amber
        case .failed: return StudioPalette.red
        }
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

    static func detail(_ status: AIDJConnectionStatus, picksSongs: Bool) -> String? {
        switch status {
        case .ready(_, let model): return "The AI chooses the songs and the way of mixing." + (model.isEmpty ? "" : " Model: \(model).")
        case .checking: return nil
        case .failed(let message): return message + " The AI DJ still mixes, without the AI."
        case .notConfigured:
            return picksSongs ? "Without one it can only pick songs you have played in Lyra before. With a key it finds new ones."
                              : "The AI DJ works without one. With a key an AI also chooses the songs and the mixes."
        }
    }
}

/// A small section title.
struct AIDJSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.9))
    }
}
