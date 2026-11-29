import SwiftUI
import LyraCore
import LyraStyle

public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    /// The theme's numbers (LyraStyle, shared with the Windows app).
    public var style: ThemeColorStyle {
        switch self {
        case .prismNeon: return .prismNeon
        case .cyberSunset: return .cyberSunset
        case .emeraldPulse: return .emeraldPulse
        }
    }

    public var deckA: Color { Color(style.deckA) }

    public var deckASecondary: Color { Color(style.deckASecondary) }

    public var deckB: Color { Color(style.deckB) }

    public var deckBSecondary: Color { Color(style.deckBSecondary) }

    public var fxAccent: Color { Color(style.fxAccent) }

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

public enum StudioPalette {
    public static let obsidian = Color(PaletteStyle.obsidian) // #0C0D10
    public static let deckA = Color(PaletteStyle.deckA)
    public static let deckASoft = Color(PaletteStyle.deckASoft)
    public static let deckB = Color(PaletteStyle.deckB)
    public static let deckBSoft = Color(PaletteStyle.deckBSoft)
    public static let amber = Color(PaletteStyle.amber)
    public static let emerald = Color(PaletteStyle.emerald)
    public static let crimson = Color(PaletteStyle.crimson)
    public static let violet = Color(PaletteStyle.violet)

    // Pronounced Mixxx-inspired hardware LED colors for tactile 3D controls.
    public static let ledRed = Color(LEDColorStyle.red)
    public static let ledGreen = Color(LEDColorStyle.green)
    public static let ledBlue = Color(LEDColorStyle.blue)
    public static let ledAmber = Color(LEDColorStyle.amber)

    public static func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }
}

@MainActor
public struct StudioBackdrop: View {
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
        let baseDark = Color(BackdropStyle.baseDark)   // #0C0D10
        let baseSlate = Color(BackdropStyle.baseSlate)  // #14161B
        let studioLightA = (isPlayingA ? BackdropStyle.deckLightPlaying : BackdropStyle.deckLightIdle) + energyA * BackdropStyle.deckLightEnergy
        let studioLightB = (isPlayingB ? BackdropStyle.deckLightPlaying : BackdropStyle.deckLightIdle) + energyB * BackdropStyle.deckLightEnergy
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
                    Color(BackdropStyle.meshTop),
                    baseDark,
                    theme.deckA.opacity(studioLightA),
                    baseSlate,
                    theme.deckB.opacity(studioLightB),
                    baseDark,
                    Color(BackdropStyle.meshBottom),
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
                        colors: [Color.white.opacity(BackdropStyle.whiteDiffusion), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: w * 0.32
                    )
                    .frame(width: w * 0.64, height: w * 0.64)
                    .position(x: w * diffX, y: h * 0.28)

                    RadialGradient(
                        colors: [theme.fxAccent.opacity(BackdropStyle.accentDiffusion), .clear],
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
                colors: [.clear, Color.black.opacity(BackdropStyle.vignette)],
                center: .center,
                startRadius: BackdropStyle.vignetteStartRadius,
                endRadius: BackdropStyle.vignetteEndRadius
            )
        }
        .animation(.easeOut(duration: 0.22), value: mix)
        .animation(.easeInOut(duration: 0.30), value: theme)
        .ignoresSafeArea()
    }
}

/// Physical keycap press. The button style only reports the pressed state (up the view tree, to the keycap
/// built around the button by `hardware3DKeycap` / `hardwareKeycap`), which sinks the face and its legend
/// together, with an inner shadow; the legend also dims a touch while the key bottoms out. Without a keycap
/// around it, the legend still dims.
public struct Hardware3DButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? KeycapStyle.pressedLegendOpacity : 1.0)
            .preference(key: KeycapPressedKey.self, value: configuration.isPressed)
            .animation(.easeOut(duration: KeycapStyle.pressAnimationSeconds), value: configuration.isPressed)
    }
}

/// Console hardware surface colours (anodized dark aluminium, matte rubber caps).
public enum HardwareSurface {
    public static let panelTop = Color(SurfaceStyle.panelTop)
    public static let panelMid = Color(SurfaceStyle.panelMid)
    public static let panelBottom = Color(SurfaceStyle.panelBottom)
    public static let well = Color(SurfaceStyle.well)
    public static let capTop = Color(SurfaceStyle.capTop)
    public static let capMid = Color(SurfaceStyle.capMid)
    public static let capBottom = Color(SurfaceStyle.capBottom)
    public static let recess = Color(SurfaceStyle.recess)
}

/// A real LED light pipe: dark tinted lens when off; when on, a bright lens with a white-hot core.
/// The light stays inside the lens: no bloom past its edge and nothing cast onto the cap around it
/// (the owner's rule, 2026-11-28: light must not spill into the nearby pixels of a button).
public struct HardwareLED: View {
    public var color: Color
    public var isOn: Bool
    public var width: CGFloat
    public var height: CGFloat

    public init(color: Color, isOn: Bool, width: CGFloat = CGFloat(LEDStyle.defaultWidth),
                height: CGFloat = CGFloat(LEDStyle.defaultHeight)) {
        self.color = color
        self.isOn = isOn
        self.width = width
        self.height = height
    }

    public var body: some View {
        ZStack {
            Capsule()
                .fill(isOn
                      ? AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(LEDStyle.onCoreWhite), color, color.opacity(LEDStyle.onBottomAlpha)], startPoint: .top, endPoint: .bottom))
                      : AnyShapeStyle(LinearGradient(colors: [Color.black.opacity(LEDStyle.offTopBlack), color.opacity(LEDStyle.offBottomAlpha)], startPoint: .top, endPoint: .bottom)))
                .overlay {
                    Capsule().strokeBorder(isOn ? color.opacity(LEDStyle.onRimAlpha) : Color.white.opacity(LEDStyle.offRimWhite), lineWidth: LEDStyle.rimWidth)
                }
                .frame(width: width, height: height)
        }
        .allowsHitTesting(false)
    }
}

/// Backlit legend: the label is tinted by the LED when on (no halo around the letters).
private struct LEDLegendModifier: ViewModifier {
    var color: Color
    var isOn: Bool
    var offColor: Color

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn ? color : offColor)
    }
}

/// Hardware replacement for segmented pickers: a row of mini keycaps where the
/// selected key lights its LED and backlit legend.
public struct HardwareSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [(value: Value, label: String)]
    var ledColor: Color
    var height: CGFloat

    public init(selection: Binding<Value>, options: [(value: Value, label: String)], ledColor: Color = StudioPalette.ledBlue, height: CGFloat = CGFloat(SegmentedStyle.height)) {
        _selection = selection
        self.options = options
        self.ledColor = ledColor
        self.height = height
    }

    public var body: some View {
        HStack(spacing: SegmentedStyle.spacing) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(.system(size: SegmentedStyle.fontSize, weight: .semibold))
                        .ledLegend(ledColor, isOn: isOn, offColor: Color.white.opacity(SegmentedStyle.legendOffWhite))
                        .lineLimit(1)
                        .minimumScaleFactor(SegmentedStyle.minimumScale)
                        .padding(.horizontal, SegmentedStyle.horizontalPadding)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Hardware3DButtonStyle())
                .hardware3DKeycap(ledColor: ledColor, isActive: isOn, cornerRadius: SegmentedStyle.cornerRadius)
            }
        }
        .padding(.horizontal, SegmentedStyle.outerPadding)
    }
}

public extension View {
    /// Anodized aluminium console panel (opaque: no backdrop blur, so moving
    /// content beneath or inside never forces the compositor to re-blur).
    ///
    /// - Parameter glowIntensity: ignored. Panels never glow (the light rule: light comes only from LEDs and
    ///   stays inside them). The parameter stays so the existing call sites keep compiling.
    func hardwarePanel(
        tint: Color? = nil,
        cornerRadius: CGFloat = CGFloat(PanelStyle.cornerRadius),
        glowIntensity: Double = 0.24
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self.background {
            shape
                .fill(LinearGradient(colors: [HardwareSurface.panelTop, HardwareSurface.panelMid, HardwareSurface.panelBottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(PanelStyle.tintAlpha), .clear], startPoint: .top, endPoint: .center))
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(PanelStyle.rimTopWhite), Color.white.opacity(PanelStyle.rimMidWhite), Color.black.opacity(PanelStyle.rimBottomBlack)], startPoint: .top, endPoint: .bottom),
                        lineWidth: PanelStyle.rimWidth
                    )
                }
                .shadow(color: Color.black.opacity(PanelStyle.shadowBlack), radius: PanelStyle.shadowRadius, y: PanelStyle.shadowOffsetY)
                .allowsHitTesting(false)
        }
    }

    /// Small capsule surface. Interactive pills are raised mini-keys; static
    /// pills are recessed readout windows.
    func hardwarePill(tint: Color? = nil, interactive: Bool = true) -> some View {
        self.background {
            ZStack {
                if interactive {
                    Capsule().fill(LinearGradient(colors: [HardwareSurface.capTop, HardwareSurface.capBottom], startPoint: .top, endPoint: .bottom))
                    if let tint { Capsule().fill(tint.opacity(PanelStyle.pillTintAlpha)) }
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(PanelStyle.pillRimTopWhite), Color.black.opacity(PanelStyle.pillRimBottomBlack)], startPoint: .top, endPoint: .bottom),
                        lineWidth: PanelStyle.pillRimWidth
                    )
                } else {
                    Capsule().fill(HardwareSurface.recess)
                    if let tint { Capsule().fill(tint.opacity(PanelStyle.readoutTintAlpha)) }
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(PanelStyle.readoutRimTopBlack), Color.white.opacity(PanelStyle.readoutRimBottomWhite)], startPoint: .top, endPoint: .bottom),
                        lineWidth: PanelStyle.pillRimWidth
                    )
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// Physical keycap in a recessed well: a visible wall under the face, a top-left chamfer, embossed legend
    /// and an LED light pipe. `isActive` latches the key (the face sits lower and the LED is on). The face never
    /// floods with colour; only the LED lens and a lit legend change. The wall is drawn inside the frame, so the
    /// key keeps its layout size. New code uses `hardwareKeycap(led:pose:metrics:)`.
    func hardware3DKeycap(
        ledColor: Color? = nil,
        isActive: Bool = false,
        cornerRadius: CGFloat = 12
    ) -> some View {
        modifier(HardwareKeycapBody(
            led: ledColor,
            ledOn: isActive,
            pose: isActive ? .latched : .rest,
            metrics: .legacy(cornerRadius: cornerRadius)
        ))
    }

    /// Tints a button legend with its LED colour when on (backlit, with no halo around the letters).
    func ledLegend(_ color: Color, isOn: Bool, offColor: Color = Color.white.opacity(LEDStyle.legendOffWhite)) -> some View {
        modifier(LEDLegendModifier(color: color, isOn: isOn, offColor: offColor))
    }
}

/// The Lyra mark: a black record inside a blue → violet → amber ring (flat paint, no glow),
/// with three lyre strings (which double as level bars) on the label.
public struct LyraMark: View {
    public var size: CGFloat

    public init(size: CGFloat = 26) { self.size = size }

    private static let ring = AngularGradient(
        colors: [
            Color(MarkStyle.ringBlue),
            Color(MarkStyle.ringViolet),
            Color(MarkStyle.ringAmber)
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
            Circle()
                .fill(Color(MarkStyle.record))
                .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6) }
                .padding(size * 0.15)
            HStack(spacing: size * 0.07) {
                Capsule().fill(Color(MarkStyle.stringBlue)).frame(width: size * 0.055, height: size * 0.18)
                Capsule().fill(Color(MarkStyle.stringViolet)).frame(width: size * 0.055, height: size * 0.27)
                Capsule().fill(Color(MarkStyle.stringAmber)).frame(width: size * 0.055, height: size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

public extension Color {
    /// A LyraStyle colour (sRGB with alpha), exactly as `Color(red:green:blue:opacity:)` with its numbers.
    init(_ style: StyleColor) {
        self.init(red: style.red, green: style.green, blue: style.blue, opacity: style.alpha)
    }
}
