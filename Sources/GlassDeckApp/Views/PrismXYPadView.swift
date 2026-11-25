import SwiftUI
import GlassDeckCore

/// Interactive 2D macOS 27 Liquid Glass XY Touch-FX Pad.
/// X-axis sweeps bi-polar Resonant Filter (-1 LPF ... 0 ... +1 HPF);
/// Y-axis sweeps FX Wet (0 bottom ... 1 top) and auto-engages FX while dragging.
@MainActor
public struct PrismXYPadView: View {
    public let deck: DeckID
    public let accentColor: Color
    public let secondaryColor: Color
    @Binding public var filterValue: Float
    @Binding public var fxWet: Float
    @Binding public var fxEnabled: Bool
    public let audioEnergy: Float

    @State private var isLockMode: Bool = false
    @State private var isDragging: Bool = false
    @State private var trail: [TrailSample] = []

    private struct TrailSample: Sendable {
        let normalizedPoint: CGPoint
        let timestamp: TimeInterval
    }

    public init(
        deck: DeckID,
        accentColor: Color,
        secondaryColor: Color,
        filterValue: Binding<Float>,
        fxWet: Binding<Float>,
        fxEnabled: Binding<Bool>,
        audioEnergy: Float
    ) {
        self.deck = deck
        self.accentColor = accentColor
        self.secondaryColor = secondaryColor
        _filterValue = filterValue
        _fxWet = fxWet
        _fxEnabled = fxEnabled
        self.audioEnergy = audioEnergy
    }

    private var clampedEnergy: Double {
        Double(min(max(audioEnergy, 0), 1))
    }

    private var isPadActive: Bool {
        fxEnabled || isDragging || abs(filterValue) > 0.01
    }

    private var normalizedCursor: CGPoint {
        let x = CGFloat(min(max((filterValue + 1) * 0.5, 0), 1))
        let y = CGFloat(min(max(1 - fxWet, 0), 1))
        return CGPoint(x: x, y: y)
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            ZStack {
                padBackdrop
                padCanvas(size: size)
                padHitSurface(size: size)
                padHUD
            }
            .background(Color.black.opacity(0.24), in: shape)
            .glassEffect(.regular, in: shape)
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isPadActive ? 0.42 : 0.24),
                                Color.white.opacity(0.08),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Layers

    private var padBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.white.opacity(0.05),
                    Color.black.opacity(0.14)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Whisper-soft studio glass directional tint when active
            LinearGradient(
                colors: [
                    accentColor.opacity(isPadActive ? 0.08 + clampedEnergy * 0.05 : 0.02),
                    Color.clear,
                    secondaryColor.opacity(isPadActive ? 0.08 + clampedEnergy * 0.05 : 0.02)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
    }

    private func padCanvas(size: CGSize) -> some View {
        let cursor = normalizedCursor
        let energy = clampedEnergy
        let active = isPadActive
        let currentTrail = trail
        let accent = accentColor

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isDragging && currentTrail.isEmpty && !fxEnabled)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, canvasSize in
                let w = max(1, canvasSize.width)
                let h = max(1, canvasSize.height)

                Self.drawCoordinateGrid(context: &context, width: w, height: h, active: active)
                Self.drawPearlTrail(context: &context, width: w, height: h, trail: currentTrail, now: now, accent: accent)
                Self.drawReticleOrb(
                    context: &context,
                    width: w,
                    height: h,
                    cursor: cursor,
                    energy: energy,
                    active: active,
                    accent: accent
                )
            }
        }
        .allowsHitTesting(false)
    }

    private func padHitSurface(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        isDragging = true
                        updateFromDrag(location: gesture.location, in: size)
                    }
                    .onEnded { _ in
                        isDragging = false
                        if !isLockMode {
                            filterValue = 0
                            fxEnabled = false
                            trail.removeAll()
                        }
                    }
            )
            .onTapGesture(count: 2) {
                filterValue = 0
                fxEnabled = false
                trail.removeAll()
            }
            .help("Drag: X = Filter (LPF/HPF), Y = FX Wet · Double-click resets")
    }

    private var padHUD: some View {
        VStack {
            HStack(spacing: 6) {
                Text(telemetryLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.32), in: Capsule())
                    .allowsHitTesting(false)

                Spacer()

                Button {
                    isLockMode.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isLockMode ? "lock.fill" : "hand.tap.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text(isLockMode ? "LOCK" : "HOLD")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .liquidGlassPill(
                        tint: isLockMode ? accentColor.opacity(0.24) : nil,
                        interactive: true
                    )
                }
                .buttonStyle(.plain)
                .help(isLockMode ? "LOCK Mode: holds FX position after release" : "HOLD Mode: snaps filter & FX off on release")
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)

            Spacer()

            HStack {
                Text("LPF")
                    .foregroundStyle(Color.white.opacity(0.58))
                Spacer()
                Text("FX WET")
                    .foregroundStyle(Color.white.opacity(0.46))
                Spacer()
                Text("HPF")
                    .foregroundStyle(Color.white.opacity(0.58))
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
            .allowsHitTesting(false)
        }
    }

    private var telemetryLabel: String {
        let filterText: String
        if filterValue < -0.03 {
            filterText = String(format: "LPF %.0f%%", abs(filterValue) * 100)
        } else if filterValue > 0.03 {
            filterText = String(format: "HPF %.0f%%", filterValue * 100)
        } else {
            filterText = "CENTER"
        }
        let wetText = String(format: "WET %.0f%%", fxWet * 100)
        return fxEnabled || isDragging ? "\(filterText) · \(wetText)" : "\(filterText) · DRY"
    }

    // MARK: - Interaction

    private func updateFromDrag(location: CGPoint, in size: CGSize) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let nx = min(max(location.x / w, 0), 1)
        let ny = min(max(location.y / h, 0), 1)

        filterValue = Float(nx * 2 - 1)
        fxWet = Float(1 - ny)
        if !fxEnabled {
            fxEnabled = true
        }

        let now = Date.timeIntervalSinceReferenceDate
        trail.append(TrailSample(normalizedPoint: CGPoint(x: nx, y: ny), timestamp: now))
        trail.removeAll { now - $0.timestamp > 0.45 }
        if trail.count > 24 {
            trail.removeFirst(trail.count - 24)
        }
    }

    // MARK: - Canvas Drawing

    private nonisolated static func drawCoordinateGrid(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        active: Bool
    ) {
        let cols = 8
        let rows = 4
        let hairline = Color.white.opacity(active ? 0.09 : 0.06)

        for i in 1..<cols where i != cols / 2 {
            let x = width * CGFloat(i) / CGFloat(cols)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: height))
            context.stroke(line, with: .color(hairline), lineWidth: 0.5)
        }

        for j in 1..<rows where j != rows / 2 {
            let y = height * CGFloat(j) / CGFloat(rows)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: width, y: y))
            context.stroke(line, with: .color(hairline), lineWidth: 0.5)
        }

        // Clean center bypass crosshair
        var centerV = Path()
        centerV.move(to: CGPoint(x: width * 0.5, y: 0))
        centerV.addLine(to: CGPoint(x: width * 0.5, y: height))
        context.stroke(centerV, with: .color(Color.white.opacity(0.18)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

        var centerH = Path()
        centerH.move(to: CGPoint(x: 0, y: height * 0.5))
        centerH.addLine(to: CGPoint(x: width, y: height * 0.5))
        context.stroke(centerH, with: .color(Color.white.opacity(0.15)), lineWidth: 0.75)
    }

    private nonisolated static func drawPearlTrail(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        trail: [TrailSample],
        now: TimeInterval,
        accent: Color
    ) {
        let alive = trail.filter { now - $0.timestamp <= 0.45 }
        guard alive.count >= 2 else { return }

        for index in 1..<alive.count {
            let prev = alive[index - 1]
            let curr = alive[index]
            let age = now - curr.timestamp
            let life = max(0, 1 - age / 0.45)
            let progress = Double(index) / Double(alive.count - 1)
            let alpha = life * progress

            let p0 = CGPoint(x: prev.normalizedPoint.x * width, y: prev.normalizedPoint.y * height)
            let p1 = CGPoint(x: curr.normalizedPoint.x * width, y: curr.normalizedPoint.y * height)

            var segment = Path()
            segment.move(to: p0)
            segment.addLine(to: p1)

            context.stroke(
                segment,
                with: .color(accent.opacity(alpha * 0.28)),
                style: StrokeStyle(lineWidth: 2.5 + CGFloat(progress) * 6, lineCap: .round)
            )
            context.stroke(
                segment,
                with: .color(Color.white.opacity(alpha * 0.75)),
                style: StrokeStyle(lineWidth: 1.0 + CGFloat(progress) * 2.2, lineCap: .round)
            )
        }
    }

    private nonisolated static func drawReticleOrb(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        cursor: CGPoint,
        energy: Double,
        active: Bool,
        accent: Color
    ) {
        let cx = cursor.x * width
        let cy = cursor.y * height

        // Subtle alignment hairlines
        let guideAlpha = active ? 0.22 : 0.10
        var hGuide = Path()
        hGuide.move(to: CGPoint(x: 0, y: cy))
        hGuide.addLine(to: CGPoint(x: width, y: cy))
        context.stroke(hGuide, with: .color(Color.white.opacity(guideAlpha)), lineWidth: 0.6)

        var vGuide = Path()
        vGuide.move(to: CGPoint(x: cx, y: 0))
        vGuide.addLine(to: CGPoint(x: cx, y: height))
        context.stroke(vGuide, with: .color(Color.white.opacity(guideAlpha)), lineWidth: 0.6)

        // Soft pearl-silver glass bloom
        let haloRadius = CGFloat((active ? 13 : 9) + energy * 9)
        let haloRect = CGRect(x: cx - haloRadius, y: cy - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    Color.white.opacity(active ? 0.36 + energy * 0.16 : 0.14),
                    accent.opacity(active ? 0.18 : 0.05),
                    .clear
                ]),
                center: CGPoint(x: cx, y: cy),
                startRadius: 1,
                endRadius: haloRadius
            )
        )

        // Precision frosted ring
        let ringRadius = CGFloat((active ? 9.5 : 7.0) + energy * 3.0)
        let ringRect = CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(Color.white.opacity(active ? 0.85 : 0.45)),
            lineWidth: active ? 1.3 : 0.9
        )

        // Luminous silver-white center orb
        let coreRadius: CGFloat = active ? 4.2 : 3.2
        let coreRect = CGRect(x: cx - coreRadius, y: cy - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
        context.fill(
            Path(ellipseIn: coreRect),
            with: .color(Color.white.opacity(active ? 0.98 : 0.72))
        )
    }
}
