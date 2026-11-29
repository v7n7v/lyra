import Foundation
import LyraCore

/// What the crossfader and channel faders show while the engine runs a transition. The engine automates the
/// audio on its own clock and only reports the end state, so without this the faders sat still and then
/// jumped ("the song just changes"). Only the views that draw those faders observe this small model.
public struct TransitionVisualState: Equatable, Sendable {
    /// -1 = deck A ... +1 = deck B.
    public var crossfader: Float
    public var faderA: Float
    public var faderB: Float
    /// 0...1 through the transition.
    public var progress: Double

    public func fader(_ deck: DeckID) -> Float { deck == .a ? faderA : faderB }
}

@MainActor
public final class TransitionVisualModel: ObservableObject {
    @Published public internal(set) var state: TransitionVisualState?
    public init() {}
}

extension StudioViewModel {
    /// 15 updates a second; the faders glide between them on the render server (no per-frame CPU work).
    static let transitionVisualInterval: TimeInterval = 1.0 / 15.0

    func beginTransitionVisual(_ recipe: TransitionRecipe, outgoing: DeckID) {
        transitionVisualRecipe = (recipe, outgoing)
        transitionVisualTimer?.cancel()
        // A main-actor task instead of a RunLoop timer: Windows has no Foundation run loop spinning on the
        // main thread. Same 15 Hz cadence.
        transitionVisualTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.transitionVisualInterval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.updateTransitionVisual()
            }
        }
    }

    /// Stops the updates and hands the faders back to the real mixer state.
    func endTransitionVisual() {
        transitionVisualTimer?.cancel()
        transitionVisualTimer = nil
        transitionVisualRecipe = nil
        if transitionVisual.state != nil { transitionVisual.state = nil }
    }

    private func updateTransitionVisual() {
        guard let (recipe, outgoing) = transitionVisualRecipe else { endTransitionVisual(); return }
        let status = engine.transitionStatus()
        guard status.isActive else {
            // Finished or cancelled: the Autopilot adopts the end state on its next tick (which also ends this).
            // Keep the last picture briefly so the faders don't flick back, then let go regardless.
            transitionVisualTimer?.cancel()
            transitionVisualTimer = nil
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, self.transitionVisualTimer == nil else { return }
                self.endTransitionVisual()
            }
            return
        }
        let beat = status.beat
        guard let share = recipe.incomingShare(atBeat: beat) else { return }   // pre-roll: nothing moves yet
        let incoming: DeckID = outgoing == .a ? .b : .a
        let outFader = recipe.value(of: .channelFader(.outgoing), atBeat: beat) ?? liveDeckParams[outgoing]?.channelFader ?? 1
        let inFader = recipe.value(of: .channelFader(.incoming), atBeat: beat) ?? liveDeckParams[incoming]?.channelFader ?? 0
        let towardIncoming = share * 2 - 1                      // -1 outgoing side ... +1 incoming side
        let next = TransitionVisualState(
            crossfader: outgoing == .a ? towardIncoming : -towardIncoming,
            faderA: outgoing == .a ? outFader : inFader,
            faderB: outgoing == .a ? inFader : outFader,
            progress: recipe.lengthBeats > 0 ? min(1, max(0, beat / recipe.lengthBeats)) : 1
        )
        if let current = transitionVisual.state,
           abs(current.crossfader - next.crossfader) < 0.004, abs(current.faderA - next.faderA) < 0.004,
           abs(current.faderB - next.faderB) < 0.004, abs(current.progress - next.progress) < 0.01 {
            return
        }
        transitionVisual.state = next
    }
}
