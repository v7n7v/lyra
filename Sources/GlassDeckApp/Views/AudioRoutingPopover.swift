import SwiftUI
import CoreAudio
import GlassDeckCore
import GlassDeckDSP

/// macOS 27 Liquid Glass audio routing & MIDI settings popover.
@MainActor
public struct AudioRoutingPopover: View {
    @ObservedObject public var viewModel: StudioViewModel
    @ObservedObject private var midiController: CoreMIDIController

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.midiController = viewModel.midiController
    }

    private var master: MasterMixerParams { viewModel.masterParams }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Audio & MIDI Routing")
                .font(.system(size: 14, weight: .black, design: .rounded))

            masterSection
            Divider().opacity(0.4)
            cueSection
            Divider().opacity(0.4)
            tapSection
            Divider().opacity(0.4)
            midiSection
        }
        .padding(16)
        .frame(width: 340)
        .liquidGlassCard(tint: .white.opacity(0.07), cornerRadius: 20)
        .onAppear { viewModel.refreshAudioDevices() }
    }

    // MARK: - Master

    private var masterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Master Output", systemImage: "speaker.wave.3.fill")
                .font(.system(size: 11, weight: .black))
            deviceMenu(
                selectedID: viewModel.selectedMasterDeviceID,
                emptyLabel: "System Default"
            ) { viewModel.selectMasterDevice($0) }
            HStack(spacing: 12) {
                GlassKnob(
                    title: "MASTER",
                    value: masterBinding(get: { $0.masterVolume }, set: { $0.masterVolume = $1 }),
                    range: 0...1.25, defaultValue: 0.9, isBipolar: false,
                    accentColor: .green, size: 52,
                    valueFormatter: { "\(Int($0 * 100))%" }
                )
                Text("Main speakers / PA output.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Cue

    private var cueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Headphone Cue Output", systemImage: "headphones")
                .font(.system(size: 11, weight: .black))
            Menu {
                Button("None") { viewModel.selectCueDevice(nil) }
                ForEach(viewModel.outputDevices) { device in
                    Button(device.name) { viewModel.selectCueDevice(device.id) }
                }
            } label: {
                HStack {
                    Text(cueDeviceName).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .liquidGlassPill(tint: .white.opacity(0.08), interactive: true)
            }
            HStack(spacing: 12) {
                GlassKnob(
                    title: "CUE VOL",
                    value: masterBinding(get: { $0.cueVolume }, set: { $0.cueVolume = $1 }),
                    range: 0...1.25, defaultValue: 0.85, isBipolar: false,
                    accentColor: .yellow, size: 52,
                    valueFormatter: { "\(Int($0 * 100))%" }
                )
                GlassKnob(
                    title: "CUE MIX",
                    value: masterBinding(get: { $0.cueMasterMix }, set: { $0.cueMasterMix = $1 }),
                    range: 0...1, defaultValue: 0.25, isBipolar: false,
                    accentColor: .orange, size: 52,
                    valueFormatter: { $0 < 0.5 ? "Cue \(Int((1 - $0) * 100))%" : "Mst \(Int($0 * 100))%" }
                )
            }
        }
    }

    private var cueDeviceName: String {
        guard let id = viewModel.selectedCueDeviceID else { return "None" }
        return viewModel.outputDevices.first(where: { $0.id == id })?.name ?? "None"
    }

    // MARK: - Process Tap status

    private var tapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("CoreAudio Process Tap", systemImage: "waveform.badge.mic")
                    .font(.system(size: 11, weight: .black))
                Spacer()
                Button {
                    viewModel.refreshAudioDevices()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .liquidGlassPill(tint: nil, interactive: true)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                tapBadge(.a)
                tapBadge(.b)
            }

            Button {
                viewModel.relockAudioTaps()
            } label: {
                Label("Re-lock Audio Taps", systemImage: "lock.rotation")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .liquidGlassPill(tint: nil, interactive: true)
            }
            .buttonStyle(.plain)

            Text("YouTube deck audio is captured per-process. If a tap shows Waiting for tap, grant GlassDeck “System Audio Recording” in System Settings → Privacy & Security, then click Re-lock Audio Taps.")
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tapBadge(_ deck: DeckID) -> some View {
        let state = viewModel.deckState(deck)
        let active = state.isTapActive
        let tapPID = deck == .a ? viewModel.deckATapPID : viewModel.deckBTapPID
        let dotColor: Color = active ? GlassPalette.emerald : Color.white.opacity(0.45)
        let statusText: String
        if active {
            if let tapPID {
                statusText = "Locked • GPU PID \(tapPID)"
            } else {
                statusText = "Tap Active"
            }
        } else if state.isAgentConnected {
            statusText = "Waiting for tap"
        } else {
            statusText = "Agent Offline"
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
            Text("Deck \(deck.rawValue):")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
            Text(statusText)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? GlassPalette.emerald : Color.white.opacity(0.65))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .liquidGlassPill(tint: active ? GlassPalette.emerald.opacity(0.14) : nil, interactive: false)
    }

    // MARK: - MIDI

    private var midiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("CoreMIDI Controller & MIDI Learn", systemImage: "pianokeys")
                .font(.system(size: 11, weight: .black))

            if midiController.connectedDevices.isEmpty {
                Text("No MIDI devices connected.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(midiController.connectedDevices, id: \.self) { device in
                    HStack(spacing: 6) {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text(device).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                }
            }

            if midiController.learningTarget != nil {
                HStack(spacing: 8) {
                    Text("MIDI Learn: \(midiController.learningTarget?.displayName ?? "") — move a control on your controller…")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.orange)
                    Button("Cancel") { midiController.cancelLearn() }
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .liquidGlassPill(tint: .red.opacity(0.30), interactive: true)
                        .buttonStyle(.plain)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(MIDIControlTarget.allCases, id: \.self) { target in
                        Button(target.displayName) {
                            midiController.beginLearn(target: target)
                        }
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .liquidGlassPill(tint: .white.opacity(0.08), interactive: true)
                        .buttonStyle(.plain)
                        .help("MIDI Learn: \(target.displayName)")
                    }
                }
                Text("Click a control, then move the knob / fader / button on your controller to map it.")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Helpers

    private func deviceMenu(
        selectedID: AudioDeviceID?, emptyLabel: String,
        select: @escaping (AudioDeviceID) -> Void
    ) -> some View {
        Menu {
            ForEach(viewModel.outputDevices) { device in
                Button {
                    select(device.id)
                } label: {
                    if device.id == selectedID {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            HStack {
                Text(viewModel.outputDevices.first(where: { $0.id == selectedID })?.name ?? emptyLabel)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .liquidGlassPill(tint: .white.opacity(0.08), interactive: true)
        }
    }

    private func masterBinding(
        get: @escaping (MasterMixerParams) -> Float,
        set: @escaping (inout MasterMixerParams, Float) -> Void
    ) -> Binding<Float> {
        Binding(
            get: { get(viewModel.masterParams) },
            set: { newValue in viewModel.updateMasterParams { set(&$0, newValue) } }
        )
    }
}
