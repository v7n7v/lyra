// LyraStyle: the console's look as plain numbers, shared by both apps so they draw from the same values.
// Pure data: no SwiftUI, AppKit or CoreGraphics. Colours are sRGB components with an alpha, all 0...1; sizes are
// points as Double. The Mac theme (Sources/LyraApp/Theme) turns them into SwiftUI colours and CGFloats; the Windows
// app into Direct2D brushes.

/// A colour as plain numbers: sRGB red, green, blue and alpha, each 0...1.
public struct StyleColor: Sendable, Equatable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// The same colour with its alpha multiplied by `factor` (SwiftUI's `opacity`).
    public func opacity(_ factor: Double) -> StyleColor {
        StyleColor(red: red, green: green, blue: blue, alpha: alpha * factor)
    }

    public static let white = StyleColor(red: 1, green: 1, blue: 1)
    public static let black = StyleColor(red: 0, green: 0, blue: 0)
}
