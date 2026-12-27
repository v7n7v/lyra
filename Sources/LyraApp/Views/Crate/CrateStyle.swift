import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// The song list's surfaces and texts: flat, opaque or a flat white at low opacity, nothing that animates per frame. Colour
// means something: a deck's colour is "on that deck", green / amber / gray dots are how well a song fits.

enum CrateStyle {
    static let cardFill = Color.white.opacity(0.045)
    static let rowHover = Color.white.opacity(0.05)
    static let rowSelected = Color.white.opacity(0.085)
    static let divider = Color.white.opacity(0.06)
    static let primaryText = Color.white.opacity(0.92)
    static let secondaryText = Color.white.opacity(0.60)
    static let tertiaryText = Color.white.opacity(0.38)
    static let fieldFill = Color.white.opacity(0.06)

    /// A small section title ("Find", "My music").
    static func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(tertiaryText)
            .lineLimit(1)
    }

    static func ledColor(_ light: KeyFitLight) -> Color {
        switch light {
        case .fits: return StudioPalette.green
        case .lifts: return StudioPalette.amber
        case .clashes: return Color.white.opacity(0.36)
        case .unknown: return .clear
        }
    }
}

/// A key-fit or tempo-fit dot (green fits, amber lifts, gray clashes). `.unknown` keeps the space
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
