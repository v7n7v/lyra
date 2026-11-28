import Foundation
import LyraCore

// Learn Lyra narration controls: mute / unmute from the coach card, and voice choice.

extension StudioViewModel {
    private static let lastTutorialVoiceKey = "lyra.tutorial.lastVoice"

    /// The voice to come back to after muting (the last recorded voice used, female by default).
    var lastTutorialVoice: TutorialVoice {
        let stored = UserDefaults.standard.string(forKey: Self.lastTutorialVoiceKey).flatMap(TutorialVoice.init(rawValue:))
        return (stored == nil || stored == .off) ? .female : stored!
    }

    /// Speaker button: mute (stops at once) or unmute (the last voice reads the current card right away).
    func toggleTutorialNarration() {
        setTutorialVoice(settings.tutorialVoice == .off ? lastTutorialVoice : .off)
    }

    /// Chooses the narration voice (or off). A recorded voice reads the current card straight away.
    func setTutorialVoice(_ voice: TutorialVoice) {
        if settings.tutorialVoice != .off {
            UserDefaults.standard.set(settings.tutorialVoice.rawValue, forKey: Self.lastTutorialVoiceKey)
        }
        updateSettings { $0.tutorialVoice = voice }
        if voice == .off {
            tutorialNarrator.stopSpeaking()
            return
        }
        UserDefaults.standard.set(voice.rawValue, forKey: Self.lastTutorialVoiceKey)
        guard let step = tutorial.currentStep else { return }
        let narrator = tutorialNarrator
        Task { await narrator.speak(TutorialNarration.stepText(step)) }
    }
}
