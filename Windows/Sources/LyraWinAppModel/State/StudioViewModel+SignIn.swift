import Foundation
import LyraCore
import LyraWinSessionExport

// First-run streaming sign-in on Windows. The Mac signs in once in its Library web view and copies the session to
// both deck helpers; the Windows app has no Library web view, so the user signs in inside a deck helper's own
// WebView2 window and the app copies the session to the other deck (see SessionExport for the wire).

extension StudioViewModel {
    /// "Sign in to YouTube Music": shows a helper's sign-in window (Google's page, 900x760, on top). One sign-in
    /// serves both decks: when it completes the helper reports its session and `handleSessionExport` copies it.
    public func signInToYouTubeMusic() {
        if webView2RuntimeMissing {
            statusMessage = "Install the Microsoft Edge WebView2 Runtime to sign in to YouTube Music"
            return
        }
        let order: [DeckID] = deckState(.a).isAgentConnected || !deckState(.b).isAgentConnected ? [.a, .b] : [.b, .a]
        guard let deck = order.first(where: { deckState($0).isAgentConnected }), let server = server(for: deck) else {
            statusMessage = "The streaming decks are still starting. Try again in a moment."
            return
        }
        server.send(.signIn(service: .youtubeMusic))
        statusMessage = "Sign in to YouTube Music in the window that opened. Lyra copies the login to both decks."
    }

    /// A helper's session report (sign-in finished, or an answer to the app's request): remembers a real login,
    /// updates the signed-in flag and copies the cookies into the other deck's profile when that is needed.
    func handleSessionExport(from deck: DeckID, _ reply: SessionExport.Reply) {
        guard reply.service == .youtubeMusic else { return }
        let hasLogin = SessionExport.hasYouTubeLogin(reply.cookies)
        // A plain report can be older than a copy the app already pushed to this deck (its answer was still on the way):
        // it never takes back a login the deck was given.
        if hasLogin || reply.reason == .signIn || youTubeLoginOnDeck[deck] != true { youTubeLoginOnDeck[deck] = hasLogin }
        let other: DeckID = deck == .a ? .b : .a
        guard hasLogin else {
            // This deck has no login but another one reported one this session: bring it up to date.
            if reply.reason == .state, let cached = sessionCache[.youtubeMusic], SessionExport.hasYouTubeLogin(cached.cookies) {
                server(for: deck)?.send(.syncSession(service: .youtubeMusic, cookies: cached.cookies, storage: [:]))
            }
            return
        }
        sessionCache[.youtubeMusic] = (reply.cookies, [:])
        updateYouTubeSignInStatus(from: reply.cookies)
        // After a sign-in always copy; for a plain report only to a deck known to have no login.
        if reply.reason == .signIn || youTubeLoginOnDeck[other] == false {
            server(for: other)?.send(.syncSession(service: .youtubeMusic, cookies: reply.cookies, storage: [:]))
            youTubeLoginOnDeck[other] = true
        }
        if reply.reason == .signIn { statusMessage = "Signed in to YouTube Music on both decks" }
    }
}
