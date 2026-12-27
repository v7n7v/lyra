import SwiftUI
import AppKit
import CoreAudio
import LyraCore
import LyraDSP

/// Speakers and headphones (More menu): where the mix plays, the headphones for listening to the next song, whether the
/// streaming songs' sound reaches the mixer, and a MIDI controller's knobs.
@MainActor
struct SoundPanel: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var midi: CoreMIDIController
    @State private var showsControls = false

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.midi = viewModel.midiController
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                speakers
                headphones
                streamingSound
                controller
            }
            .padding(16)
        }
        .scrollIndicators(.never)
        .frame(width: 380)
        .frame(maxHeight: 640)
        .fixedSize(horizontal: false, vertical: true)
        .background(HardwareSurface.panelMid)
        .preferredColorScheme(.dark)
        .onAppear { viewModel.refreshAudioDevices() }
    }

    // MARK: Speakers

    private var speakers: some View {
        SettingsSection("Speakers", "Where everybody hears the mix.") {
            deviceMenu(name: name(of: viewModel.selectedMasterDeviceID) ?? "The Mac's own output", label: "Speakers") {
                ForEach(viewModel.outputDevices) { device in
                    deviceButton(device.name, isOn: device.id == viewModel.selectedMasterDeviceID) { viewModel.selectMasterDevice(device.id) }
                }
            }
        }
    }

    // MARK: Headphones

    private var headphones: some View {
        SettingsSection("Headphones", "Listen to the next song before everybody hears it. This needs a second output, besides the speakers.") {
            deviceMenu(name: name(of: viewModel.selectedCueDeviceID) ?? "None", label: "Headphones") {
                deviceButton("None", isOn: viewModel.selectedCueDeviceID == nil) { viewModel.selectCueDevice(nil) }
                Divider()
                ForEach(viewModel.outputDevices) { device in
                    deviceButton(device.name, isOn: device.id == viewModel.selectedCueDeviceID) { viewModel.selectCueDevice(device.id) }
                }
            }
            if viewModel.selectedCueDeviceID != nil {
                HStack(spacing: 16) {
                    HardwareKnob(title: "Volume", value: master(\.cueVolume), range: 0...1.25, defaultValue: 0.85,
                                 accentColor: StudioPalette.ledAmber, size: 44, valueFormatter: { "\(Int($0 * 100))%" })
                    HardwareKnob(title: "Mix", value: master(\.cueMasterMix), range: 0...1, defaultValue: 0.25,
                                 accentColor: StudioPalette.ledAmber, size: 44, valueFormatter: { "\(Int($0 * 100))% of the mix" })
                    SettingsCaption("Press the headphones key over a deck in the mixer to hear that deck. Mix adds what everybody hears.")
                }
            }
        }
    }

    // MARK: Streaming sound

    private var streamingSound: some View {
        let waiting = DeckID.allCases.filter { !viewModel.deckState($0).isTapActive }
        return SettingsSection("Sound from streaming songs") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(DeckID.allCases, id: \.self) { deck in
                    let isOn = viewModel.deckState(deck).isTapActive
                    HStack(spacing: 8) {
                        HardwareLED(color: isOn ? StudioPalette.ledGreen : StudioPalette.ledAmber, isOn: true, width: 7, height: 7)
                            .frame(width: 7, height: 7)
                        Text("Deck \(deck.rawValue)").font(.system(size: 12.5, weight: .medium))
                        Text(isOn ? "Works" : viewModel.deckState(deck).isAgentConnected ? "No sound yet" : "Starting…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.6))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !waiting.isEmpty {
                SettingsCaption("macOS asks once if Lyra may record the sound of this Mac. Lyra needs it to mix streaming songs. If you said no, allow Lyra in the privacy settings, then connect again.")
                HStack(spacing: 8) {
                    FlatTextButton(title: "Privacy Settings…", symbol: "lock.shield", help: "Open System Settings ▸ Privacy & Security") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    FlatTextButton(title: "Connect Again", symbol: "arrow.clockwise", help: "Connect the decks' sound again") {
                        viewModel.relockAudioTaps()
                    }
                }
            }
        }
    }

    // MARK: MIDI controller

    private var controller: some View {
        SettingsSection("DJ controller", midi.connectedDevices.isEmpty
                        ? "Plug in a MIDI controller to mix with real knobs and faders."
                        : midi.connectedDevices.joined(separator: ", ")) {
            if let target = midi.learningTarget {
                HStack(spacing: 10) {
                    Text("Now move the knob, fader or button for \(target.displayName)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(StudioPalette.ledAmber)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    FlatTextButton(title: "Cancel", help: "Leave it as it was") { midi.cancelLearn() }
                }
            } else if !midi.connectedDevices.isEmpty {
                DisclosureGroup(isExpanded: $showsControls) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(MIDIControlTarget.allCases, id: \.self) { target in
                            FlatTextButton(title: target.displayName, isOn: midi.bindings[target] != nil,
                                           help: midi.bindings[target] == nil ? "Choose the knob or button for it" : "Set. Click to choose another knob or button.") {
                                midi.beginLearn(target: target)
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Choose what each knob does").font(.system(size: 12.5, weight: .medium))
                }
            }
        }
    }

    // MARK: Pieces

    private func name(of id: AudioDeviceID?) -> String? {
        id.flatMap { id in viewModel.outputDevices.first { $0.id == id }?.name }
    }

    private func deviceMenu<Items: View>(name: String, label: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            HStack {
                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .bold)).opacity(0.6)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(name)
    }

    @ViewBuilder
    private func deviceButton(_ name: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isOn { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }

    private func master(_ value: WritableKeyPath<MasterMixerParams, Float> & Sendable) -> Binding<Float> {
        Binding(get: { viewModel.masterParams[keyPath: value] },
                set: { new in viewModel.updateMasterParams { $0[keyPath: value] = new } })
    }
}
