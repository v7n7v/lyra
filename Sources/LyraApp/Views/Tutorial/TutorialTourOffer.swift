import SwiftUI
import LyraCore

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

/// Mounted above the console: the offer, on a new install only (`StudioViewModel.welcomeIfNew`).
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
                    minutes: viewModel.tutorial.lessons(for: .advanced).reduce(0) { $0 + $1.minutes },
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
            Text("Lyra plays every feature for you on the real console, with sample songs. About \(TutorialFlow.minutesLabel(minutes)); stop any time with Esc. You can find it later in the \u{22EF} menu.")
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
