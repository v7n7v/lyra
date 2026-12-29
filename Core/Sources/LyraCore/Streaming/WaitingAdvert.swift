import Foundation

/// Without Premium, YouTube Music opens a song with an advert. A deck that waits lets it run its whole course in
/// silence, so that the song itself stands ready when somebody starts the deck. Nothing is skipped, and a deck that
/// plays is never silenced: there the advert is heard, as on the site.
///
/// This is the decision for one look at the page; the helper carries it out.
public struct WaitingAdvert: Sendable, Equatable {
    /// More than any run of adverts takes. After that the page is only held still.
    public static let longestSeconds = 150.0
    /// The page is asked again to play when it stands still for this long.
    static let askAgainSeconds = 1.0
    /// How long the song has to stand still at its start before the page may be heard again.
    static let settleSeconds = 0.6

    public enum Step: Sendable, Equatable {
        /// No advert here: the deck waits as always.
        case none
        /// Make the page silent and play on.
        case play
        /// All is well. Only see to it that the page is still silent: it may have got a new player.
        case wait
        /// The song itself began: stop it and go back to its start.
        case hold
        /// The song stands at its start: the page may be heard again.
        case release
    }

    /// The page is silent and plays through its adverts.
    public private(set) var isRunning = false
    private var isOver = false
    private var began = 0.0
    private var asked = -Double.infinity
    private var held: Double?

    public init() {}

    /// - Parameters:
    ///   - isAd: an advert shows now.
    ///   - isAdDue: the page has not started yet and will open with an advert.
    ///   - time: the song's position, meaningless during an advert.
    ///   - start: where the song has to wait.
    public mutating func look(isAd: Bool, isAdDue: Bool, isPaused: Bool, time: Double, start: Double, now: Double) -> Step {
        if !isRunning {
            guard !isOver, isAd || isAdDue else { return .none }
            isRunning = true
            began = now
            asked = now
            return .play   // even when it plays already: it has to go silent
        }
        let isLate = now - began >= Self.longestSeconds
        if !isLate, isAd || isAdDue || (held == nil && isPaused) {
            // An advert, or the moment before an advert or the song begins.
            if isAd || isAdDue { held = nil }
            guard isPaused, now - asked >= Self.askAgainSeconds else { return .wait }
            asked = now
            return .play
        }
        guard let since = held, isPaused, isLate || abs(time - start) <= 0.3 else {
            if held == nil || !isPaused { held = now }
            return .hold
        }
        guard now - since >= Self.settleSeconds else { return .wait }
        end()
        return .release
    }

    /// Somebody started the deck, or it got another song: the page belongs to them.
    public mutating func end() {
        isRunning = false
        isOver = true
    }

    // MARK: Waiting for it

    /// How long the AI DJ waits for a song to stand ready on a deck: a cold helper has to open the site first, and once
    /// the page is on the song, its adverts take their time.
    public static func patienceSeconds(isOnSong: Bool) -> Double { isOnSong ? 75 : 15 }
    /// How long before its mix the AI DJ loads a YouTube Music song, so that there is time for all of that.
    public static let leadSeconds = 90.0
}

/// A deck was moved while its song was not on yet. When the song comes on, the page still puts it at the start it was
/// loaded with, sometimes a moment after the deck asked for the new place. So the deck asks until the song has stayed.
public struct WaitingSeek: Sendable, Equatable {
    /// How long the song has to stay where it was asked to go, and when the deck stops asking.
    static let settleSeconds = 0.5, longestSeconds = 20.0

    public let target: Double
    /// The song is where it belongs, or will not go there.
    public private(set) var isDone = false
    private var began: Double?
    private var asked: Double?
    private var arrived: Double?

    public init(to target: Double) { self.target = max(0, target) }

    /// One look at the song, which is on by now. Returns where it still has to go.
    /// - Parameter isReady: it plays, or stands still because the deck waits. A page that is still fetching does neither.
    public mutating func look(time: Double, duration: Double, isReady: Bool, now: Double) -> Double? {
        let place = min(target, max(0, duration - 1))
        if began == nil { began = now }
        guard now - began! < Self.longestSeconds else {
            isDone = true
            return nil
        }
        // It may have played on since, a little faster than normal.
        guard let asked, time >= place - 0.1, time <= place + (now - asked) * 1.6 + 0.3 else {
            asked = now
            arrived = nil
            return place
        }
        guard isReady else {
            arrived = nil
            return nil
        }
        if arrived == nil { arrived = now }
        isDone = now - arrived! >= Self.settleSeconds
        return nil
    }
}
