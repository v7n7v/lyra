import SwiftUI
import AppKit
import LyraCore

// The keys on a song's row: A and B play it on that deck, + adds it to Up next. They are on every row (+ is a quiet sign
// until the pointer is on its row) and the table's heading names them. Only the row under the pointer, or the selected
// one, has real buttons (one SwiftUI host for the whole table, which moves to it); the others show a picture of the same
// keys at the same place, so nothing jumps and scrolling costs nothing. The deck a song is on lights its key.
// LIGHT RULE: the LED lens and the lit legend are the only light; no halo, no wash on the key face.

enum SongKeycapKind: Sendable {
    case loadA, loadB, queue
}

/// The keys. `onTap` is called with the key that was pressed.
struct SongRowKeycaps: View {
    let theme: StudioColorTheme
    /// The deck this song is on: its key is lit.
    var loadedOn: DeckID?
    /// The picture on the other rows: + is only a sign there, not a key.
    var isPicture = false
    let onTap: @MainActor (SongKeycapKind) -> Void

    var body: some View {
        HStack(spacing: SongKeycapHost.gap) {
            key("A", color: theme.deckA, isLit: loadedOn == .a, help: "Play on Deck A (1)", kind: .loadA)
            key("B", color: theme.deckB, isLit: loadedOn == .b, help: "Play on Deck B (2)", kind: .loadB)
            if isPicture {
                Text("+")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .offset(y: -1.5)
                    .frame(width: SongKeycapHost.keyWidth, height: SongKeycapHost.keyHeight)
            } else {
                key("+", color: nil, isLit: false, help: "Add to Up next (Return)", kind: .queue)
            }
        }
        .padding(SongKeycapHost.padding)
        .fixedSize()
    }

    private func key(_ legend: String, color: Color?, isLit: Bool, help: String, kind: SongKeycapKind) -> some View {
        Button { onTap(kind) } label: {
            Text(legend)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(color ?? Color.white.opacity(0.85))
                .offset(y: -1.5)
                .frame(width: SongKeycapHost.keyWidth, height: SongKeycapHost.keyHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardwareKeycap(led: isLit ? color : nil, pose: isLit ? .latched : .rest, metrics: .small)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The picture of the A and B keys for the rows without the pointer, drawn once per theme, lit deck and screen scale.
@MainActor
enum SongKeycapPicture {
    private struct Key: Hashable {
        var theme: StudioColorTheme
        var loadedOn: DeckID?
        var scale: CGFloat
    }
    private static var pictures: [Key: NSImage] = [:]

    static func image(theme: StudioColorTheme, loadedOn: DeckID?, scale: CGFloat) -> NSImage? {
        let key = Key(theme: theme, loadedOn: loadedOn, scale: scale)
        if let ready = pictures[key] { return ready }
        let renderer = ImageRenderer(content: SongRowKeycaps(theme: theme, loadedOn: loadedOn, isPicture: true, onTap: { _ in })
            .environment(\.colorScheme, .dark))
        renderer.scale = scale
        let image = renderer.nsImage
        pictures[key] = image
        return image
    }
}

/// The AppKit view that carries the real keys into a row.
@MainActor
final class SongKeycapHost: NSHostingView<SongRowKeycaps> {
    static let keyWidth: CGFloat = 30
    static let keyHeight: CGFloat = 24
    static let gap: CGFloat = 6
    static let padding: CGFloat = 2
    /// Three keys, two gaps and the padding.
    static let width: CGFloat = keyWidth * 3 + gap * 2 + padding * 2
    static let height: CGFloat = keyHeight + padding * 2
    /// The middle of A and B together, and of +, from the host's left edge: where the table's heading names them.
    static let decksMiddle: CGFloat = padding + keyWidth + gap / 2
    static let queueMiddle: CGFloat = padding + (keyWidth + gap) * 2 + keyWidth / 2

    /// The key at a point of this view.
    func kind(at point: NSPoint) -> SongKeycapKind? {
        guard bounds.contains(point) else { return nil }
        switch Int((point.x - Self.padding) / (Self.keyWidth + Self.gap)) {
        case 0: return .loadA
        case 1: return .loadB
        default: return .queue
        }
    }

    required init(rootView: SongRowKeycaps) {
        super.init(rootView: rootView)
        translatesAutoresizingMaskIntoConstraints = true
        // The host keeps the size it is given; SwiftUI never resizes it (no layout feedback inside a table row).
        sizingOptions = []
        setFrameSize(NSSize(width: Self.width, height: Self.height))
        // The keycap wall is drawn inside the key frame; nothing may draw outside the row.
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
