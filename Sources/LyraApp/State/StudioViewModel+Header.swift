import Foundation
import Combine
import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). The view-model side of the header (plan §4 Header): the centre strip's
// transient message, the ⋯ menu entries and actions, and the automatic Compact layout.
// FROZEN: `HeaderStatusModel`, `headerStatusStrip`, `headerMenuEntries`, `performHeaderMenu(_:)`.

/// Header state (U2 adds members here, never in StudioViewModel.swift).
@MainActor
public final class HeaderStatusModel: ObservableObject {
    /// The status message shown in the centre strip and until when.
    @Published public internal(set) var message: String?
    @Published public internal(set) var messageUntil: Date?
    /// True while the Compact layout is on because the window is short (the ⋯ menu says so).
    @Published public internal(set) var isCompactAutomatic = false
    /// The one-time tip after the AI DJ merge while it is on screen (a small popover under the strip), else nil.
    @Published public internal(set) var updateTip: String?

    var autoCompact = AutoCompactPolicy()
    var windowHeight: Double = 0
    private var statusSubscription: AnyCancellable?
    private var expiryTask: Task<Void, Never>?
    private var pendingBurst: [String] = []
    private var settledMessage: String?
    private var drainScheduled = false

    public init() {}

    /// Shows `message` for a few seconds, then lets the strip fall back to A ▸ B.
    func post(_ message: String, now: Date = Date()) {
        guard let cleaned = HeaderStatusStrip.sanitized(message) else { return }
        let seconds = HeaderStatusStrip.messageDuration(for: cleaned)
        self.message = cleaned
        messageUntil = now.addingTimeInterval(seconds)
        expiryTask?.cancel()
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.message = nil
            self.messageUntil = nil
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
    /// Starts following `statusMessage` for the centre strip. Called once from the app's root (`LyraStudioApp`).
    public func startHeaderStatus() {
        headerStatus.follow($statusMessage, initial: statusMessage)
        // A moment after launch, once the window has settled: the one-time tip for users upgrading past the merge.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            self?.showMergeTipIfDue()
        }
    }

    /// Shows the one-time tip after the AI DJ merge when it is owed (`AIDJMergeTip`): only for a settings file from
    /// before the merge, never on a fresh install, and only once (it is marked shown and saved as it appears).
    func showMergeTipIfDue() {
        guard AIDJMergeTip.isDue(settings, needsInterfaceModeChoice: needsInterfaceModeChoice) else { return }
        var tip: String?
        updateSettings { tip = AIDJMergeTip.take(from: &$0, needsInterfaceModeChoice: false) }
        headerStatus.updateTip = tip
    }

    /// Closes the tip ("Got it", or a click anywhere else).
    func dismissMergeTip() {
        headerStatus.updateTip = nil
    }

    /// The centre strip: `A <title> ▸ <title> B`, the mix progress, or a short message.
    public var headerStatusStrip: HeaderStatusStrip {
        HeaderStatusStrip.make(
            deckATitle: deckA.track?.title ?? "",
            deckBTitle: deckB.track?.title ?? "",
            liveDeck: onAirDeckForKeys,
            mixProgress: transitionVisual.state?.progress,
            message: headerStatus.message,
            messageUntil: headerStatus.messageUntil
        )
    }

    /// The ⋯ menu rows.
    public var headerMenuEntries: [HeaderMenuEntry] {
        HeaderMenuModel.entries(mode: interfaceMode, isCompact: isCompactMode, isAutomatic: headerStatus.isCompactAutomatic)
    }

    /// The ⋯ menu rows in groups (View | Routing, Compact | Settings, Learn), for the dividers.
    public var headerMenuGroups: [[HeaderMenuEntry]] {
        HeaderMenuModel.groups(mode: interfaceMode, isCompact: isCompactMode, isAutomatic: headerStatus.isCompactAutomatic)
    }

    /// Runs a ⋯ menu item. Returns false for items the header view presents itself (Routing opens a popover).
    @discardableResult
    public func performHeaderMenu(_ item: HeaderMenuItem) -> Bool {
        switch item {
        case .viewLite: setInterfaceMode(.lite)
        case .viewAdvanced: setInterfaceMode(.advanced)
        case .compact: setCompactLayout(!isCompactMode, byUser: true)
        case .settings: showSettings = true
        case .learn: TutorialEntry.openPicker(self)
        case .routing: return false
        }
        return true
    }

    /// Switches the Compact layout. A choice made by the user is never overridden by the short-window rule.
    func setCompactLayout(_ compact: Bool, byUser: Bool) {
        if byUser { headerStatus.autoCompact.userSet(compact: compact, height: headerStatus.windowHeight) }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { isCompactMode = compact }
        headerStatus.isCompactAutomatic = headerStatus.autoCompact.engagedAutomatically
    }

    /// The window's height changed (reported at the window root): Compact follows short windows by itself.
    public func windowHeightChanged(_ height: Double) {
        headerStatus.windowHeight = height
        guard let compact = headerStatus.autoCompact.evaluate(height: height, isCompact: isCompactMode) else {
            let automatic = headerStatus.autoCompact.engagedAutomatically
            if headerStatus.isCompactAutomatic != automatic { headerStatus.isCompactAutomatic = automatic }
            return
        }
        setCompactLayout(compact, byUser: false)
    }
}
