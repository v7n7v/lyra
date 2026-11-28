import SwiftUI
import LyraCore

/// The coach card's speaker: click to mute or unmute the narration, right-click to choose the voice.
/// A leaf view that observes the view model on its own, so the card and overlay don't redraw with it.
@MainActor
struct TutorialVoiceButton: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        let voice = viewModel.settings.tutorialVoice
        FlatIconButton(
            symbol: voice == .off ? "speaker.slash" : "speaker.wave.2",
            help: voice == .off
                ? "Narration is muted: click to hear it (right-click to choose a voice)"
                : "Narration: \(voice.displayName.lowercased()) voice. Click to mute; right-click to change the voice",
            isOn: voice != .off
        ) {
            viewModel.toggleTutorialNarration()
        }
        .contextMenu {
            ForEach(TutorialVoice.recorded) { option in
                Button {
                    viewModel.setTutorialVoice(option)
                } label: {
                    if option == voice { Label("\(option.displayName) voice", systemImage: "checkmark") } else { Text("\(option.displayName) voice") }
                }
            }
            Divider()
            Button(voice == .off ? "Unmute" : "Mute") { viewModel.toggleTutorialNarration() }
        }
        .accessibilityLabel(voice == .off ? "Unmute narration" : "Mute narration")
    }
}
