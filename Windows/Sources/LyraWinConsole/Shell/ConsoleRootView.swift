import Foundation
import LyraWinUI
import LyraWinAppModel

/// The whole console window content: header, the two decks, the mixer, the waveform stage, the crate and
/// the AI DJ panel, laid out per Windows/docs/ui-spec.md §2. Each region is its own view in its own folder
/// (Header/, Deck/, Mixer/, Waveform/, Crate/, AIDJ/, Settings/, Learn/), bound to the shared `StudioViewModel`.
public final class ConsoleRootView: View {
    public let model: StudioViewModel
    public let header: HeaderView
    public let deckA: DeckView
    public let deckB: DeckView
    public let mixer: MixerView
    public let stage: WaveformStageView
    public let crate: CrateView
    public let aiDJ: AIDJPanelView

    public init(model: StudioViewModel) {
        self.model = model
        header = HeaderView(model: model)
        deckA = DeckView(model: model, deck: .a)
        deckB = DeckView(model: model, deck: .b)
        mixer = MixerView(model: model)
        stage = WaveformStageView(model: model)
        crate = CrateView(model: model)
        aiDJ = AIDJPanelView(model: model)
        super.init(frame: .zero)
        for v in [header, stage, deckA, mixer, deckB, crate, aiDJ] as [View] { addSubview(v) }
        aiDJ.isHidden = true
        ConsoleOverlays.attach(to: self, model: model)
    }

    /// Placeholder geometry until the shell layout (spec §2) lands.
    public override func layoutSubviews() {
        let w = bounds.width, h = bounds.height
        header.frame = Rect(0, 0, w, 56)
        stage.frame = Rect(0, 56, w, 200)
        let deckW = (w - 360) / 2
        deckA.frame = Rect(0, 256, deckW, 300)
        mixer.frame = Rect(deckW, 256, 360, 300)
        deckB.frame = Rect(deckW + 360, 256, deckW, 300)
        crate.frame = Rect(0, 556, w, max(0, h - 556))
        aiDJ.frame = Rect(w - 520, 56, 520, max(0, h - 56))
    }
}