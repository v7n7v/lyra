import SwiftUI
import LyraCore

// Overhaul ownership: E5 (wave 1). The keycap construction API (plan §5: wall, top-left chamfer, side shade,
// latched and pressed states, embossed legends) and the fader slot tick scale.
// FROZEN signatures: `View.hardwareKeycap(led:pose:metrics:)`, `View.embossedLegend()`,
// `SlotTickScale(orientation:majorEvery:count:)`. Scaffold placeholders forward to today's
// `hardware3DKeycap` and draw nothing new, so the console looks exactly as before until E5 builds them.

public extension View {
    /// A hardware keycap in `pose`, with an LED of `led` (nil = no LED).
    func hardwareKeycap(led: Color?, pose: KeycapPose, metrics: KeycapMetrics = .standard) -> some View {
        hardware3DKeycap(ledColor: led, isActive: pose != .rest, cornerRadius: metrics.cornerRadius)
    }

    /// The stamped-in look for key labels and icons (a one-pixel dark copy under the legend). Placeholder: none.
    func embossedLegend() -> some View { self }
}

/// Tick marks beside a fader slot (every tenth, major and minor). Placeholder: draws nothing.
public struct SlotTickScale: View {
    public var orientation: HardwareLinearFaderOrientation
    /// Every `majorEvery`-th tick is major.
    public var majorEvery: Int
    public var count: Int

    public init(orientation: HardwareLinearFaderOrientation, majorEvery: Int = 5, count: Int = 11) {
        self.orientation = orientation
        self.majorEvery = majorEvery
        self.count = count
    }

    public var body: some View { EmptyView() }
}
