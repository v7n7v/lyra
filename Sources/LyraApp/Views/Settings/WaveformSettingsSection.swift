import SwiftUI
import LyraCore

// Overhaul ownership: U4 (wave 2). The waveform options in Settings (waveform plan §6): style RGB (default) / 3-band /
// Simple, default zoom, bar numbers, the AI DJ mix window. Flat controls (this is not the deck or the mixer).
// FROZEN: `WaveformSettingsSection(viewModel:)` (placed in the General tab of StudioSettingsView by the scaffold).

@MainActor
struct WaveformSettingsSection: View {
    @ObservedObject var viewModel: StudioViewModel

    private var settings: WaveformDisplaySettings { viewModel.waveformSettings }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Waveforms")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("RGB colours the song by frequency: bass red, mids green, highs blue, and white where all three hit. 3-band stacks the three layers. Simple uses one colour per deck.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            row("Style") {
                FlatTabGroup {
                    ForEach(WaveformStyle.allCases) { style in
                        FlatTab(title: style.displayName, isOn: settings.style == style) {
                            viewModel.updateWaveformSettings { $0.style = style }
                        }
                    }
                }
            }

            row("Default zoom") {
                FlatTabGroup {
                    ForEach([WaveformZoom.bars4, .bars8, .bars16]) { zoom in
                        FlatTab(title: "\(zoom.rawValue) bars", isOn: settings.defaultZoom == zoom) {
                            viewModel.updateWaveformSettings { $0.defaultZoom = zoom }
                            // The new default applies at once: forget a zoom picked by scrolling.
                            viewModel.setWaveformZoom(nil)
                        }
                    }
                }
            }

            Toggle(isOn: Binding(
                get: { settings.showBarNumbers },
                set: { show in viewModel.updateWaveformSettings { $0.showBarNumbers = show } }
            )) {
                toggleLabel("Show bar numbers", "Numbers the bar lines on the lanes.")
            }
            .toggleStyle(.switch)

            Toggle(isOn: Binding(
                get: { settings.showMixWindow },
                set: { show in viewModel.updateWaveformSettings { $0.showMixWindow = show } }
            )) {
                toggleLabel("Show the AI DJ mix window", "Shades the part of each song the next mix covers. Drag its edge to move the mix point.")
            }
            .toggleStyle(.switch)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
                .frame(width: 92, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func toggleLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
