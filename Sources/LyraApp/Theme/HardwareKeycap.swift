import SwiftUI
import LyraCore
import LyraStyle

// Overhaul ownership: E5 (wave 1). The keycap construction (plan section 5: wall, top-left chamfer, side shade,
// latched and pressed states, embossed legends) and the fader slot tick scale.
// FROZEN signatures: `View.hardwareKeycap(led:pose:metrics:)`, `View.embossedLegend()`,
// `SlotTickScale(orientation:majorEvery:count:)`.
//
// Construction of one key, back to front, all inside the key's own frame (a key never grows its layout):
//   recess well in the panel -> two contact shadows (fixed shapes, no live blur) -> the wall (the key's dark
//   side, `wallHeight` tall at rest) -> the face (soft side-to-side shade, top sheen, a top-left chamfer
//   stroke from light to dark) and, on the face, the LED lens.
// Poses: at rest the face sits on top of the full wall; latched, the face sits `latchedDrop` lower with its LED
// on; pressed, the face is fully sunk with an inner shadow and a slightly darker face. Only the face group
// moves (a short animation on a static drawing); nothing is redrawn per frame.
// LIGHT RULE: light stays inside the LED lens and the lit legend. No bloom, no wash on the face, no halo.

public extension View {
    /// A hardware keycap in `pose`, with an LED of `led` (nil = no LED). The LED is on whenever the key is
    /// latched or pressed, or whenever `isLit` says so (a light that reports something, on a key that does not stay
    /// down). The legend is embossed and centred on the face.
    func hardwareKeycap(led: Color?, pose: KeycapPose, isLit: Bool? = nil, metrics: KeycapMetrics = .standard) -> some View {
        modifier(HardwareKeycapBody(led: led, ledOn: isLit ?? (pose != .rest), pose: pose, metrics: metrics))
    }

    /// The stamped-in look for key labels and icons: a one-pixel dark copy straight under the legend (a
    /// zero-radius shadow, so it is a copy, not a blur). The backlit tint comes from `ledLegend` when the LED is on.
    func embossedLegend() -> some View {
        shadow(color: Color.black.opacity(KeycapStyle.embossBlack), radius: 0, x: 0, y: KeycapStyle.embossOffset)
    }
}

// MARK: - Pressed state from the button style

/// `Hardware3DButtonStyle` reports its pressed state up the view tree so the keycap built outside the button
/// can sink without any call-site change.
struct KeycapPressedKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension KeycapMetrics {
    /// The metrics of a key built through the older `hardware3DKeycap(cornerRadius:)` entry point: small radii
    /// get the small wall, everything else the standard one.
    static func legacy(cornerRadius: CGFloat) -> KeycapMetrics {
        cornerRadius <= KeycapMetricsStyle.legacySmallRadiusLimit
            ? KeycapMetrics(cornerRadius: cornerRadius, wallHeight: KeycapMetrics.small.wallHeight, latchedDrop: KeycapMetrics.small.latchedDrop)
            : KeycapMetrics(cornerRadius: cornerRadius, wallHeight: KeycapMetrics.standard.wallHeight, latchedDrop: KeycapMetrics.standard.latchedDrop)
    }
}

/// The face's resting state, for the animation trigger.
private struct KeycapStateKey: Equatable {
    var isLatched: Bool
    var isPressed: Bool
}

// MARK: - The keycap

struct HardwareKeycapBody: ViewModifier {
    var led: Color?
    var ledOn: Bool
    var pose: KeycapPose
    var metrics: KeycapMetrics

    @State private var buttonPressed = false

    /// A short travel on a static drawing: only the face group's offset animates.
    static let travel = Animation.easeOut(duration: KeycapStyle.travelSeconds)

    private var isPressed: Bool { pose == .pressed || buttonPressed }
    private var isLatched: Bool { pose == .latched }

    private func geometry(_ size: CGSize) -> KeycapGeometry {
        KeycapGeometry(
            width: Double(size.width), height: Double(size.height),
            cornerRadius: Double(metrics.cornerRadius),
            wallHeight: Double(metrics.wallHeight), latchedDrop: Double(metrics.latchedDrop)
        )
    }

    func body(content: Content) -> some View {
        let state = KeycapStateKey(isLatched: isLatched, isPressed: isPressed)
        content
            .embossedLegend()
            .visualEffect { [metrics] view, proxy in
                let g = KeycapGeometry(
                    width: Double(proxy.size.width), height: Double(proxy.size.height),
                    cornerRadius: Double(metrics.cornerRadius),
                    wallHeight: Double(metrics.wallHeight), latchedDrop: Double(metrics.latchedDrop)
                )
                let drop = g.drop(isLatched: state.isLatched, isPressed: state.isPressed)
                return view.offset(y: CGFloat(g.contentShift(drop: drop)))
            }
            .animation(Self.travel, value: state)
            .background {
                GeometryReader { proxy in
                    KeycapShell(
                        geometry: geometry(proxy.size),
                        led: led,
                        ledOn: ledOn,
                        isLatched: isLatched,
                        isPressed: isPressed
                    )
                    .animation(Self.travel, value: state)
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(KeycapPressedKey.self) { buttonPressed = $0 }
    }
}

/// The drawing of a key: well, contact shadows, wall, and the moving face.
private struct KeycapShell: View {
    let geometry: KeycapGeometry
    let led: Color?
    let ledOn: Bool
    let isLatched: Bool
    let isPressed: Bool

    var body: some View {
        let g = geometry
        let drop = CGFloat(g.drop(isLatched: isLatched, isPressed: isPressed))
        let wall = CGFloat(g.wall)
        let r = CGFloat(g.faceCornerRadius)
        let faceH = CGFloat(g.faceHeight)
        let body = RoundedRectangle(cornerRadius: r, style: .continuous)
        let well = RoundedRectangle(cornerRadius: r + KeycapStyle.wellCornerExtra, style: .continuous)

        ZStack(alignment: .top) {
            // Recess cut into the panel: dark floor, the panel's light catching its lower lip.
            well
                .fill(HardwareSurface.well)
                .overlay {
                    well.strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(KeycapStyle.wellRimTopBlack), Color.white.opacity(KeycapStyle.wellRimBottomWhite)], startPoint: .top, endPoint: .bottom),
                        lineWidth: KeycapStyle.wellRimWidth
                    )
                }
                .padding(-KeycapStyle.wellInset)

            // Contact shadows on the recess floor: fixed shapes (no live blur), tight and dark, then wide and faint.
            body.fill(Color.black.opacity(KeycapStyle.wideShadowBlack)).offset(y: wall * KeycapStyle.wideShadowWallFactor + KeycapStyle.wideShadowExtra)
            body.fill(Color.black.opacity(KeycapStyle.tightShadowBlack)).offset(y: KeycapStyle.tightShadowOffset)

            // The wall: the key's side, in shade (light is from the top-left). Its upper part only shows when the face
            // sits lower, where it reads as the dark gap of the recess.
            body
                .fill(LinearGradient(colors: [Color(KeycapStyle.wallTop), Color(KeycapStyle.wallBottom)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    // The crisp black lip around the wall.
                    body.strokeBorder(Color.black.opacity(KeycapStyle.wallLipBlack), lineWidth: KeycapStyle.wallLipWidth)
                }

            // The face and its LED move together; the animation is on the offset only.
            KeycapFace(radius: r, height: faceH, led: led, ledOn: ledOn, ledHeight: ledHeight, ledTop: ledTop, isPressed: isPressed, isLatched: isLatched)
                .offset(y: drop)
        }
    }

    /// LED lens height: a little thicker on tall keys (as before the rebuild).
    private var ledHeight: CGFloat {
        CGFloat(geometry.height >= KeycapStyle.ledTallKeyHeight ? KeycapStyle.ledHeightTall : KeycapStyle.ledHeightShort)
    }

    /// Top of the LED lens inside the face, measured from the face's own top (the face at rest has drop 0).
    private var ledTop: CGFloat {
        CGFloat(geometry.ledCenterY(drop: 0, ledHeight: Double(ledHeight))) - ledHeight * 0.5
    }
}

/// The key's top surface: matte rubber with a soft side shade, a faint top sheen, and a top-left chamfer.
private struct KeycapFace: View {
    let radius: CGFloat
    let height: CGFloat
    let led: Color?
    let ledOn: Bool
    let ledHeight: CGFloat
    let ledTop: CGFloat
    let isPressed: Bool
    let isLatched: Bool

    var body: some View {
        let face = RoundedRectangle(cornerRadius: radius, style: .continuous)

        face
            .fill(LinearGradient(colors: [HardwareSurface.capTop, HardwareSurface.capMid, HardwareSurface.capBottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                // Soft side-to-side shade (Mixxx: elevated keys shade from one side to the other).
                face.fill(LinearGradient(colors: [Color.white.opacity(KeycapStyle.faceSideLightWhite), Color.black.opacity(KeycapStyle.faceSideShadeBlack)], startPoint: .leading, endPoint: .trailing))
            }
            .overlay {
                // Gentle curvature: the top catches a little more.
                face.fill(LinearGradient(colors: [Color.white.opacity(KeycapStyle.faceSheenWhite), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: KeycapStyle.faceSheenEnd)))
            }
            .overlay {
                if isPressed {
                    // Sunk into the panel: darker face, inner shadow from the top-left edges.
                    ZStack {
                        face.fill(Color.black.opacity(KeycapStyle.pressedDarkenBlack))
                        face.fill(LinearGradient(colors: [Color.black.opacity(KeycapStyle.pressedTopShadowBlack), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: KeycapStyle.pressedTopShadowEnd)))
                        face.fill(LinearGradient(colors: [Color.black.opacity(KeycapStyle.pressedLeftShadowBlack), .clear], startPoint: .leading, endPoint: UnitPoint(x: KeycapStyle.pressedLeftShadowEnd, y: 0.5)))
                    }
                } else if isLatched {
                    // Latched keys sit lower: a slimmer shadow where the panel overhangs the top edge.
                    face.fill(LinearGradient(colors: [Color.black.opacity(KeycapStyle.latchedTopShadowBlack), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: KeycapStyle.latchedTopShadowEnd)))
                }
            }
            .overlay {
                // Top-left chamfer: light to dark along the diagonal. Quieter when sunk.
                face.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isPressed ? KeycapStyle.chamferLightWhitePressed : KeycapStyle.chamferLightWhite),
                            Color.white.opacity(isPressed ? KeycapStyle.chamferMidWhitePressed : KeycapStyle.chamferMidWhite),
                            Color.black.opacity(KeycapStyle.chamferDarkBlack)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: KeycapStyle.chamferWidth
                )
            }
            .frame(height: height)
            .overlay(alignment: .top) {
                if let led {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let ledW = min(KeycapStyle.ledMaxWidth, max(KeycapStyle.ledMinWidth, w * KeycapStyle.ledWidthShare))
                        HardwareLED(color: led, isOn: ledOn, width: ledW, height: ledHeight)
                            .position(x: w * 0.5, y: ledTop + ledHeight * 0.5)
                    }
                }
            }
    }
}

// MARK: - Slot tick scale

/// Which side of the slot the ticks go on (start = left / top, end = right / bottom).
public enum SlotTickSides: Sendable, Equatable {
    /// Both sides of a vertical slot, the top side of a horizontal one (as in the concept image).
    case automatic
    case both
    case start
    case end
}

/// Tick marks beside a fader slot (every tenth, major and minor). The view fills the fader's frame, so place
/// it behind or beside the fader with the same size; ticks run from `endInset` to `extent - endInset` along the
/// travel, which is half a cap length so they line up with the cap's centre at each end stop. Static drawing
/// (rendered asynchronously, once per size); it does not move or animate.
public struct SlotTickScale: View {
    public var orientation: HardwareLinearFaderOrientation
    /// Every `majorEvery`-th tick is major.
    public var majorEvery: Int
    public var count: Int
    public var sides: SlotTickSides
    /// Gap between each end of the scale and the first / last tick; nil = half of the usual cap length.
    public var endInset: CGFloat?

    public init(orientation: HardwareLinearFaderOrientation, majorEvery: Int = 5, count: Int = 11) {
        self.orientation = orientation
        self.majorEvery = majorEvery
        self.count = count
        self.sides = .automatic
        self.endInset = nil
    }

    /// The same scale with explicit sides and end inset.
    public init(orientation: HardwareLinearFaderOrientation, majorEvery: Int = 5, count: Int = 11, sides: SlotTickSides, endInset: CGFloat? = nil) {
        self.orientation = orientation
        self.majorEvery = majorEvery
        self.count = count
        self.sides = sides
        self.endInset = endInset
    }

    private var resolvedSides: SlotTickSides {
        guard sides == .automatic else { return sides }
        return orientation == .vertical ? .both : .start
    }

    private var resolvedInset: Double {
        Double(endInset ?? CGFloat(orientation == .vertical ? SlotTickStyle.verticalEndInset : SlotTickStyle.horizontalEndInset))
    }

    public var body: some View {
        Canvas(opaque: false, rendersAsynchronously: true) { context, size in
            let scale = max(1, context.environment.displayScale)
            let isVertical = orientation == .vertical
            let extent = Double(isVertical ? size.height : size.width)
            let ticks = SlotTickLayout.ticks(count: count, majorEvery: majorEvery, extent: extent, endInset: resolvedInset)
            let sides = resolvedSides
            let cross = isVertical ? size.width : size.height

            // Whole-pixel lines: snap to the device pixel grid so every tick is crisp.
            func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale + 0.5 / scale }

            var minor = Path()
            var major = Path()
            for tick in ticks {
                let along = snap(CGFloat(tick.position))
                let len = CGFloat(tick.length)
                var segments: [(CGFloat, CGFloat)] = []
                if sides == .both || sides == .start { segments.append((0, len)) }
                if sides == .both || sides == .end { segments.append((cross - len, cross)) }
                for (from, to) in segments {
                    var p = Path()
                    if isVertical {
                        p.move(to: CGPoint(x: from, y: along)); p.addLine(to: CGPoint(x: to, y: along))
                    } else {
                        p.move(to: CGPoint(x: along, y: from)); p.addLine(to: CGPoint(x: along, y: to))
                    }
                    if tick.isMajor { major.addPath(p) } else { minor.addPath(p) }
                }
            }
            let line = 1.0 / scale
            context.stroke(minor, with: .color(Color.white.opacity(SlotTickStyle.minorWhite)), lineWidth: max(line, SlotTickStyle.minimumLineWidth))
            context.stroke(major, with: .color(Color.white.opacity(SlotTickStyle.majorWhite)), lineWidth: max(line, SlotTickStyle.minimumLineWidth))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
