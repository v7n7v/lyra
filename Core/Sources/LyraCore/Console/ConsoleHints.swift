import Foundation

// What the top line says while the pointer is on a control: at once, in one or two short sentences. The same text is the
// tooltip beside the pointer and what a screen reader adds to the control's name. Rules (`ConsoleHintsTests`): say what
// happens when you use it, not what it is; no jargon, unless it is given as the DJ's own word for the thing.

public enum ConsoleHints {
    // MARK: Top bar

    /// - Parameter picksSongs: it finds the songs itself; otherwise it plays the ones in Up next.
    public static func aiDJ(isOn: Bool, picksSongs: Bool) -> String {
        if isOn { return "Stops the AI DJ. The songs on the decks keep playing." }
        return picksSongs ? "Lyra picks the songs and mixes them for you."
                          : "Plays and mixes the songs in Up next for you. Press + on a song to put it there."
    }
    public static let aiDJOptions = "What the AI DJ plays, how long its mixes last, and what happens when your songs run out."
    public static func skip(isMixing: Bool) -> String {
        isMixing ? "The next song is coming in already." : "Mixes into the next song now."
    }
    public static let volume = "How loud everything is. Double-click the slider for the usual 90%."
    public static let help = "Short lessons that show you every button, on the real console."
    public static func more(isCasting: Bool) -> String {
        isCasting ? "Your mix is playing on another device. Open this to change it, to record, or for Settings."
                  : "Record your mix, play it on a TV, choose speakers and headphones, or open Settings."
    }
    public static let recording = "Your mix is being recorded. Click to stop and save it."

    // MARK: Waveforms

    public static let lanes = "Your songs as pictures, passing the white line as they play. Drag one to move in it; scroll to zoom."

    // MARK: A deck

    public static func play(_ deck: DeckID, isPlaying: Bool, hasSong: Bool) -> String {
        guard hasSong else { return "Plays the song on Deck \(deck.rawValue). Put one there first: press \(deck.rawValue) on a song." }
        let key = deck == .a ? "the space bar" : "Shift and the space bar"
        return "\(isPlaying ? "Pauses" : "Plays") the song on Deck \(deck.rawValue). So does \(key)."
    }
    public static func matchSpeed(_ deck: DeckID, isMatched: Bool = false) -> String {
        if isMatched { return "Both songs play at the same speed, so the beats fit together." }
        let other: DeckID = deck == .a ? .b : .a
        return "Plays this song at Deck \(other.rawValue)'s speed, so the beats fit together. DJs call it SYNC."
    }
    /// - Parameter isWaiting: the other deck plays, and this song waits for its mix.
    public static func songStrip(isWaiting: Bool = false) -> String {
        "The whole song. " + (isWaiting ? "Click where the next mix should start it." : "Click anywhere to jump there.")
    }
    public static let platter = "Drag it to move through the song, like a record."
    public static let opening = "Without YouTube Premium a song may open with an advert. A deck that waits lets it pass in silence."
    /// - Parameter name: "A minor".
    public static func songKey(_ name: String, isSure: Bool, _ verdict: HarmonicBadge?) -> String {
        let song = isSure ? "This song is in \(name)" : "This song is probably in \(name)"
        switch verdict {
        case .match: return "\(song). That fits the song that is playing: they sound good together."
        case .boost: return "\(song). That is a step above the song that is playing: the mix lifts the energy."
        case .clash: return "\(song). That clashes with the song that is playing: mix fast, or choose another."
        case .unknown, .none: return "\(song). With the next song on the other deck, this says if the two fit."
        }
    }
    public static let songTempo = "How fast the song plays now, in beats per minute. Click to make it faster or slower, or to correct it."
    public static func drawer(isOpen: Bool) -> String {
        isOpen ? "Hides these buttons again. What you switched on stays on."
               : "Save spots in the song, play horns and sirens, add effects, change the speed."
    }

    // MARK: Effects and sounds

    public static let savedSpots = "Four places in the song you can jump back to. DJs call them cue points."
    public static func sounds(keys: String) -> String { "Four sounds to play over the music: horns, sirens, risers. The keys \(keys) play them too." }
    /// A pad while the pads play sounds. `key`: the letter that plays it too.
    public static func soundPad(_ name: String?, isHeld: Bool, key: String) -> String {
        guard var name else { return "This pad is empty. Click it to choose a sound for it." }
        if name.count > 26 { name = name.prefix(25).trimmingCharacters(in: .whitespaces) + "…" }   // your own file's name
        let what = isHeld ? "Plays \(name) for as long as you hold it." : "Plays \(name) over the music."
        return what + (key.isEmpty ? "" : " So does the \(key) key.") + " Right-click to change the sound."
    }
    public static func spot(at time: String?) -> String {
        time.map { "Jumps to \($0) in the song. Right-click to clear this spot." }
            ?? "Saves this place in the song. Press it again later to jump back here."
    }
    public static func move(_ move: MixerMove) -> String {
        switch move {
        case .drop: return "Takes the bass away, builds up, then slams it back."
        case .echo: return "Lets the sound float away on its own echo, then brings the song back."
        case .brake: return "Slows the song down until it stops, like a record."
        }
    }
    public static func effect(_ mode: DeckFXMode, isOn: Bool) -> String {
        isOn ? "Switches \(mode.rawValue) off. The arrow has the other effects."
             : "\(effectMeaning(mode)) The arrow has the other effects."
    }
    public static let effectMenu = "Choose another effect, how strong it is and how long it lasts."
    /// What an effect sounds like.
    public static func effectMeaning(_ mode: DeckFXMode) -> String {
        switch mode {
        case .echoOut: return "The sound repeats and fades away."
        case .tapeDelay: return "Echoes that wobble a little, like an old tape machine."
        case .dubDelay: return "Deep echoes that go on for a long time."
        case .reverb: return "The song plays in a big room."
        case .darkHall: return "The song plays in a huge, dark hall."
        case .gate: return "Chops the song on and off with the beat."
        case .beatRepeat: return "Catches a piece of the song and repeats it."
        case .autoPan: return "The sound moves from left to right and back."
        case .tremolo: return "The sound gets louder and quieter with the beat."
        case .spiral: return "Echoes that twist up and down."
        case .flanger: return "A whoosh through the song, like a jet flying past."
        case .phaser: return "A soft swirl through the song."
        case .chorus: return "Wider and thicker, as if several were playing."
        case .vinylWarmth: return "Warm and soft, like an old record."
        case .radioFilter: return "Thin, like a small old radio."
        case .bitCrush: return "Rough and digital, like an old video game."
        case .overdrive: return "Hot and crunchy, like a loud amplifier."
        case .subBoost: return "More of the deepest bass."
        case .noiseSweep: return "A rising hiss over the song, for just before a big moment."
        case .hpWash: return "The bass leaves and the rest washes away."
        }
    }
    public static let speed = "Makes the song faster or slower."
    public static let loudness = "Makes a quiet song louder, or a loud one quieter. DJs call it gain."

    // MARK: The mixer

    public static func deckVolume(_ deck: DeckID) -> String {
        "How loud Deck \(deck.rawValue) is. Double-click for the usual level."
    }
    public static func headphones(_ deck: DeckID) -> String {
        "Lets you hear Deck \(deck.rawValue) in your headphones before everybody else does."
    }
    public static let crossfader = "Slides from one song to the other: left is Deck A, right is Deck B, the middle is both."
    public static func mixNow(isReady: Bool, isAIDJOn: Bool, isMixing: Bool = false) -> String {
        if isAIDJOn, isMixing { return "The AI DJ is mixing into the next song. Press Stop AI DJ to finish the mix yourself." }
        if isAIDJOn { return "Mixes into the next song now, instead of waiting for the right moment." }
        if isMixing { return "Press again to stop the mix. The volumes stay where they are then." }
        return isReady ? "Blends into the song on the other deck by itself, with the beats together."
                       : "Blends into the other song by itself. Play a song on one deck and put the next one on the other first."
    }
    public static func toneDrawer(isOpen: Bool) -> String {
        isOpen ? "Hides the knobs again. What you turned stays as it is."
               : "Turn the bass, the voices or the bright sounds up or down on each deck."
    }

    /// A tone knob.
    public enum Tone: CaseIterable, Sendable { case bass, mid, treble, filter }

    public static func toneName(_ tone: Tone) -> String {
        switch tone {
        case .bass: return "Bass"
        case .mid: return "Mid"
        case .treble: return "Treble"
        case .filter: return "Filter"
        }
    }
    public static func tone(_ tone: Tone) -> String {
        switch tone {
        case .bass: return "The deep thump. Drag the knob up for more, down for less."
        case .mid: return "Voices and melody. Drag the knob up for more, down for less."
        case .treble: return "The bright, sharp sounds. Drag the knob up for more, down for less."
        case .filter: return "Turned left it keeps only the deep sounds, turned right only the bright ones."
        }
    }
    public static func cut(_ tone: Tone, isCut: Bool) -> String {
        let what: String
        switch tone {
        case .bass: what = "bass"
        case .mid: what = "voices and the melody"
        case .treble, .filter: what = "bright sounds"
        }
        return isCut ? "Brings the \(what) back." : "Takes the \(what) out completely. Press again to bring \(tone == .bass ? "it" : "them") back."
    }
    public static func toneReset(_ deck: DeckID) -> String { "Puts Deck \(deck.rawValue)'s knobs back to normal." }

    // MARK: The songs

    public static let sources = "Which songs you see: all of them, the files on this Mac, a list you made, or a streaming site."
    public static let search = "Finds songs in your music and on YouTube Music. You can also paste a YouTube link."
    public static let filter = "Shows only some songs: the ones that fit, a tempo, a genre."
    public static let addAll = "Adds all the songs shown here to Up next, or to a list of your own."
    public static func listSize(isBig: Bool) -> String {
        isBig ? "Brings the decks and the mixer back." : "More room for songs. The decks fold into one line and keep playing."
    }
    /// A and B on a song's row. `startsAtOnce`: what a press does right now (`SongRowKeyRules`).
    public static func rowKey(_ deck: DeckID, startsAtOnce: Bool) -> String {
        startsAtOnce ? "Plays this song on Deck \(deck.rawValue) now."
                     : "Puts this song on Deck \(deck.rawValue), where it waits. Then press Mix now to blend into it."
    }
    public static let rowAdd = "Adds this song to Up next, the songs that play after this one."
    /// The same keys on a song in a streaming site's own page.
    public static func pageKey(_ deck: DeckID) -> String {
        "Plays this song on Deck \(deck.rawValue). While the other deck plays, it waits there."
    }
    public static func pageTabs(_ name: String) -> String { "Your own library on \(name), or its search. Click the open one to go back to its start." }
    public static let pageAddAll = "Adds every song of the playlist or album you have open to Up next."
    public static let pageMenu = "The parts of the site and your account there. Also loads the page again, or shows two side by side."
    public static let pageSite = "The site on this side. Click to have another one here."
    public static func pageSignIn(_ name: String) -> String { "Opens \(name)'s own sign-in. You do it once; both decks and your library use it." }
    /// A column's heading. A click on it sorts by it.
    public static func heading(_ column: SongTableColumn) -> String {
        switch column {
        case .position: return "The usual order. Click it to come back to it."
        case .track: return "Click to sort by name. A and B play a song on that deck, + adds it to Up next."
        case .waveform: return "The song's loudness from start to end. Tall is loud."
        case .bpm: return "How fast a song is, in beats per minute. Songs with a similar number blend best."
        case .key: return "Which notes a song is built on, as DJs number them. The same or the next number sounds good together."
        case .time: return "How long the song is."
        case .energy: return "How strong the song feels, from calm to wild."
        case .source: return "Where the song comes from: a file on this Mac, YouTube Music or another service."
        }
    }
    public static let upNextMenu = "Puts these songs in a good order, takes out the played ones, or clears the list."
    public static let upNextHide = "Hides Up next. The songs stay in it."
    public static let upNextShow = "Shows the songs that play next. You can also drop a song here."
    public static let addedByAIDJ = "The AI DJ added this song."
    public static func whenSongsRunOut(keepsGoing: Bool) -> String {
        keepsGoing ? "When these songs run out, the AI DJ goes on with songs like the last ones. Click to make it stop instead."
                   : "When these songs run out, the music stops. Click to make the AI DJ go on with similar songs."
    }
    public static func pin(isPinned: Bool) -> String {
        isPinned ? "Lets this song move again when the list is put in order."
                 : "Keeps this song at its place when the list is put in order."
    }
}

/// Which explanation is shown when the pointer is on several controls at once, one inside the other: the one it entered
/// last. Leaving it brings the outer one back.
public struct ConsoleHintStack: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var id: String
        var text: String
    }
    private var entries: [Entry] = []

    public init() {}

    public var current: String? { entries.last?.text }

    /// The pointer is on the control `id`. A control that is already there only changes its text.
    /// - Returns: whether the pointer has just come to it.
    @discardableResult
    public mutating func enter(_ id: String, text: String) -> Bool {
        guard !text.isEmpty else {
            leave(id)
            return false
        }
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].text = text
            return false
        }
        entries.append(Entry(id: id, text: text))
        return true
    }

    public mutating func leave(_ id: String) { entries.removeAll { $0.id == id } }
}
