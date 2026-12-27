import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LyraCore

// Settings, the AI DJ tab: the connection (whose AI, which model, the key), what happens during a set and, folded away,
// the rest. What the AI DJ plays and how it mixes is in its own setup (the sliders on the AI DJ key).
// Keys go straight to the Keychain and are never shown again; only "Key saved in Keychain" is.

@MainActor
struct AIDJSettingsView: View {
    @ObservedObject var viewModel: StudioViewModel

    private enum TestState: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }

    @State private var baseURLDraft = ""
    @State private var modelDraft = ""
    @State private var showAdvanced = false
    @State private var showMore = false
    @State private var test: TestState = .idle
    @State private var models: [String] = []
    @State private var modelsNote: String?
    @State private var loadingModels = false
    @State private var logNote: String?
    @State private var drafted = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case baseURL, model }

    private var ai: AIDJSettings { viewModel.settings.aiDJ }
    private var provider: AIProviderConfig { ai.provider }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                providerSection
                keySection
                setSection
                DisclosureGroup(isExpanded: $showMore) {
                    VStack(alignment: .leading, spacing: 12) {
                        budgetSection
                        dataKeysSection
                        logSection
                    }
                    .padding(.top, 10)
                } label: {
                    Text("More: token cap, song popularity, set history").font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 4)
            }
            .padding(.trailing, 4)
        }
        .scrollIndicators(.automatic)
        .onAppear(perform: loadDrafts)
        .onDisappear(perform: commitDrafts)
        .onChange(of: focus) { _, _ in commitDrafts() }
        .onChange(of: viewModel.settings.aiDJ.provider) { _, _ in viewModel.checkAIDJConnection(force: true) }
    }

    // MARK: Provider

    private var providerSection: some View {
        SettingsSection("Connection", "The AI DJ mixes your own list without any AI. To pick songs for you it needs a key from an AI service.") {
            HStack(spacing: 10) {
                label("Service")
                Menu {
                    ForEach(AIProviderKind.allCases) { kind in
                        Button(kind.displayName) { selectKind(kind) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(provider.kind.displayName).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                    .flatChrome()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
            }

            if provider.kind.baseURLIsPrimary {
                baseURLRow
            }

            HStack(spacing: 10) {
                label("Model")
                TextField(provider.kind.modelHint, text: $modelDraft)
                    .focused($focus, equals: .model)
                    .onSubmit(commitDrafts)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .flatField()
                if models.isEmpty {
                    FlatTextButton(title: loadingModels ? "Looking…" : "Find models", symbol: "list.bullet",
                                   help: "Ask the provider which models your key can use") { findModels() }
                        .disabled(loadingModels)
                } else {
                    Menu {
                        ForEach(models.prefix(80), id: \.self) { id in
                            Button(id) { modelDraft = id; commitDrafts() }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "list.bullet").font(.system(size: 10.5, weight: .semibold))
                            Text("\(models.count) models").font(.system(size: 11.5, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .flatChrome()
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if let modelsNote {
                note(modelsNote, tint: StudioPalette.ledAmber)
            }

            if !provider.kind.baseURLIsPrimary {
                DisclosureGroup(isExpanded: $showAdvanced) {
                    baseURLRow.padding(.top, 6)
                } label: {
                    Text("Advanced")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5))
            }

            HStack(spacing: 10) {
                FlatTextButton(title: test == .running ? "Testing…" : "Test", symbol: "bolt.horizontal",
                               help: "Send a tiny request to check the key, address and model") { runTest() }
                    .disabled(test == .running)
                switch test {
                case .idle, .running: EmptyView()
                case .ok(let model): note("Connected. Model: \(model)", tint: StudioPalette.ledGreen)
                case .failed(let message): note(message, tint: StudioPalette.ledRed)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var baseURLRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                label("Base URL")
                TextField(provider.kind.defaultBaseURL.isEmpty ? "https://…/v1" : provider.kind.defaultBaseURL, text: $baseURLDraft)
                    .focused($focus, equals: .baseURL)
                    .onSubmit(commitDrafts)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .flatField()
                if provider.kind.defaultBaseURL != baseURLDraft, !provider.kind.defaultBaseURL.isEmpty {
                    FlatTextButton(title: "Reset", help: "Use the standard address for \(provider.kind.displayName)") {
                        baseURLDraft = provider.kind.defaultBaseURL
                        commitDrafts()
                    }
                }
            }
            if let problem = baseURLProblem {
                note(problem, tint: StudioPalette.ledAmber).padding(.leading, 78)
            }
        }
    }

    private var baseURLProblem: String? {
        let text = baseURLDraft.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return provider.kind == .custom ? "Enter the provider's address (ends in /v1 for most)." : nil }
        if case .failure(let error) = Result(catching: { try AIProviderSupport.validatedBaseURL(text) }),
           let known = error as? AIProviderError { return known.userMessage }
        return nil
    }

    // MARK: Keys

    private var keySection: some View {
        SettingsSection("Key", keyNote) {
            SecretRow(store: viewModel.aiSecrets, account: .aiProvider(provider.kind),
                      placeholder: provider.kind.requiresKey ? "Paste your \(provider.kind.displayName) key" : "Key (optional for this server)",
                      onChange: {
                          test = .idle
                          // A saved (or removed) key is checked right away, so the AI DJ keycap shows it.
                          viewModel.checkAIDJConnection(force: true)
                      })
                .id(provider.kind)
            SettingsCaption("Only song titles, artists, genres and play counts go to this service. Never audio, files, your library or a sign-in.")
        }
    }

    private var keyNote: String {
        switch provider.kind {
        case .ollama, .lmStudio: return "A local server usually needs no key. Lyra talks to it on this Mac only."
        case .custom: return "Saved in the macOS Keychain. A custom address needs a key: for a local server that ignores keys, type any text."
        default: return "Saved in the macOS Keychain on this Mac. Lyra never shows it again, writes it to a file, or logs it."
        }
    }

    private var dataKeysSection: some View {
        SettingsSection("Song popularity (optional)",
                        "Real play counts make the picks better. Both keys are free, and Lyra works without them.") {
            VStack(alignment: .leading, spacing: 10) {
                labeledSecret("YouTube Data API key", account: .youtubeDataAPI, placeholder: "Paste a YouTube Data API key",
                              help: "https://console.cloud.google.com/apis/library/youtube.googleapis.com")
                labeledSecret("Last.fm API key", account: .lastFM, placeholder: "Paste a Last.fm API key",
                              help: "https://www.last.fm/api/account/create")
            }
        }
    }

    private func labeledSecret(_ title: String, account: AISecretAccount, placeholder: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .medium))
                if let url = URL(string: help) {
                    Link("How to get one (free)", destination: url)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            SecretRow(store: viewModel.aiSecrets, account: account, placeholder: placeholder, onChange: {})
        }
    }

    // MARK: Budget and set behaviour

    private var budgetSection: some View {
        SettingsSection("Token cap per set", "After this many tokens a set stops asking the AI and goes on with Lyra's own ranking. The music never stops.") {
            FlatTabGroup {
                ForEach(Self.capPresets, id: \.value) { preset in
                    FlatTab(title: preset.label, isOn: ai.sessionTokenCap == preset.value) {
                        viewModel.updateSettings { $0.aiDJ.sessionTokenCap = preset.value }
                    }
                }
            }
        }
    }

    private static let capPresets: [(value: Int, label: String)] = [
        (100_000, "100k"), (400_000, "400k"), (1_000_000, "1M"), (0, "No cap")
    ]

    private var setSection: some View {
        SettingsSection("During a set") {
            SettingsChoice(options: [AIDJSettings.CoPilotTimeout.playAIPick, .playMyQueue], selection: ai.coPilotTimeout,
                           name: { $0 == .playAIPick ? "Play the AI's pick" : "Play my own list" },
                           caption: "When you approve each song and do not answer in time.") { choice in
                viewModel.updateSettings { $0.aiDJ.coPilotTimeout = choice }
            }
            SettingsToggle(title: "Keep the pitch when the speed changes",
                           isOn: Binding(get: { ai.keyLockDuringSets },
                                         set: { on in viewModel.updateSettings { $0.aiDJ.keyLockDuringSets = on } }))
            SettingsToggle(title: "Skip silence", detail: "Leaves out a silent start or end of a song when it picks where to mix.",
                           isOn: Binding(get: { viewModel.settings.autopilot.skipSilence },
                                         set: { on in viewModel.updateAutopilotSettings { $0.skipSilence = on } }))
        }
    }

    // MARK: History

    private var logSection: some View {
        SettingsSection("Set history", "The songs and choices of your last 50 sets, kept on this Mac. No audio, no keys.") {
            HStack(spacing: 8) {
                FlatTextButton(title: "Open sessions folder", symbol: "folder") { openSessionsFolder() }
                FlatTextButton(title: "Export last session as CSV…", symbol: "square.and.arrow.up") { exportLastSession() }
                Spacer(minLength: 0)
            }
            if let logNote { note(logNote, tint: nil) }
        }
    }

    // MARK: Actions

    private func selectKind(_ kind: AIProviderKind) {
        guard kind != provider.kind else { return }
        viewModel.updateSettings { $0.aiDJ.provider = AIProviderConfig(kind: kind, baseURL: "", model: "") }
        baseURLDraft = kind.defaultBaseURL
        modelDraft = ""
        test = .idle
        models = []
        modelsNote = nil
    }

    private func loadDrafts() {
        guard !drafted else { return }
        drafted = true
        baseURLDraft = provider.effectiveBaseURL
        modelDraft = provider.model
    }

    /// Persists the two text fields (on Return, when focus moves, and when the tab closes).
    private func commitDrafts() {
        guard drafted else { return }
        let url = baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedURL = url == provider.kind.defaultBaseURL ? "" : url
        let model = String(modelDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        if storedURL != provider.baseURL || model != provider.model {
            viewModel.updateSettings {
                $0.aiDJ.provider.baseURL = storedURL
                $0.aiDJ.provider.model = model
            }
            test = .idle
        }
    }

    private func runTest() {
        commitDrafts()
        let config = provider
        let secrets = viewModel.aiSecrets
        test = .running
        Task {
            let result = await AIProviderFactory.testConnection(config: config, secrets: secrets)
            viewModel.recordAIDJConnection(result, config: config)
            switch result {
            case .success(let model): test = .ok(model)
            case .failure(let error): test = .failed(error.userMessage)
            }
        }
    }

    private func findModels() {
        commitDrafts()
        let config = provider
        let secrets = viewModel.aiSecrets
        loadingModels = true
        modelsNote = nil
        Task {
            let result = await AIProviderFactory.listModels(config: config, secrets: secrets)
            loadingModels = false
            switch result {
            case .success(let ids):
                models = ids
                if ids.isEmpty { modelsNote = "The provider returned no models. Type the model name instead." }
            case .failure(let error):
                modelsNote = error.userMessage
            }
        }
    }

    private func openSessionsFolder() {
        let directory = AIDJDecisionLog.defaultDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(directory)
    }

    private func exportLastSession() {
        guard let latest = AIDJDecisionLog.sessionFiles(in: AIDJDecisionLog.defaultDirectory).first else {
            logNote = "No AI DJ sets yet."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = latest.deletingPathExtension().lastPathComponent + ".csv"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try AIDJDecisionLog.exportCSV(from: latest, to: destination)
            logNote = "Saved \(destination.lastPathComponent)."
        } catch {
            logNote = "Could not save the CSV."
        }
    }

    // MARK: Pieces

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 68, alignment: .leading)
    }

    private func note(_ text: String, tint: Color?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let tint { Circle().fill(tint).frame(width: 6, height: 6) }
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Secret field

/// One key: a secure field with Save and Remove. After saving it shows only "Key saved in Keychain".
@MainActor
private struct SecretRow: View {
    let store: KeychainStore
    let account: AISecretAccount
    let placeholder: String
    let onChange: () -> Void

    @State private var draft = ""
    @State private var saved = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if saved {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(StudioPalette.ledGreen)
                        Text("Key saved in Keychain").font(.system(size: 12))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 26)
                } else {
                    SecureField(placeholder, text: $draft)
                        .onSubmit(save)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .flatField()
                }
                if !saved {
                    FlatTextButton(title: "Save", symbol: "key", help: "Save to the macOS Keychain") { save() }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if saved {
                    FlatTextButton(title: "Replace", help: "Enter a different key") { saved = false }
                }
                FlatTextButton(title: "Remove", symbol: "trash", help: "Delete the key from the Keychain") { remove() }
                    .disabled(!saved && draft.isEmpty)
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(StudioPalette.ledAmber)
            }
        }
        .onAppear { saved = store.hasSecret(for: account) }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try store.setSecret(trimmed, for: account)
            draft = ""
            saved = true
            message = nil
            onChange()
        } catch {
            message = "Could not save to the Keychain."
        }
    }

    private func remove() {
        do {
            try store.setSecret(nil, for: account)
            draft = ""
            saved = false
            message = nil
            onChange()
        } catch {
            message = "Could not remove the key from the Keychain."
        }
    }
}

// MARK: - Field look

private extension View {
    /// A plain text field on a soft fill, matching the flat controls.
    func flatField() -> some View {
        self
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}
