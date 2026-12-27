import SwiftUI
import LyraCore

/// What the AI DJ is doing: its status, the set's energy, your wishes for the next songs, the songs it proposes and why it
/// chose what it chose. It is the "Now" tab of the AI DJ's options.
/// Flat controls only. The curve is a static path with a "you are here" marker; the session updates the marker at
/// most once a second, so nothing redraws per frame.
struct AIDJPanelView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var session: AIDJSessionController
    /// The title row ("AI DJ") is left out when the setup panel already shows it above.
    var showsTitle = true
    /// Padding around the panel (0 when it sits inside another scrolling panel that pads it).
    var inset: CGFloat = 16

    private var isPlaying: Bool { session.phase == .playing }
    /// A run that mixes your queue has no set arc: the energy curve would be an empty box.
    private var showsEnergyCurve: Bool { !session.isQueueDriven && !session.curvePoints.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if case .failed = session.phase {
                HStack {
                    Spacer()
                    FlatTextButton(title: "Close", symbol: "xmark", help: "Close the AI DJ") { session.stop() }
                }
            } else {
                if showsEnergyCurve {
                    AIDJEnergyStrip(points: session.curvePoints, fraction: session.elapsedFraction,
                                    target: session.currentTargetEnergy)
                }
                if session.isQueueDriven { AIDJContinuationGenrePicker(session: session) }
                feedbackRow
                if session.isCoPilot { AIDJCoPilotCard(session: session) }
                AIDJNotesView(notes: session.notes)
                footer
            }
        }
        .padding(inset)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if showsTitle {
                    Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold))
                    Text("AI DJ").font(.system(size: 15, weight: .semibold))
                }
                if session.isQueueDriven {
                    AIDJSectionTitle(session.isContinuing ? "Your songs are over. It picks similar ones" : "It plays your songs in Up next")
                } else if let request = session.request {
                    FlatTag(text: request.genre.displayName)
                    FlatTag(text: ConsoleWords.aiDJMode(request.mode))
                }
                Spacer()
            }
            .foregroundStyle(Color.white.opacity(0.92))
            Text(session.statusLine)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(isFailed ? 0.85 : 0.6))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isFailed: Bool {
        if case .failed = session.phase { return true }
        return false
    }

    /// Wilder and Calmer never touch the user's own list: they count for the songs the AI DJ adds after it.
    private var ownSongsFirst: Bool { session.isQueueDriven && !session.isContinuing }

    private var feedbackRow: some View {
        HStack(spacing: 2) {
            FlatTextButton(title: "Wilder", isOn: session.energyShift > 0) { session.send(.moreEnergy) }
                .hint(ownSongsFirst ? "Stronger songs, once your own are over." : "Stronger songs next.")
            FlatTextButton(title: "Calmer", isOn: session.energyShift < 0) { session.send(.chill) }
                .hint(ownSongsFirst ? "Quieter songs, once your own are over." : "Quieter songs next.")
            if !session.isQueueDriven {
                FlatTextButton(title: "Surprise me", isOn: session.surpriseArmed) { session.send(.surpriseMe) }
                    .hint("The next song is one you would not expect.")
            }
            FlatTextButton(title: "Skip", symbol: "forward.fill") { session.send(.skip) }
                .hint(ConsoleHints.skip)
            FlatTextButton(title: "Love it", symbol: "heart") { session.send(.love) }
                .hint("More songs like this one.")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.045)))
        .disabled(!isPlaying)
    }

    private var footer: some View {
        HStack {
            if let budget = session.budget { AIDJTokenLine(budget: budget) }
            Spacer()
            if !session.isQueueDriven {
                FlatTextButton(title: "Back to my songs", symbol: "arrow.uturn.backward") { session.stop() }
                    .hint("Ends this set. The AI DJ goes on with the songs in Up next.")
            }
        }
    }
}

/// Tokens used out of the session cap. Observes the budget on its own so only this line redraws as it grows.
private struct AIDJTokenLine: View {
    @ObservedObject var budget: AITokenBudget

    var body: some View {
        let used = budget.used.total
        if used > 0 {
            Text(budget.cap == 0
                 ? "AI tokens used: \(used.formatted())"
                 : "AI tokens used: \(used.formatted()) of \(budget.cap.formatted())")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(budget.canSpend ? 0.5 : 0.85))
                .help("Only song titles, artists and play counts go to your AI service")
        }
    }
}

/// The set's energy curve (1...10 over the set) with a marker for where the set is now.
struct AIDJEnergyStrip: View {
    let points: [ArcPoint]
    let fraction: Double
    let target: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AIDJSectionTitle("Energy of this set")
                Spacer()
                Text("Now \(Int(target.rounded())) of 10")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            GeometryReader { proxy in
                let width = proxy.size.width, height = proxy.size.height
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.045))
                    AIDJCurveShape(points: points, closed: true).fill(Color.white.opacity(0.08))
                    AIDJCurveShape(points: points, closed: false)
                        .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    // "You are here".
                    let x = width * min(max(fraction, 0), 1)
                    Rectangle().fill(StudioPalette.ledBlue).frame(width: 2, height: height).offset(x: x - 1)
                    Circle().fill(StudioPalette.ledBlue).frame(width: 8, height: 8)
                        .offset(x: x - 4, y: AIDJCurveShape.y(forEnergy: target, height: height) - 4)
                }
            }
            .frame(height: 54)
            .accessibilityElement()
            .accessibilityLabel("Energy curve. \(Int(fraction * 100)) percent through the set. Target energy \(String(format: "%.0f", target)) of 10.")
        }
    }
}

/// A static path through the arc points (position 0...1, energy 1...10).
private struct AIDJCurveShape: Shape {
    let points: [ArcPoint]
    let closed: Bool

    /// Vertical position for an energy of 1...10 (10 near the top, 1 near the bottom, with a small margin).
    static func y(forEnergy energy: Double, height: CGFloat) -> CGFloat {
        let e = min(max(energy, 1), 10)
        return height - height * CGFloat((e - 1) / 9) * 0.9 - height * 0.05
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        func point(_ p: ArcPoint) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * min(max(p.position, 0), 1),
                    y: rect.minY + Self.y(forEnergy: p.energy, height: rect.height))
        }
        let start = point(first)
        if closed { path.move(to: CGPoint(x: start.x, y: rect.maxY)); path.addLine(to: start) } else { path.move(to: start) }
        for p in points.dropFirst() { path.addLine(to: point(p)) }
        if closed, let last = points.last {
            path.addLine(to: CGPoint(x: point(last).x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
