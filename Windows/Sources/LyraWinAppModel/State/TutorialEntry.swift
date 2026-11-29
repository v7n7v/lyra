import Foundation
import LyraCore

// Mac: Views/Tutorial/TutorialPickerView.swift (`TutorialEntry`). The ways into the tutorial, shared by the top-bar
// Learn buttons, the Help menu and the first-launch offer. The sheet itself is UI.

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
