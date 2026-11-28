import SwiftUI
import LyraCore

// Overhaul U1: the mixer's AI DJ row (plan §3 Controls, clean-mixer image): ONE wide AI DJ key with its light and a
// one-line status ("Ethiopian · mix in 1:25 · echo out"), and Skip. It replaces the AUTO / Style / Bars / Glide /
// Steady row and the readout window; those options live in the AI DJ setup.
//
// The key and the header's key are one session: both read `aiDJMerge.keyStatus` and drive `toggleAIDJ`. A click turns
// the AI DJ on or off; the sliders glyph at the right end (and a right-click) opens the setup. LIGHT RULE: the only light
// is the LED lens and the lit status text; the key face never takes a colour, and nothing glows past the lens.

struct MixerAIDJRow: View {
    @ObservedObject var viewModel: StudioViewModel
    /// The shared status store: the row redraws when the status line changes (at most about once a second).
    @ObservedObject var merge: AIDJMergeState
    @State private var showSetup = false

    static let height: CGFloat = 48

    var body: some View {
        let display = viewModel.mixerAIDJKeyDisplay
        HStack(spacing: 8) {
            aiDJKey(display)
                .frame(maxWidth: .infinity)
            skipKey(isOn: display.isOn)
        }
        .frame(height: Self.height)
        .tutorialAnchor(.autopilotRow)
    }

    // MARK: The AI DJ key

    private func aiDJKey(_ display: AIDJKeyDisplay) -> some View {
        let color = AIDJKeyLook.color(display.tone)
        return Button {
            viewModel.toggleAIDJ()
        } label: {
            HStack(spacing: 10) {
                socketLED(color: color, lit: display.tone != .off)
                VStack(alignment: .leading, spacing: 1) {
                    Text(display.title)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(1)
                    Text(display.detail)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(display.isOn ? color : Color.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Only a picture: the real hit area is the overlay below (a button inside a button label would not work).
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.34))
                    .frame(width: 22)
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: display.isOn ? .latched : .rest)
        .overlay(alignment: .trailing) {
            Button { showSetup.toggle() } label: {
                Color.clear.frame(width: 40, height: Self.height).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("AI DJ setup: what to play, mixing, when the queue ends")
            .accessibilityLabel("AI DJ setup")
        }
        .contextMenu {
            Button(display.isOn ? "Turn AI DJ off" : "Turn AI DJ on") { viewModel.toggleAIDJ() }
            Button("AI DJ setup…") { showSetup = true }
        }
        .popover(isPresented: $showSetup, arrowEdge: .top) {
            AIDJSetupPanel(viewModel: viewModel, dismiss: { showSetup = false })
        }
        .help(display.tooltip)
        .accessibilityLabel("AI DJ")
        .accessibilityValue(display.detail)
        .accessibilityAddTraits(display.isOn ? .isSelected : [])
        .accessibilityAction(named: "Open AI DJ setup") { showSetup = true }
        .tutorialAnchor(.aiDJKey)
    }

    /// The round light pipe in a dark socket (clean-mixer image): the light stays inside the lens.
    private func socketLED(color: Color, lit: Bool) -> some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.42))
            Circle().strokeBorder(Color.white.opacity(0.06), lineWidth: 0.75)
            HardwareLED(color: color, isOn: lit, width: 12, height: 12)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    // MARK: Skip

    private func skipKey(isOn: Bool) -> some View {
        Button {
            viewModel.skipAIDJ()
        } label: {
            Text("Skip")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(isOn ? 0.92 : 0.34))
                .frame(width: 72, height: Self.height)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: nil, pose: .rest)
        .disabled(!isOn)
        .help(isOn ? "Skip: start the next transition at the next phrase" : "Skip works while the AI DJ is on")
        .accessibilityLabel("Skip to the next song")
        .tutorialAnchor(.aiDJSkip)
    }
}
