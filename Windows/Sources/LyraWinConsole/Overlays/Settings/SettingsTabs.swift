import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore
import LyraWinAudio

// The Settings tabs other than AI DJ (spec 2.12). Each reads the model in `refresh()` and writes through the same
// methods the Mac settings use: `setInterfaceMode`, `updateSettings`, `setSyncMode`, `setUserCrossfaderCurve`,
// `setTutorialVoice`, `selectMasterDevice` / `selectCueDevice`, `updateWaveformSettings`, `updateAutopilotSettings`.

// MARK: - General

final class GeneralSettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    let interfaceTabs = OvTabs(items: ["Lite", "Advanced"])
    private let startReadout = Label("0:00", style: OvStyle.mono(14, weight: 700, align: .trailing), color: OvStyle.primary)
    let startSlider = OvSlider(minimum: 0, maximum: 60, value: 0, step: 0.5)
    let presets = OvButtonStrip()
    let pausedRow = OvSwitchRow(title: "Stay paused on track load (wait for Play)",
                                        detail: "When on, loading from the crate, search or by drag cues the song silently until you press Play.")
    let artRow = OvSwitchRow(title: "Show album art on the platter",
                                     detail: "Off keeps a clean black vinyl. You can also right-click a platter to switch.")
    let syncTabs = OvTabs(items: ["Tempo only", "Tempo + beat", "Auto"])
    let curveTabs = OvTabs(items: CrossfaderCurve.allCases.map(\.rawValue))
    private let curveCaption = ovCaption("")
    let voiceTabs = OvTabs(items: ["Female", "Male", "Off"])
    let updateRow = OvSwitchRow(title: "Check for updates",
                                detail: "Once a day Lyra asks GitHub whether a newer version is out and says so in the header. It sends no personal data and downloads nothing.")
    let youTubeButton = OvButton("Sign in to YouTube Music")
    private let youTubeNote = OvNote("")
    private static let presetValues: [Double] = [0, 4, 7, 12, 16, 30]
    private static let syncModes: [SyncMode] = [.tempo, .tempoAndBeat, .auto]
    private static let voices: [TutorialVoice] = [.female, .male, .off]

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        self.build()
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func build() {
        interfaceTabs.frame.width = 176
        interfaceTabs.onChange = { [model] i in model.setInterfaceMode(i == 0 ? .lite : .advanced) }
        column.add(ovCard(0, [OvTitledControl("Interface",
            "Lite: put on music and Lyra mixes it. Advanced: the full console with decks, EQ, effects and cues. Switching never stops the music.",
            control: interfaceTabs, width: 176)]))

        startSlider.onChange = { [weak self] v in self?.startReadout.text = Self.clock(v) }
        startSlider.onCommit = { [model] v in model.updateSettings { $0.defaultStartOffsetSeconds = v } }
        presets.buttons = Self.presetValues.map { p in
            OvButton("\(Int(p)) s") { [model] in model.updateSettings { $0.defaultStartOffsetSeconds = p } }
        }
        let head = OvTitledControl("Default start position", "Songs cue cleanly to this time on load instead of 0:00.", control: startReadout, width: 70)
        startReadout.frame.height = 20
        column.add(ovCard(10, [head, startSlider, presets]))

        pausedRow.onChange = { [model] stay in model.updateSettings { $0.autoPlayOnLoad = !stay } }
        artRow.onChange = { [model] show in model.updateSettings { $0.platterShowsAlbumArt = show } }
        column.add(ovCard(0, [pausedRow]))
        column.add(ovCard(0, [artRow]))

        syncTabs.onChange = { [model] i in model.setSyncMode(Self.syncModes[i]) }
        column.add(ovCard(10, [OvTitleBlock("Deck SYNC",
            "Tempo only matches the speed. Tempo + beat also moves the deck so its beats land on the other deck's. Auto does both for local files and tempo only for streams. Beat matching needs both decks playing with a confident beat grid."),
            syncTabs]))

        curveTabs.onChange = { [model] i in model.setUserCrossfaderCurve(CrossfaderCurve.allCases[i]) }
        column.add(ovCard(10, [OvTitleBlock("Crossfader curve",
            "How the two decks blend as you move the crossfader. You can also right-click the crossfader on the mixer."),
            curveTabs, curveCaption]))

        voiceTabs.onChange = { [model] i in model.setTutorialVoice(Self.voices[i]) }
        column.add(ovCard(10, [OvTitleBlock("Learn Lyra narration voice", "A voice reads every card and demo to you."), voiceTabs]))

        youTubeButton.onTap = { [model] in model.signInToYouTubeMusic() }
        let youTubeStrip = OvButtonStrip()
        youTubeStrip.buttons = [youTubeButton]
        column.add(ovCard(10, [OvTitleBlock("YouTube Music",
            "Sign in once and Lyra uses the login on both decks. A window opens with Google's own page; Lyra keeps only the login cookies on this PC, never your password."),
            youTubeStrip, youTubeNote]))

        // The MSIX is updated by Windows itself: no switch there.
        if model.updateChecksApply {
            updateRow.onChange = { [model] on in model.setUpdateChecksEnabled(on) }
            column.add(ovCard(0, [updateRow]))
        }

        let credit = OvParagraph("Sample songs: Tricks & Traps, CC0 (opengameart.org)", style: OvStyle.ui(11), color: OvStyle.tertiary)
        column.add(credit)
        addSubview(column)
        refresh()
    }

    static func curveCaption(_ curve: CrossfaderCurve) -> String {
        switch curve {
        case .smoothBlend: return "Blend: a smooth, even blend between the two songs."
        case .constantPower: return "Power: the loudness stays level through the middle."
        case .sharpCut: return "Cut: each song stays full until the crossfader is nearly across."
        }
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        let s = model.settings
        interfaceTabs.selectedIndex = s.interfaceMode == .lite ? 0 : 1
        if !startSlider.isDragging { startSlider.value = s.defaultStartOffsetSeconds; startReadout.text = Self.clock(s.defaultStartOffsetSeconds) }
        for (b, p) in zip(presets.buttons, Self.presetValues) { b.isOn = abs(s.defaultStartOffsetSeconds - p) < 0.1 }
        pausedRow.isOn = !s.autoPlayOnLoad
        artRow.isOn = s.platterShowsAlbumArt
        syncTabs.selectedIndex = Self.syncModes.firstIndex(of: s.syncMode) ?? 0
        let curve = model.userCrossfaderCurve
        curveTabs.selectedIndex = CrossfaderCurve.allCases.firstIndex(of: curve) ?? 0
        curveCaption.text = Self.curveCaption(curve)
        voiceTabs.selectedIndex = Self.voices.firstIndex(of: s.tutorialVoice) ?? 0
        updateRow.isOn = model.updateChecksEnabled
        let signedIn = model.isYouTubeSignedIn
        youTubeButton.title = signedIn ? "Sign in again" : "Sign in to YouTube Music"
        youTubeButton.sizeToFit()
        youTubeNote.dot = signedIn ? OvStyle.green : OvStyle.amber
        youTubeNote.message = signedIn ? "Signed in on both decks" : "Not signed in. Search works without it."
    }
}

// MARK: - Audio

/// Master and headphone (cue) outputs from the engine's device list, and the buffer note.
final class AudioSettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    let masterSelect = OvSelect(items: [])
    let cueSelect = OvSelect(items: [])
    private let tapNote = OvParagraph("", style: OvStyle.ui(11.5), color: OvStyle.secondary)
    private var devices: [AudioDeviceInfo] = []

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        self.build()
    }

    private func build() {
        masterSelect.onSelect = { [weak self] i in
            guard let self, self.devices.indices.contains(i) else { return }
            self.model.selectMasterDevice(self.devices[i].id)
        }
        cueSelect.onSelect = { [weak self] i in
            guard let self else { return }
            // Row 0 is "None": the headphone output is off.
            self.model.selectCueDevice(i == 0 ? nil : self.devices[i - 1].id)
        }
        let masterRow = OvLabeledRow("Master", control: masterSelect, labelWidth: 78)
        masterRow.controlMaxWidth = 360
        let cueRow = OvLabeledRow("Headphones", control: cueSelect, labelWidth: 78)
        cueRow.controlMaxWidth = 360
        column.add(ovCard(10, [OvTitleBlock("Master output", "Main speakers or the PA. The crowd hears this."), masterRow]))
        column.add(ovCard(10, [OvTitleBlock("Headphone (cue) output",
            "Cue a song in your headphones before it goes live. Choosing a device shows the CUE keys on the mixer."), cueRow]))
        let actions = OvButtonStrip()
        actions.buttons = [OvButton("Refresh devices") { [model] in model.refreshAudioDevices() },
                           OvButton("Re-lock audio taps") { [model] in model.relockAudioTaps() }]
        column.add(ovCard(10, [OvTitleBlock("Audio taps", "Streaming decks play inside their helper; Lyra captures that program's sound so it can be mixed."),
                               tapNote, actions]))
        column.add(ovCard(8, [OvTitleBlock("Buffer size",
            "Lyra opens each output in WASAPI shared mode with an event-driven buffer. Windows picks the buffer size for each device, so there is nothing to set here; "
            + "a device that drops out is reconnected automatically.")]))
        addSubview(column)
        model.refreshAudioDevices()
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        devices = model.outputDevices
        masterSelect.items = devices.map(\.name)
        masterSelect.selectedIndex = model.selectedMasterDeviceID.flatMap { id in devices.firstIndex { $0.id == id } }
        masterSelect.placeholder = devices.isEmpty ? "No output devices found" : "Choose a device"
        cueSelect.items = ["None"] + devices.map(\.name)
        cueSelect.selectedIndex = model.selectedCueDeviceID.flatMap { id in devices.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0
        var lines: [String] = []
        for deck in DeckID.allCases {
            let tap = model.deckState(deck).isTapActive ? "capturing" : "idle"
            lines.append("Deck \(deck.rawValue): \(model.deckAdapterStatus[deck] ?? tap)")
        }
        tapNote.text = lines.joined(separator: "\n")
        invalidateLayoutChain()
    }
}

// MARK: - AI DJ Mixing

/// The AI DJ's mixing setup: the same stored settings the setup panel edits.
final class MixingSettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    let queueEnd: AIDJQueueEndSection
    let mixing: AIDJMixingSection
    let silence = OvSwitchRow(title: "Skip silence and mix out of dead air",
                                      detail: "The AI DJ ignores silent starts and ends of songs when it picks where to mix.")

    init(model: StudioViewModel) {
        self.model = model
        queueEnd = AIDJQueueEndSection(model: model)
        mixing = AIDJMixingSection(model: model)
        super.init(frame: .zero)
        self.build()
    }

    private func build() {
        silence.onChange = { [model] on in model.updateAutopilotSettings { $0.skipSilence = on } }
        column.add(ovCard(0, [queueEnd]))
        column.add(ovCard(0, [mixing]))
        column.add(ovCard(0, [silence]))
        column.add(OvParagraph("What to play (My queue or Pick for me) is in the AI DJ setup: click the AI DJ key at the top.", style: OvStyle.ui(11), color: OvStyle.tertiary))
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        queueEnd.refresh(); mixing.refresh()
        silence.isOn = model.settings.autopilot.skipSilence
        invalidateLayoutChain()
    }
}

// MARK: - Waveforms

final class WaveformSettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    let styleTabs = OvTabs(items: WaveformStyle.allCases.map(\.displayName))
    let zoomTabs = OvTabs(items: ["4 bars", "8 bars", "16 bars"])
    let barNumbers = OvSwitchRow(title: "Show bar numbers", detail: "Numbers the bar lines on the lanes.")
    let mixWindow = OvSwitchRow(title: "Show the AI DJ mix window",
                                        detail: "Shades the part of each song the next mix covers. Drag its edge to move the mix point.")
    private static let zooms: [WaveformZoom] = [.bars4, .bars8, .bars16]

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        self.build()
    }

    private func build() {
        styleTabs.onChange = { [model] i in model.updateWaveformSettings { $0.style = WaveformStyle.allCases[i] } }
        zoomTabs.onChange = { [model] i in
            model.updateWaveformSettings { $0.defaultZoom = Self.zooms[i] }
            model.setWaveformZoom(nil)
        }
        barNumbers.onChange = { [model] on in model.updateWaveformSettings { $0.showBarNumbers = on } }
        mixWindow.onChange = { [model] on in model.updateWaveformSettings { $0.showMixWindow = on } }
        column.add(ovCard(10, [OvTitleBlock("Style",
            "RGB colours the song by frequency: bass red, mids green, highs blue, and white where all three hit. 3-band stacks the three layers. Simple uses one colour per deck."),
            styleTabs]))
        column.add(ovCard(10, [OvTitleBlock("Default zoom", "How much of the song the lanes show at once."), zoomTabs]))
        column.add(ovCard(0, [barNumbers]))
        column.add(ovCard(0, [mixWindow]))
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        let w = model.waveformSettings
        styleTabs.selectedIndex = WaveformStyle.allCases.firstIndex(of: w.style) ?? 0
        zoomTabs.selectedIndex = Self.zooms.firstIndex(of: w.defaultZoom) ?? 1
        barNumbers.isOn = w.showBarNumbers
        mixWindow.isOn = w.showMixWindow
    }
}

// MARK: - MIDI

/// MIDI devices and one Learn row per control. The Windows MIDI input is not wired yet, so the list shows what the
/// controller reports (nothing, for now) and the rows behave as they will once it is.
final class MIDISettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)
    private let devices = OvParagraph("", style: OvStyle.ui(12), color: OvStyle.primary)
    private let activity = OvParagraph("", style: OvStyle.mono(11, weight: 400), color: OvStyle.secondary)
    private let rows = OvColumn(spacing: 2)
    private var learnButtons: [MIDIControlTarget: OvButton] = [:]
    private var bindingLabels: [MIDIControlTarget: Label] = [:]

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        self.build()
    }

    private func build() {
        let strip = OvButtonStrip()
        strip.buttons = [OvButton("Refresh devices") { [model] in model.midiController.refreshDevices() }]
        column.add(ovCard(8, [OvTitleBlock("MIDI devices", "Controllers Lyra can see."), devices, activity, strip]))
        for target in MIDIControlTarget.allCases {
            let row = MIDIRow(target: target)
            row.learn.onTap = { [model] in
                if model.midiController.learningTarget == target { model.midiController.cancelLearn() } else { model.midiController.beginLearn(target: target) }
            }
            row.clear.onTap = { [model] in model.midiController.clearBinding(for: target) }
            rows.add(row, height: 28)
            learnButtons[target] = row.learn
        }
        column.add(ovCard(8, [OvTitleBlock("Controls", "Press Learn, then move a control on your controller to bind it."), rows]))
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        let midi = model.midiController
        devices.text = midi.connectedDevices.isEmpty ? "No MIDI devices found." : midi.connectedDevices.joined(separator: "\n")
        activity.text = midi.lastMIDIActivity
        for case let row as MIDIRow in rows.subviews {
            let binding = midi.bindings[row.target]
            row.bindingText = binding.map { ($0.isNote ? "Note " : "CC ") + "\($0.number) ch \($0.channel + 1)" } ?? "Not bound"
            row.learn.title = midi.learningTarget == row.target ? "Cancel" : "Learn"
            row.learn.isOn = midi.learningTarget == row.target
            row.learn.sizeToFit()
            row.clear.isHidden = binding == nil
        }
        invalidateLayoutChain()
    }
}

final class MIDIRow: View {
    let target: MIDIControlTarget
    let learn = OvButton("Learn")
    let clear = OvButton("Clear")
    var bindingText = "" { didSet { setNeedsDisplay() } }

    init(target: MIDIControlTarget) {
        self.target = target
        super.init(frame: Rect(0, 0, 0, 28))
        learn.frame.width = 58
        addSubview(learn); addSubview(clear)
    }

    override func layoutSubviews() {
        clear.frame = Rect(bounds.width - clear.fittingWidth, 2, clear.fittingWidth, 24)
        learn.frame = Rect(clear.frame.x - 62, 2, 58, 24)
    }

    override func draw(_ canvas: Canvas) {
        canvas.text(target.displayName, in: Rect(0, 0, bounds.width * 0.45, bounds.height), style: OvStyle.ui(12), color: OvStyle.primary)
        canvas.text(bindingText, in: Rect(bounds.width * 0.45, 0, max(0, learn.frame.x - bounds.width * 0.45 - 8), bounds.height),
                    style: OvStyle.mono(11, weight: 400), color: OvStyle.tertiary)
    }
}

// MARK: - About

final class AboutSettingsTab: View, SettingsTab {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        self.build()
    }

    static var versionText: String {
        // The version the release build embeds in the executable (Packaging/Lyra.rc).
        AppVersion.ofRunningExecutable().map { "Version \($0)" } ?? "Development build"
    }

    private func build() {
        column.add(ovCard(6, [OvTitleBlock("Lyra for Windows", Self.versionText, titleSize: 16),
                              OvParagraph("A DJ console with an AI DJ. Your music, streaming services and local files, two decks, one mixer.",
                                          style: OvStyle.ui(11.5), color: OvStyle.secondary)]))
        let strip = OvButtonStrip()
        strip.buttons = [
            OvButton("Open Learn Lyra", prominent: true) { [model] in
                model.showSettings = false
                TutorialEntry.openPicker(model)
            },
            OvButton("Watch the tour") { [model] in
                model.showSettings = false
                TutorialEntry.startTour(model)
            }
        ]
        column.add(ovCard(10, [OvTitleBlock("Learn Lyra", "Short lessons on the real console. Lyra shows you, then you try it."), strip]))
        let link = OvButtonStrip()
        link.buttons = [OvButton("Source") { OvSystem.open("https://opengameart.org/content/free-rhythm-game-music-pack-1") }]
        column.add(ovCard(6, [OvTitleBlock("Credits", "Sample songs: Tricks & Traps, CC0 (opengameart.org)"), link]))
        addSubview(column)
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }
    func refresh() {}
}
