import AppKit
import QuartzCore

/// The cap of every fader: a flat, light tab with a dark line where its value is. The keys are dark, so the caps are what
/// asks to be dragged. All layers are static and rasterized once per size; a drag only moves them.
final class HardwareFaderCapLayer: CALayer {
    private let line = CALayer()
    private var lastKey = ""

    override init() {
        super.init()
        backgroundColor = NSColor(srgbRed: 0.87, green: 0.88, blue: 0.91, alpha: 1).cgColor
        cornerRadius = 4
        cornerCurve = .continuous
        // A dark edge keeps the cap apart from the bright part of its track.
        borderColor = NSColor.black.withAlphaComponent(0.55).cgColor
        borderWidth = 1
        line.backgroundColor = NSColor(srgbRed: 0.13, green: 0.14, blue: 0.17, alpha: 1).cgColor
        line.cornerRadius = 1
        addSublayer(line)
        shouldRasterize = true
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Sets the cap's size; its owner sets `position` (the cap's centre) to move it.
    func configure(size: CGSize, scale: CGFloat) {
        let key = "\(size.width)x\(size.height)@\(scale)"
        guard key != lastKey, size.width > 2, size.height > 2 else { return }
        lastKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rasterizationScale = scale
        contentsScale = scale
        bounds = CGRect(origin: .zero, size: size)
        let height = (size.height * 0.5).rounded()
        line.frame = CGRect(x: size.width / 2 - 1, y: (size.height - height) / 2, width: 2, height: height)
        CATransaction.commit()
    }
}
