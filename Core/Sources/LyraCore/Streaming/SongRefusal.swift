import Foundation

/// A YouTube Music song that doesn't come on: YouTube won't play it (removed, blocked in this country, only for people who
/// are signed in), the site shows something else first, such as a question about cookies, or its player never comes. A deck
/// would wait for such a song forever, so the app is told why, once per song. One look at the page at a time.
public struct SongRefusal: Sendable, Equatable {
    /// A page that is still opening says little, and sometimes the wrong thing.
    static let settleSeconds = 2.0
    static let elsewhereSeconds = 5.0
    static let silentSeconds = 30.0

    // What the app is told (`ConsoleWords.streamProblem`).
    public static let unplayable = "unplayable"
    public static let signInRequired = "sign-in-required"
    public static let elsewhere = "asks-first"
    /// The page did not open, or its player never came.
    public static let unreachable = "unreachable"
    /// The page crashed again and again (`PageCrashes`).
    public static let crashing = "crashing"

    private var code: String?
    private var began = 0.0
    private var isTold = false

    public init() {}

    /// It is not coming on, as far as the page says now.
    public var isRefused: Bool { code != nil }
    /// The user can change that on the site's page: sign in, or answer what it asks.
    public var waitsForUser: Bool { code == Self.signInRequired || code == Self.elsewhere }

    /// - Parameters:
    ///   - playability: YouTube's word for whether it plays the song ("OK", "ERROR", "LOGIN_REQUIRED", …), empty while it opens.
    ///   - isElsewhere: the site shows something else than its player.
    ///   - hasLength: the player has the song.
    /// - Returns: what the app has to be told now.
    public mutating func look(playability: String, isElsewhere: Bool, hasLength: Bool, now: Double) -> String? {
        let found: String?, patience: Double
        switch playability {
        case _ where isElsewhere: (found, patience) = (Self.elsewhere, Self.elsewhereSeconds)
        case "" where !hasLength: (found, patience) = (Self.unreachable, Self.silentSeconds)
        case "", "OK": (found, patience) = (nil, 0)
        case "LOGIN_REQUIRED", "AGE_VERIFICATION_REQUIRED", "AGE_CHECK_REQUIRED":
            (found, patience) = (Self.signInRequired, Self.settleSeconds)
        default: (found, patience) = (Self.unplayable, Self.settleSeconds)
        }
        if found != code {
            code = found
            began = now
        }
        guard let found, !isTold, now - began >= patience else { return nil }
        isTold = true
        return found
    }
}

/// A song's page that crashes is opened again at once, but not over and over.
public struct PageCrashes: Sendable, Equatable {
    static let mostAtOnce = 2
    static let withinSeconds = 60.0

    private var times: [Double] = []

    public init() {}

    /// The page has crashed. Whether it may be opened again right away.
    public mutating func crashed(now: Double) -> Bool {
        times = times.filter { now - $0 < Self.withinSeconds } + [now]
        return times.count <= Self.mostAtOnce
    }
}
