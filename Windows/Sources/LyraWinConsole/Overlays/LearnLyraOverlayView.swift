import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// Learn Lyra (spec 3.11; Mac: Views/Tutorial/*). Built from the model's `TutorialSession`: the picker (state `.picker`),
// and while a lesson or the tour runs, a spotlight and a coach card (`.running`, `.finished`). The dim layer and the
// ring never take clicks, so the learner uses the real console; only the card is interactive.

// MARK: - Geometry (pure)

/// The spotlight and card maths, apart from drawing so it can be tested. Coordinates are overlay (window) dp.
enum LearnGeometry {
    static let cutoutRadius = 10.0
    static let ringWidth = 1.5
    static let glideSeconds = 0.28

    /// The cut-out for an anchor frame: the frame inflated by 6 dp, or nil when the anchor is not on screen (collapsed
    /// crate, absent headphone output, narrow window).
    static func cutout(anchor: Rect?, container: Size) -> Rect? {
        guard let anchor else { return nil }
        let frame = CGRect(x: anchor.x, y: anchor.y, width: anchor.width, height: anchor.height)
        guard let visible = TutorialLayout.visibleAnchor(frame, in: CGSize(width: container.width, height: container.height)) else { return nil }
        let r = TutorialLayout.spotlightRect(for: visible)
        return Rect(Double(r.minX), Double(r.minY), Double(r.width), Double(r.height))
    }

    /// Where the card goes next to the cut-out (gap 14, edge inset 12; below, above, right, left; centred without one).
    static func placement(container: Size, cutout: Rect?, card: Size) -> (origin: Point, side: TutorialCardSide) {
        let p = TutorialLayout.place(container: CGSize(width: container.width, height: container.height),
                                     anchor: cutout.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
                                     card: CGSize(width: card.width, height: card.height))
        return (Point(Double(p.origin.x), Double(p.origin.y)), p.side)
    }

    /// Ease-in-out between two cut-outs, `t` from 0 to 1.
    static func glide(from a: Rect, to b: Rect, t: Double) -> Rect {
        let e = t * t * (3 - 2 * t)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * e }
        return Rect(mix(a.x, b.x), mix(a.y, b.y), mix(a.width, b.width), mix(a.height, b.height))
    }

    /// The dim layer: the whole container and, when there is a cut-out, a rounded rectangle punched out (even-odd).
    static func dimPath(container: Size, cutout: Rect?) -> Path {
        let p = Path()
        p.move(Point(0, 0)); p.line(Point(container.width, 0)); p.line(Point(container.width, container.height)); p.line(Point(0, container.height)); p.close()
        if let c = cutout { appendRoundedRect(p, c, radius: cutoutRadius) }
        return p
    }

    static func appendRoundedRect(_ p: Path, _ r: Rect, radius: Double) {
        let rad = min(radius, r.width / 2, r.height / 2)
        p.move(Point(r.minX + rad, r.minY))
        p.line(Point(r.maxX - rad, r.minY))
        p.arc(to: Point(r.maxX, r.minY + rad), rx: rad, ry: rad)
        p.line(Point(r.maxX, r.maxY - rad))
        p.arc(to: Point(r.maxX - rad, r.maxY), rx: rad, ry: rad)
        p.line(Point(r.minX + rad, r.maxY))
        p.arc(to: Point(r.minX, r.maxY - rad), rx: rad, ry: rad)
        p.line(Point(r.minX, r.minY + rad))
        p.arc(to: Point(r.minX + rad, r.minY), rx: rad, ry: rad)
        p.close()
    }
}

// MARK: - The spotlight

/// The dim layer with a rounded cut-out and a 1.5 dp `led.blue` ring. One even-odd path, redrawn only when the step, the
/// spotlight or the window size changes; the cut-out glides between steps over 280 ms. Never takes a click.
final class LearnSpotlightView: View, @unchecked Sendable {
    private(set) var cutout: Rect?
    /// The last cut-out shown, so a spotlight that appears after a gap glides from where it was.
    private(set) var lastCutout: Rect?
    private var glideID = 0

    init() {
        super.init(frame: .zero)
        isHitTestable = false
    }

    /// Where the spotlight is heading (the cut-out follows it over `glideSeconds`).
    private(set) var target: Rect?

    /// Moves the spotlight to `new` (nil = no cut-out: the dim layer only).
    func setTarget(_ new: Rect?) {
        guard new != target else { return }
        target = new
        glideID += 1
        let id = glideID
        guard let new else { cutout = nil; setNeedsDisplay(); return }
        guard let from = cutout ?? lastCutout, from != new, let w = window else {
            cutout = new; lastCutout = new; setNeedsDisplay(); return
        }
        w.animate(duration: LearnGeometry.glideSeconds) { [weak self] t in
            guard let self, self.glideID == id else { return }
            self.cutout = t >= 1 ? new : LearnGeometry.glide(from: from, to: new, t: t)
            self.lastCutout = self.cutout
            self.setNeedsDisplay()
        }
    }

    override func draw(_ canvas: Canvas) {
        canvas.fill(LearnGeometry.dimPath(container: bounds.size, cutout: cutout), Color(0, 0, 0, 0.5))
        if let c = cutout {
            let ring = Path()
            LearnGeometry.appendRoundedRect(ring, c.inset(LearnGeometry.ringWidth / 2), radius: LearnGeometry.cutoutRadius)
            canvas.stroke(ring, OvStyle.blue, width: LearnGeometry.ringWidth)
        }
    }
}

// MARK: - The card

private final class CardHeaderRow: View, OvSizable, @unchecked Sendable {
    let caption = Label("", style: OvStyle.ui(9.5, weight: 700, spacing: 0.9), color: Color(1, 1, 1, 0.5))
    let sub = Label("", style: OvStyle.ui(11, weight: 500), color: Color(1, 1, 1, 0.62))
    let voice = OvButton("", glyph: .speaker)
    let close = OvButton("", glyph: .cross)
    let led = LED(frame: Rect(0, 0, 12, 3), color: OvStyle.green, isOn: true, shape: .bar)

    init(showsLED: Bool) {
        super.init(frame: Rect(0, 0, 0, 30))
        for v in [caption, sub, voice, close] as [View] { addSubview(v) }
        if showsLED { addSubview(led) }
        led.isHidden = !showsLED
    }

    func fittingHeight(width: Double) -> Double { 30 }

    override func layoutSubviews() {
        close.frame = Rect(bounds.width - 26, 3, 26, 24)
        var right = close.frame.x
        if !voice.isHidden { voice.frame = Rect(right - 28, 3, 26, 24); right = voice.frame.x }
        let x = led.isHidden ? 0.0 : 20.0
        led.frame = Rect(0, 7, 12, 3)
        caption.frame = Rect(x, 1, max(0, right - x - 4), 14)
        sub.frame = Rect(x, 15, max(0, right - x - 4), 14)
    }
}

/// A 4 dp progress bar (the tour).
private final class CardProgress: View, OvSizable, @unchecked Sendable {
    var value = 0.0 { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 0, 4)); isHitTestable = false }
    func fittingHeight(width: Double) -> Double { 4 }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 2, Color(1, 1, 1, 0.12))
        canvas.fillRoundedRect(Rect(0, 0, bounds.width * clamp(value, 0, 1), bounds.height), radius: 2, OvStyle.blue)
    }
}

/// "Try it: ..." with the goal LED (12 x 3, green when met) and "Nice!" once it is.
private final class CardGoalRow: View, OvSizable, @unchecked Sendable {
    let led = LED(frame: Rect(0, 0, 12, 3), color: OvStyle.green, isOn: false, shape: .bar)
    let text = OvParagraph("", style: OvStyle.ui(12.5, weight: 600), color: Color(1, 1, 1, 0.92))
    init() { super.init(frame: .zero); addSubview(led); addSubview(text); isHitTestable = false }
    func fittingHeight(width: Double) -> Double { text.fittingHeight(width: max(0, width - 20 - 21)) + 16 }
    override func layoutSubviews() {
        led.frame = Rect(10, 14, 12, 3)
        let w = max(0, bounds.width - 20 - 21)
        text.frame = Rect(31, 8, w, text.fittingHeight(width: w))
    }
    override func draw(_ canvas: Canvas) { canvas.fillRoundedRect(bounds, radius: 8, Color(1, 1, 1, 0.05)) }
}

/// Back at the left; the other buttons at the right.
private final class CardButtonRow: View, OvSizable, @unchecked Sendable {
    var left: [OvButton] = []
    var right: [OvButton] = []
    func fittingHeight(width: Double) -> Double { 28 }
    func set(left: [OvButton], right: [OvButton]) {
        (self.left + self.right).forEach { $0.removeFromSuperview() }
        self.left = left; self.right = right
        (left + right).forEach { addSubview($0) }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        var x = 0.0
        for b in left { b.frame = Rect(x, 2, b.fittingWidth + 6, 24); x += b.fittingWidth + 10 }
        var r = bounds.width
        for b in right.reversed() { r -= b.fittingWidth + 6; b.frame = Rect(r, 2, b.fittingWidth + 6, 24); r -= 4 }
    }
}

/// The coach card: 340 wide, radius 14, fill `#15171B`, a 0.75 dp hairline, no blur.
final class LearnCardView: View, OvSizable, @unchecked Sendable {
    static let width = 340.0
    let model: StudioViewModel
    private let column = OvColumn(spacing: 10, insets: Insets(14), fill: Color(hex: 0x15171B), border: Color(1, 1, 1, 0.12), cornerRadius: 14)
    private var signature = ""
    /// What the card shows now (for tests).
    private(set) var titleText = ""
    private(set) var buttonTitles: [String] = []

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: Rect(0, 0, Self.width, 200))
        addSubview(column)
    }

    override var acceptsFirstResponder: Bool { true }
    func fittingHeight(width: Double) -> Double { column.fittingHeight(width: width) }
    override func layoutSubviews() { column.frame = bounds }

    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.escape {
            onMain { model.tutorial.stopDemo(); model.tutorial.exit() }
            return true
        }
        return false
    }

    /// Rebuilds the card for the session's state when it changed. Returns whether the card is showing anything.
    @discardableResult
    func refresh() -> Bool {
        onMain {
            let session = model.tutorial
            let voice = model.settings.tutorialVoice
            let sig = "\(session.state)|\(session.caption ?? "-")|\(voice.rawValue)|\(session.console.rawValue)"
            if sig == signature { return column.subviews.isEmpty == false }
            signature = sig
            column.subviews.forEach { $0.removeFromSuperview() }
            buttonTitles = []
            switch session.state {
            case .running(let lessonID, let stepIndex, let demoPlaying, let goalMet, let tour):
                guard let lesson = session.lessons.first(where: { $0.id == lessonID }), lesson.steps.indices.contains(stepIndex) else { return false }
                buildStep(session, lesson, lesson.steps[stepIndex], stepIndex, demoPlaying, goalMet, tour)
            case .finished(let lessonID):
                buildFinished(session, lessonID)
            case .idle, .picker:
                return false
            }
            invalidateLayoutChain()
            return true
        }
    }

    @MainActor private func buildStep(_ session: TutorialSession, _ lesson: TutorialLesson, _ step: TutorialStep, _ stepIndex: Int,
                                      _ demoPlaying: Bool, _ goalMet: Bool, _ tour: Bool) {
        let tourLessons = session.lessons(for: session.console)
        let tourIndex = tourLessons.firstIndex { $0.id == lesson.id } ?? 0
        let isLastStep = stepIndex == lesson.steps.count - 1
        let isLastOfTour = isLastStep && tourIndex == tourLessons.count - 1
        let canGoBack = stepIndex > 0 || (tour && tourIndex > 0)
        titleText = step.title

        let header = CardHeaderRow(showsLED: false)
        header.caption.text = (tour ? TutorialFlow.tourLabel(lessonIndex: tourIndex, lessonCount: tourLessons.count) : lesson.title).uppercased()
        header.sub.text = tour ? "\(lesson.title) · \(TutorialFlow.stepLabel(stepIndex: stepIndex, stepCount: lesson.steps.count))"
                               : TutorialFlow.stepLabel(stepIndex: stepIndex, stepCount: lesson.steps.count)
        header.voice.glyph = model.settings.tutorialVoice == .off ? .speakerOff : .speaker
        header.voice.onTap = { [model] in model.toggleTutorialNarration() }
        header.close.onTap = { [session] in session.stopDemo(); session.exit() }
        column.add(header)

        if tour {
            let progress = CardProgress()
            progress.value = TutorialFlow.tourProgress(stepCounts: tourLessons.map { $0.steps.count }, lessonIndex: tourIndex, stepIndex: stepIndex)
            column.add(progress)
        }
        column.add(OvParagraph(step.title, style: Theme.text(16, weight: 700), color: .white))
        column.add(OvParagraph(step.body, style: OvStyle.ui(12.5), color: Color(1, 1, 1, 0.74)))
        if let goal = step.goal, !tour {
            let row = CardGoalRow()
            row.led.isOn = goalMet
            row.text.text = goalMet ? "Nice!" : "Try it: \(goal.instruction)"
            row.text.color = goalMet ? OvStyle.green : Color(1, 1, 1, 0.92)
            row.text.style = OvStyle.ui(12.5, weight: goalMet ? 700 : 600)
            column.add(row)
        }
        if demoPlaying {
            column.add(OvParagraph("♪ " + (session.caption ?? "Watch the console…"), style: OvStyle.ui(12, weight: 500), color: Color(1, 1, 1, 0.85)))
        }

        let back = OvButton("Back", glyph: .back) { [session] in session.back() }
        back.isEnabled = canGoBack
        var right: [OvButton] = []
        if tour {
            right.append(OvButton("Stop tour", glyph: .stop) { [session] in session.stopDemo(); session.exit() })
        } else if demoPlaying {
            right.append(OvButton("Stop", glyph: .stop) { [session] in session.stopDemo() })
        } else if !step.demo.isEmpty {
            right.append(OvButton("Show me", glyph: .play) { [session] in session.showMe() })
        }
        let next = OvButton((isLastStep && (!tour || isLastOfTour)) ? "Finish" : "Next", prominent: goalMet || step.goal == nil || tour) { [session] in session.next() }
        right.append(next)
        let row = CardButtonRow()
        row.set(left: [back], right: right)
        column.add(row)
        buttonTitles = ([back] + right).map(\.title)
    }

    @MainActor private func buildFinished(_ session: TutorialSession, _ lessonID: String) {
        let lesson = session.lessons.first { $0.id == lessonID }
        let ids = session.lessons(for: session.console).map(\.id)
        let next = TutorialFlow.nextLessonID(after: lessonID, in: ids).flatMap { id in session.lessons.first { $0.id == id } }
        titleText = lesson?.title ?? "Lesson complete"

        let header = CardHeaderRow(showsLED: true)
        header.caption.text = "LESSON COMPLETE"
        header.caption.frame.height = 14
        header.voice.isHidden = true
        header.close.onTap = { [session] in session.exit() }
        column.add(header)
        column.add(OvParagraph(titleText, style: Theme.text(16, weight: 700), color: .white))
        column.add(OvParagraph(next.map { "Up next: \($0.title). \($0.summary)" } ?? "That was the last lesson here. You can replay any of them from Learn.",
                               style: OvStyle.ui(12.5), color: Color(1, 1, 1, 0.74)))
        let row = CardButtonRow()
        var right = [OvButton("Done", prominent: next == nil) { [session] in session.exit() }]
        if let next { right.append(OvButton("Next lesson", prominent: true) { [session] in session.start(lessonID: next.id) }) }
        row.set(left: [OvButton("Back to lessons", glyph: .list) { [session] in session.openPicker() }], right: right)
        column.add(row)
        buttonTitles = ["Back to lessons"] + right.map(\.title)
    }
}

// MARK: - The picker

private final class LessonRowView: View, @unchecked Sendable {
    let lesson: TutorialLesson
    let done: Bool
    let note: String?
    var onTap: (() -> Void)?
    private var hovering = false

    init(lesson: TutorialLesson, done: Bool, note: String?) {
        self.lesson = lesson; self.done = done; self.note = note
        super.init(frame: Rect(0, 0, 0, 56))
    }

    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) { if bounds.contains(e.location) { onTap?() } }

    override func draw(_ canvas: Canvas) {
        if hovering { canvas.fillRoundedRect(bounds, radius: 8, OvStyle.hover) }
        // The done mark: a green LED dot when the lesson is done, a hollow ring otherwise.
        if done { LEDPainter.draw(canvas, rect: Rect(14, bounds.midY - 5, 10, 10), color: OvStyle.green, on: true, shape: .dot) }
        else { canvas.strokeCircle(center: Point(19, bounds.midY), radius: 4.5, Color(1, 1, 1, 0.25), width: 1.2) }
        let right = 12.0
        let count = "\(lesson.steps.count) steps"
        canvas.text(count, in: Rect(bounds.width - 120 - right, 10, 120, 16), style: OvStyle.mono(10.5, weight: 600, align: .trailing), color: Color(1, 1, 1, 0.5))
        if let note {
            canvas.text(note, in: Rect(bounds.width - 220 - right, 34, 220, 14), style: OvStyle.ui(10.5, align: .trailing), color: OvStyle.blue.lighter(0.15))
        }
        let tw = bounds.width - 40 - 130
        canvas.text(lesson.title, in: Rect(38, 8, tw, 18), style: OvStyle.ui(13, weight: 600), color: Color(1, 1, 1, 0.95))
        canvas.text(lesson.summary, in: Rect(38, 27, tw, 18), style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.6))
    }
}

/// The lesson list: "Learn Lyra", the tour row, the narration voice, the lessons for the console on screen (and, below,
/// the other console's, which switch over when started), progress and Reset progress. A modal card over a dim layer.
final class LearnPickerView: View, @unchecked Sendable {
    let model: StudioViewModel
    static let cardSize = Size(560, 640)
    private let title = Label("Learn Lyra", style: Theme.text(20, weight: 700), color: .white)
    private let subtitle = Label("Short lessons on the real console. Lyra shows you, then you try it.", style: OvStyle.ui(12, weight: 500), color: Color(1, 1, 1, 0.6))
    private let closeButton = OvButton("", glyph: .cross)
    private let content = OvColumn(spacing: 14, insets: Insets(top: 14, left: 18, bottom: 14, right: 18))
    private let scroll: OvScroll
    private let footerLabel = Label("", style: OvStyle.ui(11.5, weight: 500), color: Color(1, 1, 1, 0.5))
    private let resetButton = OvButton("Reset progress")
    private let voiceTabs = OvTabs(items: TutorialVoice.allCases.map(\.displayName))
    private var signature = ""
    private(set) var lessonRowCount = 0

    init(model: StudioViewModel) {
        self.model = model
        scroll = OvScroll(content: content)
        super.init(frame: .zero)
        for v in [title, subtitle, closeButton, scroll, footerLabel, resetButton] as [View] { addSubview(v) }
        onMain { self.build() }
    }

    var cardRect: Rect {
        let w = min(Self.cardSize.width, max(320, bounds.width - 40)), h = min(Self.cardSize.height, max(320, bounds.height - 40))
        return Rect((bounds.width - w) / 2, (bounds.height - h) / 2, w, h)
    }

    @MainActor private func build() {
        closeButton.onTap = { [model] in model.tutorial.exit() }
        resetButton.onTap = { [model] in model.tutorial.resetProgress() }
        voiceTabs.onChange = { [model] i in
            let voice = TutorialVoice.allCases[i]
            model.updateSettings { $0.tutorialVoice = voice }
            if voice == .off { model.tutorialNarrator.stopSpeaking() }
            else { model.tutorialNarrator.preview(voice, text: TutorialCatalog.lessons.first?.steps.first.map(TutorialNarration.stepText) ?? "") }
        }
        isHidden = true
    }

    override var acceptsFirstResponder: Bool { true }

    /// Rebuilds the list for the session and the console on screen.
    func refresh() {
        onMain {
            let session = model.tutorial
            let showing = session.state == .picker
            if showing == isHidden {
                isHidden = !showing
                if showing { window?.makeFirstResponder(self) }
            }
            guard showing else { signature = ""; return }
            let current = model.interfaceMode
            let sig = "\(current.rawValue)|\(session.completedLessons.sorted().joined(separator: ","))|\(model.settings.tutorialVoice.rawValue)"
            guard sig != signature else { return }
            signature = sig
            rebuild(session, current)
        }
    }

    @MainActor private func rebuild(_ session: TutorialSession, _ current: InterfaceMode) {
        content.subviews.forEach { $0.removeFromSuperview() }
        let other: InterfaceMode = current == .lite ? .advanced : .lite
        let currentLessons = session.lessons(for: current)
        let otherLessons = session.lessons(for: other).filter { $0.console != .both }
        let minutes = currentLessons.reduce(0) { $0 + $1.minutes }

        let tour = TourRow(minutes: minutes)
        tour.onTap = { [model] in model.tutorial.console = current; model.tutorial.startTour(for: current) }
        content.add(tour, height: 58)

        voiceTabs.selectedIndex = TutorialVoice.allCases.firstIndex(of: model.settings.tutorialVoice) ?? 0
        let voice = OvTitledControl("Narration", "A voice reads every card and demo to you.", control: voiceTabs, width: 200)
        content.add(voice)

        func section(_ caption: String, _ lessons: [TutorialLesson], note: String?, switching: InterfaceMode?) {
            let box = OvColumn(spacing: 2)
            box.add(OvParagraph(caption, style: OvStyle.ui(9.5, weight: 700, spacing: 1.0), color: Color(1, 1, 1, 0.45)))
            for lesson in lessons {
                let row = LessonRowView(lesson: lesson, done: session.completedLessons.contains(lesson.id), note: note)
                row.onTap = { [model] in
                    if let switching { model.setInterfaceMode(switching) }
                    model.tutorial.console = switching ?? current
                    model.tutorial.start(lessonID: lesson.id)
                }
                box.add(row, height: 56)
            }
            content.add(box)
        }
        section(current == .lite ? "LITE CONSOLE" : "ADVANCED CONSOLE", currentLessons, note: nil, switching: nil)
        if !otherLessons.isEmpty {
            section(other == .lite ? "LITE CONSOLE" : "ADVANCED CONSOLE", otherLessons,
                    note: "Switch to \(other == .lite ? "Lite" : "Advanced") and start", switching: other)
        }
        lessonRowCount = currentLessons.count + otherLessons.count
        footerLabel.text = "\(session.completedLessons.count) of \(session.lessons.count) lessons done"
        resetButton.isEnabled = !session.completedLessons.isEmpty
        invalidateLayoutChain()
    }

    override func layoutSubviews() {
        let c = cardRect
        title.frame = Rect(c.x + 18, c.y + 14, c.width - 80, 28)
        subtitle.frame = Rect(c.x + 18, c.y + 42, c.width - 36, 16)
        closeButton.frame = Rect(c.maxX - 18 - 26, c.y + 16, 26, 24)
        let body = Rect(c.x, c.y + 72, c.width, c.height - 72 - 44)
        scroll.frame = body
        let h = content.fittingHeight(width: body.width)
        content.frame = Rect(0, 0, body.width, h)
        scroll.contentHeight = h
        footerLabel.frame = Rect(c.x + 18, c.maxY - 34, 260, 18)
        resetButton.sizeToFit()
        resetButton.frame = Rect(c.maxX - 18 - resetButton.fittingWidth, c.maxY - 38, resetButton.fittingWidth, 24)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRect(bounds, Color(0, 0, 0, 0.5))
        let c = cardRect
        canvas.fillRoundedRect(c, radius: 14, Color(hex: 0x15171B))
        canvas.strokeRoundedRect(c.inset(0.5), radius: 13.5, Color(1, 1, 1, 0.12), width: 0.75)
        canvas.fillRect(Rect(c.x, c.y + 71, c.width, 1), Color(1, 1, 1, 0.08))
        canvas.fillRect(Rect(c.x, c.maxY - 44, c.width, 1), Color(1, 1, 1, 0.08))
    }

    override func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.escape { onMain { model.tutorial.exit() }; return true }
        return false
    }
}

/// "Watch the full tour": a flat row with a blue outline.
private final class TourRow: View, @unchecked Sendable {
    let minutes: Int
    var onTap: (() -> Void)?
    private var hovering = false
    init(minutes: Int) { self.minutes = minutes; super.init(frame: .zero) }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) { if bounds.contains(e.location) { onTap?() } }
    override func draw(_ canvas: Canvas) {
        if hovering { canvas.fillRoundedRect(bounds, radius: 10, OvStyle.hover) }
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 9.5, OvStyle.blue.withAlpha(0.55), width: 1)
        OvGlyph.play.draw(canvas, in: Rect(14, bounds.midY - 10, 20, 20), color: OvStyle.blue)
        canvas.text("Watch the full tour", in: Rect(48, 10, bounds.width - 140, 20), style: OvStyle.ui(14, weight: 600), color: .white)
        canvas.text("Lyra plays every demo for you, hands-free. About \(minutes) minutes.", in: Rect(48, 31, bounds.width - 140, 16),
                    style: OvStyle.ui(11.5), color: Color(1, 1, 1, 0.62))
        canvas.text(TutorialFlow.minutesLabel(minutes), in: Rect(bounds.width - 76, 0, 62, bounds.height),
                    style: OvStyle.mono(11, weight: 600, align: .trailing), color: Color(1, 1, 1, 0.5))
    }
}

// MARK: - The overlay

/// Mounts the picker, the spotlight and the card over the console and keeps them in step with `model.tutorial`. It also
/// keeps `tutorial.console` in step with the console on screen.
final class LearnLyraOverlayView: View, @unchecked Sendable {
    let model: StudioViewModel
    let picker: LearnPickerView
    let spotlight = LearnSpotlightView()
    let card: LearnCardView
    private let observer = ModelObserver()
    private var cardWasShowing = false
    private(set) var isShowingCard = false

    init(model: StudioViewModel) {
        self.model = model
        picker = LearnPickerView(model: model)
        card = LearnCardView(model: model)
        super.init(frame: .zero)
        isHitTestable = false
        for v in [spotlight, card, picker] as [View] { addSubview(v) }
        onMain { self.build() }
    }

    @MainActor private func build() {
        observer.watch(model.tutorial)
        observer.watch(model)
        observer.onChange = { [weak self] in self?.refresh() }
        model.tutorial.console = model.interfaceMode
        card.isHidden = true
        spotlight.isHidden = true
        refresh()
    }

    func refresh() {
        onMain {
            let session = model.tutorial
            if session.console != model.interfaceMode { session.console = model.interfaceMode }
            var running = false, showing = false
            switch session.state {
            case .running: running = true; showing = true
            case .finished: showing = true
            case .idle, .picker: break
            }
            let has = showing && card.refresh()
            isShowingCard = has
            spotlight.isHidden = !running
            card.isHidden = !has
            if has && !cardWasShowing { window?.makeFirstResponder(card) }
            cardWasShowing = has
            picker.refresh()
            updateSpotlight()
            needsLayout = true
            setNeedsDisplay()
        }
    }

    /// The cut-out for the session's spotlight anchor (nil when it is not on screen: the card then centres).
    func currentCutout() -> Rect? {
        onMain {
            guard model.tutorial.state.isRunning, let anchor = model.tutorial.spotlight else { return nil }
            return LearnGeometry.cutout(anchor: ConsoleOverlays.anchors.frame(of: anchor, in: self), container: bounds.size)
        }
    }

    private func updateSpotlight() { spotlight.setTarget(currentCutout()) }

    override func prepare(graphics: Graphics, scale: Double) {
        // Anchors move with the controls: re-check each frame (cheap) so a layout change moves the cut-out.
        if isShowingCard { updateSpotlight(); needsLayout = true; layoutIfNeeded() }
    }

    override func layoutSubviews() {
        spotlight.frame = bounds
        picker.frame = bounds
        guard isShowingCard else { return }
        let size = Size(LearnCardView.width, card.fittingHeight(width: LearnCardView.width))
        let target = spotlight.cutout ?? currentCutout()
        let placement = LearnGeometry.placement(container: bounds.size, cutout: onMain { model.tutorial.state.isRunning } ? target : nil, card: size)
        card.frame = Rect(placement.origin.x, placement.origin.y, size.width, size.height)
    }
}

extension TutorialState {
    var isRunning: Bool { if case .running = self { return true }; return false }
}
