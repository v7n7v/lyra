import Foundation
import LyraWinUI

/// The one-time tip after the AI DJ merge (Mac `HeaderUpdateTipView`): "What moved", the text and one button. Flat.
final class UpdateTipView: View {
    let lines: [String]
    let preferredSize: Size
    private let gotIt: Button

    init(text: String, graphics: Graphics, onDismiss: @escaping () -> Void) {
        let width = 300.0, pad = 14.0
        lines = wrapLines(text, style: Style.ui(13), width: width - pad * 2, graphics: graphics)
        let height = pad + 16 + 8 + Double(lines.count) * 18 + 12 + 28 + pad
        preferredSize = Size(width, height)
        gotIt = Button("Got it", frame: Rect(width - pad - 84, height - pad - 28, 84, 28), accent: true, onTap: onDismiss)
        super.init(frame: Rect(0, 0, width, height))
        addSubview(gotIt)
    }

    override func draw(_ c: Canvas) {
        c.text("What moved", in: Rect(14, 14, 200, 16), style: Style.ui(12, weight: 600), color: Style.textSecondary)
        for (i, l) in lines.enumerated() {
            c.text(l, in: Rect(14, 38 + Double(i) * 18, bounds.width - 28, 18), style: Style.ui(13), color: Style.textPrimary)
        }
    }
}
