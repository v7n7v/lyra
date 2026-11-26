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
    public let onLivePadChange: ((Float, Float, Bool, Bool) -> Void)?

    @State private var isLockMode: Bool = false
    @State private var isDragging: Bool = false
    @State private var dragFilter: Float = 0
    @State private var dragWet: Float = 0.35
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
        audioEnergy: Float,
        onLivePadChange: ((Float, Float, Bool, Bool) -> Void)? = nil
    ) {
        self.deck = deck
        self.accentColor = accentColor
        self.secondaryColor = secondaryColor
        _filterValue = filterValue
        _fxWet = fxWet
        _fxEnabled = fxEnabled
        self.audioEnergy = audioEnergy
        self.onLivePadChange = onLivePadChange
    }

    private var activeFilter: Float {
        isDragging ? dragFilter : filterValue
    }

    private var activeWet: Float {
        isDragging ? dragWet : fxWet
    }

    private var clampedEnergy: Double {
        Double(min(max(audioEnergy, 0), 1))
    }

    private var isPadActive: Bool {
        fxEnabled || isDragging || abs(activeFilter) > 0.01
    }

    private var normalizedCursor: CGPoint {
        let x = CGFloat(min(max((activeFilter + 1) * 0.5, 0), 1))
        let y = CGFloat(min(max(1 - activeWet, 0), 1))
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
            .background(Color.black.opacity(0.56), in: shape)
            .glassEffect(.regular, in: shape)
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.65),
                                Color.white.opacity(isPadActive ? 0.36 : 0.20),
                                Color.white.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Layers

    private var padBackdrop: some View {
        ZStack {
            Color.black.opacity(0.42)

            LinearGradient(
                colors: [
                    GlassPalette.ledBlue.opacity(isPadActive ? 0.14 + clampedEnergy * 0.08 : 0.04),
                    Color.clear,
                    GlassPalette.ledAmber.opacity(isPadActive ? 0.14 + clampedEnergy * 0.08 : 0.04)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            LinearGradient(
                colors: [
                    GlassPalette.ledGreen.opacity(isPadActive ? 0.10 : 0.02),
                    Color.clear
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
        let currentTrail = trail
        let currentFilter = activeFilter

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isDragging && currentTrail.isEmpty)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, canvasSize in
                let w = max(1, canvasSize.width)
                let h = max(1, canvasSize.height)

                Self.drawCoordinateGrid(context: &context, width: w, height: h, active: active)
                Self.drawPearlTrail(context: &context, width: w, height: h, trail: currentTrail, now: now, filterValue: currentFilter)
                Self.drawReticleOrb(
                    context: &context,
                    width: w,
                    height: h,
                    cursor: cursor,
                    energy: energy,
                    active: active,
                    filterValue: currentFilter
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
                            dragFilter = 0
                            trail.removeAll()
                            if let onLivePadChange {
                                onLivePadChange(0, dragWet, false, true)
                            } else {
                                filterValue = 0
                                fxEnabled = false
                            }
                        } else {
                            if let onLivePadChange {
                                onLivePadChange(dragFilter, dragWet, true, true)
                            }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                dragFilter = 0
                trail.removeAll()
                if let onLivePadChange {
                    onLivePadChange(0, fxWet, false, true)
                } else {
                    filterValue = 0
                    fxEnabled = false
                }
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
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(
                    ledColor: isLockMode ? GlassPalette.ledAmber : GlassPalette.ledBlue,
                    isActive: isLockMode,
                    cornerRadius: 10
                )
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
        let f = activeFilter
        let filterText: String
        if f < -0.03 {
            filterText = String(format: "LPF %.0f%%", abs(f) * 100)
        } else if f > 0.03 {
            filterText = String(format: "HPF %.0f%%", f * 100)
        } else {
            filterText = "CENTER"
        }
        let wetText = String(format: "WET %.0f%%", activeWet * 100)
        return fxEnabled || isDragging ? "\(filterText) · \(wetText)" : "\(filterText) · DRY"
    }

    // MARK: - Interaction

    private func updateFromDrag(location: CGPoint, in size: CGSize) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let nx = min(max(location.x / w, 0), 1)
        let ny = min(max(location.y / h, 0), 1)

        let newFilter = Float(nx * 2 - 1)
        let newWet = Float(1 - ny)
        dragFilter = newFilter
        dragWet = newWet

        if let onLivePadChange {
            onLivePadChange(newFilter, newWet, true, false)
        } else {
            filterValue = newFilter
            fxWet = newWet
            if !fxEnabled {
                fxEnabled = true
            }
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
        filterValue: Float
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

            let segColor = curr.normalizedPoint.x < 0.48
                ? GlassPalette.ledBlue
                : (curr.normalizedPoint.x > 0.52 ? GlassPalette.ledAmber : GlassPalette.ledGreen)
            context.stroke(
                segment,
                with: .color(segColor.opacity(alpha * 0.45)),
                style: StrokeStyle(lineWidth: 2.5 + CGFloat(progress) * 6.5, lineCap: .round)
            )
            context.stroke(
                segment,
                with: .color(Color.white.opacity(alpha * 0.85)),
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
        filterValue: Float
    ) {
        let cx = cursor.x * width
        let cy = cursor.y * height
        let ledColor: Color = filterValue < -0.04
            ? GlassPalette.ledBlue
            : (filterValue > 0.04 ? GlassPalette.ledAmber : GlassPalette.ledGreen)

        // Subtle alignment hairlines
        let guideAlpha = active ? 0.34 : 0.12
        var hGuide = Path()
        hGuide.move(to: CGPoint(x: 0, y: cy))
        hGuide.addLine(to: CGPoint(x: width, y: cy))
        context.stroke(hGuide, with: .color(ledColor.opacity(guideAlpha)), lineWidth: 0.75)

        var vGuide = Path()
        vGuide.move(to: CGPoint(x: cx, y: 0))
        vGuide.addLine(to: CGPoint(x: cx, y: height))
        context.stroke(vGuide, with: .color(ledColor.opacity(guideAlpha)), lineWidth: 0.75)

        // High-contrast LED reticle bloom
        let haloRadius = CGFloat((active ? 15 : 9) + energy * 10)
        let haloRect = CGRect(x: cx - haloRadius, y: cy - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    ledColor.opacity(active ? 0.55 + energy * 0.22 : 0.18),
                    GlassPalette.ledGreen.opacity(active ? 0.22 : 0.04),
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
            with: .color(ledColor.opacity(active ? 0.95 : 0.50)),
            lineWidth: active ? 1.5 : 1.0
        )

        // Luminous white-hot center orb
        let coreRadius: CGFloat = active ? 4.2 : 3.2
        let coreRect = CGRect(x: cx - coreRadius, y: cy - coreRadius, width: coreRadius * 2, height: coreRadius * 2)
        context.fill(
            Path(ellipseIn: coreRect),
            with: .color(Color.white.opacity(active ? 0.98 : 0.72))
        )
    }
}
