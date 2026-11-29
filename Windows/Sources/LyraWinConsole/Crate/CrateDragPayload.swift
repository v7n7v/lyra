import Foundation
import LyraCore
import LyraWinUI

// The drag of crate songs between the song table, the waveform lanes, the folded deck line and Up next.
//
// The Mac carries a crate drag as the validated text "lyra-track:" + base64 JSON on an NSItemProvider
// (`CrateTrackDrag.dragText` / `init?(dragText:)`, LyraCore). The Windows toolkit has no OLE drag source, and a drag
// between views of one window needs none: the table that owns the mouse gesture starts a `CrateDragSession`, the
// session hit-tests the window under the pointer and tells whichever view implements `CrateDropReceiver` what is
// happening, and the drop is delivered the same way. The payload is the SAME `CrateTrackDrag` the Mac uses, and a
// target may read it from its text form (`CrateDragPayload.init?(dragText:)`), which validates exactly as the Mac does.
//
// How another region accepts a drop (agent A: decks and the folded deck line; this folder: lanes and Up next):
//
//     final class DeckView: View, CrateDropReceiver {
//         func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool { true }   // show the drop state
//         func crateDragExit() { /* clear it */ }
//         func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
//             model.loadCrateTrack(payload.tracks[0], on: deck); return true
//         }
//     }
//
// `point` is in the target's own local coordinates. Return true from `crateDragUpdate` to say "I would accept this
// here": the session then shows the copy cursor, and calls `crateDragDrop` on release. The session finds the target
// by walking up from the deepest view under the pointer, so a deck card (or its folded line) only has to implement the
// protocol once for everything inside it. `CrateDragSession.current` is non-nil only while a drag is in progress.

/// What is being dragged: one or more crate songs.
public struct CrateDragPayload: Equatable, Sendable {
    public var tracks: [CrateTrackDrag]

    public init(tracks: [CrateTrackDrag]) { self.tracks = tracks }
    public init(track: CrateTrackDrag) { self.tracks = [track] }

    /// Reads the text form of a drag ("lyra-track:" + base64 JSON; several songs are joined by a newline). Every song is
    /// validated by `CrateTrackDrag(dragText:)`; anything invalid makes the whole payload nil (any app can put text
    /// on the clipboard or a drag).
    public init?(dragText: String) {
        let parts = dragText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, parts.count <= CrateDragPayload.maxTracks else { return nil }
        var tracks: [CrateTrackDrag] = []
        for part in parts {
            guard let track = CrateTrackDrag(dragText: part) else { return nil }
            tracks.append(track)
        }
        self.tracks = tracks
    }

    /// The most songs one drag carries.
    public static let maxTracks = 200

    /// The text form (round-trips through `init?(dragText:)`).
    public var dragText: String { tracks.map(\.dragText).joined(separator: "\n") }

    /// The first song (a deck takes one).
    public var first: CrateTrackDrag? { tracks.first }

    /// "Tizita Nights" or "3 songs" (the ghost under the pointer).
    public var summary: String {
        guard let first else { return "" }
        if tracks.count > 1 { return "\(tracks.count) songs" }
        return first.title.isEmpty ? "Unknown Track" : first.title
    }
}

/// A view that accepts dropped crate songs. Implement it on the view the drop should land on (a deck card, a lane,
/// the folded deck line, Up next, a sidebar crate row); the session walks up from the deepest view under the pointer.
@MainActor
public protocol CrateDropReceiver: AnyObject {
    /// The drag is over this view (called for every pointer move). `point` is in this view's coordinates. Return true
    /// when a drop here would be accepted (the target shows its own drop state: border, pill, insertion line).
    func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool
    /// The drag left this view or was cancelled: clear the drop state.
    func crateDragExit()
    /// The drag was released over this view. Return true when the drop was handled.
    func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool
}

/// The drag in progress. One at a time; the song table starts it after the pointer moved a few points with the button
/// held, feeds it the pointer, and ends it on release.
@MainActor
public final class CrateDragSession {
    /// Points the pointer must move before a press on a row becomes a drag.
    public nonisolated static let startDistance: Double = 5

    public static private(set) var current: CrateDragSession?

    public let payload: CrateDragPayload
    public private(set) var location: Point
    public private(set) weak var window: Window?
    public private(set) weak var hovered: (any CrateDropReceiver)?
    public private(set) var accepted = false
    private weak var ghost: CrateDragGhostView?

    private init(payload: CrateDragPayload, window: Window, location: Point) {
        self.payload = payload
        self.window = window
        self.location = location
    }

    /// Starts a drag at a window point. Replaces any drag already running (a stray one is cancelled).
    @discardableResult
    public static func begin(_ payload: CrateDragPayload, in window: Window, at windowPoint: Point) -> CrateDragSession {
        current?.cancel()
        let session = CrateDragSession(payload: payload, window: window, location: windowPoint)
        current = session
        let ghost = CrateDragGhostView(session: session)
        window.rootView.addSubview(ghost)              // last: drawn on top of everything
        ghost.frame = window.rootView.bounds
        session.ghost = ghost
        session.update(to: windowPoint)
        return session
    }

    /// The pointer moved (window coordinates).
    public func update(to windowPoint: Point) {
        location = windowPoint
        let target = Self.target(in: window, at: windowPoint)
        if target?.view !== hovered as AnyObject? {
            hovered?.crateDragExit()
            hovered = target?.view
        }
        if let target {
            accepted = target.view.crateDragUpdate(payload, at: target.local)
        } else {
            accepted = false
        }
        ghost?.setNeedsDisplay()
    }

    /// The button was released. Returns true when a target took the drop.
    @discardableResult
    public func end(at windowPoint: Point) -> Bool {
        update(to: windowPoint)
        defer { finish() }
        guard let target = Self.target(in: window, at: windowPoint) else { return false }
        return target.view.crateDragDrop(payload, at: target.local)
    }

    /// Abandons the drag (capture lost, Esc).
    public func cancel() {
        hovered?.crateDragExit()
        finish()
    }

    private func finish() {
        hovered = nil
        ghost?.removeFromSuperview()
        if Self.current === self { Self.current = nil }
    }

    /// The nearest `CrateDropReceiver` at or above the deepest hit-testable view at a window point, and the point in its
    /// own coordinates.
    static func target(in window: Window?, at windowPoint: Point) -> (view: any CrateDropReceiver, local: Point)? {
        guard let window else { return nil }
        var cur: View? = window.rootView.hitTest(windowPoint)
        while let v = cur {
            if let t = v as? any CrateDropReceiver { return (t, v.convertFromWindow(windowPoint)) }
            cur = v.superview
        }
        return nil
    }
}

/// The song title on a small pill that follows the pointer while a drag runs. Draws every frame (dynamic) and never
/// takes the mouse.
public final class CrateDragGhostView: View, @unchecked Sendable {
    private let summary: String
    private weak var sessionRef: CrateDragSession?

    @MainActor init(session: CrateDragSession) {
        summary = session.payload.summary
        sessionRef = session
        super.init(frame: .zero)
        isHitTestable = false
        isDynamic = true
    }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated {
            guard let session = sessionRef else { return }
            let m = canvas.graphics.measure(summary, Theme.text(12, weight: 600), maxWidth: 260)
            let w = min(260, m.width) + 24, h = 26.0
            var x = session.location.x + 14, y = session.location.y + 10
            x = min(max(4, x), bounds.width - w - 4)
            y = min(max(4, y), bounds.height - h - 4)
            let r = Rect(x, y, w, h)
            canvas.fillRoundedRect(r, radius: 8, Color(hex: 0x23252C))
            canvas.strokeRoundedRect(r.inset(0.5), radius: 7.5, session.accepted ? Theme.ledGreen : Theme.flatBorder, width: 1)
            canvas.text(summary, in: r.inset(Insets(horizontal: 12, vertical: 0)), style: Theme.text(12, weight: 600), color: Theme.text)
        }
    }
}
