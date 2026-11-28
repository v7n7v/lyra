import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U2 (wave 2). Header pieces shared by both consoles (meter, master volume, cast, record). See docs/plans/overhaul-ownership.md.

@MainActor
struct TopBarVUMeterHost: View {
    let telemetry: TelemetryStore
    var accentColor: Color

    var body: some View {
        LevelMeter(
            leftLevel: 0,
            rightLevel: 0,
            segmentCount: 18,
            accentColor: accentColor,
            isHorizontal: true,
            telemetry: telemetry
        )
        .frame(width: 112, height: 14)
    }
}

@MainActor
struct TopBarCastButtonHost: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var castManager: GoogleCastManager
    @State private var showCast = false

    var body: some View {
        let isCasting = castManager.activeDevice != nil
        Button { showCast.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "tv.and.hifispeaker.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Cast")
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 13, weight: .semibold))
                Circle()
                    .fill(isCasting ? StudioPalette.ledGreen : Color.white.opacity(0.22))
                    .frame(width: 7, height: 7)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledGreen, isActive: isCasting, cornerRadius: 11)
        .popover(isPresented: $showCast, arrowEdge: .top) {
            GoogleCastPopover(viewModel: viewModel)
        }
        .help("Cast Live Mix to Google Home / Chromecast")
    }
}

@MainActor
struct TopBarRecordButtonHost: View {
    @ObservedObject var telemetry: TelemetryStore
    var isRecording: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(StudioPalette.ledRed)
                    .frame(width: 8, height: 8)
                Text(isRecording ? MainConsoleView.format(telemetry.recordingDuration) : "Record")
                    .font(.system(size: 13, weight: .semibold, design: isRecording ? .monospaced : .default))
                    .foregroundStyle(isRecording ? StudioPalette.ledRed : .primary)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(ledColor: StudioPalette.ledRed, isActive: isRecording, cornerRadius: 11)
        .help(isRecording ? "Stop Recording" : "Record Mix (Cmd+R)")
    }
}

// MARK: - Shared console pieces (used by the Advanced and Lite consoles)

/// Master meter + master volume pill for the top bar.
@MainActor
struct MasterVolumeSection: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        let volume = viewModel.masterParams.masterVolume
        HStack(spacing: 10) {
            TopBarVUMeterHost(telemetry: viewModel.telemetry, accentColor: viewModel.colorTheme.deckA)
            Text("MASTER")
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
            HardwareLinearFader(
                orientation: .horizontal,
                value: volume,
                range: 0...1.25,
                defaultValue: 0.9,
                enableCenterDetent: false
            ) { newValue, isFinal in
                viewModel.updateMasterParamsLive(isFinal: isFinal) { $0.masterVolume = newValue }
            }
            .frame(width: 132, height: 30)
            .help("Master volume (double-click resets to 90%)")
            Text("\(Int((volume * 100).rounded()))%")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(volume > 1.0 ? StudioPalette.ledAmber : Color.white.opacity(0.85))
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: 38)
        .hardwarePill(tint: nil, interactive: false)
        .tutorialAnchor(.masterVolume)
    }
}
