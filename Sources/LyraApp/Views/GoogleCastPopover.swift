import SwiftUI
import AppKit
import LyraCore
import LyraDSP

/// Popover for casting the live mix to Google Home / Chromecast devices on the local network.
@MainActor
public struct GoogleCastPopover: View {
    @ObservedObject public var viewModel: StudioViewModel
    @ObservedObject private var castManager: GoogleCastManager

    /// The device being renamed, and the name being typed.
    @State private var renamingDeviceID: String?
    @State private var renameText = ""
    @FocusState private var renameFieldFocused: Bool

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.castManager = viewModel.castManager
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            if case .error(let message) = castManager.state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(StudioPalette.crimson)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().opacity(0.35)
            speakerMuteRow
            turboLowLatencyRow
            if viewModel.castManager.activeDevice != nil {
                snapToLiveEdgeButton
            }
            Divider().opacity(0.35)
            deviceListSection

            if let streamURL = castManager.localStreamURL {
                Divider().opacity(0.35)
                liveStreamBadge(urlString: streamURL)
            }
        }
        .padding(16)
        .frame(width: 340)
        .hardwarePanel(tint: nil, cornerRadius: 20, glowIntensity: 0.08)
        .onAppear {
            if castManager.devices.isEmpty {
                castManager.startDiscovery()
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            Label("Cast to a speaker or TV", systemImage: "tv.and.hifispeaker.fill")
                .font(.system(size: 14, weight: .bold, design: .rounded))

            Spacer()

            statusPill

            Button {
                castManager.startDiscovery()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hardwarePill(tint: nil, interactive: true)
            .help("Look for speakers again")
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch castManager.state {
        case .idle:
            Text("Not casting")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .hardwarePill(tint: nil, interactive: false)
        case .discovering:
            Text("Looking for speakers…")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .hardwarePill(tint: viewModel.colorTheme.deckA.opacity(0.16), interactive: false)
        case .connecting(let name):
            Text("Connecting \(name)…")
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .hardwarePill(tint: StudioPalette.amber.opacity(0.22), interactive: false)
        case .casting(let name):
            HStack(spacing: 5) {
                Circle()
                    .fill(StudioPalette.emerald)
                    .frame(width: 6, height: 6)
                Text("Casting to \(name)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .hardwarePill(tint: StudioPalette.emerald.opacity(0.22), interactive: false)
        case .error:
            Text("Did not work")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(StudioPalette.crimson)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .hardwarePill(tint: StudioPalette.crimson.opacity(0.18), interactive: false)
        }
    }

    // MARK: - Mute Mac Speakers

    private var speakerMuteRow: some View {
        Toggle(isOn: $castManager.muteLocalSpeakersWhileCasting) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mute Mac speakers while casting")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("So you do not hear the music twice.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }

    private var turboLowLatencyRow: some View {
        let isTurbo = viewModel.castManager.lowLatencyTurboMode
        return Toggle(isOn: Binding(
            get: { viewModel.castManager.lowLatencyTurboMode },
            set: { viewModel.castManager.lowLatencyTurboMode = $0 }
        )) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isTurbo ? StudioPalette.ledGreen : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill((isTurbo ? StudioPalette.ledGreen : Color.white).opacity(isTurbo ? 0.18 : 0.06))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Shorter delay")
                        .font(.system(size: 12, weight: .semibold))
                    Text("The speaker follows within about a second. Turn it off if the sound breaks up.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
        .tint(StudioPalette.ledGreen)
        .padding(.horizontal, 11)
        .padding(.top, 9)
        .padding(.bottom, 12)
        .hardware3DKeycap(
            ledColor: StudioPalette.ledGreen,
            isActive: isTurbo,
            cornerRadius: 12
        )
    }

    private var snapToLiveEdgeButton: some View {
        Button {
            viewModel.castManager.resyncLiveEdge()
            viewModel.statusMessage = "Catching the speaker up…"
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(StudioPalette.ledBlue)
                Text("Catch up now")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Skips the delay")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(
            ledColor: StudioPalette.ledBlue,
            isActive: true,
            cornerRadius: 11
        )
        .help("Skips what the speaker still has to play, so it is on time again")
    }

    // MARK: - Discovered Devices

    @ViewBuilder
    private var deviceListSection: some View {
        if castManager.devices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("No speakers found yet.")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Your Mac and the speaker or TV must be on the same Wi-Fi, and macOS must allow Lyra to use your local network.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    castManager.startDiscovery()
                } label: {
                    Label("Look again", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hardwarePill(tint: viewModel.colorTheme.deckA.opacity(0.18), interactive: true)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(castManager.devices) { device in
                    let isActive = castManager.activeDevice?.id == device.id
                    HStack(spacing: 10) {
                        Image(systemName: iconName(for: device.model))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isActive ? StudioPalette.emerald : .primary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            if renamingDeviceID == device.id {
                                TextField("Name", text: $renameText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, weight: .semibold))
                                    .focused($renameFieldFocused)
                                    .onSubmit { commitRename(device) }
                                    .onExitCommand { renamingDeviceID = nil }
                            } else {
                                Text(castManager.displayName(for: device))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            Text(deviceSubtitle(device))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Button {
                            if renamingDeviceID == device.id {
                                commitRename(device)
                            } else {
                                renameText = castManager.displayName(for: device)
                                renamingDeviceID = device.id
                                renameFieldFocused = true
                            }
                        } label: {
                            Image(systemName: renamingDeviceID == device.id ? "checkmark" : "pencil")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(renamingDeviceID == device.id ? "Save name" : "Give it another name in Lyra")

                        Button {
                            if isActive {
                                castManager.stopCasting()
                            } else {
                                // The TV keeps this title for the whole cast (track changes don't reload
                                // the stream), so a fixed title is never stale.
                                castManager.startCasting(to: device, trackTitle: "Lyra Live Mix")
                            }
                        } label: {
                            Text(isActive ? "Disconnect" : "Cast")
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hardwarePill(
                            tint: isActive ? StudioPalette.crimson.opacity(0.24) : viewModel.colorTheme.deckA.opacity(0.20),
                            interactive: true
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(isActive ? 0.08 : 0.04))
                    )
                }
            }
        }
    }

    private func deviceSubtitle(_ device: CastDevice) -> String {
        let kind = device.model.isEmpty ? device.host : device.model
        let renamed = castManager.displayName(for: device) != device.name
        return renamed ? "\(device.name) · \(kind)" : kind
    }

    private func commitRename(_ device: CastDevice) {
        castManager.renameDevice(device, to: renameText)
        renamingDeviceID = nil
    }

    // MARK: - LAN Stream Badge

    private func liveStreamBadge(urlString: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urlString, forType: .string)
            viewModel.statusMessage = "Copied the address of the live mix"
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(StudioPalette.emerald)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text("The live mix on your network")
                        .font(.system(size: 11, weight: .semibold))
                    Text(urlString)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
        }
        .buttonStyle(.plain)
        .help("Copy this address. Any player on your network can open it.")
    }

    private func iconName(for model: String) -> String {
        let lower = model.lowercased()
        if lower.contains("tv") || lower.contains("chromecast") || lower.contains("shield") {
            return "tv.fill"
        }
        return "hifispeaker.fill"
    }
}
