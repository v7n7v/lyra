import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// Settings > AI DJ (Mac: AIDJ/AIDJSettingsView.swift). Flat controls only. Keys go straight to the model's secret store
// (the Windows Credential Manager in the app) and are never shown again: after a save the row says only
// "Key saved in Windows Credential Manager".

/// Lets a non-Sendable view travel into a main-actor `Task` (the UI is main thread only).
struct OvUnchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// One key: a password field with Save and Remove. After saving it shows only that a key is saved.
final class SecretRowView: View, OvSizable, @unchecked Sendable {
    private(set) var store: any SecretStore
    private(set) var account: AISecretAccount
    let field = TextField(frame: Rect(0, 0, 0, 26), placeholder: "")
    private let savedLabel = Label("Key saved in Windows Credential Manager", style: OvStyle.ui(12), color: OvStyle.primary)
    private let saveButton = OvButton("Save", prominent: true)
    private let replaceButton = OvButton("Replace")
    private let removeButton = OvButton("Remove")
    private let message = OvNote("")
    private(set) var isSaved = false
    var onChange: (() -> Void)?

    init(store: any SecretStore, account: AISecretAccount, placeholder: String) {
        self.store = store
        self.account = account
        super.init(frame: .zero)
        field.isPassword = true
        field.placeholder = placeholder
        for v in [field, savedLabel, saveButton, replaceButton, removeButton, message] as [View] { addSubview(v) }
        message.dot = OvStyle.amber
        message.message = ""
        field.onCommit = { [weak self] _ in self?.save() }
        saveButton.onTap = { [weak self] in self?.save() }
        replaceButton.onTap = { [weak self] in self?.beginReplace() }
        removeButton.onTap = { [weak self] in self?.remove() }
        reload()
    }

    func setAccount(_ account: AISecretAccount, placeholder: String) {
        self.account = account
        field.placeholder = placeholder
        field.text = ""
        message.message = ""
        reload()
    }

    /// Reads whether a key is saved (never its value).
    func reload() {
        isSaved = store.hasSecret(for: account)
        updateVisibility()
    }

    private func updateVisibility() {
        field.isHidden = isSaved
        savedLabel.isHidden = !isSaved
        saveButton.isHidden = isSaved
        replaceButton.isHidden = !isSaved
        removeButton.isEnabled = isSaved || !field.text.isEmpty
        invalidateLayoutChain()
    }

    /// Stores the typed key (trimmed) and clears the field. Nothing is shown back.
    func save() {
        let trimmed = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try store.setSecret(trimmed, for: account)
            field.text = ""
            message.message = ""
            isSaved = true
            updateVisibility()
            onChange?()
        } catch {
            message.message = "Could not save to the Windows Credential Manager."
            invalidateLayoutChain()
        }
    }

    func beginReplace() {
        isSaved = false
        field.text = ""
        updateVisibility()
        field.makeFirstResponder()
    }

    func remove() {
        do {
            try store.setSecret(nil, for: account)
            field.text = ""
            message.message = ""
            isSaved = false
            updateVisibility()
            onChange?()
        } catch {
            message.message = "Could not remove the key from the Windows Credential Manager."
            invalidateLayoutChain()
        }
    }

    func fittingHeight(width: Double) -> Double {
        26 + (message.isHidden ? 0 : 4 + message.fittingHeight(width: width))
    }

    override func layoutSubviews() {
        removeButton.sizeToFit(); saveButton.sizeToFit(); replaceButton.sizeToFit()
        var right = bounds.width
        removeButton.frame = Rect(right - removeButton.fittingWidth, 1, removeButton.fittingWidth, 24)
        right = removeButton.frame.x - 4
        let action = isSaved ? replaceButton : saveButton
        action.frame = Rect(right - action.fittingWidth, 1, action.fittingWidth, 24)
        right = action.frame.x - 8
        field.frame = Rect(0, 0, max(0, right), 26)
        savedLabel.frame = Rect(0, 5, max(0, right), 16)
        message.frame = Rect(0, 30, bounds.width, message.fittingHeight(width: bounds.width))
    }
}

final class AIDJSettingsTab: View, SettingsTab, @unchecked Sendable {
    let model: StudioViewModel
    private let column = OvColumn(spacing: 12)

    // Provider
    let providerSelect = OvSelect(items: AIProviderKind.allCases.map(AIDJSettingsTab.providerName))
    let baseURLField = TextField(frame: Rect(0, 0, 0, 26), placeholder: "https://…/v1")
    let baseURLRow: OvLabeledRow
    private let baseURLProblem = OvNote("")
    private let baseURLBox = OvColumn(spacing: 4)
    private let advancedButton = OvButton("Advanced")
    private let resetButton = OvButton("Reset")
    let modelField = TextField(frame: Rect(0, 0, 0, 26), placeholder: "")
    private let modelRow: OvLabeledRow
    private let findButton = OvButton("Find models", glyph: .list)
    private let modelsNote = OvNote("")
    let testButton = OvButton("Test")
    let testNote = OvNote("")
    // Key
    let providerKey: SecretRowView
    private let keyNote = OvParagraph("", style: OvStyle.ui(11), color: OvStyle.tertiary)
    private let keyTitle = OvTitleBlock("Key", nil)
    let youtubeKey: SecretRowView
    let lastFMKey: SecretRowView
    // Budget and set
    let capTabs = OvTabs(items: ["100k", "400k", "1M", "No cap"])
    let timeoutTabs = OvTabs(items: ["Play the AI's pick", "Play my queue"])
    let keyLock = OvSwitchRow(title: "Key lock during AI DJ sets", detail: "Songs keep their pitch when Lyra changes their tempo to match.", titleSize: 12)
    private let logNote = OvNote("")

    private static let capValues = [100_000, 400_000, 1_000_000, 0]
    private var showsAdvanced = false
    private var models: [String] = []
    private var loadingModels = false
    private var testing = false
    private var drafted = false
    private var shownKind: AIProviderKind?

    static func providerName(_ kind: AIProviderKind) -> String {
        kind.displayName.replacingOccurrences(of: "this Mac", with: "this PC")
    }

    init(model: StudioViewModel) {
        self.model = model
        let store = onMain { model.aiSecrets }
        baseURLRow = OvLabeledRow("Base URL", control: baseURLField)
        modelRow = OvLabeledRow("Model", control: modelField)
        providerKey = SecretRowView(store: store, account: .aiProvider(onMain { model.settings.aiDJ.provider.kind }), placeholder: "Paste your key")
        youtubeKey = SecretRowView(store: store, account: .youtubeDataAPI, placeholder: "Paste a YouTube Data API key")
        lastFMKey = SecretRowView(store: store, account: .lastFM, placeholder: "Paste a Last.fm API key")
        super.init(frame: .zero)
        onMain { self.build() }
    }

    private var provider: AIProviderConfig { onMain { model.settings.aiDJ.provider } }

    @MainActor private func build() {
        providerSelect.frame.width = 220
        providerSelect.onSelect = { [weak self] i in self?.selectKind(AIProviderKind.allCases[i]) }
        let providerRow = OvLabeledRow("Provider", control: providerSelect)
        providerRow.controlMaxWidth = 260

        baseURLField.onCommit = { [weak self] _ in self?.commitDrafts() }
        baseURLField.onBlur = { [weak self] in self?.commitDrafts() }
        modelField.onCommit = { [weak self] _ in self?.commitDrafts() }
        modelField.onBlur = { [weak self] in self?.commitDrafts() }
        baseURLProblem.dot = OvStyle.amber
        resetButton.onTap = { [weak self] in
            guard let self else { return }
            self.baseURLField.text = self.provider.kind.defaultBaseURL
            self.commitDrafts()
        }
        baseURLRow.trailing = resetButton
        baseURLBox.add(baseURLRow)
        baseURLBox.add(baseURLProblem)
        advancedButton.onTap = { [weak self] in
            guard let self else { return }
            self.showsAdvanced.toggle()
            self.refresh()
        }
        findButton.onTap = { [weak self] in self?.findModels() }
        modelRow.trailing = findButton
        testButton.onTap = { [weak self] in self?.runTest() }
        testNote.dot = OvStyle.green
        let testStrip = OvButtonStrip()
        testStrip.buttons = [testButton, advancedButton]

        column.add(ovCard(10, [
            OvTitleBlock("AI provider", "Any key works. Pick where your key is from, then the model you want the AI DJ to think with."),
            providerRow, baseURLBox, modelRow, modelsNote, testStrip, testNote
        ]))

        providerKey.onChange = { [weak self] in
            self?.testNote.message = ""
            // A saved (or removed) key is checked right away, so the AI DJ key shows it.
            self?.model.checkAIDJConnection(force: true)
            self?.invalidateLayoutChain()
        }
        column.add(ovCard(10, [keyTitle, providerKey, keyNote]))

        let yt = OvButtonStrip(); yt.buttons = [OvButton("How to get one (free)") { OvSystem.open("https://console.cloud.google.com/apis/library/youtube.googleapis.com") }]
        let fm = OvButtonStrip(); fm.buttons = [OvButton("How to get one (free)") { OvSystem.open("https://www.last.fm/api/account/create") }]
        column.add(ovCard(12, [
            OvTitleBlock("Song popularity (optional)", "Real play counts make the picks better. Both are free, and Lyra works without them."),
            ovFieldLabel("YouTube Data API key"), youtubeKey, yt,
            ovFieldLabel("Last.fm API key"), lastFMKey, fm
        ]))

        capTabs.onChange = { [model] i in model.updateSettings { $0.aiDJ.sessionTokenCap = Self.capValues[i] } }
        column.add(ovCard(10, [OvTitleBlock("Token cap per set",
            "A set stops asking the AI after this many tokens (input plus output) and carries on with Lyra's own ranking. Music never stops."), capTabs]))

        timeoutTabs.onChange = { [model] i in
            model.updateSettings { $0.aiDJ.coPilotTimeout = i == 0 ? .playAIPick : .playMyQueue }
        }
        keyLock.onChange = { [model] on in model.updateSettings { $0.aiDJ.keyLockDuringSets = on } }
        column.add(ovCard(10, [OvTitleBlock("During a set", nil), ovFieldLabel("When co-pilot gets no answer"), timeoutTabs, keyLock]))

        column.add(ovCard(6, [OvTitleBlock("What is sent",
            "Only song titles, artists, genres and play counts go to the AI provider you chose. Never audio, files, your library, or any sign-in.")]))

        let logStrip = OvButtonStrip()
        logStrip.buttons = [OvButton("Open sessions folder") { [weak self] in self?.openSessionsFolder() },
                            OvButton("Export last session as CSV") { [weak self] in self?.exportLastSession() }]
        logNote.dot = nil
        column.add(ovCard(10, [OvTitleBlock("Set history",
            "Each AI DJ set is logged on this PC (songs, scores and choices, no audio and no keys). The newest 50 are kept."), logStrip, logNote]))
        addSubview(column)
        refresh()
    }

    // MARK: Model -> view

    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    func refresh() {
        onMain {
            let config = provider
            let kind = config.kind
            providerSelect.selectedIndex = AIProviderKind.allCases.firstIndex(of: kind)
            if shownKind != kind {
                shownKind = kind
                providerKey.setAccount(.aiProvider(kind), placeholder: kind.requiresKey ? "Paste your \(Self.providerName(kind)) key" : "Key (optional for this server)")
                keyNote.text = Self.keyNote(kind)
                modelField.placeholder = kind.modelHint
                baseURLField.placeholder = kind.defaultBaseURL.isEmpty ? "https://…/v1" : kind.defaultBaseURL
                drafted = false
            }
            if !drafted {
                drafted = true
                baseURLField.text = config.effectiveBaseURL
                modelField.text = config.model
            }
            baseURLBox.isHidden = !(kind.baseURLIsPrimary || showsAdvanced)
            advancedButton.isHidden = kind.baseURLIsPrimary
            advancedButton.title = showsAdvanced ? "Advanced ▾" : "Advanced ▸"
            advancedButton.sizeToFit()
            resetButton.isHidden = kind.defaultBaseURL.isEmpty || baseURLField.text == kind.defaultBaseURL
            baseURLProblem.message = baseURLProblemText(kind)
            findButton.title = loadingModels ? "Looking…" : "Find models"
            findButton.isEnabled = !loadingModels
            testButton.title = testing ? "Testing…" : "Test"
            testButton.isEnabled = !testing
            modelsNote.message = modelsNote.message
            providerKey.reload()
            youtubeKey.reload()
            lastFMKey.reload()
            let ai = model.settings.aiDJ
            capTabs.selectedIndex = Self.capValues.firstIndex(of: ai.sessionTokenCap) ?? -1
            timeoutTabs.selectedIndex = ai.coPilotTimeout == .playAIPick ? 0 : 1
            keyLock.isOn = ai.keyLockDuringSets
            invalidateLayoutChain()
        }
    }

    static func keyNote(_ kind: AIProviderKind) -> String {
        switch kind {
        case .ollama, .lmStudio: return "A local server usually needs no key. Lyra talks to it on this PC only."
        case .custom: return "Saved in the Windows Credential Manager. A custom address needs a key: for a local server that ignores keys, type any text."
        default: return "Saved in the Windows Credential Manager on this PC. Lyra never shows it again, writes it to a file, or logs it."
        }
    }

    @MainActor private func baseURLProblemText(_ kind: AIProviderKind) -> String {
        let text = baseURLField.text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return kind == .custom ? "Enter the provider's address (ends in /v1 for most)." : "" }
        if case .failure(let error) = Result(catching: { try AIProviderSupport.validatedBaseURL(text) }),
           let known = error as? AIProviderError { return known.userMessage }
        return ""
    }

    // MARK: Editing

    @MainActor private func selectKind(_ kind: AIProviderKind) {
        guard kind != provider.kind else { return }
        model.updateSettings { $0.aiDJ.provider = AIProviderConfig(kind: kind, baseURL: "", model: "") }
        models = []
        modelsNote.message = ""
        testNote.message = ""
        refresh()
        model.checkAIDJConnection(force: true)
    }

    /// Persists the two text fields (on Return, when focus moves and when the tab closes).
    func commitDrafts() {
        onMain {
            guard drafted else { return }
            let config = provider
            let url = baseURLField.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let storedURL = url == config.kind.defaultBaseURL ? "" : url
            let name = String(modelField.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            if storedURL != config.baseURL || name != config.model {
                model.updateSettings {
                    $0.aiDJ.provider.baseURL = storedURL
                    $0.aiDJ.provider.model = name
                }
                testNote.message = ""
                refresh()
            }
        }
    }

    func commitPending() { commitDrafts() }

    @MainActor private func runTest() {
        commitDrafts()
        let config = provider
        let secrets = model.aiSecrets
        testing = true
        testNote.message = ""
        refresh()
        let me = OvUnchecked(self)
        Task { @MainActor in
            let result = await AIProviderFactory.testConnection(config: config, secrets: secrets)
            let tab = me.value
            tab.model.recordAIDJConnection(result, config: config)
            tab.testing = false
            switch result {
            case .success(let name): tab.testNote.dot = OvStyle.green; tab.testNote.message = "Connected. Model: \(name)"
            case .failure(let error): tab.testNote.dot = OvStyle.red; tab.testNote.message = error.userMessage
            }
            tab.refresh()
        }
    }

    @MainActor private func findModels() {
        commitDrafts()
        let config = provider
        let secrets = model.aiSecrets
        loadingModels = true
        modelsNote.message = ""
        refresh()
        let me = OvUnchecked(self)
        Task { @MainActor in
            let result = await AIProviderFactory.listModels(config: config, secrets: secrets)
            let tab = me.value
            tab.loadingModels = false
            switch result {
            case .success(let ids):
                tab.models = Array(ids.prefix(80))
                tab.modelsNote.dot = nil
                tab.modelsNote.message = ids.isEmpty ? "The provider returned no models. Type the model name instead."
                                                      : "\(ids.count) models found. Type a name above or pick one from the list."
                tab.showModelMenu()
            case .failure(let error):
                tab.modelsNote.dot = OvStyle.amber
                tab.modelsNote.message = error.userMessage
            }
            tab.refresh()
        }
    }

    private func showModelMenu() {
        guard !models.isEmpty, let root = window?.rootView else { return }
        let o = findButton.convert(Point(0, findButton.bounds.height + 4), to: root)
        let layer = OvMenuLayer(items: models, selected: nil, anchor: Rect(max(8, o.x - 140), o.y, 240, 0)) { [weak self] i in
            guard let self, self.models.indices.contains(i) else { return }
            self.modelField.text = self.models[i]
            self.commitDrafts()
        }
        layer.frame = root.bounds
        root.addSubview(layer)
        window?.makeFirstResponder(layer)
    }

    // MARK: Session log

    private func openSessionsFolder() {
        let directory = AIDJDecisionLog.defaultDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        OvSystem.open(directory.path)
    }

    private func exportLastSession() {
        guard let latest = AIDJDecisionLog.sessionFiles(in: AIDJDecisionLog.defaultDirectory).first else {
            logNote.message = "No AI DJ sets yet."
            invalidateLayoutChain()
            return
        }
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let folder = documents.appendingPathComponent("Lyra", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(latest.deletingPathExtension().lastPathComponent + ".csv")
        do {
            try AIDJDecisionLog.exportCSV(from: latest, to: destination)
            logNote.message = "Saved \(destination.lastPathComponent) in Documents\\Lyra."
        } catch {
            logNote.message = "Could not save the CSV."
        }
        invalidateLayoutChain()
    }
}
