import Foundation

/// Which console the app shows (M2). One engine and one Autopilot: the mode only changes what is on
/// screen and the defaults; switching never stops the music.
public enum InterfaceMode: String, Codable, Sendable, CaseIterable {
    /// "Let Lyra DJ": simple deck cards, crossfader, big Autopilot panel.
    case lite
    /// "I'll DJ": the full console.
    case advanced
}

/// What the deck SYNC button matches (M7; Traktor's Beat Sync vs Tempo Sync).
public enum SyncMode: String, Codable, Sendable, CaseIterable {
    /// Tempo + beat for local files, tempo only for streams (a stream can't be phase-nudged cleanly).
    case auto
    /// Match the tempo only.
    case tempo
    /// Match the tempo and line the beats up (phase).
    case tempoAndBeat
}

/// Persistent user-configurable studio playback, Auto-Mix, and FX bank settings.
public struct StudioSettings: Codable, Sendable, Equatable {
    public var defaultStartOffsetSeconds: Double
    public var autoPlayOnLoad: Bool
    public var autoMixFadeInSeconds: Double
    public var autoMixCenterHoldSeconds: Double
    public var autoMixFadeOutSeconds: Double
    public var autoMixBassSwap: Bool
    public var autoMixEchoTail: Bool
    public var autoMixAutoPauseOutgoing: Bool
    public var favoriteFXSlots: [DeckFXMode]
    /// Draw the loaded track's album art on the platter (off = clean vinyl).
    public var platterShowsAlbumArt: Bool
    /// Autopilot DJ options (style, energy arc, blend length, "When the queue ends", …). Since the AI DJ merge they are
    /// the "Mixing" and "When the queue ends" part of the AI DJ setup (`AIDJSetup(settings:)`), stored here under the
    /// same keys as before. Older settings files without them decode to defaults.
    public var autopilot: AutopilotSettings
    /// Streaming services with a Library tab and a deck player (Phase D). YouTube Music is always on;
    /// older settings files without the key decode to just YouTube Music. The Mac always lists every site and leaves
    /// this as it is.
    public var enabledServices: [StreamingService]
    /// Lite or Advanced console (M2).
    public var interfaceMode: InterfaceMode
    /// False only on a fresh install until the first-launch choice is made. Settings files written
    /// before modes existed decode as (advanced, chosen) so existing users see no change.
    public var interfaceModeChosen: Bool
    /// SYNC behaviour (M7).
    public var syncMode: SyncMode
    /// AI DJ (M8): provider, last request, budget. Keys are in the Keychain, never here.
    public var aiDJ: AIDJSettings
    /// Learn Lyra narration voice (recorded, shipped in the app). Older files decode to the female voice.
    public var tutorialVoice: TutorialVoice
    /// Waveform style, default zoom, bar numbers and the mix window (overhaul C7). Older files decode to RGB.
    public var waveform: WaveformDisplaySettings
    /// True once the one-time tip about the merged AI DJ (`AIDJMergeTip`) has been shown, or when there is nothing to
    /// tell: settings built fresh (a new install) and files written by the merged build start true. Only a file
    /// from before the merge (no AI DJ setup version, or no AI DJ block at all) decodes to false.
    public var mergeTipShown: Bool
    /// Silent pre-scan (feature/prescan): a streaming song loaded on a deck that is not on air is played once at 2x
    /// into the analysers only (never to the speakers), so its waveform, beat grid and key are known before it is
    /// needed. On by default; files written before it existed decode to on.
    public var scanUpcomingStreams: Bool
    /// The user hid the crate's list ("Hide list"): the collapsed Advanced console keeps the 40 pt strip even where
    /// the docked crate would fit under the decks, until the strip's "Show list" opens it again. Older files decode
    /// to false (the list shows).
    public var crateListHidden: Bool
    // Sound pads (feature/sound-engine). Older files decode to the defaults.
    /// The sound banks (eight slots each); deck A's pads fire slots 0-3 of the active bank, deck B's slots 4-7.
    public var soundBanks: [SoundPadBank]
    /// The bank the pads fire (always one of `soundBanks`).
    public var activeSoundBankID: String
    /// Level of the sound pads, 0...1.
    public var soundsVolume: Float
    /// Fire sounds on the next beat of the playing deck's grid.
    public var soundsQuantize: Bool
    /// Whether each deck's four pads are hot cues or sound pads.
    public var padModeA: PadMode
    public var padModeB: PadMode
    // The Mac's one console. Older files decode to the defaults.
    /// A song loaded from the list waits for Play, even when nothing is playing (`SongRowKeyRules`). Off by default: the
    /// first song starts with one click. `autoPlayOnLoad` still means every song starts as it loads.
    public var songsWaitForPlay: Bool
    /// The decks whose "Effects and sounds" drawer is open.
    public var openDeckDrawers: [DeckID]
    /// The mixer's "Bass and treble" drawer is open.
    public var isToneDrawerOpen: Bool
    /// The tip about where things moved in the one console was shown, or there is nothing to tell: settings built fresh
    /// (a new install) start true. A file from before the one console decodes to false.
    public var consoleTipShown: Bool

    public var totalAutoMixSeconds: Double {
        autoMixFadeInSeconds + autoMixCenterHoldSeconds + autoMixFadeOutSeconds
    }

    public init(
        defaultStartOffsetSeconds: Double = 7.0,
        autoPlayOnLoad: Bool = false,
        autoMixFadeInSeconds: Double = 4.5,
        autoMixCenterHoldSeconds: Double = 2.0,
        autoMixFadeOutSeconds: Double = 4.5,
        autoMixBassSwap: Bool = true,
        autoMixEchoTail: Bool = true,
        autoMixAutoPauseOutgoing: Bool = true,
        favoriteFXSlots: [DeckFXMode] = DeckFXMode.defaultFavoriteSlots,
        platterShowsAlbumArt: Bool = false,
        autopilot: AutopilotSettings = AutopilotSettings(),
        enabledServices: [StreamingService] = [.youtubeMusic],
        interfaceMode: InterfaceMode = .advanced,
        interfaceModeChosen: Bool = false,
        syncMode: SyncMode = .auto,
        aiDJ: AIDJSettings = AIDJSettings(),
        tutorialVoice: TutorialVoice = .female,
        waveform: WaveformDisplaySettings = WaveformDisplaySettings(),
        mergeTipShown: Bool = true,
        scanUpcomingStreams: Bool = true,
        crateListHidden: Bool = false,
        soundBanks: [SoundPadBank] = SoundPadBank.defaultBanks,
        activeSoundBankID: String = SoundPadBank.partyID,
        soundsVolume: Float = 0.8,
        soundsQuantize: Bool = false,
        padModeA: PadMode = .cues,
        padModeB: PadMode = .cues,
        songsWaitForPlay: Bool = false,
        openDeckDrawers: [DeckID] = [],
        isToneDrawerOpen: Bool = false,
        consoleTipShown: Bool = true
    ) {
        self.defaultStartOffsetSeconds = min(max(defaultStartOffsetSeconds, 0), 60)
        self.autoPlayOnLoad = autoPlayOnLoad
        self.autoMixFadeInSeconds = min(max(autoMixFadeInSeconds, 0.5), 12)
        self.autoMixCenterHoldSeconds = min(max(autoMixCenterHoldSeconds, 0), 6)
        self.autoMixFadeOutSeconds = min(max(autoMixFadeOutSeconds, 0.5), 12)
        self.autoMixBassSwap = autoMixBassSwap
        self.autoMixEchoTail = autoMixEchoTail
        self.autoMixAutoPauseOutgoing = autoMixAutoPauseOutgoing
        self.favoriteFXSlots = Self.normalizedSlots(favoriteFXSlots)
        self.platterShowsAlbumArt = platterShowsAlbumArt
        self.autopilot = Self.sanitized(autopilot)
        self.enabledServices = Self.normalizedServices(enabledServices)
        self.interfaceMode = interfaceMode
        self.interfaceModeChosen = interfaceModeChosen
        self.syncMode = syncMode
        self.aiDJ = aiDJ
        self.tutorialVoice = tutorialVoice
        self.waveform = waveform
        self.mergeTipShown = mergeTipShown
        self.scanUpcomingStreams = scanUpcomingStreams
        self.crateListHidden = crateListHidden
        let banks = soundBanks.isEmpty ? SoundPadBank.defaultBanks : soundBanks
        self.soundBanks = banks
        self.activeSoundBankID = banks.contains { $0.id == activeSoundBankID } ? activeSoundBankID : banks[0].id
        self.soundsVolume = soundsVolume.isFinite ? min(max(soundsVolume, 0), 1) : 0.8
        self.soundsQuantize = soundsQuantize
        self.padModeA = padModeA
        self.padModeB = padModeB
        self.songsWaitForPlay = songsWaitForPlay
        self.openDeckDrawers = DeckID.allCases.filter(openDeckDrawers.contains)
        self.isToneDrawerOpen = isToneDrawerOpen
        self.consoleTipShown = consoleTipShown
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let startOffset = try c.decodeIfPresent(Double.self, forKey: .defaultStartOffsetSeconds) ?? 7.0
        let autoPlay = try c.decodeIfPresent(Bool.self, forKey: .autoPlayOnLoad) ?? false
        let fadeIn = try c.decodeIfPresent(Double.self, forKey: .autoMixFadeInSeconds) ?? 4.5
        let hold = try c.decodeIfPresent(Double.self, forKey: .autoMixCenterHoldSeconds) ?? 2.0
        let fadeOut = try c.decodeIfPresent(Double.self, forKey: .autoMixFadeOutSeconds) ?? 4.5
        let bassSwap = try c.decodeIfPresent(Bool.self, forKey: .autoMixBassSwap) ?? true
        let echoTail = try c.decodeIfPresent(Bool.self, forKey: .autoMixEchoTail) ?? true
        let autoPause = try c.decodeIfPresent(Bool.self, forKey: .autoMixAutoPauseOutgoing) ?? true
        let slots = try c.decodeIfPresent([DeckFXMode].self, forKey: .favoriteFXSlots) ?? DeckFXMode.defaultFavoriteSlots
        let platterArt = try c.decodeIfPresent(Bool.self, forKey: .platterShowsAlbumArt) ?? false
        // `try?` so a damaged or partial autopilot block resets only itself, never the whole file.
        let autopilot = (try? c.decodeIfPresent(AutopilotSettings.self, forKey: .autopilot)) ?? AutopilotSettings()
        // Decoded as raw strings so a service this build doesn't know (a newer file) is skipped, not fatal.
        let serviceNames = (try? c.decodeIfPresent([String].self, forKey: .enabledServices)) ?? nil
        let services = serviceNames?.compactMap(StreamingService.init(rawValue:)) ?? [.youtubeMusic]
        // A file without the key predates modes: an existing user, who keeps the full console.
        let modeName = (try? c.decodeIfPresent(String.self, forKey: .interfaceMode)) ?? nil
        let mode = modeName.flatMap(InterfaceMode.init(rawValue:)) ?? .advanced
        let modeChosen = (try? c.decodeIfPresent(Bool.self, forKey: .interfaceModeChosen)) ?? nil
        let syncName = (try? c.decodeIfPresent(String.self, forKey: .syncMode)) ?? nil
        let aiDJ = (try? c.decodeIfPresent(AIDJSettings.self, forKey: .aiDJ)) ?? AIDJSettings()
        let voiceName = (try? c.decodeIfPresent(String.self, forKey: .tutorialVoice)) ?? nil
        let waveform = (try? c.decodeIfPresent(WaveformDisplaySettings.self, forKey: .waveform)) ?? WaveformDisplaySettings()
        // Read before the migration below stamps the version: a file older than the merge still owes its user the tip.
        let fileSetupVersion = c.contains(.aiDJ) ? aiDJ.setupVersion : 0
        let tipShown = (try? c.decodeIfPresent(Bool.self, forKey: .mergeTipShown)) ?? nil
        let scanStreams = (try? c.decodeIfPresent(Bool.self, forKey: .scanUpcomingStreams)) ?? nil
        let listHidden = (try? c.decodeIfPresent(Bool.self, forKey: .crateListHidden)) ?? nil
        let padBanks = (try? c.decodeIfPresent([SoundPadBank].self, forKey: .soundBanks)) ?? nil
        let padActiveBank = (try? c.decodeIfPresent(String.self, forKey: .activeSoundBankID)) ?? nil
        let padVolume = (try? c.decodeIfPresent(Float.self, forKey: .soundsVolume)) ?? nil
        let padQuantize = (try? c.decodeIfPresent(Bool.self, forKey: .soundsQuantize)) ?? nil
        let padModeAName = (try? c.decodeIfPresent(String.self, forKey: .padModeA)) ?? nil
        let padModeBName = (try? c.decodeIfPresent(String.self, forKey: .padModeB)) ?? nil
        let songsWait = (try? c.decodeIfPresent(Bool.self, forKey: .songsWaitForPlay)) ?? nil
        let drawerNames = (try? c.decodeIfPresent([String].self, forKey: .openDeckDrawers)) ?? nil
        let toneOpen = (try? c.decodeIfPresent(Bool.self, forKey: .isToneDrawerOpen)) ?? nil
        let consoleTip = (try? c.decodeIfPresent(Bool.self, forKey: .consoleTipShown)) ?? nil

        self.init(
            defaultStartOffsetSeconds: startOffset,
            autoPlayOnLoad: autoPlay,
            autoMixFadeInSeconds: fadeIn,
            autoMixCenterHoldSeconds: hold,
            autoMixFadeOutSeconds: fadeOut,
            autoMixBassSwap: bassSwap,
            autoMixEchoTail: echoTail,
            autoMixAutoPauseOutgoing: autoPause,
            favoriteFXSlots: slots,
            platterShowsAlbumArt: platterArt,
            autopilot: autopilot,
            enabledServices: services,
            interfaceMode: mode,
            interfaceModeChosen: modeChosen ?? true,
            syncMode: syncName.flatMap(SyncMode.init(rawValue:)) ?? .auto,
            aiDJ: aiDJ,
            tutorialVoice: voiceName.flatMap(TutorialVoice.init(rawValue:)) ?? .female,
            waveform: waveform,
            mergeTipShown: tipShown ?? (fileSetupVersion >= AIDJSetupMigration.currentVersion),
            scanUpcomingStreams: scanStreams ?? true,
            crateListHidden: listHidden ?? false,
            soundBanks: padBanks ?? SoundPadBank.defaultBanks,
            activeSoundBankID: padActiveBank ?? SoundPadBank.partyID,
            soundsVolume: padVolume ?? 0.8,
            soundsQuantize: padQuantize ?? false,
            padModeA: padModeAName.flatMap(PadMode.init(rawValue:)) ?? .cues,
            padModeB: padModeBName.flatMap(PadMode.init(rawValue:)) ?? .cues,
            songsWaitForPlay: songsWait ?? false,
            openDeckDrawers: (drawerNames ?? []).compactMap(DeckID.init(rawValue:)),
            isToneDrawerOpen: toneOpen ?? false,
            consoleTipShown: consoleTip ?? false
        )
        // Older files (before the AI DJ merge) carry no setup version: bring them to the current storage here, so
        // every way of decoding a settings file gives the migrated value.
        self = AIDJSetupMigration.migrated(self)
    }

    /// De-duplicated, in order, with YouTube Music always present (first when it was missing).
    private static func normalizedServices(_ raw: [StreamingService]) -> [StreamingService] {
        var result: [StreamingService] = []
        for service in raw where !result.contains(service) { result.append(service) }
        if !result.contains(.youtubeMusic) { result.insert(.youtubeMusic, at: 0) }
        return result
    }

    /// Keeps persisted autopilot values inside ranges the controller can honour.
    private static func sanitized(_ raw: AutopilotSettings) -> AutopilotSettings {
        var s = raw
        s.preferredLengthBeats = s.preferredLengthBeats.isFinite ? min(max(s.preferredLengthBeats, 8), 64) : 32
        s.localSyncRange = s.localSyncRange.isFinite ? min(max(s.localSyncRange, 0), 0.08) : 0.03
        s.prerollSeconds = s.prerollSeconds.isFinite ? min(max(s.prerollSeconds, 10), 180) : 45
        s.targetLUFS = s.targetLUFS.isFinite ? min(max(s.targetLUFS, -24), -6) : -10
        return s
    }

    private static func normalizedSlots(_ raw: [DeckFXMode]) -> [DeckFXMode] {
        var result = Array(raw.prefix(4))
        for fallback in DeckFXMode.defaultFavoriteSlots where result.count < 4 {
            result.append(fallback)
        }
        return result
    }
}

/// Thread-safe JSON persistence store for `StudioSettings`.
public final class StudioSettingsStore: @unchecked Sendable {
    private let storageURL: URL
    private let lock = NSLock()

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            self.storageURL = LyraPaths.applicationSupport.appendingPathComponent("settings.json")
        }
    }

    public func load() -> StudioSettings {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(StudioSettings.self, from: data) else {
            return StudioSettings()
        }
        return decoded
    }

    public func save(_ settings: StudioSettings) {
        lock.lock()
        defer { lock.unlock() }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

/// Shared on-disk locations.
public enum LyraPaths {
    /// "Lyra Dev", a build made for testing (`LYRA_DEV_APP=1 Scripts/bundle_app.sh`). Its library, settings, saved keys,
    /// YouTube sign-in and macOS permissions are its own, so testing never touches the real app's.
    public static let isDevelopmentApp = Bundle.main.bundleIdentifier?.hasSuffix(".dev") ?? false

    /// `~/Library/Application Support/Lyra`. On first use, data from the app's
    /// earlier name (`…/GlassDeck`) is moved here so cues and settings carry over.
    public static let applicationSupport: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        if isDevelopmentApp {
            let own = base.appendingPathComponent("Lyra Dev", isDirectory: true)
            try? fm.createDirectory(at: own, withIntermediateDirectories: true)
            return own
        }
        let current = base.appendingPathComponent("Lyra", isDirectory: true)
        let legacy = base.appendingPathComponent("GlassDeck", isDirectory: true)
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: current)
        }
        try? fm.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }()
}
