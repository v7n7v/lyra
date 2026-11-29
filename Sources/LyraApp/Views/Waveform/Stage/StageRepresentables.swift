import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The SwiftUI hosts of the stage's AppKit views. `updateNSView` compares the plain-data
// input first, so a console republish that changes nothing about the lane costs one comparison.

@MainActor
struct StageLaneRepresentable: NSViewRepresentable {
    var input: StageLaneInput
    var telemetry: TelemetryStore
    var actions: StageLaneActions

    func makeNSView(context: Context) -> StageLaneNSView {
        let view = StageLaneNSView(deck: input.deck, telemetry: telemetry)
        view.actions = actions
        view.apply(input)
        return view
    }

    func updateNSView(_ nsView: StageLaneNSView, context: Context) {
        nsView.telemetry = telemetry
        nsView.actions = actions
        if nsView.input != input { nsView.apply(input) }
    }
}

@MainActor
struct StageOverviewRepresentable: NSViewRepresentable {
    var input: StageOverviewInput
    var telemetry: TelemetryStore
    var onSeek: @MainActor (Double) -> Void

    func makeNSView(context: Context) -> StageOverviewNSView {
        let view = StageOverviewNSView(frame: .zero)
        view.telemetry = telemetry
        view.onSeek = onSeek
        view.apply(input)
        return view
    }

    func updateNSView(_ nsView: StageOverviewNSView, context: Context) {
        nsView.telemetry = telemetry
        nsView.onSeek = onSeek
        if nsView.input != input { nsView.apply(input) } else { nsView.refreshProgress() }
    }
}
