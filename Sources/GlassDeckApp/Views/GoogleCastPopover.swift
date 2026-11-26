import SwiftUI
import AppKit
import GlassDeckCore
import GlassDeckDSP

/// Pure macOS 27 Liquid Glass popover for Google Home / Chromecast local network casting.
@MainActor
public struct GoogleCastPopover: View {
    @ObservedObject public var viewModel: StudioViewModel
    @ObservedObject private var castManager: GoogleCastManager

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.castManager = viewModel.castManager
    }

    private var activeTrackTitle: String {
        let primaryDeck: DeckID = viewModel.masterParams.crossfader <= 0 ? .a : .b
        let fallbackDeck: DeckID = primaryDeck == .a ? .b : .a
        if let title = viewModel.deckState(primaryDeck).track?.title, !title.isEmpty {
            return title
        }
        if let title = viewModel.deckState(fallbackDeck).track?.title, !title.isEmpty {
            return title
        }
        return "GlassDeck Live Mix"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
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
        .liquidGlassCard(tint: nil, cornerRadius: 20, glowIntensity: 0.08)
        .onAppear {
            if castManager.devices.isEmpty {
                castManager.startDiscovery()
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            Label("Cast to Google Home", systemImage: "tv.and.hifispeaker.fill")
                .font(.system(size: 14, weight: .bold, design: .rounded))

            Spacer()

            statusPill

            Button {
                castManager.startDiscovery()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .liquidGlassPill(tint: nil, interactive: true)
            .help("Refresh Google Cast devices")
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch castManager.state {
        case .idle:
            Text("Idle")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .liquidGlassPill(tint: nil, interactive: false)
        case .discovering:
            Text("Scanning Wi-Fi…")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .liquidGlassPill(tint: viewModel.colorTheme.deckA.opacity(0.16), interactive: false)
        case .connecting(let name):
            Text("Connecting \(name)…")
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .liquidGlassPill(tint: GlassPalette.amber.opacity(0.22), interactive: false)
        case .casting(let name):
            HStack(spacing: 5) {
                Circle()
                    .fill(GlassPalette.emerald)
                    .frame(width: 6, height: 6)
                Text("Casting to \(name)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .liquidGlassPill(tint: GlassPalette.emerald.opacity(0.22), interactive: false)
        case .error(let message):
            Text(message)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(GlassPalette.crimson)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .liquidGlassPill(tint: GlassPalette.crimson.opacity(0.18), interactive: false)
        }
    }

    // MARK: - Mute Mac Speakers

    private var speakerMuteRow: some View {
        Toggle(isOn: $castManager.muteLocalSpeakersWhileCasting) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mute Mac speakers while casting")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Prevents room echo against Google Home.")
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
                    .foregroundStyle(isTurbo ? GlassPalette.ledGreen : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill((isTurbo ? GlassPalette.ledGreen : Color.white).opacity(isTurbo ? 0.18 : 0.06))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Turbo Low-Latency Mode (<1s)")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Minimizes LAN buffer & catches up receiver to live edge")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
        .tint(GlassPalette.ledGreen)
        .padding(.horizontal, 11)
        .padding(.top, 9)
        .padding(.bottom, 12)
        .hardware3DKeycap(
            ledColor: GlassPalette.ledGreen,
            isActive: isTurbo,
            cornerRadius: 12
        )
    }

    private var snapToLiveEdgeButton: some View {
        Button {
            viewModel.castManager.resyncLiveEdge()
            viewModel.statusMessage = "Snapping Cast stream to live edge…"
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(GlassPalette.ledBlue)
                Text("Snap to Live Edge")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Text("RESYNC")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(GlassPalette.ledBlue.opacity(0.9))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(Hardware3DButtonStyle())
        .hardware3DKeycap(
            ledColor: GlassPalette.ledBlue,
            isActive: true,
            cornerRadius: 11
        )
        .help("Flush LAN audio buffer and catch up receiver to the live edge")
    }

    // MARK: - Discovered Devices

    @ViewBuilder
    private var deviceListSection: some View {
        if castManager.devices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("No Google Cast devices discovered yet.")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Make sure your Mac and Google Home / Chromecast are on the same Wi-Fi network and Local Network access is allowed.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    castManager.startDiscovery()
                } label: {
                    Label("Scan Again", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
                .liquidGlassPill(tint: viewModel.colorTheme.deckA.opacity(0.18), interactive: true)
            }
        } else {
            VStack(spacing: 8) {
                ForEach(castManager.devices) { device in
                    let isActive = castManager.activeDevice?.id == device.id
                    HStack(spacing: 10) {
                        Image(systemName: iconName(for: device.model))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isActive ? GlassPalette.emerald : .primary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                            Text(device.model.isEmpty ? device.host : device.model)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            if isActive {
                                castManager.stopCasting()
                            } else {
                                castManager.startCasting(to: device, trackTitle: activeTrackTitle)
                            }
                        } label: {
                            Text(isActive ? "Disconnect" : "Cast")
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                        }
                        .buttonStyle(.plain)
                        .liquidGlassPill(
                            tint: isActive ? GlassPalette.crimson.opacity(0.24) : viewModel.colorTheme.deckA.opacity(0.20),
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

    // MARK: - LAN Stream Badge

    private func liveStreamBadge(urlString: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urlString, forType: .string)
            viewModel.statusMessage = "Copied LAN Cast stream URL"
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(GlassPalette.emerald)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Live LAN Stream Active")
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
        .help("Copy live WAV stream URL")
    }

    private func iconName(for model: String) -> String {
        let lower = model.lowercased()
        if lower.contains("tv") || lower.contains("chromecast") || lower.contains("shield") {
            return "tv.fill"
        }
        return "hifispeaker.fill"
    }
}
