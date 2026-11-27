import SwiftUI
import LyraCore

/// Lite | Advanced switch (M2): two mini keycaps, the chosen one lit. Used in both top bars and in
/// Settings. Switching only changes what is on screen; the music keeps playing.
@MainActor
struct InterfaceModeSwitch: View {
    @ObservedObject var viewModel: StudioViewModel
    var height: CGFloat = 30

    var body: some View {
        HardwareSegmented(
            selection: Binding(
                get: { viewModel.settings.interfaceMode },
                set: { viewModel.setInterfaceMode($0) }
            ),
            options: [
                (value: InterfaceMode.lite, label: "Lite"),
                (value: InterfaceMode.advanced, label: "Advanced")
            ],
            ledColor: StudioPalette.ledGreen,
            height: height
        )
        .help("Lite: put on music and Lyra mixes it. Advanced: the full console. The music keeps playing when you switch.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interface mode")
    }
}

/// First-launch choice, shown once on a fresh install over the console. There is no dismiss
/// without choosing; Escape picks Advanced (the full console), and 1 / 2 pick Lite / Advanced.
@MainActor
struct InterfaceModeChoiceView: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        ZStack {
            // Opaque scrim, no backdrop blur.
            Color.black.opacity(0.78)
                .ignoresSafeArea()

            VStack(spacing: 26) {
                VStack(spacing: 8) {
                    LyraMark(size: 46)
                    Text("How do you want to play?")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                    Text("You can switch any time from the top bar or in Settings. The music never stops when you do.")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 22) {
                    ModeChoiceCard(
                        symbol: "wand.and.stars",
                        title: "Let Lyra DJ",
                        subtitle: "Put on music and Lyra mixes it",
                        detail: "Two decks, a crossfader and a big Autopilot panel. Pick songs, press Start.",
                        keyHint: "1",
                        ledColor: StudioPalette.ledGreen
                    ) {
                        viewModel.chooseInterfaceModeAtFirstLaunch(.lite)
                    }

                    ModeChoiceCard(
                        symbol: "slider.horizontal.3",
                        title: "I'll DJ",
                        subtitle: "The full console: decks, EQ, FX, cues",
                        detail: "Platters, EQ, filters, FX, hot cues and the waveform stage. Autopilot is there too.",
                        keyHint: "2",
                        ledColor: StudioPalette.ledBlue
                    ) {
                        viewModel.chooseInterfaceModeAtFirstLaunch(.advanced)
                    }
                }

                Text("Esc chooses the full console")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.42))

                // Escape picks Advanced: no way out of the choice without making one.
                Button("") { viewModel.chooseInterfaceModeAtFirstLaunch(.advanced) }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 34)
            .frame(width: 880)
            .hardwarePanel(tint: nil, cornerRadius: 30, glowIntensity: 0.1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose your interface")
    }
}

/// One large keycap card of the first-launch choice. Hover lights its LED; the number key picks it.
@MainActor
private struct ModeChoiceCard: View {
    let symbol: String
    let title: String
    let subtitle: String
    let detail: String
    let keyHint: String
    let ledColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let lit = isHovered
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.system(size: 30, weight: .semibold))
                        .ledLegend(ledColor, isOn: lit, offColor: Color.white.opacity(0.86))
                    Spacer(minLength: 0)
                    Text(keyHint)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .frame(width: 22, height: 22)
                        .hardwarePill(tint: nil, interactive: false)
                }
                Text(title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .tracking(-0.3)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 252)
            .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: ledColor, isActive: lit, cornerRadius: 22)
        .keyboardShortcut(KeyEquivalent(Character(keyHint)), modifiers: [])
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}

// MARK: - First-launch tour offer

/// Whether the one-time "New to DJing? Take the tour" offer is on screen. A shared object so the console's
/// Esc shortcut can dismiss it (Esc = Not now) without observing it. Remembered in UserDefaults
/// (`lyra.tutorial.offered`), so it is shown at most once.
@MainActor
final class TutorialTourOffer: ObservableObject {
    static let shared = TutorialTourOffer()
    static let offeredKey = "lyra.tutorial.offered"

    @Published private(set) var isVisible = false

    /// Shows the offer unless it has been made before.
    func presentIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: Self.offeredKey) else { return }
        isVisible = true
    }

    /// "Not now" (or Esc, or Start tour): hide it and never offer again.
    func decline(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: Self.offeredKey)
        isVisible = false
    }
}

/// Mounted above the console. Offers the tour once, right after the first-launch console choice
/// (a fresh install only: an existing user who updates is never interrupted).
@MainActor
struct TutorialTourOfferHost: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var offer = TutorialTourOffer.shared

    var body: some View {
        ZStack {
            // A base layer so the lifecycle modifiers always have a view; it never takes clicks.
            Color.clear.allowsHitTesting(false)

            if offer.isVisible {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .transition(.opacity)
                TutorialTourOfferCard(
                    minutes: viewModel.tutorial.lessons(for: viewModel.interfaceMode).reduce(0) { $0 + $1.minutes },
                    onStart: {
                        offer.decline()   // marks it offered, then starts
                        TutorialEntry.startTour(viewModel)
                    },
                    onDecline: { offer.decline() }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: offer.isVisible)
        .onChange(of: viewModel.needsInterfaceModeChoice) { wasChoosing, isChoosing in
            if wasChoosing && !isChoosing { offer.presentIfNeeded() }
        }
    }
}

@MainActor
private struct TutorialTourOfferCard: View {
    let minutes: Int
    let onStart: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "graduationcap.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(StudioPalette.ledBlue)
                Text("New to DJing? Take the tour")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
            Text("Lyra plays every feature for you on the real console, with sample songs. About \(TutorialFlow.minutesLabel(minutes)); stop any time with Esc. You can find it later under Help or the Learn button.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                TutorialCardButton(title: "Not now", symbol: nil, action: onDecline)
                TutorialCardButton(title: "Start tour", symbol: "play.fill", prominent: true, action: onStart)
            }
        }
        .padding(18)
        .frame(width: 380, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HardwareSurface.panelMid))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
        // Esc = Not now (the console's Esc shortcut also routes here, so either one fires correctly).
        .background {
            Button("", action: onDecline)
                .keyboardShortcut(.escape, modifiers: [])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Take the tour")
    }
}
