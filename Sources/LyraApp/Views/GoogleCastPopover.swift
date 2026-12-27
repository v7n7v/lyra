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
                    .foregroundStyle(StudioPalette.red)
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
        .background(HardwareSurface.panel)
        .onAppear {
            if castManager.devices.isEmpty {
                castManager.startDiscovery()
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cast to a speaker or TV").font(.system(size: 14, weight: .semibold))
                HStack(spacing: 6) {
                    StatusDot(color: status.color ?? .clear, isOn: status.color != nil)
                    Text(status.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            FlatIconButton(symbol: "arrow.clockwise", help: "Look for speakers again") { castManager.startDiscovery() }
        }
    }

    private var status: (text: String, color: Color?) {
        switch castManager.state {
        case .idle: return ("Not casting", nil)
        case .discovering: return ("Looking for speakers…", nil)
        case .connecting(let name): return ("Connecting \(name)…", StudioPalette.amber)
        case .casting(let name): return ("Casting to \(name)", StudioPalette.green)
        case .error: return ("Did not work", StudioPalette.red)
        }
    }

    // MARK: - Settings

    private var speakerMuteRow: some View {
        SettingsToggle(title: "Mute Mac speakers while casting", detail: "So you do not hear the music twice.",
                       isOn: $castManager.muteLocalSpeakersWhileCasting)
    }

    private var turboLowLatencyRow: some View {
        SettingsToggle(title: "Shorter delay", detail: "The speaker follows within about a second. Turn it off if the sound breaks up.",
                       isOn: $castManager.lowLatencyTurboMode)
    }

    private var snapToLiveEdgeButton: some View {
        Button {
            viewModel.castManager.resyncLiveEdge()
            viewModel.statusMessage = "Catching the speaker up…"
        } label: {
            HStack(spacing: 8) {
                KeyLine(title: "Catch up now", symbol: "forward.end.fill")
                Spacer()
                Text("Skips the delay")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        }
        .buttonStyle(KeyButtonStyle())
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
                FlatTextButton(title: "Look again", symbol: "dot.radiowaves.left.and.right", prominent: true) { castManager.startDiscovery() }
            }
        } else {
            VStack(spacing: 8) {
                ForEach(castManager.devices) { device in
                    let isActive = castManager.activeDevice?.id == device.id
                    HStack(spacing: 10) {
                        Image(systemName: iconName(for: device.model))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isActive ? StudioPalette.green : .primary)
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

                        FlatIconButton(symbol: renamingDeviceID == device.id ? "checkmark" : "pencil",
                                       help: renamingDeviceID == device.id ? "Save name" : "Give it another name in Lyra") {
                            if renamingDeviceID == device.id {
                                commitRename(device)
                            } else {
                                renameText = castManager.displayName(for: device)
                                renamingDeviceID = device.id
                                renameFieldFocused = true
                            }
                        }

                        FlatTextButton(title: isActive ? "Disconnect" : "Cast") {
                            if isActive {
                                castManager.stopCasting()
                            } else {
                                // The TV keeps this title for the whole cast (track changes don't reload
                                // the stream), so a fixed title is never stale.
                                castManager.startCasting(to: device, trackTitle: "Lyra Live Mix")
                            }
                        }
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
                StatusDot(color: StudioPalette.green)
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
        }
        .buttonStyle(KeyButtonStyle(fill: .soft))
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
