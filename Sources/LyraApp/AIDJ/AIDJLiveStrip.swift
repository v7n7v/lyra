import SwiftUI
import LyraCore

// U1: the AI DJ Live Strip. The live panel lives in a popover that any click on the console dismisses, which hid
// the co-pilot's 60 s approval countdown mid-mix. This strip stays on screen for every AI DJ run, My queue included:
// the latest DJ note, the co-pilot's top proposal with Approve / Swap / Remove and its countdown, the steering
// buttons (no Surprise me while the AI DJ only mixes your queue), and Panel / Stop.
//
// Flat controls only (this is not the instrument); the only light is the status LED. It observes the session and
// nothing else, and takes the countdown from the session's own 1 Hz published value, so there is no timer here and
// no per-frame redraw.

extension Notification.Name {
    /// Posted by the strip's "Panel" button; the top-bar AI DJ key opens its popover on the Live tab.
    static let lyraOpenAIDJPanel = Notification.Name("lyra.aidj.openPanel")
}

struct AIDJLiveStrip: View {
    enum Style {
        /// One row, 36 pt: the Advanced console, above the crate.
        case slim
        /// Two rows in the Lite console's 92 pt Up Next slot.
        case stacked
    }

    @ObservedObject var session: AIDJSessionController
    var style: Style = .slim

    /// Height of the slim strip.
    static let slimHeight: CGFloat = 36

    private var model: AIDJStripModel {
        AIDJStripModel(phase: session.phase, statusLine: session.statusLine, notes: session.notes,
                       proposals: session.proposals, swappingVideoID: session.swappingVideoID,
                       swapOptions: session.swapOptions, coPilotCountdown: session.coPilotCountdown,
                       isCoPilot: session.isCoPilot, isQueueDriven: session.isQueueDriven)
    }

    var body: some View {
        let model = model
        GeometryReader { proxy in
            let layout = AIDJStripModel.steeringLayout(width: proxy.size.width, stacked: style == .stacked,
                                                       showsDecision: model.showsDecision)
            switch style {
            case .slim:
                HStack(spacing: 10) {
                    statusDot(model)
                    headline(model, size: 12)
                    decisionView(model)
                    steering(model, layout: layout)
                    trailing(model)
                }
                .padding(.horizontal, 12)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.045)))
            case .stacked:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        statusDot(model)
                        FlatTag(text: "AI DJ")
                        headline(model, size: 12.5)
                        trailing(model)
                    }
                    HStack(spacing: 10) {
                        decisionView(model)
                        Spacer(minLength: 0)
                        steering(model, layout: layout)
                    }
                }
                .padding(.horizontal, 18)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI DJ live controls")
    }

    // MARK: Pieces

    /// The status LED: green playing, amber warming up, red failed. The console's LED lens does the light.
    private func statusDot(_ model: AIDJStripModel) -> some View {
        let color: Color
        switch model.led {
        case .playing: color = StudioPalette.ledGreen
        case .warmingUp: color = StudioPalette.ledAmber
        case .failed: color = StudioPalette.ledRed
        case .off: color = StudioPalette.ledGreen
        }
        return AIDJStatusLED(color: color, lit: model.led != .off, size: 8)
            .frame(width: 14)
            .help(statusHelp(model.led))
    }

    private func statusHelp(_ led: AIDJStripModel.LED) -> String {
        switch led {
        case .playing: return session.isQueueDriven ? "The AI DJ is mixing your queue" : "The AI DJ is playing a set"
        case .warmingUp: return "The AI DJ is finding songs"
        case .failed: return "The AI DJ could not start"
        case .off: return "The AI DJ is off"
        }
    }

    private func headline(_ model: AIDJStripModel, size: CGFloat) -> some View {
        Text(model.headline)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Color.white.opacity(model.isFailed ? 0.88 : 0.7))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
            .help(model.headline)
    }

    @ViewBuilder
    private func decisionView(_ model: AIDJStripModel) -> some View {
        switch model.decision {
        case .none:
            EmptyView()
        case .proposal(let p):
            HStack(spacing: 6) {
                Text("Next")
                    .font(.system(size: 10.5, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.45))
                HStack(spacing: 6) {
                    Text(p.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .layoutPriority(1)
                    if !p.artist.isEmpty {
                        Text(p.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 230, alignment: .leading)
                    .help(p.artist.isEmpty ? p.title : "\(p.title) · \(p.artist)")
                if let seconds = p.countdownSeconds {
                    FlatTag(text: "\(seconds) s", tint: StudioPalette.amber)
                        .help(session.coPilotTimeout == .playAIPick
                              ? "When this reaches 0 the AI's top pick plays"
                              : "When this reaches 0 your own queue plays")
                        .accessibilityLabel("\(seconds) seconds left to decide")
                }
                Button { session.approve(p.videoID) } label: {
                    Label("Approve", systemImage: "checkmark")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }
                .buttonStyle(FlatButtonStyle(prominent: true))
                .help("Queue this song")
                FlatTextButton(title: "Swap", symbol: "arrow.triangle.2.circlepath", help: "See three other songs") {
                    session.requestSwap(p.videoID)
                }
                FlatTextButton(title: "Remove", symbol: "xmark", help: "Drop this song and pick another") {
                    session.remove(p.videoID)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        case .swapping(_, let options, let countdown):
            HStack(spacing: 4) {
                if let seconds = countdown {
                    FlatTag(text: "\(seconds) s", tint: StudioPalette.amber)
                        .help(session.coPilotTimeout == .playAIPick
                              ? "When this reaches 0 the AI's top pick plays"
                              : "When this reaches 0 your own queue plays")
                        .accessibilityLabel("\(seconds) seconds left to decide")
                        .padding(.trailing, 2)
                }
                Text("Swap for")
                    .font(.system(size: 10.5, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.trailing, 2)
                if options.isEmpty {
                    Text("Finding alternatives...")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
                ForEach(options) { option in
                    Button { session.chooseSwap(option.id) } label: {
                        Text(option.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: 130, minHeight: 24, maxHeight: 24)
                    }
                    .buttonStyle(FlatButtonStyle(isOn: false))
                    .help(option.artist.isEmpty ? "Use \(option.title)" : "Use \(option.title) · \(option.artist)")
                }
                FlatIconButton(symbol: "xmark", help: "Keep the original proposal") { session.cancelSwap() }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func steering(_ model: AIDJStripModel, layout: AIDJStripModel.SteeringLayout) -> some View {
        if model.isFailed {
            EmptyView()
        } else {
            HStack(spacing: 2) {
                steer("More energy", "flame", on: session.energyShift > 0, layout,
                      help: "Aim for higher energy over the next songs") { session.send(.moreEnergy) }
                steer("Chill", "snowflake", on: session.energyShift < 0, layout,
                      help: "Ease the energy down over the next songs") { session.send(.chill) }
                if model.showsSurprise {
                    steer("Surprise me", "dice", on: session.surpriseArmed, layout,
                          help: "The next pick comes from outside the usual top choices") { session.send(.surpriseMe) }
                }
                steer("Love", "heart", on: false, layout, help: "More songs like this one") { session.send(.love) }
                steer("Skip", "forward.fill", on: false, layout, help: "Move on to the next song now") { session.send(.skip) }
            }
            .disabled(!model.steeringEnabled)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func steer(_ title: String, _ symbol: String, on: Bool, _ layout: AIDJStripModel.SteeringLayout,
                       help: String, action: @escaping () -> Void) -> some View {
        switch layout {
        case .labelled:
            FlatTextButton(title: title, symbol: symbol, isOn: on, help: help, action: action)
        case .iconOnly:
            FlatIconButton(symbol: symbol, help: "\(title): \(help)", isOn: on, action: action)
        }
    }

    private func trailing(_ model: AIDJStripModel) -> some View {
        HStack(spacing: 2) {
            if !model.isFailed {
                FlatTextButton(title: "Panel", symbol: "list.bullet.rectangle",
                               help: "Open the AI DJ panel: live notes and energy, and the setup") {
                    NotificationCenter.default.post(name: .lyraOpenAIDJPanel, object: nil)
                }
            }
            FlatTextButton(title: model.isFailed ? "Close" : (model.isQueueDriven ? "Turn off" : "Stop"),
                           symbol: model.isFailed ? "xmark" : "stop.fill", help: model.stopHelp) {
                session.stop()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Advanced console placement

/// The Advanced console's bottom region while the crate is open: the crate, with the slim strip above it while a
/// set is active. The strip is added whenever the region can hold it plus the crate's hard floor
/// (`AIDJStripModel.crateFloorHeight`), and its height comes out of the crate's flexible space (the region is
/// `maxHeight: .infinity`, so the strip never asks the decks, the mixer or the waveform stage for room). Trade-off:
/// where the web crate had only 240 to 282 pt of content, the strip's 42 pt pushes it into its "Make the window
/// taller" bar while a set runs; the countdown stays visible instead. The crate stays one view in one place, so
/// its state (the web crate, search text) survives a set starting or ending.
struct AIDJStripDock<Crate: View>: View {
    @ObservedObject var session: AIDJSessionController
    /// The crate is open (otherwise it is the 54 pt dock and the strip sits in the gap above it instead).
    let isCrateExpanded: Bool
    @ViewBuilder let crate: Crate
    @State private var regionHeight: CGFloat = 0

    static var gap: CGFloat { CGFloat(AIDJStripModel.stripGap) }

    var body: some View {
        let showsStrip = AIDJStripModel.showsStripAboveCrate(regionHeight: Double(regionHeight),
                                                             setActive: session.isActive, crateOpen: isCrateExpanded)
        VStack(spacing: Self.gap) {
            if showsStrip {
                AIDJLiveStrip(session: session, style: .slim)
                    .frame(height: AIDJLiveStrip.slimHeight)
            }
            crate
                .frame(maxWidth: .infinity, maxHeight: isCrateExpanded ? .infinity : 54)
        }
        .frame(maxWidth: .infinity, maxHeight: isCrateExpanded ? .infinity : nil)
        // The region's own height does not depend on whether the strip is inside it (it is `.infinity` while the
        // crate is open), so measuring it cannot loop.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { regionHeight = $0 }
    }
}

/// The gap above the collapsed crate dock (it replaces the console's `Spacer`). While a set is active the strip is
/// drawn at the bottom of that gap when the gap has room; a short window keeps the plain gap (the top-bar AI DJ
/// button still opens the panel), so nothing is pushed or overlapped.
struct AIDJCollapsedStripSlot: View {
    @ObservedObject var session: AIDJSessionController

    var body: some View {
        GeometryReader { proxy in
            if session.isActive && proxy.size.height >= AIDJLiveStrip.slimHeight + 4 {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    AIDJLiveStrip(session: session, style: .slim)
                        .frame(height: AIDJLiveStrip.slimHeight)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .frame(minHeight: 8, maxHeight: .infinity)
    }
}
