import Foundation
import LyraCore

// Mac: Views/Tutorial/TutorialPickerView.swift (`TutorialEntry`) and Views/InterfaceModeChoiceView.swift
// (`TutorialTourOffer`). The ways into the tutorial, shared by the top-bar Learn buttons, the Help menu and the
// first-launch offer. The sheet and the offer card are UI.

/// Opens the lesson list or plays the tour for the console on screen.
@MainActor
public enum TutorialEntry {
    /// Opens the lesson list for the console on screen.
    public static func openPicker(_ viewModel: StudioViewModel) {
        let tutorial = viewModel.tutorial
        tutorial.console = viewModel.interfaceMode
        if tutorial.state != .idle { tutorial.stopDemo() }
        tutorial.openPicker()
    }

    /// Plays the whole tour for the console on screen.
    public static func startTour(_ viewModel: StudioViewModel) {
        let tutorial = viewModel.tutorial
        tutorial.console = viewModel.interfaceMode
        if tutorial.state != .idle { tutorial.stopDemo() }
        tutorial.startTour(for: viewModel.interfaceMode)
    }
}

/// Whether the one-time "New to DJing? Take the tour" offer is on screen. The console's Esc shortcut dismisses it
/// (Esc = Not now). Remembered in the preferences (`lyra.tutorial.offered`), so it is shown at most once.
///
/// Mac: a `shared` singleton over `UserDefaults.standard`; here each view model owns one over its own preferences.
@MainActor
public final class TutorialTourOffer: ObservableObject {
    public static let offeredKey = "lyra.tutorial.offered"

    @Published public private(set) var isVisible = false
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Shows the offer unless it has been made before.
    public func presentIfNeeded() {
        guard !defaults.bool(forKey: Self.offeredKey) else { return }
        isVisible = true
    }

    /// "Not now" (or Esc, or Start tour): hide it and never offer again.
    public func decline() {
        defaults.set(true, forKey: Self.offeredKey)
        isVisible = false
    }
}

extension StudioViewModel {
    /// The tour offer's host: offered once, right after the first-launch console choice (a fresh install only: an
    /// existing user who updates is never interrupted). The host calls this when `needsInterfaceModeChoice` changes.
    public func interfaceModeChoiceDidChange(from wasChoosing: Bool, to isChoosing: Bool) {
        if wasChoosing && !isChoosing { tourOffer.presentIfNeeded() }
    }

    /// "Start tour" on the offer card: marks it offered, then starts.
    public func startTourFromOffer() {
        tourOffer.decline()
        TutorialEntry.startTour(self)
    }

    /// The offer card's minutes ("about N minutes").
    public var tourOfferMinutes: Int {
        tutorial.lessons(for: interfaceMode).reduce(0) { $0 + $1.minutes }
    }
}
