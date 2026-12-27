import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Learn Lyra: pure layout and wording helpers for the overlay (no SwiftUI, fully unit-tested).

/// Which side of the spotlighted control the coach card sits on.
public enum TutorialCardSide: String, Sendable, Equatable {
    case below, above, right, left
    /// No anchor on screen: the card is centred in the container.
    case centered
}

public struct TutorialCardPlacement: Equatable, Sendable {
    /// Top-left corner of the card in the container's coordinate space.
    public var origin: CGPoint
    public var side: TutorialCardSide
    public init(origin: CGPoint, side: TutorialCardSide) {
        self.origin = origin
        self.side = side
    }
}

public enum TutorialLayout {
    /// Space between the spotlighted control and the card.
    public static let gap: CGFloat = 14
    /// Minimum distance from the card to every container edge.
    public static let edgeInset: CGFloat = 12
    /// Padding the spotlight cut-out adds around the control.
    public static let spotlightPadding: CGFloat = 6

    /// Where to put a card of `card` size inside `container`, next to `anchor`.
    ///
    /// Prefers below, then above, right, left, with a 14 pt gap, and keeps 12 pt from every edge. A side
    /// is used only when the card fits entirely on it, so the card never overlaps the anchor while any
    /// side has room. When no side fits (a huge anchor, a tiny container) the side with the most room is
    /// used and the card is clamped into the container. With no anchor the card is centred.
    ///
    /// `sidesFirst` tries right and left before below and above: beside an open panel, which may still grow downwards.
    public static func place(container: CGSize, anchor: CGRect?, card: CGSize, sidesFirst: Bool = false) -> TutorialCardPlacement {
        guard let anchor, !anchor.isNull, !anchor.isEmpty else {
            return TutorialCardPlacement(origin: centred(container, card), side: .centered)
        }

        // Free space on each side of the anchor (after the edge inset and the gap) against what the card needs.
        var room: [(side: TutorialCardSide, free: CGFloat, need: CGFloat)] = [
            (.below, container.height - edgeInset - (anchor.maxY + gap), card.height),
            (.above, (anchor.minY - gap) - edgeInset, card.height),
            (.right, container.width - edgeInset - (anchor.maxX + gap), card.width),
            (.left, (anchor.minX - gap) - edgeInset, card.width)
        ]
        if sidesFirst { room = Array(room[2...] + room[..<2]) }
        let side = room.first { $0.free >= $0.need }?.side
            ?? room.max { $0.free < $1.free }?.side
            ?? .below

        let x: CGFloat
        let y: CGFloat
        switch side {
        case .below:
            y = anchor.maxY + gap
            x = anchor.midX - card.width / 2
        case .above:
            y = anchor.minY - gap - card.height
            x = anchor.midX - card.width / 2
        case .right:
            x = anchor.maxX + gap
            y = anchor.midY - card.height / 2
        case .left:
            x = anchor.minX - gap - card.width
            y = anchor.midY - card.height / 2
        case .centered:
            return TutorialCardPlacement(origin: centred(container, card), side: .centered)
        }
        // Clamp both axes, so the fallback (no side fits) also stays inside the container.
        let origin = CGPoint(x: clamp(x, lower: edgeInset, upper: container.width - edgeInset - card.width),
                             y: clamp(y, lower: edgeInset, upper: container.height - edgeInset - card.height))
        return TutorialCardPlacement(origin: origin, side: side)
    }

    /// The anchor grown by the spotlight padding: what the cut-out and the ring cover.
    public static func spotlightRect(for anchor: CGRect) -> CGRect {
        anchor.insetBy(dx: -spotlightPadding, dy: -spotlightPadding)
    }

    /// The anchor's frame if it is actually on screen (non-trivial and inside the container), else nil.
    public static func visibleAnchor(_ frame: CGRect?, in container: CGSize) -> CGRect? {
        guard let frame, frame.width > 1, frame.height > 1 else { return nil }
        let bounds = CGRect(origin: .zero, size: container)
        return frame.intersects(bounds) ? frame : nil
    }

    private static func centred(_ container: CGSize, _ card: CGSize) -> CGPoint {
        CGPoint(x: (container.width - card.width) / 2, y: (container.height - card.height) / 2)
    }

    /// Clamps into `lower...upper`; when the range is empty (the card is bigger than the room) it centres.
    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        if upper < lower { return (lower + upper) / 2 }
        return min(max(value, lower), upper)
    }
}

/// Wording and ordering for the card, kept pure so it can be tested.
public enum TutorialFlow {
    /// "Step 3 of 6" (1-based from a 0-based index, clamped).
    public static func stepLabel(stepIndex: Int, stepCount: Int) -> String {
        let count = max(1, stepCount)
        return "Step \(min(max(stepIndex, 0), count - 1) + 1) of \(count)"
    }

    /// "Tour · Lesson 3 of 8" (1-based from a 0-based index, clamped).
    public static func tourLabel(lessonIndex: Int, lessonCount: Int) -> String {
        let count = max(1, lessonCount)
        return "Tour · Lesson \(min(max(lessonIndex, 0), count - 1) + 1) of \(count)"
    }

    /// How far through a tour the learner is, 0...1: steps up to and including the current one over all
    /// steps of all the tour's lessons.
    public static func tourProgress(stepCounts: [Int], lessonIndex: Int, stepIndex: Int) -> Double {
        let total = stepCounts.reduce(0) { $0 + max(0, $1) }
        guard total > 0, stepCounts.indices.contains(lessonIndex) else { return 0 }
        let before = stepCounts[..<lessonIndex].reduce(0) { $0 + max(0, $1) }
        let within = min(max(stepIndex + 1, 0), max(0, stepCounts[lessonIndex]))
        return min(1, max(0, Double(before + within) / Double(total)))
    }

    /// The lesson after `id` in `orderedIDs`, or nil when `id` is last or unknown.
    public static func nextLessonID(after id: String, in orderedIDs: [String]) -> String? {
        guard let index = orderedIDs.firstIndex(of: id), orderedIDs.indices.contains(index + 1) else { return nil }
        return orderedIDs[index + 1]
    }

    /// "5 min", never "0 min".
    public static func minutesLabel(_ minutes: Int) -> String {
        "\(max(1, minutes)) min"
    }
}
