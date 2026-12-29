import SwiftUI
import LyraCore

/// How the waveforms look.
@MainActor
struct WaveformSettingsSection: View {
    @ObservedObject var viewModel: StudioViewModel

    private var settings: WaveformDisplaySettings { viewModel.waveformSettings }

    var body: some View {
        SettingsSection("Waveforms") {
            SettingsChoice(label: "Colors", options: WaveformStyle.allCases, selection: settings.style, name: \.displayName,
                           caption: caption(settings.style)) { style in
                viewModel.updateWaveformSettings { $0.style = style }
            }
            SettingsChoice(label: "Zoom", options: [WaveformZoom.bars4, .bars8, .bars16], selection: settings.defaultZoom,
                           name: { "\($0.rawValue) bars" }) { zoom in
                viewModel.updateWaveformSettings { $0.defaultZoom = zoom }
                viewModel.setWaveformZoom(nil)   // at once: forget a zoom picked by scrolling
            }
            SettingsToggle(title: "Bar numbers", isOn: Binding(
                get: { settings.showBarNumbers }, set: { on in viewModel.updateWaveformSettings { $0.showBarNumbers = on } }))
            SettingsToggle(title: "Show where the next mix happens",
                           detail: "Shades the part of each song the AI DJ will mix. Drag its edge to move the mix.",
                           isOn: Binding(get: { settings.showMixWindow },
                                         set: { on in viewModel.updateWaveformSettings { $0.showMixWindow = on } }))
        }
    }

    private func caption(_ style: WaveformStyle) -> String {
        switch style {
        case .rgb: return "Bass is red, voices and instruments are green, high sounds are blue."
        case .threeBand: return "Bass, middle and high sounds as three layers."
        case .simple: return "One color per deck."
        }
    }
}
