import Foundation

// Overhaul ownership: E5 (hardware feel, plan C5). Pure geometry for the physical controls: keycap wall and
// poses, fader slot tick scales, fader cap construction and travel, knob LED rings. Plain Double math with no
// UI framework, so it is testable here and the app only converts the numbers to points and layers.
// Light rule: nothing in here describes light spilling past a lens; it only places edges, walls and ticks.

// MARK: - Keycap

/// How a keycap sits in its frame. The wall is drawn **inside** the frame so a key never grows its layout
/// (plan section 8). The face is `height - wall` tall and sits on top at rest; a latched key drops part of the wall, a
/// pressed key all of it.
public struct KeycapGeometry: Sendable, Equatable {
    public let width: Double
    public let height: Double
    /// The visible wall at rest, already limited so small keys keep a usable face.
    public let wall: Double
    /// Share of the nominal wall a latched face drops (the plan's 4 pt of 6 pt).
    public let latchedShare: Double
    public let faceCornerRadius: Double

    /// The largest share of a key's height the wall may take.
    public static let maxWallShare = 0.2

    public init(width: Double, height: Double, cornerRadius: Double, wallHeight: Double, latchedDrop: Double) {
        let w = max(0, width), h = max(0, height)
        let nominal = max(0, wallHeight)
        self.width = w
        self.height = h
        self.wall = min(nominal, h * Self.maxWallShare)
        self.latchedShare = nominal > 0 ? min(1, max(0, latchedDrop) / nominal) : 0
        let faceH = max(0, h - self.wall)
        self.faceCornerRadius = max(0, min(cornerRadius, min(w, faceH) * 0.5))
    }

    /// Height of the face (the cap's top surface), the same in every pose.
    public var faceHeight: Double { max(0, height - wall) }

    /// How far the face sits below its resting place: nothing at rest, a share of the wall when latched, the
    /// whole wall when pressed. A pressed key stays sunk even when latched.
    public func drop(isLatched: Bool, isPressed: Bool) -> Double {
        if isPressed { return wall }
        return isLatched ? wall * latchedShare : 0
    }

    /// Wall still showing under the face for `drop`.
    public func visibleWall(drop: Double) -> Double { max(0, wall - drop) }

    /// Vertical centre of the face (from the top of the frame) for `drop`.
    public func faceCenterY(drop: Double) -> Double { drop + faceHeight * 0.5 }

    /// How far to move the key's legend from the frame centre so it sits on the face (positive = down).
    public func contentShift(drop: Double) -> Double { faceCenterY(drop: drop) - height * 0.5 }

    /// Centre line of the LED lens, measured from the top of the frame, kept `inset` above the face's lower edge.
    public func ledCenterY(drop: Double, ledHeight: Double, inset: Double = 3.5) -> Double {
        drop + faceHeight - inset - ledHeight * 0.5
    }
}

// MARK: - Slot tick scale

/// One mark of a fader's tick scale.
public struct SlotTick: Sendable, Equatable {
    /// Distance along the scale from its start, in points.
    public let position: Double
    public let isMajor: Bool
    /// Mark length across the slot, in points.
    public let length: Double
}

/// Tick marks beside a fader slot: `count` marks evenly spaced between the cap-centre end stops; every
/// `majorEvery`-th mark, and always the first and last, is major (Mixxx LateNight: major and minor ticks).
public enum SlotTickLayout {
    public static let majorLength = 11.0
    public static let minorLength = 6.0

    public static func ticks(count: Int, majorEvery: Int, extent: Double, endInset: Double) -> [SlotTick] {
        guard count > 0, extent > 0 else { return [] }
        let inset = min(max(0, endInset), extent * 0.5)
        let span = extent - inset * 2
        let every = max(1, majorEvery)
        return (0..<count).map { index in
            let t = count == 1 ? 0.5 : Double(index) / Double(count - 1)
            let major = index == 0 || index == count - 1 || index % every == 0
            return SlotTick(position: inset + t * span, isMajor: major, length: major ? majorLength : minorLength)
        }
    }
}

// MARK: - Fader travel and cap

/// Where a fader cap sits for a normalised value, and the inverse for a pointer. `norm` 0 is the start of the
/// track (bottom for vertical, left for horizontal).
public enum FaderTravel {
    /// Distance the cap's lower / left edge moves.
    public static func travel(trackLength: Double, capLength: Double) -> Double { max(1, trackLength - capLength) }

    public static func capOrigin(norm: Double, trackLength: Double, capLength: Double) -> Double {
        min(1, max(0, norm)) * travel(trackLength: trackLength, capLength: capLength)
    }

    /// Normalised value for a pointer at `pointer` along the track (the cap centres on the pointer).
    public static func norm(forPointer pointer: Double, trackLength: Double, capLength: Double) -> Double {
        min(1, max(0, (pointer - capLength * 0.5) / travel(trackLength: trackLength, capLength: capLength)))
    }
}

/// One contact shadow under a fader cap: Mixxx stacks three, each offset a little further and more opaque.
public struct CapContactShadow: Sendable, Equatable {
    /// Grows the cap's footprint by this much on every side (negative shrinks).
    public let spread: Double
    /// Points the shadow sits below the cap (positive = down).
    public let drop: Double
    public let opacity: Double
}

/// Construction numbers for a Mixxx LateNight style fader cap: three contact shadows, a two-triangle chamfer
/// (top-left edge light `#444`, bottom-right edge dark `#1a1a1a`), an inset face `#262626`, grip lines and a
/// two-tone indicator line.
public struct FaderCapGeometry: Sendable, Equatable {
    public let width: Double
    public let height: Double
    /// Whether the cap travels along x (crossfader, pitch) or y (channel fader).
    public let isHorizontalTravel: Bool

    /// Thickness of the visible chamfer ring.
    public static let chamfer = 1.5

    /// Three contact shadows, from the widest and faintest to the tightest and darkest (15 %, 50 %, 80 %).
    public static let contactShadows: [CapContactShadow] = [
        CapContactShadow(spread: 2.5, drop: 2.6, opacity: 0.15),
        CapContactShadow(spread: 1.2, drop: 1.6, opacity: 0.50),
        CapContactShadow(spread: 0.2, drop: 0.8, opacity: 0.80)
    ]

    public init(width: Double, height: Double, isHorizontalTravel: Bool) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.isHorizontalTravel = isHorizontalTravel
    }

    /// Corner radius of the cap body: a small fraction of its short side.
    public var cornerRadius: Double { min(5, min(width, height) * 0.28) }

    /// The inset face, one chamfer inside the body.
    public var faceInset: Double { min(Self.chamfer, min(width, height) * 0.25) }

    /// Offsets of grip lines from the cap centre along the travel axis, in points (negative = towards the
    /// start of travel): `perSide` lines on each side of the indicator, `pitch` apart, starting `firstGap`
    /// from the centre. Lines that would leave the face are dropped.
    public func gripOffsets(perSide: Int, pitch: Double = 3, firstGap: Double = 4) -> [Double] {
        let along = isHorizontalTravel ? width : height
        let limit = along * 0.5 - faceInset - 1.5
        var out: [Double] = []
        for i in 0..<max(0, perSide) {
            let d = firstGap + Double(i) * pitch
            guard d <= limit else { break }
            out.append(-d)
            out.append(d)
        }
        return out.sorted()
    }

    /// Length of a grip line across the cap.
    public var gripLength: Double {
        max(0, (isHorizontalTravel ? height : width) - 2 * (faceInset + 4))
    }

    /// Length of the indicator line across the cap.
    public var indicatorLength: Double {
        max(0, (isHorizontalTravel ? height : width) - 2 * (faceInset + 2))
    }
}

// MARK: - Knob LED ring

/// The knob's value ring: a 270 degree arc from 135 degrees to 405 degrees (bottom left round to bottom right).
public enum KnobRingGeometry {
    public static let startDegrees = 135.0
    public static let sweepDegrees = 270.0
    /// Smallest lit sliver so the ring never looks dead at the end stops.
    public static let minimumLitFraction = 0.004

    /// Stroke range along the full arc for a normalised value. Unipolar lights from the start; bipolar lights
    /// from the centre detent towards the value.
    public static func litRange(normalized: Double, isBipolar: Bool) -> (start: Double, end: Double) {
        let n = min(1, max(0, normalized))
        if isBipolar {
            if n >= 0.5 { return (0.5, max(n, 0.503)) }
            return (min(n, 0.497), 0.5)
        }
        return (0, max(n, minimumLitFraction))
    }

    /// Pointer rotation from straight up, in degrees (-135 at minimum, +135 at maximum).
    public static func pointerDegrees(normalized: Double) -> Double {
        -135 + min(1, max(0, normalized)) * sweepDegrees
    }

    /// Angles of the scale marks around the ring (11 marks; the ends and the centre are major).
    public static func tickAngles(count: Int = 11) -> [(degrees: Double, isMajor: Bool)] {
        guard count > 1 else { return [] }
        return (0..<count).map { step in
            let t = Double(step) / Double(count - 1)
            let major = step == 0 || step == count - 1 || step == (count - 1) / 2
            return (startDegrees + t * sweepDegrees, major)
        }
    }
}
