// The dark console material. Light comes from the top-left; the only emissive things are LEDs.

public enum Theme {
    public static let background = Color(hex: 0x0C0D11)
    public static let panel = Color(hex: 0x1B1D23)
    public static let panelHighlight = Color(hex: 0x23252C)
    public static let panelBorder = Color(hex: 0x2B2E37)
    public static let well = Color(hex: 0x090A0D)

    public static let text = Color(hex: 0xE4E6EB)
    public static let textSecondary = Color(hex: 0x9A9EAA)
    public static let textDim = Color(hex: 0x6B6F7B)
    public static let legend = Color(hex: 0xECEEF2)

    public static let accentA = Color(hex: 0x3B9CFF)      // deck A / primary
    public static let accentB = Color(hex: 0xFF9A2E)      // deck B / cap centre line
    public static let ledGreen = Color(hex: 0x3DDC84)
    public static let ledRed = Color(hex: 0xFF4D4D)
    public static let ledAmber = Color(hex: 0xFFC247)

    public static let flatFill = Color(hex: 0x262932)
    public static let flatFillHover = Color(hex: 0x2E323C)
    public static let flatFillPressed = Color(hex: 0x1E2027)
    public static let flatBorder = Color(hex: 0x393C46)

    public static let fontFamily = "Segoe UI Variable Text"
    public static let displayFamily = "Segoe UI Variable Display"

    public static func text(_ size: Double, weight: Int = 400, align: TextAlign = .leading, spacing: Double = 0) -> TextStyle {
        TextStyle(family: fontFamily, size: size, weight: weight, align: align, letterSpacing: spacing)
    }
}
