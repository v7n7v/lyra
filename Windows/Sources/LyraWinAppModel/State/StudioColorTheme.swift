import Foundation
import LyraCore

/// A colour as 0...1 sRGB components (the Mac's SwiftUI `Color(red:green:blue:)`), for the UI host to draw with.
public struct StudioRGB: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// The console colour themes (HardwareTheme.swift on the Mac): same cases, raw values and palette, with
/// `StudioRGB` in place of SwiftUI `Color`.
public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    public var deckA: StudioRGB {
        switch self {
        case .prismNeon: return StudioRGB(red: 0.48, green: 0.72, blue: 0.98)     // Frosted Apple Sky-Silver
        case .cyberSunset: return StudioRGB(red: 0.86, green: 0.76, blue: 0.58)   // Warm Champagne Silver
        case .emeraldPulse: return StudioRGB(red: 0.54, green: 0.82, blue: 0.72)  // Frosted Sage Silver
        }
    }

    public var deckASecondary: StudioRGB {
        switch self {
        case .prismNeon: return StudioRGB(red: 0.32, green: 0.50, blue: 0.76)     // Studio Slate Blue
        case .cyberSunset: return StudioRGB(red: 0.62, green: 0.52, blue: 0.38)   // Brushed Bronze
        case .emeraldPulse: return StudioRGB(red: 0.34, green: 0.58, blue: 0.52)  // Deep Slate Sage
        }
    }

    public var deckB: StudioRGB {
        switch self {
        case .prismNeon: return StudioRGB(red: 0.92, green: 0.72, blue: 0.48)     // Frosted Titanium-Sand
        case .cyberSunset: return StudioRGB(red: 0.68, green: 0.64, blue: 0.86)   // Frosted Twilight Slate
        case .emeraldPulse: return StudioRGB(red: 0.86, green: 0.64, blue: 0.62)  // Frosted Rose Titanium
        }
    }

    public var deckBSecondary: StudioRGB {
        switch self {
        case .prismNeon: return StudioRGB(red: 0.68, green: 0.52, blue: 0.36)     // Warm Brushed Sand
        case .cyberSunset: return StudioRGB(red: 0.48, green: 0.46, blue: 0.66)   // Muted Slate Violet
        case .emeraldPulse: return StudioRGB(red: 0.64, green: 0.46, blue: 0.46)  // Warm Quartz
        }
    }

    public var fxAccent: StudioRGB {
        switch self {
        case .prismNeon: return StudioRGB(red: 0.74, green: 0.76, blue: 0.88)     // Frosted Platinum-Indigo
        case .cyberSunset: return StudioRGB(red: 0.78, green: 0.78, blue: 0.84)   // Brushed Platinum
        case .emeraldPulse: return StudioRGB(red: 0.72, green: 0.78, blue: 0.84)  // Cool Silver Mist
        }
    }

    public func accent(for deck: DeckID) -> StudioRGB {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }

    public func secondary(for deck: DeckID) -> StudioRGB {
        switch deck {
        case .a: return deckASecondary
        case .b: return deckBSecondary
        }
    }
}
