// The construction numbers of the console's controls. The geometry maths that turns them into positions (wall share,
// drop, LED placement, fader caps, knob rings, tick layout) is in LyraCore's HardwareFeelGeometry.swift.
// Opacities are alphas of white or black unless the name says otherwise.

/// Keycap size presets: corner radius, wall height at rest, latched drop (points).
public struct KeycapMetricsStyle: Sendable, Equatable {
    public let cornerRadius: Double
    public let wallHeight: Double
    public let latchedDrop: Double

    public init(cornerRadius: Double, wallHeight: Double, latchedDrop: Double) {
        self.cornerRadius = cornerRadius
        self.wallHeight = wallHeight
        self.latchedDrop = latchedDrop
    }

    /// Deck, mixer and header keys.
    public static let standard = KeycapMetricsStyle(cornerRadius: 11, wallHeight: 6, latchedDrop: 4)
    /// Small keys (mixer menus, row keycaps A / B / + in the song table).
    public static let small = KeycapMetricsStyle(cornerRadius: 7, wallHeight: 3, latchedDrop: 2)
    /// Keys built with a corner radius up to this get the small wall (the older `hardware3DKeycap` entry point).
    public static let legacySmallRadiusLimit = 9.0
}

/// The keycap recipe, back to front: recess well, contact shadows, wall, face, chamfer, LED lens.
public enum KeycapStyle {
    // Recess well cut into the panel.
    public static let wellCornerExtra = 2.0
    public static let wellInset = 2.5
    public static let wellRimTopBlack = 0.8
    public static let wellRimBottomWhite = 0.10
    public static let wellRimWidth = 1.0

    // Contact shadows on the recess floor: wide and faint (offset `wall * factor + extra`), then tight and dark.
    public static let wideShadowBlack = 0.22
    public static let wideShadowWallFactor = 0.55
    public static let wideShadowExtra = 1.6
    public static let tightShadowBlack = 0.55
    public static let tightShadowOffset = 1.0

    // The wall: the key's shaded side, and its crisp black lip.
    public static let wallTop = StyleColor(red: 0.028, green: 0.030, blue: 0.036)
    public static let wallBottom = StyleColor(red: 0.078, green: 0.082, blue: 0.096)
    public static let wallLipBlack = 0.9
    public static let wallLipWidth = 0.75

    // The face (gradient `SurfaceStyle.capTop` -> `capMid` -> `capBottom`): side-to-side shade and top sheen.
    public static let faceSideLightWhite = 0.035
    public static let faceSideShadeBlack = 0.13
    public static let faceSheenWhite = 0.07
    /// The sheen fades out at this fraction of the face height.
    public static let faceSheenEnd = 0.5

    // Pressed: darker face and an inner shadow from the top-left edges.
    public static let pressedDarkenBlack = 0.14
    public static let pressedTopShadowBlack = 0.50
    public static let pressedTopShadowEnd = 0.34
    public static let pressedLeftShadowBlack = 0.32
    public static let pressedLeftShadowEnd = 0.16
    // Latched: a slimmer shadow where the panel overhangs the top edge.
    public static let latchedTopShadowBlack = 0.22
    public static let latchedTopShadowEnd = 0.22

    // Top-left chamfer stroke: light to dark along the diagonal, quieter when sunk.
    public static let chamferLightWhite = 0.34
    public static let chamferLightWhitePressed = 0.14
    public static let chamferMidWhite = 0.06
    public static let chamferMidWhitePressed = 0.02
    public static let chamferDarkBlack = 0.58
    public static let chamferWidth = 1.0

    // The LED lens on the face: width `faceWidth * share`, clamped; a little thicker on tall keys.
    public static let ledWidthShare = 0.32
    public static let ledMinWidth = 10.0
    public static let ledMaxWidth = 30.0
    public static let ledHeightTall = 3.0
    public static let ledHeightShort = 2.5
    public static let ledTallKeyHeight = 44.0

    // Legend: embossed (a one-point dark copy under it), dimmed a touch while the key bottoms out.
    public static let embossBlack = 0.72
    public static let embossOffset = 1.0
    public static let pressedLegendOpacity = 0.88

    /// Face travel animation (ease-out), seconds.
    public static let travelSeconds = 0.06
    /// Legend dim animation while pressed (ease-out), seconds.
    public static let pressAnimationSeconds = 0.05
}

/// An LED light pipe: dark tinted lens when off; when on, a bright lens with a white-hot core. The light stays inside
/// the lens (no bloom past its edge).
public enum LEDStyle {
    public static let defaultWidth = 22.0
    public static let defaultHeight = 3.0
    /// On: white core at the top, the LED colour, then the colour at this alpha at the bottom.
    public static let onCoreWhite = 0.96
    public static let onBottomAlpha = 0.92
    /// Off: black at the top, the LED colour at this alpha at the bottom.
    public static let offTopBlack = 0.85
    public static let offBottomAlpha = 0.22
    /// Rim: the LED colour at this alpha when on, white at this alpha when off.
    public static let onRimAlpha = 0.9
    public static let offRimWhite = 0.07
    public static let rimWidth = 0.5
    /// A lit legend's off colour (white alpha) for keys and for the segmented control.
    public static let legendOffWhite = 0.88
}

/// Console panels and the small pills on them.
public enum PanelStyle {
    public static let cornerRadius = 22.0
    /// A tint washes the top half at this alpha.
    public static let tintAlpha = 0.045
    /// Rim: white at the top, white in the middle, black at the bottom.
    public static let rimTopWhite = 0.12
    public static let rimMidWhite = 0.03
    public static let rimBottomBlack = 0.55
    public static let rimWidth = 1.0
    /// Drop shadow under the panel.
    public static let shadowBlack = 0.5
    public static let shadowRadius = 16.0
    public static let shadowOffsetY = 8.0

    /// Interactive pill (a raised mini key): tint alpha and rim (white top, black bottom).
    public static let pillTintAlpha = 0.14
    public static let pillRimTopWhite = 0.18
    public static let pillRimBottomBlack = 0.5
    /// Static pill (a recessed readout window): tint alpha and rim (black top, white bottom).
    public static let readoutTintAlpha = 0.12
    public static let readoutRimTopBlack = 0.75
    public static let readoutRimBottomWhite = 0.08
    public static let pillRimWidth = 0.75
}

/// The hardware segmented control (a row of mini keycaps).
public enum SegmentedStyle {
    public static let spacing = 5.0
    public static let height = 26.0
    public static let cornerRadius = 7.0
    public static let fontSize = 11.0
    public static let horizontalPadding = 8.0
    public static let outerPadding = 2.5
    public static let legendOffWhite = 0.72
    public static let minimumScale = 0.8
}

/// The fader slot tick scale.
public enum SlotTickStyle {
    public static let minorWhite = 0.20
    public static let majorWhite = 0.34
    public static let minimumLineWidth = 0.75
    /// Default gap between each end of the scale and the first / last tick (half a cap length).
    public static let verticalEndInset = 10.0
    public static let horizontalEndInset = 14.0
}

/// The crate's quiet, flat controls (text and icons only, a soft fill for the selected item and on hover).
public enum FlatControlStyle {
    /// Fill (white alpha): selected > pressed > hover.
    public static let selectedFill = 0.13
    public static let pressedFill = 0.10
    public static let hoverFill = 0.06
    public static let cornerRadius = 6.0
    /// Label (white alpha): disabled, highlighted (selected or hovered), normal. Prominent labels use the blue LED.
    public static let disabledLabel = 0.28
    public static let highlightedLabel = 0.95
    public static let normalLabel = 0.62
    /// Height of tabs, buttons and the search field.
    public static let controlHeight = 24.0

    public static let tabSpacing = 5.0
    public static let tabSymbolSize = 10.5
    public static let tabFontSize = 12.0
    public static let tabHorizontalPadding = 10.0
    /// A row of tabs on one soft track.
    public static let groupSpacing = 2.0
    public static let groupPadding = 2.0
    public static let groupTrackWhite = 0.045
    public static let groupCornerRadius = 8.0

    public static let iconSize = 11.5
    public static let iconButtonWidth = 26.0

    public static let textButtonFontSize = 11.5
    public static let textButtonHorizontalPadding = 8.0
    public static let tintDotSize = 6.0
    /// The small arrow after a menu's title.
    public static let menuArrowSize = 8.0

    public static let tagFontSize = 10.5
    public static let tagLabelWhite = 0.78
    public static let tagHorizontalPadding = 7.0
    public static let tagHeight = 18.0
    public static let tagCornerRadius = 5.0
    public static let tagFillAlpha = 0.08

    public static let searchIconWhite = 0.45
    public static let searchFontSize = 12.0
    public static let searchFillWhite = 0.06
}
