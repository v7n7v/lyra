import SwiftUI
import LyraCore

// Learn Lyra: the lesson list (a sheet) and the shared entry points (Learn button, Help menu).

/// The ways into the tutorial, shared by the top-bar Learn buttons, the Help menu and the first-launch offer.
@MainActor
enum TutorialEntry {
    /// Opens the lesson list for the console on screen.
    static func openPicker(_ viewModel: StudioViewModel) {
        let tutorial = viewModel.tutorial
        tutorial.console = viewModel.interfaceMode
        if tutorial.state != .idle { tutorial.stopDemo() }
        tutorial.openPicker()
    }

    /// Plays the whole tour for the console on screen.
    static func startTour(_ viewModel: StudioViewModel) {
        let tutorial = viewModel.tutorial
        tutorial.console = viewModel.interfaceMode
        if tutorial.state != .idle { tutorial.stopDemo() }
        tutorial.startTour(for: viewModel.interfaceMode)
    }
}

extension View {
    /// Presents the Learn Lyra lesson list whenever the session is in `.picker`. Attached once, at the
    /// window level, so switching consoles from the picker doesn't tear the sheet down mid-start.
    func tutorialPicker(viewModel: StudioViewModel) -> some View {
        background(TutorialPickerPresenter(viewModel: viewModel))
    }
}

/// An invisible host that observes the session and owns the sheet (so the console views don't).
@MainActor
private struct TutorialPickerPresenter: View {
    let viewModel: StudioViewModel
    @ObservedObject private var session: TutorialSession

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        _session = ObservedObject(wrappedValue: viewModel.tutorial)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .sheet(isPresented: Binding(
                get: { session.state == .picker },
                // Dismissing the sheet (Esc, the close button) leaves the tutorial. A lesson that has
                // already started is never exited by the sheet going away.
                set: { if !$0 && session.state == .picker { session.exit() } }
            )) {
                TutorialPickerView(viewModel: viewModel)
            }
    }
}

// MARK: - Picker

@MainActor
struct TutorialPickerView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject private var session: TutorialSession

    init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        _session = ObservedObject(wrappedValue: viewModel.tutorial)
    }

    private var current: InterfaceMode { viewModel.interfaceMode }
    private var other: InterfaceMode { current == .lite ? .advanced : .lite }
    private var currentLessons: [TutorialLesson] { session.lessons(for: current) }
    /// Lessons only the other console has (shared "both" lessons are already in the first list).
    private var otherLessons: [TutorialLesson] {
        session.lessons(for: other).filter { $0.console != .both }
    }
    private var tourMinutes: Int { currentLessons.reduce(0) { $0 + $1.minutes } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.08))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    tourRow
                    voiceRow

                    section(title: current == .lite ? "LITE CONSOLE" : "ADVANCED CONSOLE") {
                        ForEach(currentLessons) { lesson in
                            LessonRow(lesson: lesson, done: session.completedLessons.contains(lesson.id), trailingNote: nil) {
                                session.console = current
                                session.start(lessonID: lesson.id)
                            }
                        }
                    }

                    if !otherLessons.isEmpty {
                        section(title: other == .lite ? "LITE CONSOLE" : "ADVANCED CONSOLE") {
                            ForEach(otherLessons) { lesson in
                                LessonRow(
                                    lesson: lesson,
                                    done: session.completedLessons.contains(lesson.id),
                                    trailingNote: "Switch to \(other == .lite ? "Lite" : "Advanced") and start"
                                ) {
                                    // Switching never touches playback; then the lesson starts on its own console.
                                    viewModel.setInterfaceMode(other)
                                    session.console = other
                                    session.start(lessonID: lesson.id)
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
            Divider().overlay(Color.white.opacity(0.08))
            footer
        }
        .frame(width: 560, height: 640)
        .background(HardwareSurface.panelMid)
        .preferredColorScheme(.dark)
        .onAppear { session.console = current }
        .onChange(of: current) { _, mode in session.console = mode }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "graduationcap.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(StudioPalette.ledBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Learn Lyra")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Short lessons on the real console. Lyra shows you, then you try it.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            Spacer(minLength: 8)
            FlatIconButton(symbol: "xmark", help: "Close (Esc)") { session.exit() }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    /// Narration voice: the recorded voice that reads every card and caption (or none).
    private var voiceRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(viewModel.settings.tutorialVoice == .off ? Color.white.opacity(0.4) : StudioPalette.ledBlue)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Narration")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("A voice reads every card and demo to you.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            Spacer(minLength: 8)
            FlatTabGroup {
                ForEach(TutorialVoice.allCases) { voice in
                    FlatTab(title: voice.displayName,
                            symbol: voice == .off ? "speaker.slash" : nil,
                            isOn: viewModel.settings.tutorialVoice == voice) {
                        viewModel.updateSettings { $0.tutorialVoice = voice }
                        if voice == .off {
                            viewModel.tutorialNarrator.stopSpeaking()
                        } else {
                            viewModel.tutorialNarrator.preview(voice, text: Self.voicePreviewLine)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }

    /// A line the catalog already contains, so every voice has a recording of it.
    static var voicePreviewLine: String {
        TutorialCatalog.lessons.first?.steps.first.map(TutorialNarration.stepText) ?? ""
    }

    private var tourRow: some View {
        Button {
            session.console = current
            session.startTour(for: current)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(StudioPalette.ledBlue)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watch the full tour")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Lyra plays every demo for you, hands-free. About \(tourMinutes) minutes.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                Spacer(minLength: 8)
                Text(TutorialFlow.minutesLabel(tourMinutes))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(StudioPalette.ledBlue.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityLabel("Watch the full tour, about \(tourMinutes) minutes")
    }

    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(Color.white.opacity(0.45))
                .padding(.leading, 12)
            content()
        }
    }

    private var footer: some View {
        HStack {
            Text("\(session.completedLessons.count) of \(session.lessons.count) lessons done")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
            Spacer()
            FlatTextButton(title: "Reset progress", symbol: "arrow.counterclockwise", help: "Forget which lessons you have finished") {
                session.resetProgress()
            }
            .disabled(session.completedLessons.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }
}

// MARK: - Lesson row

@MainActor
private struct LessonRow: View {
    let lesson: TutorialLesson
    let done: Bool
    let trailingNote: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: lesson.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lesson.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                    Text(lesson.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(TutorialFlow.minutesLabel(lesson.minutes))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.45))
                        if done {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(StudioPalette.ledGreen)
                                .accessibilityLabel("Completed")
                        }
                    }
                    if let trailingNote {
                        Text(trailingNote)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(StudioPalette.ledBlue)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityLabel("\(lesson.title), \(TutorialFlow.minutesLabel(lesson.minutes))\(done ? ", completed" : "")")
    }
}
