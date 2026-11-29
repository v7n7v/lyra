import AppKit
import SwiftUI
import LyraCore

// Overhaul ownership: U6 (wave 2). The song table's measurements, colours and text styles in one place, so the
// header, the rows and the cells agree to the pixel (crate plan §2 design rules, concept image `crate.png`).
// LIGHT RULE: nothing here glows. Colour means something: deck blue / orange = on that deck; green / amber / grey =
// fit; RGB = frequency (the mini waveforms). Rows are flat; the selected row is only slightly lighter.

enum SongTableMetrics {
    static let rowHeight: CGFloat = 40
    static let headerHeight: CGFloat = 26
    static let artworkSize: CGFloat = 28
    static let edgeWidth: CGFloat = 3
    /// Horizontal inset of a cell's content.
    static let inset: CGFloat = 8
    /// The mini waveform in pixels (116 × 24 pt at 2×); the layer scales it to the column.
    static let waveformPixels = (width: 232, height: 48)
    static let waveformHeight: CGFloat = 24

    struct ColumnSpec {
        var column: SongTableColumn
        var title: String
        var width: CGFloat
        var minWidth: CGFloat
        var maxWidth: CGFloat
        var alignment: NSTextAlignment
        var flexible: Bool
    }

    /// In display order.
    static let columns: [ColumnSpec] = [
        ColumnSpec(column: .position, title: "#", width: 38, minWidth: 30, maxWidth: 54, alignment: .center, flexible: false),
        ColumnSpec(column: .track, title: "TRACK", width: 260, minWidth: 190, maxWidth: 2000, alignment: .left, flexible: true),
        ColumnSpec(column: .waveform, title: "WAVEFORM", width: 136, minWidth: 96, maxWidth: 260, alignment: .left, flexible: false),
        ColumnSpec(column: .bpm, title: "BPM", width: 72, minWidth: 62, maxWidth: 110, alignment: .right, flexible: false),
        ColumnSpec(column: .key, title: "KEY", width: 58, minWidth: 50, maxWidth: 90, alignment: .left, flexible: false),
        ColumnSpec(column: .time, title: "TIME", width: 54, minWidth: 46, maxWidth: 90, alignment: .right, flexible: false),
        ColumnSpec(column: .energy, title: "ENERGY", width: 66, minWidth: 58, maxWidth: 100, alignment: .left, flexible: false),
        ColumnSpec(column: .source, title: "SRC", width: 46, minWidth: 38, maxWidth: 70, alignment: .left, flexible: false),
    ]

    static func spec(_ column: SongTableColumn) -> ColumnSpec {
        columns.first { $0.column == column } ?? columns[0]
    }
}

@MainActor
enum SongTablePalette {
    static let primary = NSColor(white: 1, alpha: 0.92)
    static let secondary = NSColor(white: 1, alpha: 0.56)
    static let tertiary = NSColor(white: 1, alpha: 0.36)
    static let hairline = NSColor(white: 1, alpha: 0.05)
    static let hoverFill = NSColor(white: 1, alpha: 0.035)
    static let selectedFill = NSColor(white: 1, alpha: 0.085)
    static let tile = NSColor(white: 1, alpha: 0.06)
    static let segmentOff = NSColor(white: 1, alpha: 0.15)
    static let segmentOn = NSColor(white: 1, alpha: 0.80)

    static let green = NSColor(StudioPalette.ledGreen)
    static let amber = NSColor(StudioPalette.ledAmber)
    static let grey = NSColor(white: 1, alpha: 0.42)
    /// The text of a fit difference (a little softer than the LED lens).
    static let greenText = NSColor(StudioPalette.emerald)
    static let amberText = NSColor(StudioPalette.amber)

    /// How much a played row is dimmed.
    static let playedAlpha: CGFloat = 0.40

    static func deckColor(_ deck: DeckID, theme: StudioColorTheme) -> NSColor {
        NSColor(theme.accent(for: deck))
    }

    static func tempoTextColor(_ light: TempoFitLight) -> NSColor {
        switch light {
        case .green: return greenText
        case .amber: return amberText
        case .grey, .unknown: return tertiary
        }
    }
}

@MainActor
enum SongTableText {
    static let title: [NSAttributedString.Key: Any] = attributes(size: 13, weight: .semibold, color: SongTablePalette.primary)
    static let artist: [NSAttributedString.Key: Any] = attributes(size: 11, weight: .regular, color: SongTablePalette.secondary)
    static let position: [NSAttributedString.Key: Any] = attributes(size: 11, weight: .regular, color: SongTablePalette.tertiary,
                                                                   digits: true, alignment: .center)
    static let bpm: [NSAttributedString.Key: Any] = attributes(size: 13, weight: .semibold, color: SongTablePalette.primary,
                                                              digits: true, alignment: .right)
    static let key: [NSAttributedString.Key: Any] = attributes(size: 12, weight: .semibold, color: SongTablePalette.primary, digits: true)
    static let time: [NSAttributedString.Key: Any] = attributes(size: 11.5, weight: .regular, color: SongTablePalette.secondary,
                                                               digits: true, alignment: .right)
    static let source: [NSAttributedString.Key: Any] = attributes(size: 10, weight: .semibold, color: SongTablePalette.tertiary, kern: 0.5)
    static let tag: [NSAttributedString.Key: Any] = attributes(size: 9.5, weight: .bold, color: SongTablePalette.primary,
                                                              alignment: .center, kern: 0.4)

    static func delta(color: NSColor) -> [NSAttributedString.Key: Any] {
        attributes(size: 10.5, weight: .semibold, color: color, digits: true, alignment: .right)
    }

    static func attributes(size: CGFloat, weight: NSFont.Weight, color: NSColor, digits: Bool = false,
                           alignment: NSTextAlignment = .left, kern: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        var out: [NSAttributedString.Key: Any] = [
            .font: digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        if kern != 0 { out[.kern] = kern }
        return out
    }

    /// The same attributes with the colour's alpha scaled (played rows).
    static func dimmed(_ attributes: [NSAttributedString.Key: Any], by factor: CGFloat) -> [NSAttributedString.Key: Any] {
        guard factor < 1, let color = attributes[.foregroundColor] as? NSColor else { return attributes }
        var copy = attributes
        copy[.foregroundColor] = color.withAlphaComponent(color.alphaComponent * factor)
        return copy
    }
}
