import Foundation
import Combine
import SwiftUI
import LyraCore
import LyraDSP

/// The top bar's short messages: "Queued Flying Temple" for a few seconds, then what was there before.
@MainActor
public final class HeaderStatusModel: ObservableObject {
    /// The message on screen now.
    @Published public internal(set) var message: String?
    /// The one-time "What moved" tip after an update, while it is open.
    @Published public internal(set) var updateTip: String?

    private var statusSubscription: AnyCancellable?
    private var expiryTask: Task<Void, Never>?
    private var pendingBurst: [String] = []
    private var settledMessage: String?
    private var drainScheduled = false

    public init() {}

    /// Shows `message` for a few seconds.
    func post(_ message: String) {
        guard let cleaned = HeaderStatusStrip.sanitized(message) else { return }
        let seconds = HeaderStatusStrip.messageDuration(for: cleaned)
        self.message = cleaned
        expiryTask?.cancel()
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.message = nil
        }
    }

    /// Follows the console's `statusMessage`. Changes that arrive in one turn are resolved together
    /// (`HeaderStatusBurst`), so a message swapped out and put back stays quiet.
    func follow(_ statusMessage: Published<String>.Publisher, initial: String) {
        settledMessage = initial
        statusSubscription = statusMessage
            .dropFirst()
            .sink { [weak self] text in
                MainActor.assumeIsolated { self?.noteStatusChange(text) }
            }
    }

    private func noteStatusChange(_ text: String) {
        pendingBurst.append(text)
        guard !drainScheduled else { return }
        drainScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let burst = self.pendingBurst
            self.pendingBurst = []
            self.drainScheduled = false
            let previous = self.settledMessage
            self.settledMessage = burst.last
            if let shown = HeaderStatusBurst.resolve(previous: previous, burst: burst) { self.post(shown) }
        }
    }

    /// Stops following (quit).
    func stop() {
        statusSubscription = nil
        expiryTask?.cancel()
        expiryTask = nil
    }
}

extension StudioViewModel {
    /// Starts following `statusMessage` for the top bar. Called once from the app's root (`LyraStudioApp`).
    public func startHeaderStatus() {
        headerStatus.follow($statusMessage, initial: statusMessage)
        // A moment after launch, once the window has settled.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            self?.showConsoleTipIfDue()
        }
    }

    /// What someone who knows the old Lyra needs to find their way.
    static let consoleTip = "Lyra has one console now, in place of Lite and Advanced. Your songs are always at the bottom: press A or B on a song to play it. Cue points, sounds, effects, tempo and gain are in each deck's \u{201C}Pads and effects\u{201D} drawer. Recording, casting and settings are in the \u{22EF} menu."

    /// Shows the tip once, to someone who used Lyra before the one console (never on a new install). It is marked as
    /// shown as it opens.
    func showConsoleTipIfDue() {
        guard !settings.consoleTipShown else { return }
        updateSettings {
            $0.consoleTipShown = true
            $0.mergeTipShown = true   // the older tip pointed at controls that have moved again
        }
        headerStatus.updateTip = Self.consoleTip
    }

    func dismissConsoleTip() { headerStatus.updateTip = nil }
}
