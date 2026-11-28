import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The crate's visual vocabulary (crate plan §2 design rules): flat surfaces, light only
// in an LED lens. Colour means something: deck blue / orange is "on that deck", green / amber / grey LEDs are fit,
// nothing is coloured for decoration. No glow, no halo, no tinted rows, no backdrop blur: every fill below is opaque
// or a flat white at low opacity, and nothing here animates per frame.

enum CrateStyle {
    static let panelFill = Color(red: 0.058, green: 0.062, blue: 0.076)
    static let panelStroke = Color.white.opacity(0.07)
    static let cardFill = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.07)
    static let rowHover = Color.white.opacity(0.05)
    static let rowSelected = Color.white.opacity(0.085)
    static let divider = Color.white.opacity(0.06)
    static let primaryText = Color.white.opacity(0.92)
    static let secondaryText = Color.white.opacity(0.60)
    static let tertiaryText = Color.white.opacity(0.38)
    static let fieldFill = Color.white.opacity(0.06)

    /// Small caps section title ("FIND", "UP NEXT").
    static func caption(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.0)
            .foregroundStyle(tertiaryText)
            .lineLimit(1)
    }

    static func ledColor(_ light: KeyFitLight) -> Color {
        switch light {
        case .fits: return StudioPalette.ledGreen
        case .lifts: return StudioPalette.ledAmber
        case .clashes: return Color.white.opacity(0.36)
        case .unknown: return .clear
        }
    }

    static func ledColor(_ light: AIDJKeyStatus.LED) -> Color {
        switch light {
        case .green: return StudioPalette.ledGreen
        case .amber: return StudioPalette.ledAmber
        case .red: return StudioPalette.ledRed
        case .off: return Color.white.opacity(0.22)
        }
    }
}

/// The crate panel's surface: opaque, with a hairline. (`hardwarePanel` adds a drop shadow the crate does not need.)
struct CratePanelBackground: View {
    var cornerRadius: CGFloat = 18

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(CrateStyle.panelFill)
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(CrateStyle.panelStroke, lineWidth: 1))
            .allowsHitTesting(false)
    }
}

/// A key-fit or tempo-fit light: a flat 6 pt lens (green fits, amber lifts, grey clashes). `.unknown` keeps the space
/// and draws nothing.
struct CrateFitLight: View {
    let light: KeyFitLight
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(CrateStyle.ledColor(light))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The AI DJ's light: the same lens in its own colours.
struct CrateAILight: View {
    let light: AIDJKeyStatus.LED
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(CrateStyle.ledColor(light))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A small label on a flat outline ("ON B", "PINNED"): deck-coloured text for a deck, grey otherwise.
struct CrateTagLabel: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(tint ?? CrateStyle.secondaryText)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder((tint ?? Color.white).opacity(tint == nil ? 0.16 : 0.55), lineWidth: 0.75))
            .fixedSize()
    }
}

/// Artwork thumbnail with a flat placeholder (the same lookup the old queue used).
struct CrateArtwork: View {
    let urlString: String?
    let isLocal: Bool
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(HardwareSurface.recess)
            if let urlString, let url = Self.safeURL(urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                    default: placeholder
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
    }

    private var placeholder: some View {
        Image(systemName: isLocal ? "waveform" : "music.note")
            .font(.system(size: size * 0.38))
            .foregroundStyle(CrateStyle.tertiaryText)
    }

    /// Artwork comes from page data: https only.
    static func safeURL(_ text: String) -> URL? {
        guard text.count <= 2048, let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }
}
