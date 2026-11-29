import Foundation
import LyraCore

// The non-drawing half of the AI DJ setup panel and its parts on the Mac, so the Windows UI draws from the model.
//   AIDJ/AIDJSetupPanel.swift             (which tab is open, the on / off action, `AIDJKeyLook`'s tones)
//   AIDJ/Setup/AIDJSetupSections.swift    (the vibe draft, the remembered style bias, the bias slider's draft)
//   AIDJ/AIDJSheetView.swift              (the connection line's wording and LED)
//   AIDJ/AIDJPanelView.swift              (what the Live tab shows for a run that mixes the queue)
// Names, wording and limits are the Mac's.

extension Notification.Name {
    /// Posted by the live strip's "Panel" button; the header's AI DJ key opens its popover on the Live tab.
    /// (Mac: `AIDJLiveStrip.swift`.)
    public static let lyraOpenAIDJPanel = Notification.Name("lyra.aidj.openPanel")
    /// Posted by the setup panel just before it starts the AI DJ, so a field still being edited is stored first.
    /// (Mac: `AIDJSetupSections.swift`.)
    public static let lyraAIDJSetupWillStart = Notification.Name("lyra.aidj.setupWillStart")
}

// MARK: - Panel presentation

/// Whether the AI DJ setup popover is open and on which tab (Mac: `@State` of `HeaderAIDJKey` and of the mixer key).
@MainActor
public final class AIDJPanelState: ObservableObject {
    public enum Tab: Hashable, Sendable {
        case setup
        case live
    }

    @Published public var isOpen = false
    @Published public var tab: Tab = .setup

    public init() {}
}

extension StudioViewModel {
    /// A click on the header's AI DJ key: toggles the setup (on its Setup tab) and, when it opens, tests the
    /// connection.
    public func toggleAIDJSetupFromKey() {
        aiDJPanel.tab = .setup
        aiDJPanel.isOpen.toggle()
        if aiDJPanel.isOpen { checkAIDJConnection() }
    }

    /// The key's context menu "AI DJ Setup…".
    public func openAIDJSetup() {
        aiDJPanel.tab = .setup
        aiDJPanel.isOpen = true
    }

    /// The live strip's "Panel" button: the same setup on its Live tab, only while a set runs.
    public func openAIDJLivePanel() {
        guard aiDJSession.isActive else { return }
        aiDJPanel.tab = .live
        aiDJPanel.isOpen = true
    }

    /// The tab a freshly opened panel shows: Live only when asked for and a set runs.
    public func aiDJPanelInitialTab(requested: AIDJPanelState.Tab = .setup) -> AIDJPanelState.Tab {
        requested == .live && aiDJSession.isActive ? .live : .setup
    }

    /// The session stopped: the panel falls back to Setup.
    public func aiDJSessionActiveDidChange(_ active: Bool) {
        if !active { aiDJPanel.tab = .setup }
    }

    /// The panel header's on / off action. Starting stores a field still being edited first.
    public func toggleAIDJFromSetupPanel() {
        if isAIDJOn {
            setAIDJ(on: false)
        } else {
            aiDJSetupEditor.commitPending()
            NotificationCenter.default.post(name: .lyraAIDJSetupWillStart, object: nil)
            setAIDJ(on: true)
        }
    }

    /// The setup panel's note while the AI DJ runs, and the primary key's title.
    public var aiDJSetupRunningNote: String? {
        AIDJSetupPanelModel.runningNote(isOn: isAIDJOn, source: aiDJSetup.source)
    }

    public var aiDJSetupPrimaryActionTitle: String { AIDJSetupPanelModel.primaryActionTitle(isOn: isAIDJOn) }

    /// The Live tab shows the energy curve only for a set (a run that mixes your queue has no set arc).
    public var aiDJLiveShowsEnergyCurve: Bool {
        !aiDJSession.isQueueDriven && !aiDJSession.curvePoints.isEmpty
    }

    /// The Live tab's header tags for a run that mixes the queue ("CONTINUING" / "MY QUEUE", then the genre).
    public var aiDJLiveQueueTags: [String] {
        guard aiDJSession.isQueueDriven else { return [] }
        var tags = [aiDJSession.isContinuing ? "CONTINUING" : "MY QUEUE"]
        if let genre = aiDJSession.continuationGenre.genre { tags.append(genre.displayName.uppercased()) }
        return tags
    }

    // MARK: Continuation genre picker

    /// "Keeping it: <genre>": shown only while the AI DJ mixes the queue.
    public var aiDJContinuationPickerIsVisible: Bool { aiDJSession.isActive && aiDJSession.isQueueDriven }

    public var aiDJContinuationGenreName: String {
        aiDJSession.continuationGenre.genre?.displayName ?? "Reading the songs"
    }

    /// The picker's choice: nil reads the genre from the songs again.
    public func setAIDJContinuationGenre(_ genre: AIDJGenre?) { aiDJSession.setContinuationGenre(genre) }
}

// MARK: - Connection line

/// The setup's connection line (Mac: `AIDJConnectionLine` and `AIDJStatusLED` in AIDJSheetView.swift): an LED and what
/// it means, with Retry / Open Settings when something is wrong.
public enum AIDJConnectionLine {
    public enum LED: Sendable { case green, amber, red }

    public static func headline(_ status: AIDJConnectionStatus, active: Bool = false) -> String {
        if active { return "Playing a set" }
        switch status {
        case .ready(let provider, _): return "AI connected · \(provider) · Ready"
        case .checking: return "Checking the AI connection…"
        case .failed: return "AI not connected"
        case .notConfigured: return "No AI key yet"
        }
    }

    public static func detail(_ status: AIDJConnectionStatus) -> String? {
        switch status {
        case .ready(_, let model):
            return model.isEmpty ? "The AI DJ will choose each transition." : "Model: \(model). The AI DJ will choose each transition."
        case .checking: return nil
        case .failed(let message): return message + " The AI DJ still works from the playbook and the ranking."
        case .notConfigured:
            return "Works from the playbook and the ranking. Add an AI key in Settings ▸ AI DJ for smarter picks and mixes."
        }
    }

    public static func led(_ status: AIDJConnectionStatus) -> LED {
        switch status {
        case .ready: return .green
        case .checking: return .amber
        case .failed: return .red
        case .notConfigured: return .green
        }
    }

    public static func isLit(_ status: AIDJConnectionStatus) -> Bool {
        if case .notConfigured = status { return false }
        return true
    }

    /// The buttons the line offers.
    public enum Action: Sendable { case retry, openSettings }

    public static func actions(_ status: AIDJConnectionStatus) -> [Action] {
        switch status {
        case .failed: return [.retry, .openSettings]
        case .notConfigured: return [.openSettings]
        case .checking, .ready: return []
        }
    }
}

extension StudioViewModel {
    /// "Retry" on the connection line.
    public func retryAIDJConnection() { checkAIDJConnection(force: true) }

    /// "Settings" / "Open Settings" on the connection line (closes the popover first).
    public func openAIDJSettingsFromPanel() {
        aiDJPanel.isOpen = false
        showSettings = true
    }
}

// MARK: - Setup editing

/// The setup panel's editing state (Mac: `@State` of `AIDJWhatToPlaySection`): the vibe text while it is typed, and the
/// Traditional / Electronic slider position kept while the genre is not Ethiopian (the stored request holds 0 then),
/// so switching genres and back does not lose it.
@MainActor
public final class AIDJSetupEditor: ObservableObject {
    @Published public var vibeDraft = ""
    /// True once the draft was seeded from the stored vibe (so a later close does not store an untouched field).
    public private(set) var drafted = false
    public internal(set) var rememberedStyleBias: Double?

    public init() {}

    /// Seeds the draft from the stored vibe the first time the section shows.
    func seedIfNeeded(from request: AIDJSessionRequest) {
        guard !drafted else { return }
        vibeDraft = request.vibe
        drafted = true
    }

    /// Cuts the text the field would hold to the Mac's limit; call from the field's change handler.
    public func setVibeDraft(_ text: String) {
        vibeDraft = text.count > AIDJSetupPanelModel.maxVibeLength ? String(text.prefix(AIDJSetupPanelModel.maxVibeLength)) : text
    }

    /// Stores everything still being edited (the vibe). Called before a start, when the panel closes and on Return.
    func commitPending() { commit?() }

    var commit: (() -> Void)?
}

extension StudioViewModel {
    /// The panel opened: the vibe field starts from the stored vibe.
    public func aiDJSetupPanelDidAppear() {
        aiDJSetupEditor.commit = { [weak self] in self?.commitAIDJVibe() }
        aiDJSetupEditor.seedIfNeeded(from: aiDJSetup.request)
    }

    /// The panel closed: store what was typed.
    public func aiDJSetupPanelDidDisappear() { commitAIDJVibe() }

    /// Writes the request through the sanitiser (cleans the vibe, stores a bias of 0 where it does not apply).
    public func updateAIDJRequest(_ mutate: @escaping (inout AIDJSessionRequest) -> Void) {
        let remembered = aiDJSetupEditor.rememberedStyleBias
        var newMemory = remembered
        updateAIDJSetup { setup in
            let before = setup.request
            var request = before
            mutate(&request)
            let result = AIDJSetupPanelModel.carryingStyleBias(before: before, after: request, remembered: remembered)
            setup.request = result.request
            newMemory = result.remembered
        }
        if newMemory != remembered { aiDJSetupEditor.rememberedStyleBias = newMemory }
    }

    /// Stores the vibe text (on Return, when the field loses focus, and before a start).
    public func commitAIDJVibe() {
        let editor = aiDJSetupEditor
        guard editor.drafted else { return }
        let cleaned = AIDJSetupPanelModel.sanitized(AIDJSessionRequest(vibe: editor.vibeDraft)).vibe
        if cleaned != aiDJSetup.request.vibe { updateAIDJRequest { $0.vibe = cleaned } }
    }
}

/// A bias slider that keeps its position in a draft while it is dragged and stores it once, when the drag ends (and
/// when the panel closes or a start is about to read it): a store is a JSON encode and a file write on the main thread
/// plus a redraw of everything watching the settings, which must not happen on every drag tick mid-mix.
/// (Mac: `AIDJBiasSlider`'s `@State`.)
public struct AIDJBiasDraft: Equatable, Sendable {
    public var stored: Double
    public var draft: Double
    public var isEditing = false

    public init(stored: Double) {
        self.stored = stored
        self.draft = stored
    }

    /// The value to store now, or nil when the draft equals what is stored.
    public func valueToCommit() -> Double? { draft != stored ? draft : nil }

    /// The stored value changed from outside: follow it unless the slider is being dragged.
    public mutating func storedDidChange(to new: Double) {
        stored = new
        if !isEditing { draft = new }
    }

    /// The drag started or ended.
    public mutating func setEditing(_ editing: Bool) { isEditing = editing }
}
