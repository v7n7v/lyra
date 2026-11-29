/// The fixed console colours (the Mac's `StudioPalette`).
public enum PaletteStyle {
    public static let obsidian = StyleColor(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    public static let deckA = StyleColor(red: 0.48, green: 0.72, blue: 0.98)
    public static let deckASoft = StyleColor(red: 0.32, green: 0.50, blue: 0.76)
    public static let deckB = StyleColor(red: 0.92, green: 0.72, blue: 0.48)
    public static let deckBSoft = StyleColor(red: 0.68, green: 0.52, blue: 0.36)
    public static let amber = StyleColor(red: 0.92, green: 0.72, blue: 0.36)
    public static let emerald = StyleColor(red: 0.24, green: 0.82, blue: 0.56)
    public static let crimson = StyleColor(red: 0.94, green: 0.32, blue: 0.36)
    public static let violet = StyleColor(red: 0.66, green: 0.68, blue: 0.84)
}

/// The hardware LED colours (pronounced, Mixxx-inspired).
public enum LEDColorStyle {
    public static let red = StyleColor(red: 1.0, green: 0.18, blue: 0.28)
    public static let green = StyleColor(red: 0.08, green: 0.92, blue: 0.46)
    public static let blue = StyleColor(red: 0.12, green: 0.65, blue: 1.0)
    public static let amber = StyleColor(red: 1.0, green: 0.56, blue: 0.12)
}

/// The five colours of one console colour theme (the Mac's `StudioColorTheme`).
public struct ThemeColorStyle: Sendable, Equatable {
    public let deckA: StyleColor
    public let deckASecondary: StyleColor
    public let deckB: StyleColor
    public let deckBSecondary: StyleColor
    public let fxAccent: StyleColor

    public init(deckA: StyleColor, deckASecondary: StyleColor, deckB: StyleColor, deckBSecondary: StyleColor,
                fxAccent: StyleColor) {
        self.deckA = deckA
        self.deckASecondary = deckASecondary
        self.deckB = deckB
        self.deckBSecondary = deckBSecondary
        self.fxAccent = fxAccent
    }

    /// "Prism Neon" (the default).
    public static let prismNeon = ThemeColorStyle(
        deckA: StyleColor(red: 0.48, green: 0.72, blue: 0.98),           // Frosted Apple Sky-Silver
        deckASecondary: StyleColor(red: 0.32, green: 0.50, blue: 0.76),  // Studio Slate Blue
        deckB: StyleColor(red: 0.92, green: 0.72, blue: 0.48),           // Frosted Titanium-Sand
        deckBSecondary: StyleColor(red: 0.68, green: 0.52, blue: 0.36),  // Warm Brushed Sand
        fxAccent: StyleColor(red: 0.74, green: 0.76, blue: 0.88)         // Frosted Platinum-Indigo
    )

    /// "Cyber Sunset".
    public static let cyberSunset = ThemeColorStyle(
        deckA: StyleColor(red: 0.86, green: 0.76, blue: 0.58),           // Warm Champagne Silver
        deckASecondary: StyleColor(red: 0.62, green: 0.52, blue: 0.38),  // Brushed Bronze
        deckB: StyleColor(red: 0.68, green: 0.64, blue: 0.86),           // Frosted Twilight Slate
        deckBSecondary: StyleColor(red: 0.48, green: 0.46, blue: 0.66),  // Muted Slate Violet
        fxAccent: StyleColor(red: 0.78, green: 0.78, blue: 0.84)         // Brushed Platinum
    )

    /// "Emerald Pulse".
    public static let emeraldPulse = ThemeColorStyle(
        deckA: StyleColor(red: 0.54, green: 0.82, blue: 0.72),           // Frosted Sage Silver
        deckASecondary: StyleColor(red: 0.34, green: 0.58, blue: 0.52),  // Deep Slate Sage
        deckB: StyleColor(red: 0.86, green: 0.64, blue: 0.62),           // Frosted Rose Titanium
        deckBSecondary: StyleColor(red: 0.64, green: 0.46, blue: 0.46),  // Warm Quartz
        fxAccent: StyleColor(red: 0.72, green: 0.78, blue: 0.84)         // Cool Silver Mist
    )
}

/// Console hardware surface colours: anodized dark aluminium panels, matte rubber caps (the Mac's `HardwareSurface`).
public enum SurfaceStyle {
    public static let panelTop = StyleColor(red: 0.112, green: 0.120, blue: 0.140)
    public static let panelMid = StyleColor(red: 0.084, green: 0.090, blue: 0.106)
    public static let panelBottom = StyleColor(red: 0.068, green: 0.072, blue: 0.086)
    public static let well = StyleColor(red: 0.020, green: 0.022, blue: 0.027)
    public static let capTop = StyleColor(red: 0.262, green: 0.274, blue: 0.312)
    public static let capMid = StyleColor(red: 0.188, green: 0.196, blue: 0.226)
    public static let capBottom = StyleColor(red: 0.136, green: 0.142, blue: 0.166)
    public static let recess = StyleColor(red: 0.035, green: 0.038, blue: 0.046)
}

/// The studio backdrop behind the console (the Mac's `StudioBackdrop`): the mesh colours and its light amounts.
public enum BackdropStyle {
    public static let baseDark = StyleColor(red: 0.047, green: 0.051, blue: 0.063)   // #0C0D10
    public static let baseSlate = StyleColor(red: 0.078, green: 0.086, blue: 0.106)  // #14161B
    public static let meshTop = StyleColor(red: 0.086, green: 0.094, blue: 0.118)
    public static let meshBottom = StyleColor(red: 0.065, green: 0.071, blue: 0.088)
    /// Deck tint in the mesh: `idle` or `playing`, plus `energy` times the deck's bass energy (0...1).
    public static let deckLightIdle = 0.06
    public static let deckLightPlaying = 0.10
    public static let deckLightEnergy = 0.05
    /// The white and the FX-accent diffusion spots.
    public static let whiteDiffusion = 0.08
    public static let accentDiffusion = 0.07
    /// The vignette's black at the edge, and its start and end radius.
    public static let vignette = 0.36
    public static let vignetteStartRadius = 280.0
    public static let vignetteEndRadius = 980.0
}

/// The Lyra mark: the ring's blue, violet and amber, the record's black and the three lyre-string bars.
public enum MarkStyle {
    public static let ringBlue = StyleColor(red: 0.25, green: 0.66, blue: 1.0)
    public static let ringViolet = StyleColor(red: 0.58, green: 0.45, blue: 1.0)
    public static let ringAmber = StyleColor(red: 1.0, green: 0.70, blue: 0.30)
    public static let record = StyleColor(red: 0.03, green: 0.032, blue: 0.04)
    public static let stringBlue = StyleColor(red: 0.45, green: 0.78, blue: 1.0)
    public static let stringViolet = StyleColor(red: 0.74, green: 0.64, blue: 1.0)
    public static let stringAmber = StyleColor(red: 1.0, green: 0.80, blue: 0.48)
}
