import SwiftUI
import LyraCore

/// The Learn Lyra coach card: what this step is about, "Show me", "Try it", and the way forward.
/// Flat controls only (text, icons, soft fills); the dark fill matches the console panels. No blur, no glow.
/// The only light is an LED: green when the learner's "Try it" goal is met.
@MainActor
struct TutorialCardView: View {
    @ObservedObject var session: TutorialSession

    static let width: CGFloat = 340

    var body: some View {
        Group {
            switch session.state {
            case .running(let lessonID, let stepIndex, let demoPlaying, let goalMet, let tour):
                if let lesson = session.lessons.first(where: { $0.id == lessonID }),
                   lesson.steps.indices.contains(stepIndex) {
                    TutorialStepCard(
                        session: session, lesson: lesson, step: lesson.steps[stepIndex], stepIndex: stepIndex,
                        demoPlaying: demoPlaying, goalMet: goalMet, tour: tour
                    )
                }
            case .finished(let lessonID):
                TutorialFinishedCard(session: session, lessonID: lessonID)
            case .idle, .picker:
                EmptyView()
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(HardwareSurface.panelMid)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Learn Lyra")
    }
}

// MARK: - A running step

@MainActor
private struct TutorialStepCard: View {
    @ObservedObject var session: TutorialSession
    let lesson: TutorialLesson
    let step: TutorialStep
    let stepIndex: Int
    let demoPlaying: Bool
    let goalMet: Bool
    let tour: Bool

    private var isLastStep: Bool { stepIndex == lesson.steps.count - 1 }

    /// The lessons a tour plays, in order (the console's lessons).
    private var tourLessons: [TutorialLesson] { session.lessons(for: session.console) }
    private var tourIndex: Int { tourLessons.firstIndex { $0.id == lesson.id } ?? 0 }
    private var isLastOfTour: Bool { isLastStep && tourIndex == tourLessons.count - 1 }
    private var canGoBack: Bool { stepIndex > 0 || (tour && tourIndex > 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if tour {
                ProgressView(value: TutorialFlow.tourProgress(
                    stepCounts: tourLessons.map { $0.steps.count }, lessonIndex: tourIndex, stepIndex: stepIndex
                ))
                .progressViewStyle(.linear)
                .tint(StudioPalette.ledBlue)
                .accessibilityLabel("Tour progress")
            }

            Text(step.title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Text(step.body)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)

            if let goal = step.goal, !tour {
                goalRow(goal)
            }

            if demoPlaying {
                captionRow
            }

            buttons
        }
        .padding(14)
        .background(nextShortcut)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text((tour ? TutorialFlow.tourLabel(lessonIndex: tourIndex, lessonCount: tourLessons.count) : lesson.title).uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
                Text(tour ? "\(lesson.title) · \(TutorialFlow.stepLabel(stepIndex: stepIndex, stepCount: lesson.steps.count))"
                          : TutorialFlow.stepLabel(stepIndex: stepIndex, stepCount: lesson.steps.count))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            FlatIconButton(symbol: "xmark", help: tour ? "Stop the tour (Esc)" : "Exit the lesson (Esc)") {
                session.stopDemo()
                session.exit()
            }
        }
    }

    // MARK: Try it

    private func goalRow(_ goal: TutorialGoal) -> some View {
        HStack(alignment: .top, spacing: 9) {
            HardwareLED(color: StudioPalette.ledGreen, isOn: goalMet, width: 12, height: 3)
                .frame(width: 12, height: 3)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                if goalMet {
                    Text("Nice!")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(StudioPalette.ledGreen)
                } else {
                    Text("Try it: \(goal.instruction)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
        .accessibilityValue(goalMet ? "Done" : "Not yet")
    }

    // MARK: Demo caption

    private var captionRow: some View {
        HStack(spacing: 7) {
            Image(systemName: "waveform")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(StudioPalette.ledBlue)
            Text(session.caption ?? "Watch the console…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Caption")
        .accessibilityValue(session.caption ?? "")
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack(spacing: 4) {
            TutorialCardButton(title: "Back", symbol: "chevron.left") { session.back() }
                .disabled(!canGoBack)

            Spacer(minLength: 4)

            if tour {
                TutorialCardButton(title: "Stop tour", symbol: "stop.fill") {
                    session.stopDemo()
                    session.exit()
                }
            } else if demoPlaying {
                TutorialCardButton(title: "Stop", symbol: "stop.fill") { session.stopDemo() }
            } else if !step.demo.isEmpty {
                TutorialCardButton(title: "Show me", symbol: "play.fill") { session.showMe() }
            }

            // Next is always available (a missing control must never trap the learner); it is
            // highlighted once the goal is met or when the step has nothing to try.
            TutorialCardButton(
                title: (isLastStep && (!tour || isLastOfTour)) ? "Finish" : "Next",
                symbol: nil,
                prominent: goalMet || step.goal == nil || tour
            ) { session.next() }
        }
    }

    /// Return = Next while a step is showing, unless the learner is typing in a text field.
    private var nextShortcut: some View {
        Button("") {
            guard !ConsoleShortcutButtons.isTypingInTextInput else { return }
            session.next()
        }
        .keyboardShortcut(.return, modifiers: [])
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

// MARK: - Lesson complete

@MainActor
private struct TutorialFinishedCard: View {
    @ObservedObject var session: TutorialSession
    let lessonID: String

    private var lesson: TutorialLesson? { session.lessons.first { $0.id == lessonID } }
    private var nextLesson: TutorialLesson? {
        let ids = session.lessons(for: session.console).map(\.id)
        guard let id = TutorialFlow.nextLessonID(after: lessonID, in: ids) else { return nil }
        return session.lessons.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HardwareLED(color: StudioPalette.ledGreen, isOn: true, width: 12, height: 3)
                    .frame(width: 12, height: 3)
                Text("LESSON COMPLETE")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 4)
                FlatIconButton(symbol: "xmark", help: "Close (Esc)") { session.exit() }
            }

            Text(lesson?.title ?? "Lesson complete")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Text(nextLesson.map { "Up next: \($0.title). \($0.summary)" } ?? "That was the last lesson here. You can replay any of them from Learn.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 4) {
                TutorialCardButton(title: "Back to lessons", symbol: "list.bullet") { session.openPicker() }
                Spacer(minLength: 4)
                TutorialCardButton(title: "Done", symbol: nil, prominent: nextLesson == nil) { session.exit() }
                if let nextLesson {
                    TutorialCardButton(title: "Next lesson", symbol: nil, prominent: true) {
                        session.start(lessonID: nextLesson.id)
                    }
                }
            }
        }
        .padding(14)
    }
}

// MARK: - Card button

/// A flat text button for the card; `prominent` tints the label with the LED blue (the suggested move).
@MainActor
struct TutorialCardButton: View {
    let title: String
    var symbol: String?
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: prominent ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
        }
        .buttonStyle(FlatButtonStyle(prominent: prominent))
        .accessibilityLabel(title)
    }
}
