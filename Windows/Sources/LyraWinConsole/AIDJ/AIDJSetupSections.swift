import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// The AI DJ setup's sections (Mac: AIDJ/Setup/AIDJSetupSections.swift). They are shared by the setup panel's Setup tab
// and Settings > AI DJ Mixing, which edit the same stored setup. Each one reads the model in `refresh()` and writes
// through `StudioViewModel.updateAIDJSetup` / `updateAIDJRequest`; nothing is stored here.

/// A section view the panel can refresh from the model and ask to store a field still being edited.
protocol AIDJSection: View, OvSizable, Sendable {
    func refresh()
    /// Stores what is still being edited (a bias slider's draft); called before a start and when the panel closes.
    func commitPending()
}

extension AIDJSection {
    func commitPending() {}
}

// MARK: - A labelled choice

/// "Style" label, a tab group of choices and a one-line caption (Mac `AIDJSetupChoice`).
final class AIDJChoiceRow<Value: Hashable>: View, OvSizable, @unchecked Sendable {
    private let label: Label?
    let tabs: OvTabs
    private let captionView = ovCaption("")
    private let options: [Value]
    var onSelect: ((Value) -> Void)?
    private var hasCaption = false

    init(label: String?, options: [Value], name: (Value) -> String, onSelect: ((Value) -> Void)? = nil) {
        self.label = label.map(ovFieldLabel)
        self.options = options
        self.onSelect = onSelect
        tabs = OvTabs(items: options.map(name))
        super.init(frame: .zero)
        if let l = self.label { addSubview(l) }
        addSubview(tabs)
        addSubview(captionView)
        captionView.isHidden = true
        tabs.onChange = { [weak self] i in
            guard let self, self.options.indices.contains(i) else { return }
            self.onSelect?(self.options[i])
        }
    }

    func update(selection: Value, caption: String?) {
        tabs.selectedIndex = options.firstIndex(of: selection) ?? -1
        captionView.text = caption ?? ""
        hasCaption = caption != nil
        captionView.isHidden = caption == nil
    }

    func fittingHeight(width: Double) -> Double {
        var h = tabs.frame.height
        if label != nil { h += 16 + 5 }
        if hasCaption { h += 5 + captionView.fittingHeight(width: width) }
        return h
    }

    override func layoutSubviews() {
        var y = 0.0
        if let l = label { l.frame = Rect(0, 0, bounds.width, 16); y = 21 }
        tabs.frame = Rect(0, y, bounds.width, tabs.frame.height)
        y += tabs.frame.height
        if hasCaption { captionView.frame = Rect(0, y + 5, bounds.width, captionView.fittingHeight(width: bounds.width)) }
    }
}

// MARK: - Bias slider

/// "Classic ... Modern": a slider that keeps its position in a draft while it is dragged and stores once when the drag
/// ends (and when a start is about to read it or the panel closes); see `AIDJBiasDraft`.
final class AIDJBiasRow: View, @unchecked Sendable {
    private let leftLabel: Label
    private let rightLabel: Label
    let slider = OvSlider(minimum: -1, maximum: 1, value: 0, fillsFromCenter: true)
    private(set) var draft: AIDJBiasDraft
    private let commit: (Double) -> Void
    private var startHook: OvNotificationHook?

    init(left: String, right: String, stored: Double, commit: @escaping (Double) -> Void) {
        leftLabel = Label(left, style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.7))
        rightLabel = Label(right, style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.7))
        leftLabel.style = OvStyle.ui(11.5, align: .trailing)
        draft = AIDJBiasDraft(stored: stored)
        self.commit = commit
        super.init(frame: Rect(0, 0, 0, 22))
        slider.value = stored
        addSubview(leftLabel); addSubview(slider); addSubview(rightLabel)
        slider.onChange = { [weak self] v in
            guard let self else { return }
            self.draft.setEditing(true)
            self.draft.draft = v
        }
        slider.onCommit = { [weak self] v in
            guard let self else { return }
            self.draft.draft = v
            self.draft.setEditing(false)
            self.commitIfChanged()
        }
        startHook = OvNotificationHook(.lyraAIDJSetupWillStart) { [weak self] in self?.commitIfChanged() }
    }

    func commitIfChanged() {
        guard let v = draft.valueToCommit() else { return }
        draft.stored = v
        commit(v)
    }

    /// The stored value changed from outside: follow it unless the slider is being dragged.
    func storedDidChange(to value: Double) {
        draft.storedDidChange(to: value)
        if !slider.isDragging { slider.value = draft.draft }
    }

    override func layoutSubviews() {
        leftLabel.frame = Rect(0, 3, 74, 16)
        rightLabel.frame = Rect(bounds.width - 74, 3, 74, 16)
        slider.frame = Rect(82, 1, max(0, bounds.width - 164), 20)
    }
}

// MARK: - What to play

final class AIDJWhatToPlaySection: View, AIDJSection, @unchecked Sendable {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 10)
    private let pickCard = OvColumn(spacing: 12, insets: Insets(12), fill: OvStyle.trackFill, cornerRadius: 9)
    private var sourceRow: AIDJChoiceRow<AIDJSourceKind>!
    private var genreRowA: AIDJChoiceRow<AIDJGenre>!
    private var genreRowB: AIDJChoiceRow<AIDJGenre>!
    private let vibeField = TextField(frame: Rect(0, 0, 0, 26), placeholder: "e.g. wedding after-party, high energy")
    private var lengthRow: AIDJChoiceRow<Int>!
    private var eraRow: AIDJBiasRow!
    private var styleRow: AIDJBiasRow!
    private var modeRow: AIDJChoiceRow<AIDJMode>!
    private let explicitRow = OvSwitchRow(title: "Allow explicit lyrics", titleSize: 12)
    private let runningNote = ovCaption("")
    private let genreLabel = ovFieldLabel("Genre")
    private let vibeLabel = ovFieldLabel("Vibe")
    private let eraLabel = ovFieldLabel("Era")

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        onMain { self.build() }
    }

    @MainActor private func build() {
        let all = AIDJGenre.allCases
        sourceRow = AIDJChoiceRow(label: nil, options: AIDJSetupPanelModel.sources, name: AIDJSetupPanelModel.sourceTitle) { [model] kind in
            model.updateAIDJSetup { $0.source = kind }
        }
        genreRowA = AIDJChoiceRow(label: nil, options: Array(all.prefix(3)), name: { $0.displayName }) { [model] g in
            model.updateAIDJRequest { $0.genre = g }
        }
        genreRowB = AIDJChoiceRow(label: nil, options: Array(all.dropFirst(3)), name: { $0.displayName }) { [model] g in
            model.updateAIDJRequest { $0.genre = g }
        }
        lengthRow = AIDJChoiceRow(label: "Length", options: AIDJSetupPanelModel.lengthOptions.map(\.minutes),
                                  name: { AIDJSetupPanelModel.lengthLabel(minutes: $0) }) { [model] m in
            model.updateAIDJRequest { $0.lengthMinutes = m }
        }
        eraRow = AIDJBiasRow(left: "Classic", right: "Modern", stored: 0) { [model] v in model.updateAIDJRequest { $0.eraBias = v } }
        styleRow = AIDJBiasRow(left: "Traditional", right: "Electronic", stored: 0) { [model] v in model.updateAIDJRequest { $0.styleBias = v } }
        modeRow = AIDJChoiceRow(label: "Mode", options: AIDJSetupPanelModel.modes, name: AIDJSetupPanelModel.modeTitle) { [model] m in
            model.updateAIDJRequest { $0.mode = m }
        }
        explicitRow.onChange = { [model] on in model.updateAIDJRequest { $0.allowExplicit = on } }

        vibeField.onChange = { [weak self] text in
            guard let self else { return }
            let editor = self.model.aiDJSetupEditor
            editor.setVibeDraft(text)
            if editor.vibeDraft != text { self.vibeField.text = editor.vibeDraft }
        }
        vibeField.onCommit = { [model] _ in model.commitAIDJVibe() }
        vibeField.onBlur = { [model] in model.commitAIDJVibe() }

        let eraBox = OvColumn(spacing: 6)
        eraBox.add(eraLabel); eraBox.add(eraRow); eraBox.add(styleRow)
        let genreBox = OvColumn(spacing: 4)
        genreBox.add(genreLabel); genreBox.add(genreRowA); genreBox.add(genreRowB)
        let vibeBox = OvColumn(spacing: 5)
        vibeBox.add(vibeLabel); vibeBox.add(vibeField, height: 26)
        for v in [genreBox, vibeBox, lengthRow!, eraBox, modeRow!, explicitRow] as [View] { pickCard.add(v) }

        column.add(ovSectionTitle("What to play"))
        column.add(sourceRow)
        column.add(pickCard)
        column.add(runningNote)
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func commitPending() {
        onMain {
            model.commitAIDJVibe()
            eraRow.commitIfChanged()
            styleRow.commitIfChanged()
        }
    }

    func refresh() {
        onMain {
            let setup = model.aiDJSetup
            let request = setup.request
            sourceRow.update(selection: setup.source, caption: AIDJSetupPanelModel.sourceCaption(setup.source))
            let isPick = setup.source == .pickForMe
            pickCard.isHidden = !isPick
            if isPick {
                genreRowA.update(selection: request.genre, caption: nil)
                genreRowB.update(selection: request.genre, caption: nil)
                lengthRow.update(selection: request.lengthMinutes, caption: nil)
                modeRow.update(selection: request.mode, caption: AIDJSetupPanelModel.modeCaption(request.mode))
                explicitRow.isOn = request.allowExplicit
                eraRow.storedDidChange(to: request.eraBias)
                styleRow.storedDidChange(to: request.styleBias)
                styleRow.isHidden = !AIDJSetupPanelModel.showsStyleBias(for: request.genre)
                if !vibeField.isFirstResponder {
                    let editor = model.aiDJSetupEditor
                    if !editor.drafted { model.aiDJSetupPanelDidAppear() }
                    if vibeField.text != editor.vibeDraft { vibeField.text = editor.vibeDraft }
                }
            }
            let note = model.aiDJSetupRunningNote
            runningNote.text = note ?? ""
            runningNote.isHidden = note == nil
            invalidateLayoutChain()
        }
    }
}

// MARK: - Mixing

final class AIDJMixingSection: View, AIDJSection, @unchecked Sendable {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 14)
    private var styleRow: AIDJChoiceRow<TransitionStyle>!
    private var blendRow: AIDJChoiceRow<Double>!
    private var tempoRow: AIDJChoiceRow<AutopilotTempoMode>!
    private var arcRow: AIDJChoiceRow<EnergyArc>!

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        onMain { self.build() }
    }

    @MainActor private func build() {
        styleRow = AIDJChoiceRow(label: "Style", options: AIDJSetupPanelModel.styles, name: AIDJSetupPanelModel.styleName) { [model] s in
            model.updateAIDJSetup { $0.mixing.style = s }
        }
        blendRow = AIDJChoiceRow(label: "Blend length", options: AIDJMixingSetup.blendChoices,
                                 name: { AIDJSetupPanelModel.blendLabel(beats: $0) }) { [model] b in
            model.updateAIDJSetup { $0.mixing.blendBeats = b }
        }
        tempoRow = AIDJChoiceRow(label: "Tempo handling", options: AIDJSetupPanelModel.tempoModes, name: AIDJSetupPanelModel.tempoName) { [model] t in
            model.updateAIDJSetup { $0.mixing.tempoMode = t }
        }
        arcRow = AIDJChoiceRow(label: "Energy across the set", options: AIDJSetupPanelModel.arcs, name: AIDJSetupPanelModel.arcName) { [model] a in
            model.updateAIDJSetup { $0.mixing.arc = a }
        }
        column.add(ovSectionTitle("Mixing"))
        for r in [styleRow!, blendRow!, tempoRow!, arcRow!] as [View] { column.add(r) }
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        onMain {
            let mixing = model.aiDJSetup.mixing
            styleRow.update(selection: mixing.style, caption: AIDJSetupPanelModel.styleCaption(mixing.style))
            blendRow.update(selection: AIDJMixingSetup.nearestBlendChoice(to: mixing.blendBeats), caption: AIDJSetupPanelModel.blendCaption)
            tempoRow.update(selection: mixing.tempoMode, caption: AIDJSetupPanelModel.tempoCaption(mixing.tempoMode))
            arcRow.update(selection: mixing.arc, caption: AIDJSetupPanelModel.arcCaption(mixing.arc))
        }
    }
}

// MARK: - When the queue ends

final class AIDJQueueEndSection: View, AIDJSection, @unchecked Sendable {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 10)
    private var endRow: AIDJChoiceRow<AIDJQueueEndBehavior>!
    private let keepingRow = AIDJKeepingItRow()

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        onMain { self.build() }
    }

    @MainActor private func build() {
        endRow = AIDJChoiceRow(label: nil, options: AIDJSetupPanelModel.queueEnds, name: AIDJSetupPanelModel.queueEndName) { [model] c in
            model.updateAIDJSetup { $0.whenQueueEnds = c }
        }
        keepingRow.onPick = { [model] genre in model.setAIDJContinuationGenre(genre) }
        column.add(ovSectionTitle("When the queue ends"))
        column.add(endRow)
        column.add(keepingRow)
        addSubview(column)
        refresh()
    }

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        onMain {
            let behavior = model.aiDJSetup.whenQueueEnds
            endRow.update(selection: behavior,
                          caption: AIDJSetupPanelModel.queueEndCaption(behavior, genre: model.aiDJMerge.lastGenreGuess.genre?.displayName))
            keepingRow.isHidden = !(behavior == .keepGoing && model.aiDJContinuationPickerIsVisible)
            keepingRow.setGenre(name: model.aiDJContinuationGenreName)
            invalidateLayoutChain()
        }
    }
}

/// "Keeping it: <genre>" with a menu: "Read the genre from the songs" and the six genres (queue run only).
final class AIDJKeepingItRow: View, OvSizable, @unchecked Sendable {
    private let label = ovFieldLabel("Keeping it")
    private let select: OvSelect
    var onPick: ((AIDJGenre?) -> Void)?
    static let genres: [AIDJGenre?] = [nil] + AIDJGenre.allCases.map { Optional($0) }

    init() {
        select = OvSelect(items: ["Read the genre from the songs"] + AIDJGenre.allCases.map(\.displayName))
        super.init(frame: Rect(0, 0, 0, 26))
        addSubview(label); addSubview(select)
        select.onSelect = { [weak self] i in self?.onPick?(Self.genres[i]) }
    }

    func setGenre(name: String) {
        if let i = AIDJGenre.allCases.firstIndex(where: { $0.displayName == name }) { select.selectedIndex = i + 1 }
        else { select.selectedIndex = nil; select.placeholder = name }
    }

    func fittingHeight(width: Double) -> Double { 26 }
    override func layoutSubviews() {
        label.frame = Rect(0, 5, 70, 16)
        select.frame = Rect(76, 0, min(220, max(0, bounds.width - 76)), 26)
    }
}
