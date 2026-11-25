import SwiftUI
import GlassDeckCore

/// Interactive 2D Liquid Glass XY Touch-FX Pad.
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
            ZStack {
                padBackdrop
                padCanvas(size: size)
                padHitSurface(size: size)
                padHUD
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                accentColor.opacity(isPadActive ? 0.72 : 0.35),
                                secondaryColor.opacity(isPadActive ? 0.60 : 0.25),
                                .white.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: isPadActive ? 1.1 : 0.75
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: (filterValue >= 0 ? secondaryColor : accentColor).opacity(isPadActive ? 0.38 : 0.12),
                radius: isPadActive ? 10 : 4
            )
        }
    }

    // MARK: - Layers

    private var padBackdrop: some View {
        ZStack {
            Color.black.opacity(0.45)

            // Chromatic LPF (left) <-> HPF (right) ambient field
            LinearGradient(
                colors: [
                    accentColor.opacity(0.22 + clampedEnergy * 0.14),
                    Color.black.opacity(0.18),
                    secondaryColor.opacity(0.22 + clampedEnergy * 0.14)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Vertical wet boost glow toward top edge
            LinearGradient(
                colors: [
                    secondaryColor.opacity(isPadActive ? 0.22 : 0.08),
                    .clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
    }

    private func padCanvas(size: CGSize) -> some View {
        let cursor = normalizedCursor
        let energy = clampedEnergy
        let active = isPadActive
        let currentFilter = filterValue
        let currentTrail = trail
        let accent = accentColor
        let secondary = secondaryColor

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isDragging && currentTrail.isEmpty && !fxEnabled)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, canvasSize in
                let w = max(1, canvasSize.width)
                let h = max(1, canvasSize.height)

                Self.drawCoordinateGrid(context: &context, width: w, height: h, accent: accent, secondary: secondary, active: active)
                Self.drawPlasmaTrail(context: &context, width: w, height: h, trail: currentTrail, now: now, accent: accent, secondary: secondary)
                Self.drawReticleOrb(
                    context: &context,
                    width: w,
                    height: h,
                    cursor: cursor,
                    filterValue: currentFilter,
                    energy: energy,
                    active: active,
                    accent: accent,
                    secondary: secondary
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
                    .font(.system(size: 8.5, weight: .black, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            (filterValue < -0.02 ? accentColor : (filterValue > 0.02 ? secondaryColor : Color.white)).opacity(0.35),
                            lineWidth: 0.75
                        )
                    )
                    .allowsHitTesting(false)

                Spacer()

                Button {
                    isLockMode.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isLockMode ? "lock.fill" : "hand.tap.fill")
                            .font(.system(size: 7.5, weight: .bold))
                        Text(isLockMode ? "LOCK" : "HOLD")
                            .font(.system(size: 8, weight: .black, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .liquidGlassPill(
                        tint: (isLockMode ? secondaryColor : accentColor).opacity(isLockMode ? 0.58 : 0.34),
                        interactive: true
                    )
                }
                .buttonStyle(.plain)
                .help(isLockMode ? "LOCK Mode: holds FX position after release" : "HOLD Mode: snaps filter & FX off on release")
            }
            .padding(.horizontal, 7)
            .padding(.top, 5)

            Spacer()

            HStack {
                Text("LPF")
                    .foregroundStyle(accentColor.opacity(0.85))
                Spacer()
                Text("0")
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                Text("HPF")
                    .foregroundStyle(secondaryColor.opacity(0.85))
            }
            .font(.system(size: 7.5, weight: .black, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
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
        trail.removeAll { now - $0.timestamp > 0.5 }
        if trail.count > 26 {
            trail.removeFirst(trail.count - 26)
        }
    }

    // MARK: - Canvas Drawing

    private nonisolated static func drawCoordinateGrid(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        accent: Color,
        secondary: Color,
        active: Bool
    ) {
        let cols = 8
        let rows = 4
        let minorColor = Color.white.opacity(active ? 0.11 : 0.07)

        for i in 1..<cols where i != cols / 2 {
            let x = width * CGFloat(i) / CGFloat(cols)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: height))
            context.stroke(line, with: .color(minorColor), lineWidth: 0.6)
        }

        for j in 1..<rows where j != rows / 2 {
            let y = height * CGFloat(j) / CGFloat(rows)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: width, y: y))
            context.stroke(line, with: .color(minorColor), lineWidth: 0.6)
        }

        // Luminous center bypass crosshair
        var centerV = Path()
        centerV.move(to: CGPoint(x: width * 0.5, y: 0))
        centerV.addLine(to: CGPoint(x: width * 0.5, y: height))
        context.stroke(centerV, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

        var centerH = Path()
        centerH.move(to: CGPoint(x: 0, y: height * 0.5))
        centerH.addLine(to: CGPoint(x: width, y: height * 0.5))
        context.stroke(
            centerH,
            with: .linearGradient(
                Gradient(colors: [accent.opacity(0.28), .white.opacity(0.20), secondary.opacity(0.28)]),
                startPoint: CGPoint(x: 0, y: height * 0.5),
                endPoint: CGPoint(x: width, y: height * 0.5)
            ),
            lineWidth: 0.85
        )
    }

    private nonisolated static func drawPlasmaTrail(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        trail: [TrailSample],
        now: TimeInterval,
        accent: Color,
        secondary: Color
    ) {
        let alive = trail.filter { now - $0.timestamp <= 0.5 }
        guard alive.count >= 2 else { return }

        for index in 1..<alive.count {
            let prev = alive[index - 1]
            let curr = alive[index]
            let age = now - curr.timestamp
            let life = max(0, 1 - age / 0.5)
            let progress = Double(index) / Double(alive.count - 1)
            let alpha = life * progress

            let p0 = CGPoint(x: prev.normalizedPoint.x * width, y: prev.normalizedPoint.y * height)
            let p1 = CGPoint(x: curr.normalizedPoint.x * width, y: curr.normalizedPoint.y * height)

            var segment = Path()
            segment.move(to: p0)
            segment.addLine(to: p1)

            let color = curr.normalizedPoint.x < 0.5 ? accent : secondary
            context.stroke(
                segment,
                with: .color(color.opacity(alpha * 0.45)),
                style: StrokeStyle(lineWidth: 2 + CGFloat(progress) * 9, lineCap: .round)
            )
            context.stroke(
                segment,
                with: .color(.white.opacity(alpha * 0.85)),
                style: StrokeStyle(lineWidth: 0.8 + CGFloat(progress) * 2.5, lineCap: .round)
            )
        }
    }

    private nonisolated static func drawReticleOrb(
        context: inout GraphicsContext,
        width: CGFloat,
        height: CGFloat,
        cursor: CGPoint,
        filterValue: Float,
        energy: Double,
        active: Bool,
        accent: Color,
        secondary: Color
    ) {
        let cx = cursor.x * width
        let cy = cursor.y * height
        let orbColor = filterValue < -0.02 ? accent : (filterValue > 0.02 ? secondary : accent.opacity(0.85))

        // Live tracking reticle crosshairs
        let lineAlpha = active ? 0.34 : 0.14
        var hGuide = Path()
        hGuide.move(to: CGPoint(x: 0, y: cy))
        hGuide.addLine(to: CGPoint(x: width, y: cy))
        context.stroke(hGuide, with: .color(orbColor.opacity(lineAlpha)), lineWidth: 0.8)

        var vGuide = Path()
        vGuide.move(to: CGPoint(x: cx, y: 0))
        vGuide.addLine(to: CGPoint(x: cx, y: height))
        context.stroke(vGuide, with: .color(orbColor.opacity(lineAlpha)), lineWidth: 0.8)

        // Audio-reactive halo bloom
        let haloRadius = CGFloat((active ? 14 : 9) + energy * 14)
        let haloRect = CGRect(x: cx - haloRadius, y: cy - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    orbColor.opacity(active ? 0.58 + energy * 0.25 : 0.22),
                    secondary.opacity(active ? 0.22 : 0.08),
                    .clear
                ]),
                center: CGPoint(x: cx, y: cy),
                startRadius: 1,
                endRadius: haloRadius
            )
        )

        // Outer reactive ring
        let ringRadius = CGFloat((active ? 9 : 6.5) + energy * 4.5)
        let ringRect = CGRect(x: cx - ringRadius, y: cy - ringRadius, width: ringRadius * 2, height: ringRadius * 2)
        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(orbColor.opacity(active ? 0.92 : 0.5)),
            lineWidth: active ? 1.5 : 1.0
        )

        // Specular orb core
        let coreRadius: CGFloat = active ? 4.2 : 3.2
        let coreRect = CGRect(x: cx - coreRadius, y: cy - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
        context.fill(
            Path(ellipseIn: coreRect),
            with: .color(active ? .white : .white.opacity(0.75))
        )
    }
}
