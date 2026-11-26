import SwiftUI
import AppKit

/// Receives Magic Mouse / trackpad scroll events while hovering its frame
/// without ever intercepting clicks or drags (its hit test always misses).
final class ScrollWheelCatcherView: NSView {
    var onScroll: ((CGFloat) -> Void)?

    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let location = convert(event.locationInWindow, from: nil)
            guard bounds.contains(location) else { return event }
            let dy = event.scrollingDeltaY
            let dx = event.scrollingDeltaX
            let delta = abs(dy) >= abs(dx) ? dy : dx
            if delta != 0 {
                MainActor.assumeIsolated { self.onScroll?(delta) }
            }
            return event
        }
    }

    override func removeFromSuperview() {
        removeMonitor()
        super.removeFromSuperview()
    }

    isolated deinit { removeMonitor() }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct ScrollWheelCatcher: NSViewRepresentable {
    var onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelCatcherView {
        let view = ScrollWheelCatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCatcherView, context: Context) {
        nsView.onScroll = onScroll
    }
}

@MainActor
public struct GlassKnob: View {
    public let title: String
    @Binding public var value: Float
    public var range: ClosedRange<Float> = 0...1
    public var defaultValue: Float = 0.5
    public var isBipolar: Bool = false
    public var accentColor: Color = GlassPalette.deckA
    public var size: CGFloat = 46
    public var isKilled: Bool = false
    public var onToggleKill: (() -> Void)? = nil
    public var isMIDILearning: Bool = false
    public var valueFormatter: ((Float) -> String)? = nil

    @State private var dragStartValue: Float?
    @State private var isHovering = false
    @State private var isInteracting = false

    public init(
        title: String,
        value: Binding<Float>,
        range: ClosedRange<Float> = 0...1,
        defaultValue: Float = 0.5,
        isBipolar: Bool = false,
        accentColor: Color = GlassPalette.deckA,
        size: CGFloat = 46,
        isKilled: Bool = false,
        onToggleKill: (() -> Void)? = nil,
        isMIDILearning: Bool = false,
        valueFormatter: ((Float) -> String)? = nil
    ) {
        self.title = title
        _value = value
        self.range = range
        self.defaultValue = defaultValue
        self.isBipolar = isBipolar
        self.accentColor = accentColor
        self.size = size
        self.isKilled = isKilled
        self.onToggleKill = onToggleKill
        self.isMIDILearning = isMIDILearning
        self.valueFormatter = valueFormatter
    }

    private var span: Float { max(range.upperBound - range.lowerBound, 0.0001) }
    private var normalized: Double {
        Double(min(max((value - range.lowerBound) / span, 0), 1))
    }
    private var formatted: String {
        valueFormatter?(value) ?? String(format: "%.2f", Double(value))
    }
    private var effectiveAccent: Color { isKilled ? GlassPalette.ledRed : accentColor }

    public var body: some View {
        let capSize = max(size - 10, 20)
        VStack(spacing: 4) {
            ZStack {
                // Carved recessed dark encoder socket.
                Circle()
                    .fill(Color.black.opacity(0.62))
                    .frame(width: size + 4, height: size + 4)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.black.opacity(0.85), Color.white.opacity(0.14)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                    }

                // Crisp radial tick marks around 270° sweep.
                ForEach(0..<11, id: \.self) { step in
                    let tickFrac = Double(step) / 10.0
                    let angle = -135.0 + tickFrac * 270.0
                    let isMajor = step == 0 || step == 5 || step == 10
                    let isLit = isTickLit(tickFrac)
                    Capsule()
                        .fill(isLit ? effectiveAccent : Color.white.opacity(isMajor ? 0.36 : 0.16))
                        .frame(width: isMajor ? 1.4 : 0.95, height: isMajor ? 3.8 : 2.5)
                        .offset(y: -(size * 0.5 + 1.5))
                        .rotationEffect(.degrees(angle))
                        .shadow(color: isLit ? effectiveAccent.opacity(0.75) : .clear, radius: 2)
                }

                // 270° recessed track.
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
                    .rotationEffect(.degrees(135))

                // High-contrast glowing LED active arc.
                Circle()
                    .trim(from: activeTrim.from, to: activeTrim.to)
                    .stroke(
                        LinearGradient(
                            colors: [effectiveAccent.opacity(0.85), effectiveAccent],
                            startPoint: .bottomLeading,
                            endPoint: .topTrailing
                        ),
                        style: StrokeStyle(lineWidth: 3.1, lineCap: .round)
                    )
                    .rotationEffect(.degrees(135))
                    .shadow(
                        color: effectiveAccent.opacity(isInteracting || isKilled ? 0.90 : 0.55),
                        radius: isInteracting ? 5.5 : 3.5
                    )

                if isBipolar {
                    Circle()
                        .trim(from: 0.373, to: 0.377)
                        .stroke(Color.white.opacity(0.72), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                        .rotationEffect(.degrees(135))
                }

                if isKilled {
                    Circle()
                        .stroke(GlassPalette.ledRed, lineWidth: 1.75)
                        .frame(width: capSize + 3, height: capSize + 3)
                        .shadow(color: GlassPalette.ledRed.opacity(0.9), radius: 5)
                }

                // 3D Domed Anodized Hardware Cap.
                ZStack {
                    // Outer metallic chamfer ring.
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.32), Color(red: 0.12, green: 0.13, blue: 0.16), .black.opacity(0.75)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: capSize, height: capSize)

                    // Brushed gunmetal conical cap face.
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [
                                    Color(red: 0.24, green: 0.26, blue: 0.31),
                                    Color(red: 0.14, green: 0.15, blue: 0.19),
                                    Color(red: 0.21, green: 0.23, blue: 0.28),
                                    Color(red: 0.12, green: 0.13, blue: 0.17),
                                    Color(red: 0.24, green: 0.26, blue: 0.31)
                                ],
                                center: .center
                            )
                        )
                        .frame(width: capSize - 2.5, height: capSize - 2.5)
                        .overlay {
                            // Top-left specular crescent highlight.
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            .white.opacity(0.55),
                                            .white.opacity(0.12),
                                            .black.opacity(0.45)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.85
                                )
                        }
                }
                .shadow(color: .black.opacity(0.68), radius: 5, y: 3)

                // Center machined dimple + razor-sharp illuminated pointer notch (zero drag lag).
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 4, height: 4)

                Capsule()
                    .fill(isKilled ? GlassPalette.ledRed : .white)
                    .frame(width: 2.4, height: capSize * 0.36)
                    .offset(y: -capSize * 0.27)
                    .rotationEffect(.degrees(-135 + normalized * 270))
                    .shadow(color: effectiveAccent.opacity(0.85), radius: 2.5)

                if isMIDILearning {
                    Circle()
                        .stroke(GlassPalette.ledAmber, style: StrokeStyle(lineWidth: 1.6, dash: [3, 3]))
                        .frame(width: size + 5, height: size + 5)
                }

                ScrollWheelCatcher { delta in apply(delta: Float(delta) * span * 0.0022) }
                    .frame(width: size, height: size)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(dragGesture)
            .onTapGesture(count: 2) {
                value = clamped(defaultValue)
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            .onHover { hovering in
                isHovering = hovering
                if hovering { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
            }
            .help(formatted)
            .overlay(alignment: .top) {
                if isHovering || isInteracting {
                    Text(formatted)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2.5)
                        .liquidGlassPill(interactive: false)
                        .offset(y: -22)
                        .allowsHitTesting(false)
                }
            }

            label
        }
        .opacity(isKilled ? 0.88 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(formatted)
    }

    private func isTickLit(_ tickFrac: Double) -> Bool {
        if isBipolar {
            return normalized >= 0.5
                ? (tickFrac >= 0.5 && tickFrac <= normalized + 0.02)
                : (tickFrac <= 0.5 && tickFrac >= normalized - 0.02)
        }
        return tickFrac <= normalized + 0.02
    }

    private var activeTrim: (from: CGFloat, to: CGFloat) {
        let end = CGFloat(normalized * 0.75)
        if isBipolar {
            return normalized >= 0.5 ? (0.375, max(end, 0.376)) : (min(end, 0.374), 0.375)
        }
        return (0, max(end, 0.001))
    }

    private var label: some View {
        HStack(spacing: 4) {
            if let onToggleKill {
                Button(action: onToggleKill) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isKilled ? GlassPalette.ledRed : Color.white.opacity(0.18))
                            .frame(width: 5, height: 5)
                            .shadow(color: isKilled ? GlassPalette.ledRed.opacity(0.95) : .clear, radius: 3)
                        Text(title)
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.4)
                            .foregroundStyle(isKilled ? .white : Color.white.opacity(0.84))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule()
                            .fill(isKilled ? GlassPalette.ledRed.opacity(0.28) : Color.black.opacity(0.42))
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        isKilled ? GlassPalette.ledRed.opacity(0.90) : Color.white.opacity(0.14),
                                        lineWidth: 0.75
                                    )
                            }
                    }
                    .shadow(color: isKilled ? GlassPalette.ledRed.opacity(0.55) : .clear, radius: 4)
                }
                .buttonStyle(.plain)
                .help(isKilled ? "Restore \(title)" : "Kill \(title)")
            } else {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Color.white.opacity(0.84))
            }
            if isMIDILearning {
                Text("MIDI")
                    .font(.system(size: 7.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 4.5).padding(.vertical, 1)
                    .background(GlassPalette.ledAmber, in: Capsule())
            }
        }
        .frame(height: 16)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                isInteracting = true
                if dragStartValue == nil { dragStartValue = value }
                let prev = value
                let fine = NSEvent.modifierFlags.contains(.option) ? Float(0.25) : Float(1)
                let deltaPoints = Float(-gesture.translation.height + gesture.translation.width * 0.35)
                let next = clamped((dragStartValue ?? value) + deltaPoints / 150 * span * fine)
                if didCrossDefaultCenter(from: prev, to: next) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                value = next
            }
            .onEnded { _ in dragStartValue = nil; isInteracting = false }
    }

    private func apply(delta: Float) {
        let fine = NSEvent.modifierFlags.contains(.option) ? Float(0.25) : Float(1)
        isInteracting = true
        let prev = value
        let next = clamped(value + delta * fine)
        if didCrossDefaultCenter(from: prev, to: next) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        value = next
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            isInteracting = false
        }
    }

    private func didCrossDefaultCenter(from prev: Float, to next: Float) -> Bool {
        (prev < defaultValue && next >= defaultValue) || (prev > defaultValue && next <= defaultValue)
    }

    private func clamped(_ candidate: Float) -> Float {
        min(max(candidate, range.lowerBound), range.upperBound)
    }
}
