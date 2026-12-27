import Foundation

// The words on the Mac's one console. A button says what it does in words anybody knows; the DJ's own term, where there is
// one, is in its explanation (`ConsoleHints`) and in the lessons. Windows keeps its own texts.

/// What the console's buttons and short lines say.
public enum ConsoleWords {
    // MARK: Buttons

    /// The key says what a press does, so nobody has to know whether a lit key means on.
    public static func aiDJKey(isOn: Bool) -> String { isOn ? "Stop AI DJ" : "Start AI DJ" }
    public static func playKey(isPlaying: Bool) -> String { isPlaying ? "Pause" : "Play" }
    /// SYNC on DJ gear.
    public static let matchSpeed = "Match speed"
    public static let mixNow = "Mix now"
    /// The key of a deck's drawer: saved spots, sounds, moves, the effect, speed and loudness.
    public static let effectsAndSounds = "Effects and sounds"
    /// The key of the mixer's drawer: the tone knobs and the filter.
    public static let bassAndTreble = "Bass and treble"

    /// What is written on the mixer's drawer key while it is closed and a knob is not at rest: nothing that changes the
    /// sound is ever hidden. nil: everything is normal.
    public static func toneChanged(on decks: [DeckID]) -> String? {
        switch decks.count {
        case 0: return nil
        case 1: return "Changed on Deck \(decks[0].rawValue)"
        default: return "Changed on both decks"
        }
    }

    /// Shown once to somebody who knew the two consoles.
    public static let whatMoved = """
        Lyra has one console now. Your songs are always at the bottom: press A or B on one to play it.

        The buttons have plain names: SYNC is “\(matchSpeed)”, cue points are “Saved spots”, gain is “Loudness”.

        The rest opens with “\(effectsAndSounds)” in each deck, “\(bassAndTreble)” in the mixer, and “More” at the top right.

        Point at any button, and the line at the top says what it does.
        """

    // MARK: The next step

    /// What the next-step line needs to know about a deck.
    public struct Deck: Equatable, Sendable {
        public var hasSong: Bool
        public var isPlaying: Bool
        public var title: String
        /// Why its song can't play (`StreamProblem.text`), nil when nothing is wrong.
        public var problem: String?

        public init(hasSong: Bool = false, isPlaying: Bool = false, title: String = "", problem: String? = nil) {
            self.hasSong = hasSong
            self.isPlaying = isPlaying
            self.title = title
            self.problem = problem
        }
    }

    /// The one useful thing to do next, while the AI DJ is off and there is nothing else to say.
    /// - Parameter hasSongs: the song list has a song to press A or B on.
    public static func nextStep(a: Deck, b: Deck, isMixing: Bool, hasSongs: Bool = true) -> String {
        if isMixing { return "The mix runs by itself. Press its key again to stop it." }
        for (name, deck) in [("A", a), ("B", b)] {   // pressing Play or Mix now would not help
            if let problem = deck.problem, deck.hasSong, !deck.isPlaying { return "Deck \(name): \(problem)" }
        }
        switch (a.hasSong, b.hasSong) {
        case (false, false):
            return hasSongs ? "Press A or B on a song to play it" : "Find a song first: type its name in the search below"
        case (true, false), (false, true):
            let loaded = a.hasSong ? "A" : "B", free = a.hasSong ? "B" : "A"
            return (a.hasSong ? a : b).isPlaying ? "Next: press \(free) on the song you want to hear after this one"
                                                 : "Press Play on Deck \(loaded)"
        case (true, true):
            switch (a.isPlaying, b.isPlaying) {
            case (false, false): return "Press Play on the deck you want to hear first"
            case (true, true): return "Both songs are playing. Slide the crossfader to the one you want to hear"
            default:
                let next = a.isPlaying ? b : a
                let title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return title.isEmpty ? "Press Mix now to blend into the other song"
                                     : "Press Mix now to blend into \u{201C}\(title)\u{201D}"
            }
        }
    }

    /// Play was pressed on a deck without a song (its own key is off then; the space bar is not).
    public static func deckIsEmpty(_ deck: DeckID) -> String {
        "Put a song on Deck \(deck.rawValue) first: press \(deck.rawValue) on a song"
    }

    // MARK: Short lines

    /// What a waveform lane says beside the song's title while the waveform is not finished. nil: nothing to say.
    /// - Parameters:
    ///   - readingPercent: how far the silent read-ahead is with this song, nil when it is not reading it.
    ///   - isRead: the whole song is known.
    ///   - isHeard: the song is playing and its waveform is drawn from what is heard.
    public static func lane(hasSong: Bool, isLocal: Bool, hasWaveform: Bool, readingPercent: Int?, isRead: Bool,
                            isHeard: Bool) -> String? {
        guard hasSong else { return nil }
        if isLocal { return hasWaveform ? nil : "Reading the song" }
        if let readingPercent { return "Reading ahead \(min(100, max(0, readingPercent)))%" }
        if isRead { return nil }
        if isHeard { return "Drawing as it plays" }
        return hasWaveform ? nil : "Not read yet"
    }

    /// A streamed song that takes its time to come on.
    /// - Parameter isAdvertHeard: the deck was started and something plays, but it is not the song yet.
    public static func opening(isAdvertHeard: Bool) -> String {
        isAdvertHeard ? "An advert first, then your song" : "Getting the song ready"
    }

    /// The song list's sources with plain names: what the shared list calls "Search everything" is simply all songs here,
    /// and "Library" is the files on this Mac.
    public static func sources(_ sections: [CrateSidebarSection]) -> [CrateSidebarSection] {
        sections.map { section in
            var section = section
            if section.kind == .find { section.title = "Songs" }
            section.rows = section.rows.map { row in
                var row = row
                switch row.source {
                case .searchEverything: row.title = "All songs"
                case .library: row.title = "Files on this Mac"
                default: break
                }
                return row
            }
            return section
        }
    }

    /// The right-click menu of a song, or of `count` songs.
    public static func songMenu(_ entry: SongTableMenuEntry, count: Int) -> String {
        switch entry {
        case .load(let deck): return "Play on Deck \(deck.rawValue)"
        case .addToCrate: return "Add to a Playlist"
        case .analyzeAgain: return count > 1 ? "Measure \(count) Songs Again" : "Measure Again"
        case .queue, .playNext, .showInFinder, .openOnService, .separator: return SongTableMenuModel.title(for: entry, count: count)
        }
    }

    /// The name of `source` among `sections` (all songs when it is gone: a deleted crate, a removed service).
    public static func sourceTitle(_ source: CrateSource, in sections: [CrateSidebarSection]) -> String {
        for section in sections {
            if let row = section.rows.first(where: { $0.source == source }) { return row.title }
        }
        return "All songs"
    }

    /// How many songs the list shows, and what the search on YouTube Music is doing: "38 songs",
    /// "3 songs · searching YouTube Music…". An empty list says it in its middle (`nothingFound`), not twice.
    public static func songCount(_ count: Int, streaming: StreamingSearchStatus, asksStreaming: Bool) -> String {
        if count == 0, asksStreaming, streaming == .searching { return "" }
        let songs = CrateFilterChips.resultCountText(count, isSearching: false)
        guard asksStreaming, count > 0 else { return songs }
        switch streaming {
        case .searching: return songs + " \u{00B7} searching YouTube Music\u{2026}"
        case .unavailable: return songs + " \u{00B7} YouTube Music did not answer"
        case .idle, .ready: return songs
        }
    }

    /// What an empty list says while a search or a filter is on, and the one button that helps.
    public struct NothingFound: Equatable, Sendable {
        public enum Button: Equatable, Sendable {
            case tryAgain, clearFilters, searchAllSongs

            public var title: String {
                switch self {
                case .tryAgain: return "Try again"
                case .clearFilters: return "Clear filters"
                case .searchAllSongs: return "Search all songs"
                }
            }
        }

        public var title: String
        public var detail: String
        public var button: Button?
        /// YouTube Music is still looking: nothing is missing yet.
        public var isSearching = false
    }

    /// `isAllSongs`: the search looks through everything, not through one list only.
    public static func nothingFound(streaming: StreamingSearchStatus, asksStreaming: Bool, hasFilters: Bool,
                                    isAllSongs: Bool) -> NothingFound {
        if asksStreaming, streaming == .searching {
            return NothingFound(title: "Searching YouTube Music\u{2026}", detail: "This takes a few seconds.", isSearching: true)
        }
        if asksStreaming, streaming == .unavailable {
            return NothingFound(title: "YouTube Music did not answer",
                                detail: "Check your internet connection, then try again.", button: .tryAgain)
        }
        if hasFilters {
            return NothingFound(title: "No songs match", detail: "Clear the filters to see more songs.", button: .clearFilters)
        }
        guard isAllSongs else {
            return NothingFound(title: "Not in this list", detail: "Look through all your songs and YouTube Music instead.",
                                button: .searchAllSongs)
        }
        return NothingFound(title: "No songs found", detail: "Check the spelling, or try fewer words.")
    }

    /// Where a song comes from, in one word.
    public static func origin(_ source: QueueSource) -> String {
        switch source {
        case .local: return "File"
        case .youtube, .stream(.youtubeMusic, _): return "YouTube"
        case .stream(.appleMusic, _): return "Apple"
        case .stream(let service, _): return service.displayName
        }
    }

    /// The search field's prompt: what a search looks through.
    public static func searchPrompt(_ source: CrateSource, title: String) -> String {
        switch source {
        case .searchEverything, .streaming, .sounds: return "Search your music and YouTube Music"
        default: return "Search \(title)"
        }
    }

    /// The deck's speed as a change in percent: "+2.3%", "0.0%", "−4.0%".
    public static func tempo(rate: Double) -> String {
        guard rate.isFinite, rate > 0 else { return "0.0%" }
        let percent = ((rate - 1) * 1000).rounded() / 10
        if percent == 0 { return "0.0%" }
        return (percent > 0 ? "+" : "\u{2212}") + String(format: "%.1f%%", abs(percent))
    }

    /// A key written out: "G minor", "E♭ major".
    public static func keyName(_ key: MusicalKey) -> String {
        key.isMinor ? key.displayName.dropLast() + " minor" : key.displayName + " major"
    }

    /// Both decks run at one tempo, to the tenth that they show. `a` and `b` are the tempos you hear.
    public static func isSameTempo(_ a: Double, _ b: Double) -> Bool {
        a > 0 && b > 0 && abs(a - b) < 0.1
    }

    /// A tone knob's place: "Normal", "+35%", "−40%", "Off".
    public static func tone(_ value: Float) -> String {
        let change = Int(((min(2, max(0, value)) - 1) * 100).rounded())
        if change == 0 { return "Normal" }
        if change == -100 { return "Off" }
        return (change > 0 ? "+" : "\u{2212}") + "\(abs(change))%"
    }

    /// The filter's place: "Highs cut 40%", "Bass cut 40%", "Filter off".
    public static func filter(_ value: Float) -> String {
        let percent = "\(Int((min(1, abs(value)) * 100).rounded()))%"
        return value < -0.03 ? "Highs cut \(percent)" : value > 0.03 ? "Bass cut \(percent)" : "Filter off"
    }

    /// The XY pad's readout: "Bass cut 40% · Effect 65%".
    public static func xyPad(filter: Float, wet: Float, isEffectOn: Bool) -> String {
        Self.filter(filter) + (isEffectOn ? " · Effect \(Int((min(1, abs(wet)) * 100).rounded()))%" : " · Effect off")
    }

    // MARK: Labels on the waveforms

    /// The label on the part of a song where the AI DJ or Mix now will mix, or on a place you chose for that yourself.
    /// `position` and the window are song seconds; `rate` turns them into the seconds you wait.
    public static func mixTag(for window: LaneMixWindow, deck: DeckID, position: Double, rate: Double) -> String {
        let rate = rate.isFinite && rate > 0 ? rate : 1
        switch (window.source, window.role) {
        case (.plan, .outgoing):
            let length = "\(seconds((window.endSeconds - window.startSeconds) / rate)) long"
            if position >= window.startSeconds { return "The mix is on \u{00B7} \(length)" }
            return "The mix starts in \(WaveformStageMath.clock((window.startSeconds - position) / rate)) \u{00B7} \(length)"
        case (.plan, .incoming):
            return "Deck \(deck.rawValue) comes in here"
        case (.userPoint, let role):
            return ownMixPlace(role, at: window.startSeconds)
        }
    }

    /// The label on a place you chose yourself, also while you drag it: "Mixes leave here · 2:41".
    public static func ownMixPlace(_ role: LaneMixWindow.Role, at seconds: Double) -> String {
        "Mixes \(role == .outgoing ? "leave" : "start") here \u{00B7} \(WaveformStageMath.clock(seconds))"
    }

    /// The label at the pointer when you drag the start of a mix that is already on.
    public static let mixIsOn = "Too late to move this mix"

    /// The label on a part of a song where the bass drops out.
    public static func breakdownTag(_ breakdown: WaveformBreakdown) -> String {
        "No bass for \(seconds(breakdown.endSeconds - breakdown.startSeconds))"
    }

    /// "1 second", "15 seconds"; never none.
    private static func seconds(_ length: Double) -> String {
        let whole = max(1, Int(length.rounded()))
        return "\(whole) second\(whole == 1 ? "" : "s")"
    }

    /// Choosing where a mix starts and leaves a song: the same three items in the right-click menus of the waveform and the
    /// song strip, and in the menu bar.
    public enum MixPlace: CaseIterable, Sendable {
        case start, leave, automatic

        public var menuTitle: String {
            switch self {
            case .start: return "When Mixing, Start the Song Here"
            case .leave: return "When Mixing, Leave the Song Here"
            case .automatic: return "When Mixing, Let Lyra Choose"
            }
        }
    }

    /// The top line after you chose one of the two places. `clearedOther`: the other one no longer made sense.
    public static func mixPlaceSet(_ deck: DeckID, isStart: Bool, at time: String, clearedOther: Bool) -> String {
        var text = "Deck \(deck.rawValue): mixes \(isStart ? "start" : "leave") this song at \(time)"
        if clearedOther {
            text += isStart ? ". They were to leave it earlier, so that is cleared" : ". They were to start it later, so that is cleared"
        }
        return text
    }

    /// The top line after you moved a song that waits for its mix. nil: too little of it is left there.
    public static func waitingPlaceSet(_ deck: DeckID, at time: String?) -> String {
        guard let time else {
            return "Deck \(deck.rawValue): that is too close to the end. The next mix starts this song at its beginning"
        }
        return "Deck \(deck.rawValue): the next mix starts this song at \(time)"
    }

    /// The Mix now key's second line: where the blend goes.
    public static func mixTarget(_ deck: DeckID) -> String { "into Deck \(deck.rawValue)" }

    /// Where a mix started with the Mix now key stands.
    public enum MixStage: Equatable, Sendable {
        /// No mix. A press blends into this deck; nil: there is nothing to blend yet.
        case ready(into: DeckID?)
        /// Pressed: it starts on the next beat that fits, in this many seconds. nil: not known yet.
        case waiting(seconds: Int?)
        case mixing(percent: Int)
    }

    /// The Mix now key's two lines. While it waits for its beat it counts down, so a press never looks lost.
    public static func mixKey(_ stage: MixStage) -> (name: String, detail: String?) {
        switch stage {
        case .ready(let deck): return (mixNow, deck.map(mixTarget))
        case .waiting(let seconds): return ("Mixing", seconds.map { "in \($0) s" } ?? "getting ready")
        case .mixing(let percent): return ("Mixing", "\(min(100, max(0, percent)))%")
        }
    }

    /// The whole seconds until a pressed mix starts, from what the mixing engine reports. nil: not known.
    public static func mixWait(_ phase: AutopilotPhase?) -> Int? {
        switch phase {
        case .playing(let seconds?), .armed(let seconds):
            guard seconds.isFinite, seconds >= 0, seconds < 1000 else { return nil }
            return Int(seconds.rounded(.up))
        default: return nil
        }
    }

    /// The effect key's second line: which effect, and whether it is on.
    public static func effect(_ mode: DeckFXMode, isOn: Bool) -> String { "\(mode.rawValue) \u{00B7} \(isOn ? "on" : "off")" }

    /// A group of effects in the effect menu.
    public static func effectGroup(_ category: DeckFXCategory) -> String {
        switch category {
        case .timeSpace: return "Echo and space"
        case .rhythmic: return "With the beat"
        case .modulation: return "Color"
        case .clubPower: return "Power"
        }
    }

    /// The key tag of a deck: "Key 8A", and beside a playing song "Key 8A fits".
    public static func songKey(_ camelot: String, verdict: HarmonicBadge?) -> String {
        "Key " + DeckKeyFitWord.badgeText(camelot: camelot, verdict: verdict)
    }

    /// The song list's second line of a song that was played in the last hours, so its paler look explains itself.
    public static func played(artist: String) -> String { artist.isEmpty ? "Played" : "\(artist) \u{00B7} played" }

    /// A move's second line, under its name.
    public static func moveDetail(_ move: MixerMove) -> String {
        switch move {
        case .drop: return "Bass slam"
        case .echo: return "Float away"
        case .brake: return "Slow stop"
        }
    }

    /// A saved spot's second line: its time, or what a press does.
    public static func spot(at time: String?) -> String { time ?? "Save here" }

    /// What the AI DJ says on the top line, as a sentence: the shared text may begin with a small letter.
    public static func sentence(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// What the AI DJ says as it starts to play your own songs, with nothing to play yet or with a song.
    public static func aiDJStarted(hasSongs: Bool) -> String {
        hasSongs ? "AI DJ on: it mixes the songs in Up next" : aiDJNeedsSong
    }

    /// The AI DJ is on and has no song: what makes it go.
    static let aiDJNeedsSong = "Press + on a song, and the AI DJ plays it"

    /// What the running AI DJ does now. `next`: the song that comes after this one.
    public static func aiDJLine(phase: AutopilotPhase, session: AIDJPhase, next: String?) -> String {
        switch session {
        case .failed(let message), .warmingUp(let message): return sentence(message)
        case .off, .playing: break
        }
        let next = next.map(shortTitle)
        switch phase {
        case .off: return "Starting"
        case .waitingForTracks: return aiDJNeedsSong
        case .playing(let seconds):
            guard let seconds, seconds.isFinite, seconds >= 0 else { return next.map { "Next: \($0)" } ?? "Playing" }
            let whole = Int(min(seconds, 99 * 60 + 59))
            let time = String(format: "%d:%02d", whole / 60, whole % 60)
            return next.map { "Next: \($0), in \(time)" } ?? "The next song comes in \(time)"
        case .preparing(let title): return title.isEmpty ? "Getting the next song ready" : "Getting \(shortTitle(title)) ready"
        case .armed, .transitioning: return next.map { "Mixing into \($0)" } ?? "Mixing into the next song"
        case .recovering(let reason): return aiDJHiccup(reason)
        }
    }

    /// The light beside "Stop AI DJ": green while it works, with or without an AI service (the shared status turns amber
    /// without one, which reads like a fault), amber while it waits or has trouble, red when it gave up.
    public static func aiDJLight(phase: AutopilotPhase, session: AIDJPhase) -> AIDJKeyDisplay.Tone {
        switch session {
        case .failed: return .red
        case .warmingUp: return .amber
        case .off, .playing: break
        }
        switch phase {
        case .waitingForTracks, .recovering: return .amber
        case .off, .playing, .preparing, .armed, .transitioning: return .green
        }
    }

    /// Why the AI DJ waits or changes its plan, in the words of this console (the mixing engine gives the reason in its own).
    public static func aiDJHiccup(_ reason: String) -> String {
        let takesNext = "The AI DJ takes the song after it."
        if let title = between("loading ", " timed out: skipping", in: reason) { return "\(title) took too long to load. \(takesNext)" }
        if let title = between("could not load ", ": skipping", in: reason) { return "\(title) can't be played. \(takesNext)" }
        if let title = between("stream stalled: retrying ", "", in: reason) { return "\(title) stopped loading. Trying again." }
        if let title = between("stream stalled: skipping ", "", in: reason) { return "\(title) stopped loading. \(takesNext)" }
        switch reason {
        case "both decks playing (manual mix)": return "You are mixing, so the AI DJ waits."
        case "paused by user": return "Paused. Press Play to go on."
        case "outgoing ended before the mix: starting the next track": return "That song is over. The next one starts now."
        case "engine busy: retrying the transition": return "One moment, the AI DJ tries that mix again."
        case "audio device reset": return "The speakers changed. The AI DJ plans the mix again."
        case "transition cancelled": return "The mix was stopped. The AI DJ plans a new one."
        default: return sentence(reason)
        }
    }

    /// Why "Mix now" ended before the mix did.
    public static func mixStopped(_ reason: String) -> String {
        let why: String
        switch reason {
        case "a deck changed track": why = "a deck got another song"
        case "both decks playing (manual mix)": why = "both decks were playing"
        case "the outgoing deck was paused": why = "the song that was playing got paused"
        case "could not arm the transition in time": why = "the next song was not ready in time"
        case "the incoming stream stalled": why = "the next song stopped loading"
        default:
            why = between("could not load ", "", in: reason).map { "\($0) can't be played" } ?? reason
        }
        return "The mix stopped: \(why)"
    }

    private static func between(_ start: String, _ end: String, in text: String) -> String? {
        guard text.hasPrefix(start), text.hasSuffix(end), text.count > start.count + end.count else { return nil }
        return shortTitle(String(text.dropFirst(start.count).dropLast(end.count)))
    }

    private static func shortTitle(_ title: String) -> String {
        title.count > 40 ? title.prefix(39).trimmingCharacters(in: .whitespaces) + "\u{2026}" : title
    }

    /// What happened when a deck was matched to the other one's speed.
    public static func matched(_ deck: DeckID, bpm: Double) -> String {
        let other: DeckID = deck == .a ? .b : .a
        return "Deck \(deck.rawValue) now plays at Deck \(other.rawValue)'s speed, \(String(format: "%.1f", bpm)) BPM"
    }

    // MARK: The AI DJ's options

    /// What the AI DJ plays: the list beside the songs, by its own name, or its own choice.
    public static func aiDJSource(_ kind: AIDJSourceKind) -> String {
        kind == .yourQueue ? "Up next" : "Pick for me"
    }

    public static func aiDJSourceCaption(_ kind: AIDJSourceKind) -> String {
        kind == .yourQueue ? "Plays the songs in Up next, in that order."
                           : "Finds songs for the kind of music you choose. Songs in Up next still play first."
    }

    /// Whether the AI DJ decides alone.
    public static func aiDJMode(_ mode: AIDJMode) -> String {
        mode == .handsFree ? "Decides by itself" : "Asks you first"
    }

    public static func aiDJModeCaption(_ mode: AIDJMode) -> String {
        mode == .handsFree ? "Lyra picks and mixes everything."
                           : "Lyra proposes each song. You take it, swap it or drop it."
    }

    /// How long a mix lasts, in seconds at a usual dance tempo (128 BPM): nobody has to count bars.
    public static func mixLength(beats: Double) -> String {
        let seconds = AIDJMixingSetup.nearestBlendChoice(to: beats) * 60 / 128
        return "\(max(1, Int(seconds.rounded()))) seconds"
    }

    public static let mixLengthCaption = "At a usual dance tempo. A mix is shorter when the songs leave no room for it."

    public static func mixStyle(_ style: TransitionStyle) -> String {
        switch style {
        case .smart: return "Automatic"
        case .classic: return "Smooth"
        case .variety: return "Varied"
        case .crossfade: return "Simple fade"
        case .cut: return "Quick cut"
        }
    }

    public static func mixStyleCaption(_ style: TransitionStyle) -> String {
        switch style {
        case .smart: return "The best way for each pair of songs."
        case .classic: return "Smooth blends that hand the bass from one song to the next."
        case .variety: return "A different way each time."
        case .crossfade: return "One song fades out while the next one fades in."
        case .cut: return "No overlap: the next song starts on the beat."
        }
    }

    public static func songSpeed(_ mode: AutopilotTempoMode) -> String {
        switch mode {
        case .holdNative: return "Never change it"
        case .sync: return "Match it"
        case .syncThenGlide: return "Match it, then go back"
        }
    }

    public static func songSpeedCaption(_ mode: AutopilotTempoMode) -> String {
        switch mode {
        case .holdNative: return "Every song keeps its own speed."
        case .sync: return "The next song takes the speed of the one before, and keeps it."
        case .syncThenGlide: return "The next song matches the one before, then slowly returns to its own speed."
        }
    }

    public static func energy(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "Steady"
        case .build: return "Build up"
        case .peakThenCool: return "Peak, then cool down"
        }
    }

    public static func energyCaption(_ arc: EnergyArc) -> String {
        switch arc {
        case .steady: return "The same energy from the first song to the last."
        case .build: return "Every song a little stronger than the one before."
        case .peakThenCool: return "Strongest in the middle, calmer at the end."
        }
    }

    public static func whenSongsRunOut(_ behavior: AIDJQueueEndBehavior, genre: String?) -> String {
        guard behavior == .keepGoing else { return "Stops after the last song." }
        guard let genre, !genre.isEmpty else { return "Goes on with songs like the last ones." }
        return "Goes on with songs like the last ones (now \(genre))."
    }

    /// The three choices that matter, in one line, while the AI DJ is off.
    public static func aiDJSummary(_ setup: AIDJSetup) -> String {
        let songs = setup.source == .yourQueue ? "Up next" : setup.request.genre.displayName
        switch setup.mixing.style {
        case .crossfade, .cut: return "Plays \(songs) \u{00B7} \(mixStyle(setup.mixing.style).lowercased())"
        default: return "Plays \(songs) \u{00B7} mixes of \(mixLength(beats: setup.mixing.blendBeats))"
        }
    }

    // MARK: Streaming

    /// Why a streaming site doesn't play a deck's song: a few words for the deck, and the whole story for the top line.
    public struct StreamProblem: Equatable, Sendable {
        public let short: String
        public let text: String
        /// It is still true while the deck plays; any other problem is over then.
        public var staysWhilePlaying = false
        /// It is over as soon as the song has a length.
        public var endsWhenReady = false
        /// The site's other songs may well play.
        public var isOnlyThisSong = false
        /// The deck opens the song by itself as soon as it can.
        public var isTriedAgain = false

        public func isOver(isPlaying: Bool, hasLength: Bool) -> Bool {
            isPlaying ? !staysWhilePlaying : endsWhenReady && hasLength
        }
    }

    /// The problem in a helper's error `message`; nil when it is about something else.
    public static func streamProblem(service: StreamingService?, message: String) -> StreamProblem? {
        guard let code = LibraryBridge.adapterCode(message) else { return nil }
        let name = service?.displayName ?? "This site"
        switch code {
        case SongRefusal.unreachable:
            return StreamProblem(short: "\(name) can't be reached",
                                 text: "\(name) can't be reached. Check your internet connection. Lyra keeps trying",
                                 endsWhenReady: true, isTriedAgain: true)
        case SongRefusal.crashing:
            return StreamProblem(short: "\(name) keeps crashing",
                                 text: "\(name)'s page crashed several times. Lyra opens it again in a moment",
                                 endsWhenReady: true, isTriedAgain: true)
        case SongRefusal.unplayable:
            return StreamProblem(short: "This song doesn't play",
                                 text: "\(name) won't play this song. It may be blocked in your country. Try another version of it",
                                 endsWhenReady: true, isOnlyThisSong: true)
        case SongRefusal.elsewhere:
            return StreamProblem(short: "\(name) asks something",
                                 text: "\(name) asks something before it plays. Open its page in the song list and answer there",
                                 endsWhenReady: true)
        case SongRefusal.signInRequired where service == .youtubeMusic:
            return StreamProblem(short: "Sign in to \(name) first",
                                 text: "\(name) plays this song only when you are signed in. Open its page in the song list and click Sign in",
                                 endsWhenReady: true)
        case "not-signed-in", "signed-out", "sign-in-required", "off-player":
            return StreamProblem(short: "Sign in to \(service?.displayName ?? "the site") first",
                                 text: "\(name) plays only when you are signed in. Open its page in the song list and click Sign in")
        case "preview":
            return StreamProblem(short: "Only a short preview",
                                 text: "\(name) plays only the start of a song until you sign in. Open its page in the song list and click Sign in",
                                 staysWhilePlaying: true)
        default:
            return StreamProblem(short: "This song doesn't play",
                                 text: "\(name) would not play this song. Its page may be newer than this version of Lyra (\(code))")
        }
    }

    // MARK: Values

    /// A gain in whole decibels: "0 dB", "+3 dB", "−6 dB".
    public static func gain(decibels: Float) -> String {
        guard decibels.isFinite else { return "0 dB" }
        let whole = Int(decibels.rounded())
        if whole == 0 { return "0 dB" }
        return (whole > 0 ? "+" : "\u{2212}") + "\(abs(whole)) dB"
    }
}
