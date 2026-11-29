import SwiftUI
import LyraCore

// Overhaul U1: the sections of the AI DJ setup panel (plan §3 Controls): What to play, Mixing, When the queue ends.
// Flat controls only (this is a settings surface, not the instrument): text on soft fills, the selected choice with
// a brighter fill, no keycaps, no glow. Every edit goes through `viewModel.updateAIDJSetup`, which stores it in the
// same settings the old Autopilot controls used, so nothing stored is lost.
//
// The choices, names and captions come from `AIDJSetupPanelModel` (LyraCore, tested); these views only draw them.

// MARK: - Building blocks

/// One setup section: a small title, then its rows.
struct AIDJSetupSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AIDJSectionTitle(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A labelled choice: a row of flat tabs on one soft track and, under it, one line that explains the selected one.
struct AIDJSetupChoice<Value: Hashable>: View {
    let label: String?
    let options: [Value]
    let selection: Value
    let name: (Value) -> String
    let caption: String?
    let select: (Value) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let label {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            FlatTabGroup {
                ForEach(options, id: \.self) { option in
                    FlatTab(title: name(option), isOn: option == selection) { select(option) }
                }
            }
            if let caption {
                AIDJSetupCaption(caption)
            }
        }
    }
}

/// The small explanation line under a choice.
struct AIDJSetupCaption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A plain text field on a soft fill (the vibe).
private struct AIDJSetupFieldLook: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

// MARK: - What to play

struct AIDJWhatToPlaySection: View {
    @ObservedObject var viewModel: StudioViewModel
    @State private var vibeDraft = ""
    @State private var drafted = false
    /// The Traditional / Electronic slider position, kept here while the genre is not Ethiopian (the stored request
    /// holds 0 then), so switching genres and back does not lose it.
    @State private var rememberedStyleBias: Double?
    @FocusState private var vibeFocused: Bool

    private var setup: AIDJSetup { viewModel.aiDJSetup }

    /// Writes the request through the sanitiser (cleans the vibe, stores a bias of 0 where it does not apply).
    func updateRequest(_ mutate: @escaping (inout AIDJSessionRequest) -> Void) {
        let remembered = rememberedStyleBias
        var newMemory = remembered
        viewModel.updateAIDJSetup { setup in
            let before = setup.request
            var request = before
            mutate(&request)
            let result = AIDJSetupPanelModel.carryingStyleBias(before: before, after: request, remembered: remembered)
            setup.request = result.request
            newMemory = result.remembered
        }
        if newMemory != remembered { rememberedStyleBias = newMemory }
    }

    /// Stores the vibe text (on Return, when the field loses focus, and before a start).
    func commitVibe() {
        guard drafted else { return }
        let cleaned = AIDJSetupPanelModel.sanitized(AIDJSessionRequest(vibe: vibeDraft)).vibe
        if cleaned != setup.request.vibe { updateRequest { $0.vibe = cleaned } }
    }

    var body: some View {
        let setup = setup
        AIDJSetupSection(title: "What to play") {
            AIDJSetupChoice(label: nil, options: AIDJSetupPanelModel.sources, selection: setup.source,
                            name: AIDJSetupPanelModel.sourceTitle,
                            caption: AIDJSetupPanelModel.sourceCaption(setup.source)) { kind in
                viewModel.updateAIDJSetup { $0.source = kind }
            }
            if setup.source == .pickForMe {
                pickForMe(setup.request)
                    .padding(.top, 2)
            }
        }
        .onAppear {
            guard !drafted else { return }
            vibeDraft = setup.request.vibe
            drafted = true
        }
        .onDisappear(perform: commitVibe)
        .onChange(of: vibeFocused) { _, focused in if !focused { commitVibe() } }
        .onReceive(NotificationCenter.default.publisher(for: .lyraAIDJSetupWillStart)) { _ in commitVibe() }
    }

    @ViewBuilder
    private func pickForMe(_ request: AIDJSessionRequest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Genre")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                let all = AIDJGenre.allCases
                VStack(alignment: .leading, spacing: 4) {
                    FlatTabGroup {
                        ForEach(all.prefix(3)) { g in
                            FlatTab(title: g.displayName, isOn: request.genre == g) { updateRequest { $0.genre = g } }
                        }
                    }
                    FlatTabGroup {
                        ForEach(all.dropFirst(3)) { g in
                            FlatTab(title: g.displayName, isOn: request.genre == g) { updateRequest { $0.genre = g } }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Vibe")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                TextField("e.g. wedding after-party, high energy", text: $vibeDraft)
                    .focused($vibeFocused)
                    .onSubmit(commitVibe)
                    .onChange(of: vibeDraft) { _, new in
                        if new.count > AIDJSetupPanelModel.maxVibeLength {
                            vibeDraft = String(new.prefix(AIDJSetupPanelModel.maxVibeLength))
                        }
                    }
                    .modifier(AIDJSetupFieldLook())
            }

            AIDJSetupChoice(label: "Length", options: AIDJSetupPanelModel.lengthOptions.map(\.minutes),
                            selection: request.lengthMinutes,
                            name: { AIDJSetupPanelModel.lengthLabel(minutes: $0) }, caption: nil) { minutes in
                updateRequest { $0.lengthMinutes = minutes }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Era")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                AIDJBiasSlider(left: "Classic", right: "Modern", stored: request.eraBias) { v in
                    updateRequest { $0.eraBias = v }
                }
                if AIDJSetupPanelModel.showsStyleBias(for: request.genre) {
                    AIDJBiasSlider(left: "Traditional", right: "Electronic", stored: request.styleBias) { v in
                        updateRequest { $0.styleBias = v }
                    }
                }
            }

            AIDJSetupChoice(label: "Mode", options: AIDJSetupPanelModel.modes, selection: request.mode,
                            name: AIDJSetupPanelModel.modeTitle,
                            caption: AIDJSetupPanelModel.modeCaption(request.mode)) { mode in
                updateRequest { $0.mode = mode }
            }

            Toggle("Allow explicit lyrics", isOn: Binding(get: { request.allowExplicit },
                                                         set: { v in updateRequest { $0.allowExplicit = v } }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.78))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.03)))
    }
}

/// A bias slider that keeps its position in local state while it is dragged and stores it once, when the drag ends
/// (and when the panel closes or a start is about to read it): a store is a JSON encode and a file write on the main
/// thread plus a redraw of everything watching the settings, which must not happen on every drag tick mid-mix.
struct AIDJBiasSlider: View {
    let left: String
    let right: String
    let stored: Double
    let commit: (Double) -> Void

    @State private var draft: Double
    @State private var isEditing = false

    init(left: String, right: String, stored: Double, commit: @escaping (Double) -> Void) {
        self.left = left
        self.right = right
        self.stored = stored
        self.commit = commit
        _draft = State(initialValue: stored)
    }

    private func commitIfChanged() {
        guard draft != stored else { return }
        commit(draft)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(left).frame(width: 74, alignment: .trailing)
            Slider(value: $draft, in: -1...1) { editing in
                isEditing = editing
                if !editing { commitIfChanged() }
            }
            .controlSize(.small)
            .accessibilityLabel("\(left) to \(right)")
            Text(right).frame(width: 74, alignment: .leading)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Color.white.opacity(0.7))
        .onChange(of: stored) { _, new in if !isEditing { draft = new } }
        .onDisappear(perform: commitIfChanged)
        .onReceive(NotificationCenter.default.publisher(for: .lyraAIDJSetupWillStart)) { _ in commitIfChanged() }
    }
}

extension Notification.Name {
    /// Posted by the setup panel just before it starts the AI DJ, so a field still being edited is stored first.
    static let lyraAIDJSetupWillStart = Notification.Name("lyra.aidj.setupWillStart")
}

// MARK: - Mixing

struct AIDJMixingSection: View {
    @ObservedObject var viewModel: StudioViewModel

    var body: some View {
        let mixing = viewModel.aiDJSetup.mixing
        AIDJSetupSection(title: "Mixing") {
            AIDJSetupChoice(label: "Style", options: AIDJSetupPanelModel.styles, selection: mixing.style,
                            name: AIDJSetupPanelModel.styleName,
                            caption: AIDJSetupPanelModel.styleCaption(mixing.style)) { style in
                viewModel.updateAIDJSetup { $0.mixing.style = style }
            }

            AIDJSetupChoice(label: "Blend length", options: AIDJMixingSetup.blendChoices,
                            selection: AIDJMixingSetup.nearestBlendChoice(to: mixing.blendBeats),
                            name: { AIDJSetupPanelModel.blendLabel(beats: $0) },
                            caption: AIDJSetupPanelModel.blendCaption) { beats in
                viewModel.updateAIDJSetup { $0.mixing.blendBeats = beats }
            }
            .tutorialAnchor(.transitionBars)

            AIDJSetupChoice(label: "Tempo handling", options: AIDJSetupPanelModel.tempoModes, selection: mixing.tempoMode,
                            name: AIDJSetupPanelModel.tempoName,
                            caption: AIDJSetupPanelModel.tempoCaption(mixing.tempoMode)) { mode in
                viewModel.updateAIDJSetup { $0.mixing.tempoMode = mode }
            }
            .tutorialAnchor(.tempoMode)

            AIDJSetupChoice(label: "Energy across the set", options: AIDJSetupPanelModel.arcs, selection: mixing.arc,
                            name: AIDJSetupPanelModel.arcName,
                            caption: AIDJSetupPanelModel.arcCaption(mixing.arc)) { arc in
                viewModel.updateAIDJSetup { $0.mixing.arc = arc }
            }
        }
    }
}

// MARK: - When the queue ends

struct AIDJQueueEndSection: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var merge: AIDJMergeState
    /// The running session, when the section sits in the setup panel (Settings has none): it adds "one click changes
    /// the genre" while the AI DJ keeps going with songs like the last ones.
    var session: AIDJSessionController?

    var body: some View {
        let behavior = viewModel.aiDJSetup.whenQueueEnds
        AIDJSetupSection(title: "When the queue ends") {
            AIDJSetupChoice(label: nil, options: AIDJSetupPanelModel.queueEnds, selection: behavior,
                            name: AIDJSetupPanelModel.queueEndName,
                            caption: AIDJSetupPanelModel.queueEndCaption(behavior, genre: merge.lastGenreGuess.genre?.displayName)) { choice in
                viewModel.updateAIDJSetup { $0.whenQueueEnds = choice }
            }
            if behavior == .keepGoing, let session {
                AIDJContinuationGenrePicker(session: session)
            }
        }
    }
}

/// "Keeping it: Ethiopian": what the continuation inferred from the last songs, and one click to change it (the
/// session drops what it queued and picks again in the new genre). Shown only while the AI DJ mixes the queue.
struct AIDJContinuationGenrePicker: View {
    @ObservedObject var session: AIDJSessionController

    private var currentName: String {
        session.continuationGenre.genre?.displayName ?? "Reading the songs"
    }

    var body: some View {
        if session.isActive && session.isQueueDriven {
            HStack(spacing: 8) {
                Text("Keeping it")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                Menu {
                    Button("Read the genre from the songs") { session.setContinuationGenre(nil) }
                    Divider()
                    ForEach(AIDJGenre.allCases) { genre in
                        Button(genre.displayName) { session.setContinuationGenre(genre) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(currentName).lineLimit(1)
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
                .help("The genre the AI DJ keeps going with when your queue runs out. Changing it picks again at once.")
                Spacer(minLength: 0)
            }
        }
    }
}
