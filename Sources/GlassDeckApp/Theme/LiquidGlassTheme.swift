import SwiftUI
import GlassDeckCore

public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    public var deckA: Color {
        switch self {
        case .prismNeon: return Color(red: 0.48, green: 0.72, blue: 0.98)     // Frosted Apple Sky-Silver
        case .cyberSunset: return Color(red: 0.86, green: 0.76, blue: 0.58)   // Warm Champagne Silver
        case .emeraldPulse: return Color(red: 0.54, green: 0.82, blue: 0.72)  // Frosted Sage Silver
        }
    }

    public var deckASecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 0.32, green: 0.50, blue: 0.76)     // Studio Slate Blue
        case .cyberSunset: return Color(red: 0.62, green: 0.52, blue: 0.38)   // Brushed Bronze
        case .emeraldPulse: return Color(red: 0.34, green: 0.58, blue: 0.52)  // Deep Slate Sage
        }
    }

    public var deckB: Color {
        switch self {
        case .prismNeon: return Color(red: 0.92, green: 0.72, blue: 0.48)     // Frosted Titanium-Sand
        case .cyberSunset: return Color(red: 0.68, green: 0.64, blue: 0.86)   // Frosted Twilight Slate
        case .emeraldPulse: return Color(red: 0.86, green: 0.64, blue: 0.62)  // Frosted Rose Titanium
        }
    }

    public var deckBSecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 0.68, green: 0.52, blue: 0.36)     // Warm Brushed Sand
        case .cyberSunset: return Color(red: 0.48, green: 0.46, blue: 0.66)   // Muted Slate Violet
        case .emeraldPulse: return Color(red: 0.64, green: 0.46, blue: 0.46)  // Warm Quartz
        }
    }

    public var fxAccent: Color {
        switch self {
        case .prismNeon: return Color(red: 0.74, green: 0.76, blue: 0.88)     // Frosted Platinum-Indigo
        case .cyberSunset: return Color(red: 0.78, green: 0.78, blue: 0.84)   // Brushed Platinum
        case .emeraldPulse: return Color(red: 0.72, green: 0.78, blue: 0.84)  // Cool Silver Mist
        }
    }

    public func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }

    public func secondary(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckASecondary
        case .b: return deckBSecondary
        }
    }
}

public enum GlassPalette {
    public static let obsidian = Color(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    public static let deckA = Color(red: 0.48, green: 0.72, blue: 0.98)
    public static let deckASoft = Color(red: 0.32, green: 0.50, blue: 0.76)
    public static let deckB = Color(red: 0.92, green: 0.72, blue: 0.48)
    public static let deckBSoft = Color(red: 0.68, green: 0.52, blue: 0.36)
    public static let amber = Color(red: 0.92, green: 0.72, blue: 0.36)
    public static let emerald = Color(red: 0.24, green: 0.82, blue: 0.56)
    public static let crimson = Color(red: 0.94, green: 0.32, blue: 0.36)
    public static let violet = Color(red: 0.66, green: 0.68, blue: 0.84)

    // Pronounced Mixxx-inspired hardware LED colors for tactile 3D controls.
    public static let ledRed = Color(red: 1.0, green: 0.18, blue: 0.28)
    public static let ledGreen = Color(red: 0.08, green: 0.92, blue: 0.46)
    public static let ledBlue = Color(red: 0.12, green: 0.65, blue: 1.0)
    public static let ledAmber = Color(red: 1.0, green: 0.56, blue: 0.12)

    public static func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }
}

@MainActor
public struct AmbientGlassBackdrop: View {
    public var crossfader: Float
    public var bassEnergyA: Float
    public var bassEnergyB: Float
    public var isPlayingA: Bool
    public var isPlayingB: Bool
    public var theme: StudioColorTheme

    public init(
        crossfader: Float,
        bassEnergyA: Float,
        bassEnergyB: Float,
        isPlayingA: Bool,
        isPlayingB: Bool,
        theme: StudioColorTheme = .prismNeon
    ) {
        self.crossfader = crossfader
        self.bassEnergyA = bassEnergyA
        self.bassEnergyB = bassEnergyB
        self.isPlayingA = isPlayingA
        self.isPlayingB = isPlayingB
        self.theme = theme
    }

    private var mix: Double { Double((min(max(crossfader, -1), 1) + 1) / 2) } // 0=A, 1=B
    private var energyA: Double { Double(min(max(bassEnergyA, 0), 1)) }
    private var energyB: Double { Double(min(max(bassEnergyB, 0), 1)) }

    public var body: some View {
        let baseDark = Color(red: 0.047, green: 0.051, blue: 0.063)   // #0C0D10
        let baseSlate = Color(red: 0.078, green: 0.086, blue: 0.106)  // #14161B
        let studioLightA = (isPlayingA ? 0.10 : 0.06) + energyA * 0.05
        let studioLightB = (isPlayingB ? 0.10 : 0.06) + energyB * 0.05
        let centerX = Float(0.35 + mix * 0.30)

        ZStack {
            baseDark

            // Calm, architectural macOS dark frosted wallpaper MeshGradient.
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.5, 0), .init(1, 0),
                    .init(0, 0.5), .init(centerX, 0.48), .init(1, 0.5),
                    .init(0, 1), .init(0.5, 1), .init(1, 1)
                ],
                colors: [
                    baseDark,
                    Color(red: 0.086, green: 0.094, blue: 0.118),
                    baseDark,
                    theme.deckA.opacity(studioLightA),
                    baseSlate,
                    theme.deckB.opacity(studioLightB),
                    baseDark,
                    Color(red: 0.065, green: 0.071, blue: 0.088),
                    baseDark
                ]
            )

            // Ultra-subtle studio silver-white light diffusion via zero-blur RadialGradients.
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let diffX = 0.25 + mix * 0.50

                ZStack {
                    RadialGradient(
                        colors: [Color.white.opacity(0.08), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: w * 0.32
                    )
                    .frame(width: w * 0.64, height: w * 0.64)
                    .position(x: w * diffX, y: h * 0.28)

                    RadialGradient(
                        colors: [theme.fxAccent.opacity(0.07), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: w * 0.28
                    )
                    .frame(width: w * 0.56, height: w * 0.56)
                    .position(x: w * (1.0 - diffX * 0.45), y: h * 0.72)
                }
            }

            // Soft vignette for crisp glass contrast and legibility.
            RadialGradient(
                colors: [.clear, Color.black.opacity(0.36)],
                center: .center,
                startRadius: 280,
                endRadius: 980
            )
        }
        .animation(.easeOut(duration: 0.22), value: mix)
        .animation(.easeInOut(duration: 0.30), value: theme)
        .ignoresSafeArea()
    }
}

/// Physical keycap press: the legend sinks 1 pt and dims slightly, like a real
/// rubber cap bottoming out (no scale tricks).
public struct Hardware3DButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed ? 1.0 : 0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(.easeOut(duration: 0.05), value: configuration.isPressed)
    }
}

/// Console hardware surface colours (anodized dark aluminium, matte rubber caps).
public enum HardwareSurface {
    public static let panelTop = Color(red: 0.112, green: 0.120, blue: 0.140)
    public static let panelMid = Color(red: 0.084, green: 0.090, blue: 0.106)
    public static let panelBottom = Color(red: 0.068, green: 0.072, blue: 0.086)
    public static let well = Color(red: 0.020, green: 0.022, blue: 0.027)
    public static let capTop = Color(red: 0.262, green: 0.274, blue: 0.312)
    public static let capMid = Color(red: 0.188, green: 0.196, blue: 0.226)
    public static let capBottom = Color(red: 0.136, green: 0.142, blue: 0.166)
    public static let recess = Color(red: 0.035, green: 0.038, blue: 0.046)
}

/// A real LED light pipe: dark tinted lens when off; when on, a white-hot core,
/// a coloured bloom that spills past the lens, and soft light cast up onto the
/// cap face. Only the LED emits — the cap itself stays matte.
public struct HardwareLED: View {
    public var color: Color
    public var isOn: Bool
    public var width: CGFloat
    public var height: CGFloat

    public init(color: Color, isOn: Bool, width: CGFloat = 22, height: CGFloat = 3) {
        self.color = color
        self.isOn = isOn
        self.width = width
        self.height = height
    }

    public var body: some View {
        ZStack {
            if isOn {
                // Bloom: light scattering around the lens.
                Capsule()
                    .fill(EllipticalGradient(colors: [color.opacity(0.80), color.opacity(0.28), .clear], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
                    .frame(width: width + 20, height: height + 14)
            }
            Capsule()
                .fill(isOn
                      ? AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.96), color, color.opacity(0.92)], startPoint: .top, endPoint: .bottom))
                      : AnyShapeStyle(LinearGradient(colors: [Color.black.opacity(0.85), color.opacity(0.22)], startPoint: .top, endPoint: .bottom)))
                .overlay {
                    Capsule().strokeBorder(isOn ? color.opacity(0.9) : Color.white.opacity(0.07), lineWidth: 0.5)
                }
                .frame(width: width, height: height)
        }
        .allowsHitTesting(false)
    }
}

private struct HardwareKeycapModifier: ViewModifier {
    var ledColor: Color?
    var isActive: Bool
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let well = RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
        let cap = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let lit = isActive && ledColor != nil

        content
            .background {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        // Recess cut into the panel: dark floor, light catching its lower lip.
                        well
                            .fill(HardwareSurface.well)
                            .overlay {
                                well.strokeBorder(
                                    LinearGradient(colors: [Color.black.opacity(0.8), Color.white.opacity(0.11)], startPoint: .top, endPoint: .bottom),
                                    lineWidth: 1
                                )
                            }
                            .padding(-2.5)

                        // Cap's contact shadow on the recess floor.
                        cap
                            .fill(Color.black.opacity(0.65))
                            .offset(y: 1.6)

                        // Matte rubber cap with a gently convex face.
                        cap
                            .fill(LinearGradient(colors: [HardwareSurface.capTop, HardwareSurface.capMid, HardwareSurface.capBottom], startPoint: .top, endPoint: .bottom))
                            .overlay {
                                cap.fill(LinearGradient(colors: [Color.white.opacity(0.075), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.55)))
                            }
                            .overlay {
                                if lit, let ledColor {
                                    // Light from the LED washing up the lower cap face.
                                    cap.fill(
                                        RadialGradient(
                                            colors: [ledColor.opacity(0.26), ledColor.opacity(0.07), .clear],
                                            center: UnitPoint(x: 0.5, y: 1.0),
                                            startRadius: 0,
                                            endRadius: max(18, size.height * 0.95)
                                        )
                                    )
                                }
                            }
                            .overlay {
                                cap.strokeBorder(
                                    LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.05), Color.black.opacity(0.55)], startPoint: .top, endPoint: .bottom),
                                    lineWidth: 0.85
                                )
                            }
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if let ledColor {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let ledW = min(30, max(10, w * 0.32))
                        HardwareLED(color: ledColor, isOn: isActive, width: ledW, height: proxy.size.height >= 44 ? 3 : 2.5)
                            .position(x: w * 0.5, y: proxy.size.height - (proxy.size.height >= 44 ? 6 : 4.5))
                    }
                }
            }
    }
}

/// Backlit legend: the label is tinted by the LED and emits a faint halo when on.
private struct LEDLegendModifier: ViewModifier {
    var color: Color
    var isOn: Bool
    var offColor: Color

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn ? color : offColor)
            .shadow(color: isOn ? color.opacity(0.65) : .clear, radius: isOn ? 3.5 : 0)
    }
}

/// Hardware replacement for segmented pickers: a row of mini keycaps where the
/// selected key lights its LED and backlit legend.
public struct HardwareSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(value: Value, label: String)]
    var ledColor: Color
    var height: CGFloat

    public init(selection: Binding<Value>, options: [(value: Value, label: String)], ledColor: Color = GlassPalette.ledBlue, height: CGFloat = 26) {
        _selection = selection
        self.options = options
        self.ledColor = ledColor
        self.height = height
    }

    public var body: some View {
        HStack(spacing: 5) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(.system(size: 11, weight: .semibold))
                        .ledLegend(ledColor, isOn: isOn, offColor: Color.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .offset(y: -1.5)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: ledColor, isActive: isOn, cornerRadius: 7)
            }
        }
        .padding(.horizontal, 2.5)
    }
}

public extension View {
    /// Anodized aluminium console panel (opaque: no backdrop blur, so moving
    /// content beneath or inside never forces the compositor to re-blur).
    func liquidGlassCard(
        tint: Color? = nil,
        cornerRadius: CGFloat = 22,
        glowIntensity: Double = 0.24
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self.background {
            shape
                .fill(LinearGradient(colors: [HardwareSurface.panelTop, HardwareSurface.panelMid, HardwareSurface.panelBottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.045), .clear], startPoint: .top, endPoint: .center))
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.03), Color.black.opacity(0.55)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                }
                .shadow(color: Color.black.opacity(0.5), radius: 16, y: 8)
                .allowsHitTesting(false)
        }
    }

    /// Small capsule surface. Interactive pills are raised mini-keys; static
    /// pills are recessed readout windows.
    func liquidGlassPill(tint: Color? = nil, interactive: Bool = true) -> some View {
        self.background {
            ZStack {
                if interactive {
                    Capsule().fill(LinearGradient(colors: [HardwareSurface.capTop, HardwareSurface.capBottom], startPoint: .top, endPoint: .bottom))
                    if let tint { Capsule().fill(tint.opacity(0.14)) }
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.18), Color.black.opacity(0.5)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                } else {
                    Capsule().fill(HardwareSurface.recess)
                    if let tint { Capsule().fill(tint.opacity(0.12)) }
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.75), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// Physical keycap in a recessed well with an LED light pipe. The cap never
    /// floods with colour; only the LED (and the light it casts) changes.
    func hardware3DKeycap(
        ledColor: Color? = nil,
        isActive: Bool = false,
        cornerRadius: CGFloat = 12
    ) -> some View {
        modifier(HardwareKeycapModifier(ledColor: ledColor, isActive: isActive, cornerRadius: cornerRadius))
    }

    /// Tints a button legend with its LED colour and adds a faint emitted halo when on.
    func ledLegend(_ color: Color, isOn: Bool, offColor: Color = Color.white.opacity(0.88)) -> some View {
        modifier(LEDLegendModifier(color: color, isOn: isOn, offColor: offColor))
    }
}

/// The Lyra mark: a black record inside a blue → violet → amber light ring,
/// with three lyre strings (which double as level bars) on the label.
public struct LyraMark: View {
    public var size: CGFloat

    public init(size: CGFloat = 26) { self.size = size }

    private static let ring = AngularGradient(
        colors: [
            Color(red: 0.25, green: 0.66, blue: 1.0),
            Color(red: 0.58, green: 0.45, blue: 1.0),
            Color(red: 1.0, green: 0.70, blue: 0.30)
        ],
        center: .center,
        startAngle: .degrees(0),
        endAngle: .degrees(300)
    )

    public var body: some View {
        let ringWidth = max(1.6, size * 0.085)
        ZStack {
            Circle()
                .trim(from: 0, to: 300.0 / 360.0)
                .stroke(Self.ring, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-66))
                .shadow(color: Color(red: 0.45, green: 0.5, blue: 1.0).opacity(0.7), radius: size * 0.08)
            Circle()
                .fill(Color(red: 0.03, green: 0.032, blue: 0.04))
                .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6) }
                .padding(size * 0.15)
            HStack(spacing: size * 0.07) {
                Capsule().fill(Color(red: 0.45, green: 0.78, blue: 1.0)).frame(width: size * 0.055, height: size * 0.18)
                Capsule().fill(Color(red: 0.74, green: 0.64, blue: 1.0)).frame(width: size * 0.055, height: size * 0.27)
                Capsule().fill(Color(red: 1.0, green: 0.80, blue: 0.48)).frame(width: size * 0.055, height: size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
