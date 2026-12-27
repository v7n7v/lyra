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
                    TutorialOverlayView(session: viewModel.tutorial, size: proxy.size, origin: proxy.frame(in: .global).origin,
                                        frames: frames, viewModel: viewModel)
                }
            }
    }
}

/// Remembers the window a view is in, without keeping it alive.
@MainActor
private final class WindowBox {
    weak var window: NSWindow?
}

private struct WindowReader: NSViewRepresentable {
    let box: WindowBox

    func makeNSView(context: Context) -> NSView { Reader(box: box) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Reader: NSView {
        private let box: WindowBox

        init(box: WindowBox) {
            self.box = box
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box.window = window
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@MainActor
struct TutorialOverlayView: View {
    @ObservedObject var session: TutorialSession
    let size: CGSize
    /// Where this overlay begins in its window.
    let origin: CGPoint
    let frames: [TutorialAnchor: CGRect]
    /// Passed through (not observed) for the card's narration button.
    let viewModel: StudioViewModel

    @State private var cardSize = CGSize(width: TutorialCardView.width, height: 230)
    /// The last cut-out, so a spotlight that appears after a gap glides from where it was.
    @State private var lastCutout: CGRect?
    /// A panel that is open over the console (the AI DJ's options, a deck's tempo, its effects), in this overlay's space. It
    /// opens right where the card stands, so the card steps aside.
    @State private var panel: OpenPanel?
    /// The console's window, to tell where a panel is over it.
    @State private var console = WindowBox()

    private struct OpenPanel {
        let id: ObjectIdentifier
        let frame: CGRect
    }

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
        // Followed all the time: a panel may be open already when a lesson starts.
        Color.clear
            .allowsHitTesting(false)
            .background(WindowReader(box: console))
            // As it starts to open, so the card is out of the way at once, and again when it is open, at its final place.
            .onReceive(NotificationCenter.default.publisher(for: NSPopover.willShowNotification)) { note in
                let popover = note.object as? NSPopover
                DispatchQueue.main.async { follow(popover) }   // its window has its place by then
            }
            .onReceive(NotificationCenter.default.publisher(for: NSPopover.didShowNotification)) { note in
                follow(note.object as? NSPopover)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSPopover.willCloseNotification)) { note in
                guard let popover = note.object as? NSPopover, panel?.id == ObjectIdentifier(popover) else { return }
                panel = nil
            }
            .overlay(alignment: .topLeading) { lesson }
    }

    private func follow(_ popover: NSPopover?) {
        guard let popover, popover.isShown, let frame = frame(of: popover) else { return }
        panel = OpenPanel(id: ObjectIdentifier(popover), frame: frame)
    }

    /// Where a panel that has just opened is, in this overlay's space.
    private func frame(of popover: NSPopover) -> CGRect? {
        guard let window = popover.contentViewController?.view.window, let console = console.window, window !== console,
              let content = console.contentView else { return nil }
        let inWindow = console.convertFromScreen(window.frame)   // counted from the bottom left
        return CGRect(x: inWindow.minX - origin.x, y: content.bounds.height - inWindow.maxY - origin.y,
                      width: inWindow.width, height: inWindow.height)
    }

    @ViewBuilder
    private var lesson: some View {
        if isShowingCard {
            let cutout = spotlightFrame.map(TutorialLayout.spotlightRect(for:))
            let occupied = panel.map { panel in cutout.map(panel.frame.union) ?? panel.frame } ?? cutout
            let placement = TutorialLayout.place(container: size, anchor: occupied, card: cardSize, sidesFirst: panel != nil)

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
