import SwiftUI
import LyraCore

// Learn Lyra overlay. Mounted on both consoles; it renders from `viewModel.tutorial` alone.
//
// - The dim layer and the ring never take clicks, so the learner can use the real console ("Try it").
//   Only the card is interactive.
// - The console does not observe the tutorial: `TutorialOverlayView` is a small child that does.
// - Nothing here redraws per frame: the cut-out and ring only change when the step, the spotlight or
//   the window size changes.

extension View {
    /// Mounts the Learn Lyra overlay at the console root and keeps `tutorial.console` in step with the
    /// console on screen. Apply once per console, outside its layout (it never changes the layout).
    func tutorialOverlay(viewModel: StudioViewModel) -> some View {
        modifier(TutorialOverlayModifier(viewModel: viewModel))
    }
}

private struct TutorialOverlayModifier: ViewModifier {
    @ObservedObject var viewModel: StudioViewModel

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(TutorialAnchorFramesKey.self) { anchors in
                GeometryReader { proxy in
                    // Resolve every tagged anchor in this overlay's coordinate space.
                    let frames = anchors.mapValues { proxy[$0] }
                    TutorialOverlayView(session: viewModel.tutorial, size: proxy.size, frames: frames, viewModel: viewModel)
                }
            }
            .onAppear { viewModel.tutorial.console = viewModel.interfaceMode }
            .onChange(of: viewModel.interfaceMode) { _, mode in viewModel.tutorial.console = mode }
    }
}

@MainActor
struct TutorialOverlayView: View {
    @ObservedObject var session: TutorialSession
    let size: CGSize
    let frames: [TutorialAnchor: CGRect]
    /// Passed through (not observed) for the card's narration button.
    let viewModel: StudioViewModel

    @State private var cardSize = CGSize(width: TutorialCardView.width, height: 230)
    /// The last cut-out, so a spotlight that appears after a gap glides from where it was.
    @State private var lastCutout: CGRect?

    private var isRunning: Bool {
        if case .running = session.state { return true }
        return false
    }

    private var isShowingCard: Bool {
        switch session.state {
        case .running, .finished: return true
        case .idle, .picker: return false
        }
    }

    /// The spotlighted control's frame, or nil when it is not on screen (collapsed crate, absent
    /// headphone output, narrow window...): then there is no cut-out and the card is centred.
    private var spotlightFrame: CGRect? {
        guard isRunning, let anchor = session.spotlight else { return nil }
        return TutorialLayout.visibleAnchor(frames[anchor], in: size)
    }

    var body: some View {
        if isShowingCard {
            let cutout = spotlightFrame.map(TutorialLayout.spotlightRect(for:))
            let placement = TutorialLayout.place(container: size, anchor: cutout, card: cardSize)

            ZStack(alignment: .topLeading) {
                if isRunning {
                    SpotlightLayer(cutout: cutout, lastCutout: lastCutout)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                TutorialCardView(session: session, viewModel: viewModel)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                    .offset(x: placement.origin.x, y: placement.origin.y)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.28), value: cutout)
            .animation(.easeInOut(duration: 0.28), value: placement)
            .onChange(of: cutout) { _, new in if let new { lastCutout = new } }
        }
    }
}

// MARK: - Spotlight

/// A dim layer with a rounded cut-out around the spotlighted control and a thin LED-blue ring.
/// The layer is one even-odd path, so the control underneath stays at full brightness.
private struct SpotlightLayer: View {
    let cutout: CGRect?
    let lastCutout: CGRect?

    private static let radius: CGFloat = 10

    var body: some View {
        ZStack(alignment: .topLeading) {
            SpotlightDimShape(cutout: cutout ?? lastCutout ?? .zero, radius: Self.radius, hasCutout: cutout != nil)
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))

            if let cutout {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(StudioPalette.ledBlue, lineWidth: 1.5)
                    .frame(width: cutout.width, height: cutout.height)
                    .offset(x: cutout.minX, y: cutout.minY)
            }
        }
    }
}

private struct SpotlightDimShape: Shape {
    var cutout: CGRect
    var radius: CGFloat
    var hasCutout: Bool

    var animatableData: CGRect.AnimatableData {
        get { cutout.animatableData }
        set { cutout.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if hasCutout {
            path.addRoundedRect(in: cutout, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return path
    }
}
