import AppKit
import Foundation
import LyraCore
import LyraStreamingAdapters
import WebKit

// MARK: - Deck argument

private func deckFromArguments() -> DeckID {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: "--deck"), index + 1 < arguments.count else {
        return .a
    }
    return arguments[index + 1].uppercased() == "B" ? .b : .a
}

// MARK: - Agent controller

/// One deck's web player. Hosts YouTube Music (the shipped path, kept byte-for-byte in behaviour) or any other
/// `StreamingService` through its `ServiceAdapter` (Phase D). The helper stays on its current service and only
/// navigates when a load asks for another one. Security rules that hold for every service:
///  - main-frame navigation is limited to the current service's allow-list (`allowsNavigation`);
///  - pop-ups exist only while the helper window is visible (an explicit sign-in) and are allow-listed;
///  - cookies and web storage are never logged, and audio is never written anywhere.
@MainActor
final class DeckAgentController: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate, NSApplicationDelegate {
    let deck: DeckID

    private let webView: WKWebView
    private let window: NSWindow
    private var ipcClient: DeckIPCClient?

    private var processTimer: Timer?
    private var playbackTimer: Timer?
    private var lastPIDs: [Int32] = []
    private var pendingAutoPlay = false
    private var pendingStartSeconds: Double = 0
    private var cuePauseGuardUntil: Date = .distantPast
    private var hasAppliedInitialSeek = false
    /// The rate the app asked for; re-applied when the page resets it (nil = leave the page alone).
    private var desiredPlaybackRate: Double?
    /// Key lock the app asked for (nil until it does: the element keeps WebKit's default, pitch preserved).
    /// Survives track loads: the page swaps the media element, so it is re-applied by `reapplyKeyLockIfNeeded`.
    private var desiredKeyLock: Bool?
    private var lastKeyLockApply: Date = .distantPast
    private var lastPlaybackSignature = ""
    private var activityToken: NSObjectProtocol?

    // MARK: Phase D state

    /// The service whose page the helper is on (or heading to). Starts on YouTube Music.
    private var currentService: StreamingService = .youtubeMusic
    private let youTube = YouTubeAdapter()
    /// The loaded track's ID on `currentService` (non-YouTube; YouTube reports the page's `v=` parameter).
    private var loadedTrackID: String?
    /// YouTube: the video Lyra loaded, and how far it had played. YouTube Music's own autoplay ("Up next")
    /// must never start another song on this deck: a DJ deck stops at the end of its track.
    private var youtubeExpectedVideoID: String?
    private var youtubeLastTime: Double = 0
    private var youtubeLastDuration: Double = 0
    /// YouTube Music is on a song of its own, because the deck's is over. Nothing it says is about the deck any more.
    private var hasPageLeftSong = false
    /// YouTube without Premium: the advert before a song that waits on this deck.
    private var advert = WaitingAdvert()
    /// The page showed an advert, or was about to, when it last answered.
    private var showsAdvert = false
    /// The deck was moved while its song was not on yet: it goes there as soon as it is.
    private var seekWhenOn: WaitingSeek?
    /// YouTube won't play the deck's song, or asks something first.
    private var refusal = SongRefusal()
    /// The page of the deck's song, on any site, and its last opening.
    private var songPage: URL?
    private var songNavigation: WKNavigation?
    /// It has arrived, whatever it shows. Until then the page before it answers, which knows nothing about this song.
    private var hasSongPageArrived = false
    /// It did not open: the page before it is still there and knows nothing about this song.
    private var isSongPageMissing = false
    /// It wants something from the user first, and is opened again after that.
    private var songPageWaitsForUser = false
    private var failedOpenings = 0
    private var pageCrashes = PageCrashes()
    /// Bumped by every load / sign-in so late async work (seek, self-test, metadata) can tell it is stale.
    private var loadToken = 0
    /// A non-YouTube navigation is under way: run the song's `afterLoadScript` and the post-load steps at didFinish.
    private var streamPostLoadPending = false
    /// The navigation started by the current stream load (didFinish of any other navigation is ignored).
    private var pendingStreamNavigation: WKNavigation?
    private var streamSeeksIssued = 0
    /// Volume the page's media element is held at for non-YouTube services (1.0: level stays in Lyra's mixer).
    private var streamVolume = 1.0
    private var lastVolumeEnforce: Date = .distantPast

    private struct StreamMetadata {
        var title = ""
        var artist = ""
        var artworkURL: String?
        var duration: Double = 0
    }
    private var streamMeta = StreamMetadata()
    private var lastMetaFetch: Date = .distantPast
    private var metaInFlight = false

    /// Web-storage restore scripts per service, keyed by origin (see `SessionSync`). Held in memory only.
    private var storageScripts: [StreamingService: [String: String]] = [:]

    private var signInActive = false
    private var signInToken = 0

    private var popups: [ObjectIdentifier: (webView: WKWebView, window: NSWindow)] = [:]

    init(deck: DeckID) {
        self.deck = deck
        self.activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "Lyra live audio deck \(deck.rawValue)"
        )

        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        // Records every audio/video element the page creates or plays (Spotify's is never in the DOM).
        configuration.userContentController.addUserScript(Self.mediaTrackerScript)
        #if DEBUG || LYRA_DEV_HOOKS
        // Test runs that play a song: headphones nobody wears make macOS pause every player as it starts.
        let environment = ProcessInfo.processInfo.environment
        if environment["LYRA_QA_STREAM_PLAY"] != nil || environment["LYRA_QA_STREAM_STEPS"] != nil {
            configuration.userContentController.addUserScript(Self.ignoresMacCommandsScript)
        }
        #endif

        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            configuration: configuration
        )
        webView.allowsMagnification = true
        self.webView = webView

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.windowTitle(deck: deck, service: .youtubeMusic)
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.center()
        window.orderOut(nil)
        self.window = window

        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.load(URLRequest(url: StreamingService.youtubeMusic.homeURL))

        startPlaybackTimer()
        connectToStudio()
    }

    private static var mediaTrackerScript: WKUserScript {
        WKUserScript(source: ServiceAdapterJS.mediaTracker, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    #if DEBUG || LYRA_DEV_HOOKS
    /// Media keys, Control Center and headphones taken off reach the page as Media Session actions: nothing answers them.
    private static var ignoresMacCommandsScript: WKUserScript {
        WKUserScript(source: """
        (() => { try {
          const keys = navigator.mediaSession, shared = MediaSession.prototype, answer = shared.setActionHandler;
          for (const key of ['play', 'pause', 'stop', 'seekbackward', 'seekforward', 'seekto', 'previoustrack', 'nexttrack'])
            try { answer.call(keys, key, () => {}); } catch (e) {}
          shared.setActionHandler = () => {};
        } catch (e) {} })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }
    #endif

    private static func windowTitle(deck: DeckID, service: StreamingService) -> String {
        "Lyra Deck \(deck.rawValue) — \(service.displayName)"
    }

    static func isValidVideoID(_ id: String) -> Bool {
        StreamingService.youtubeMusic.isValidTrackID(id)
    }

    // MARK: Service switching

    /// Makes `service` the helper's current service (navigation allow-list, window title, poll path).
    private func switchService(_ service: StreamingService) {
        guard service != currentService else { return }
        currentService = service
        window.title = Self.windowTitle(deck: deck, service: service)
        streamMeta = StreamMetadata()
        lastMetaFetch = .distantPast
        lastPlaybackSignature = ""
    }

    private func isOnPlayerPage(of service: StreamingService) -> Bool {
        guard let host = webView.url?.host else { return false }
        return service.isPlayerOrigin(host: host)
    }

    /// JavaScript expression for the deck's media element. YouTube keeps its own selectors first (exactly
    /// the pre-Phase-D behaviour; the tracker is only a fallback there); other services use the tracker.
    private var mediaLookupJS: String {
        if currentService == .youtubeMusic {
            return "(document.querySelector('#movie_player video, video.html5-main-video, video, audio') || (window.__lyraActiveMedia && window.__lyraActiveMedia()))"
        }
        return "((window.__lyraActiveMedia && window.__lyraActiveMedia()) || document.querySelector('video, audio'))"
    }

    private func sendError(_ message: String) {
        ipcClient?.send(.error(deck: deck, message: message))
    }

    // MARK: Navigation policy

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame, let url = navigationAction.request.url {
            // Single-sign-on providers are allowed in pop-ups, and in the main frame only while the user is
            // signing in (the window is visible); never during playback.
            let allowSSO = webView !== self.webView || (signInActive && window.isVisible)
            if !currentService.allowsNavigation(to: url, inSignInPopup: allowSSO) {
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    // MARK: Sign-in pop-ups

    /// Pop-ups exist only for sign-in: the helper's window is hidden during normal playback, so a background
    /// page can never open one. The child window shares the helper's cookies and is held to the allow-list
    /// plus the SSO providers.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard window.isVisible, popups.count < 2 else { return nil }
        if let url = navigationAction.request.url, !currentService.allowsNavigation(to: url, inSignInPopup: true) {
            return nil
        }
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        let popupWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        popupWindow.title = "Sign in — \(currentService.displayName)"
        popupWindow.contentView = popup
        popupWindow.isReleasedWhenClosed = false
        popupWindow.delegate = self
        popupWindow.level = .floating
        popupWindow.center()
        popupWindow.makeKeyAndOrderFront(nil)
        popups[ObjectIdentifier(popup)] = (popup, popupWindow)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        closePopup(webView)
    }

    private func closePopup(_ popup: WKWebView) {
        guard let entry = popups.removeValue(forKey: ObjectIdentifier(popup)) else { return }
        entry.window.delegate = nil
        entry.webView.stopLoading()
        entry.window.close()
    }

    private func closeAllPopups() {
        for entry in Array(popups.values) { closePopup(entry.webView) }
    }

    /// The user closed a pop-up window by hand.
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow,
              let key = popups.first(where: { $0.value.window === closing })?.key,
              let entry = popups.removeValue(forKey: key) else { return }
        entry.webView.stopLoading()
    }

    // MARK: IPC

    private func connectToStudio() {
        let deck = self.deck
        let client = DeckIPCClient(socketPath: deck.socketPath) { [weak self] command in
            Task { @MainActor [weak self] in
                self?.handle(command)
            }
        }
        ipcClient = client

        Task { @MainActor [weak self] in
            guard let self else { return }
            let connected = await client.connectWithRetry(maxAttempts: 60, delayMs: 250)
            guard connected else {
                // No studio to talk to: never linger as an invisible player.
                exit(0)
            }
            self.hasConnectedToStudio = true
            client.send(.ready(
                deck: deck,
                pid: ProcessInfo.processInfo.processIdentifier
            ))
            self.startProcessTimer()
            self.checkAudioProcesses()
        }
    }

    private func startProcessTimer() {
        processTimer?.invalidate()
        processTimer = Timer.scheduledTimer(
            timeInterval: 1.5,
            target: self,
            selector: #selector(checkAudioProcesses),
            userInfo: nil,
            repeats: true
        )
    }

    // MARK: Lifetime: never outlive the studio

    private var parentWatcher: DispatchSourceProcess?
    private var hasConnectedToStudio = false
    private var disconnectedSince: Date?

    /// Exits immediately (stopping playback) when the Lyra app process ends for
    /// any reason, including a crash or force-quit.
    func watchParent(_ parentPID: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: parentPID, eventMask: .exit, queue: .main)
        source.setEventHandler { exit(0) }
        source.resume()
        parentWatcher = source
        // Covers the race where the parent died before the watcher was armed.
        if getppid() != parentPID { exit(0) }
    }

    /// Called from the playback poll: quit if re-parented or if the studio's
    /// IPC connection has been gone for a few seconds.
    private func enforceLifetime() {
        if getppid() == 1 { exit(0) }
        guard hasConnectedToStudio, let client = ipcClient else { return }
        if client.isConnected {
            disconnectedSince = nil
        } else if let since = disconnectedSince {
            if Date().timeIntervalSince(since) > 3 { exit(0) }
        } else {
            disconnectedSince = Date()
        }
    }

    private func startPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(
            timeInterval: 0.12,
            target: self,
            selector: #selector(pollPlaybackState),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func checkAudioProcesses() {
        let pids = ProcessTree.descendantPIDs(
            of: ProcessInfo.processInfo.processIdentifier
        )
        guard pids != lastPIDs else { return }
        lastPIDs = pids
        ipcClient?.send(.audioProcessesChanged(deck: deck, pids: pids))
    }

    // MARK: Playback polling

    @objc private func pollPlaybackState() {
        enforceLifetime()
        if currentService == .youtubeMusic {
            pollYouTubeState()
        } else {
            pollStreamState()
        }
    }

    private var endHoldScript: String {
        #if DEBUG || LYRA_DEV_HOOKS
        // LYRA_QA_RUN_ON=1: the end of every song is missed, so that YouTube Music goes on to one of its own.
        if ProcessInfo.processInfo.environment["LYRA_QA_RUN_ON"] != nil { return "" }
        #endif
        return youTube.endHoldScript
    }

    /// The shipped YouTube Music poll. Unchanged except that the element lookup tries YouTube's own
    /// selectors before the tracker, and the event carries the service.
    private func pollYouTubeState() {
        guard isOnSongPage else {
            if !isSongPageMissing, !webView.isLoading { songPageFailed() }   // it came to nothing
            if !pendingAutoPlay { guardCue() }   // however long the page takes, it must not start by itself
            return
        }
        let token = loadToken
        let script = """
        (() => {
          \(endHoldScript)
          const mp = document.getElementById('movie_player');
          const v = document.querySelector('#movie_player video, video.html5-main-video, video')
            || (window.__lyraActiveMedia && window.__lyraActiveMedia());
          const el = v || document.querySelector('video, audio');
          const isPlaying = (mp && typeof mp.getPlayerState === 'function')
            ? (mp.getPlayerState() === 1)
            : (el ? (!el.paused && !el.ended) : false);
          // The site's own bar stays empty now and then: the player knows the song as well.
          const song = (() => { try { return mp.getPlayerResponse().videoDetails || {}; } catch (_) { return {}; } })();
          const titleEl = document.querySelector(
            'ytmusic-player-bar .title, ytmusic-player-bar .title.ytmusic-player-bar, .title.ytmusic-player-bar'
          );
          const artistEl = document.querySelector(
            'ytmusic-player-bar .byline a, ytmusic-player-bar .byline, .byline.ytmusic-player-bar a'
          );
          const artworkEl = document.querySelector(
            'ytmusic-player-bar img#song-image, ytmusic-player-bar .image img, ytmusic-player-bar img'
          );
          let videoID = null;
          try { videoID = new URL(window.location.href).searchParams.get('v'); } catch (e) {}
          let title = titleEl && titleEl.textContent ? titleEl.textContent.trim() : '';
          if (!title && videoID && document.title) {   // without a song it is some other page's title
            title = document.title.replace(/ [-|] YouTube Music$/, '').trim();
            if (title === 'YouTube Music') title = '';
          }
          return {
            paused: !isPlaying,
            currentTime: el && isFinite(el.currentTime) ? el.currentTime : 0,
            // A cued (paused) load leaves the <video> without media, so fall back to the
            // player API, which knows the duration from the track's metadata.
            duration: (el && isFinite(el.duration) && el.duration > 0) ? el.duration
              : ((mp && typeof mp.getDuration === 'function' && isFinite(mp.getDuration())) ? mp.getDuration() : 0),
            playbackRate: el && isFinite(el.playbackRate) ? el.playbackRate : 1,
            title: title,
            artist: artistEl && artistEl.textContent ? artistEl.textContent.trim() : '',
            songTitle: song.videoId === videoID ? song.title || '' : '',
            songArtist: song.videoId === videoID ? song.author || '' : '',
            artworkURL: artworkEl ? (artworkEl.src || null) : null,
            videoID: videoID,
            // YouTube marks its player while an ad plays; the media element's time is then the ad's, not the song's.
            ad: !!(mp && mp.classList && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting'))),
            adDue: \(WaitingAdvertScripts.isDue),
            // Whether YouTube plays this song at all ("OK", "ERROR", "LOGIN_REQUIRED", …), empty while the page opens.
            playability: (() => { try { return (mp.getPlayerResponse().playabilityStatus || {}).status || ''; } catch (_) { return ''; } })(),
            // The player's own state says nothing about an advert.
            adRuns: !!(el && !el.paused && !el.ended)
          };
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.currentService == .youtubeMusic, token == self.loadToken,
                      let info = result as? [String: Any] else { return }
                let paused = (info["paused"] as? Bool) ?? true
                let currentTime = (info["currentTime"] as? NSNumber)?.doubleValue ?? 0
                let duration = (info["duration"] as? NSNumber)?.doubleValue ?? 0
                let playbackRate = (info["playbackRate"] as? NSNumber)?.doubleValue ?? 1
                let isAd = (info["ad"] as? Bool) ?? false
                let isAdDue = (info["adDue"] as? Bool) ?? false
                self.showsAdvert = isAd || isAdDue
                // An ad plays at its own rate: Lyra's rate (a pre-scan's 2x, a beat-matched 1.02) is put back once the
                // song resumes (the page resets the rate then, and the 'ratechange' hook or this poll re-applies it).
                if !isAd, let want = self.desiredPlaybackRate, abs(playbackRate - want) > 1e-4 {
                    self.handle(.setPlaybackRate(want))
                }
                self.reapplyKeyLockIfNeeded()
                func name(_ shown: String, _ known: String) -> String {
                    // An advert puts its own words there ("Video will play after ad").
                    let text = isAd ? "" : (info[shown] as? String) ?? ""
                    return text.isEmpty ? (info[known] as? String) ?? "" : text
                }
                let title = name("title", "songTitle")
                let artist = name("artist", "songArtist")
                let artworkURL = isAd ? nil : info["artworkURL"] as? String
                let videoID = info["videoID"] as? String

                if duration > 0 { self.failedOpenings = 0 }
                if self.youtubeExpectedVideoID != nil,
                   let code = self.refusal.look(playability: (info["playability"] as? String) ?? "",
                                                isElsewhere: duration <= 0 && !self.isOnPlayerPage(of: .youtubeMusic),
                                                hasLength: duration > 0, now: ProcessInfo.processInfo.systemUptime) {
                    guard code != SongRefusal.unreachable else {
                        self.refusal = SongRefusal()
                        self.songPageFailed()
                        return
                    }
                    self.songDoesNotComeOn(code)
                }

                // Backstop for YouTube's autoplay: the page moved on to another song by itself right after the
                // loaded one ended. Pause it; the deck stays on its finished song.
                if let expected = self.youtubeExpectedVideoID, let videoID, !videoID.isEmpty, videoID != expected,
                   Date() >= self.cuePauseGuardUntil {
                    let endedJustBefore = self.youtubeLastDuration > 0
                        && self.youtubeLastTime >= self.youtubeLastDuration - 4
                    if endedJustBefore {
                        if !paused { self.webView.evaluateJavaScript(self.youTube.pauseScript, completionHandler: nil) }
                        self.pageLeftSong(expected)
                        return
                    }
                    // Not at an end: YouTube swapped in its own ID for the same song (song vs. video); adopt it.
                    self.youtubeExpectedVideoID = videoID
                }
                // During an ad the element's time and duration are the ad's. Report the song's last time instead, so
                // the app sees song time stand still (the live learners and a silent pre-scan wait, keeping their
                // song-time mapping) rather than a jump to the ad's 0:00.
                if videoID == self.youtubeExpectedVideoID, !isAd {
                    self.hasPageLeftSong = false
                    self.youtubeLastTime = currentTime
                    if duration > 0 { self.youtubeLastDuration = duration }
                }

                var reportedPaused = paused
                var reportedTime = isAd ? self.youtubeLastTime : currentTime
                // A pre-roll ad (before the song's own length is known) reports no length rather than the ad's: a 30 s
                // ad must not pass for a 30 s song (the pre-scan's start check, the AI DJ's end rule).
                var reportedDuration = isAd ? max(0, self.youtubeLastDuration) : duration
                // The rate Lyra asked for, not the ad's, so the app does not keep re-sending it during the ad.
                let reportedRate = isAd ? (self.desiredPlaybackRate ?? playbackRate) : playbackRate

                // Cue-on-load guard: keep track silent & paused at pendingStartSeconds
                // until an explicit .play command arrives.
                let isWaiting = !self.pendingAutoPlay && Date() < self.cuePauseGuardUntil
                // A page that takes its time must not start by itself once the guard's few seconds are over.
                if isWaiting, duration <= 0 || !paused { self.guardCue() }
                let isStill = isAd ? !((info["adRuns"] as? Bool) ?? false) : paused
                if isWaiting, self.waitsForAdvert(isAd: isAd, isAdDue: isAdDue, isPaused: isStill, time: currentTime) {
                    // The song has no length for the app until it stands ready.
                    reportedPaused = true
                    reportedTime = self.pendingStartSeconds
                    reportedDuration = 0
                } else if var seek = self.seekWhenOn, !self.showsAdvert, duration > 0 {
                    // The song is on now: it goes where the deck was moved to meanwhile.
                    if let place = seek.look(time: currentTime, duration: duration, isReady: isWaiting || !paused,
                                             now: ProcessInfo.processInfo.systemUptime) {
                        self.evaluate(self.youTube.seekScript(seconds: place))
                        reportedTime = place
                        reportedDuration = 0   // what is heard now is not that place yet: nobody may learn from it
                    }
                    self.seekWhenOn = seek.isDone ? nil : seek
                    self.hasAppliedInitialSeek = true
                    if isWaiting {
                        if !paused { self.enforceCuePausedState() }
                        reportedPaused = true
                    }
                } else if isWaiting {
                    let target = self.pendingStartSeconds > 0 && duration > 0
                        ? min(self.pendingStartSeconds, max(0, duration - 1.0))
                        : self.pendingStartSeconds
                    let needsSeek = self.pendingStartSeconds > 0
                        && !self.hasAppliedInitialSeek
                        && (duration <= 0 || abs(currentTime - target) > 0.8)
                    if !paused || needsSeek {
                        self.enforceCuePausedState()
                    }
                    if !needsSeek && duration > 0 {
                        self.hasAppliedInitialSeek = true
                    }
                    reportedPaused = true
                    if self.pendingStartSeconds > 0 && needsSeek {
                        reportedTime = target
                    }
                }
                if self.refusal.isRefused { reportedDuration = 0 }   // nobody may take it for ready
                #if DEBUG || LYRA_DEV_HOOKS
                self.logPage("\(videoID ?? "-") \(title.prefix(20))|\(artist.prefix(40))| \(isAd ? "advert" : isAdDue ? "advert due" : "song") of \(Int(duration)) s, "
                    + "\(paused ? "stands" : "runs"), told: \(reportedPaused ? "waits" : "plays") of \(Int(reportedDuration)) s",
                             time: currentTime, told: reportedTime)
                #endif

                // Avoid spamming identical idle polls while keeping playing
                // decks responsive (currentTime advances, so those differ).
                let signature = "\(reportedPaused)|\(reportedTime)|\(reportedDuration)|\(reportedRate)|\(title)|\(artist)|\(artworkURL ?? "")|\(videoID ?? "")"
                guard signature != self.lastPlaybackSignature else { return }
                self.lastPlaybackSignature = signature

                self.ipcClient?.send(.playbackState(
                    deck: self.deck,
                    isPlaying: !reportedPaused,
                    currentTime: reportedTime,
                    duration: reportedDuration,
                    playbackRate: reportedRate,
                    title: title,
                    artist: artist,
                    artworkURL: (artworkURL?.isEmpty == true) ? nil : artworkURL,
                    videoID: (videoID?.isEmpty == true) ? nil : videoID,
                    service: .youtubeMusic
                ))
            }
        }
    }

    #if DEBUG || LYRA_DEV_HOOKS
    /// LYRA_QA_PAGE_LOG=1: what the page does and what the app is told of it, at every change and every five seconds; with
    /// it whether each of its players can be heard at all.
    private func logPage(_ line: String, time: Double, told: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        guard ProcessInfo.processInfo.environment["LYRA_QA_PAGE_LOG"] != nil,
              line != pageLogged.line || now - pageLogged.at > 5 else { return }
        pageLogged = (line, now)
        let head = String(format: "[page %@] %.2f at %.2f (told %.2f) ", deck.rawValue, now, time, told) + line
        webView.evaluateJavaScript("""
        (() => { const own = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
          return [...document.querySelectorAll('video, audio')].map((el) => (own.get.call(el) || el.volume === 0 ? 'silent' : 'heard')
            + (el.paused ? '' : ' and running')).join(', '); })()
        """) { result, _ in
            FileHandle.standardError.write(Data("\(head); players: \(result as? String ?? "?")\n".utf8))
        }
    }

    private var pageLogged = (line: "", at: 0.0)

    /// LYRA_QA_PAGE_LOG=1: which process draws this deck's page, for tests that end it as a crash would.
    private func logPageProcess() {
        let key = "_webProcessIdentifier"
        guard ProcessInfo.processInfo.environment["LYRA_QA_PAGE_LOG"] != nil, webView.responds(to: Selector((key))),
              let number = webView.value(forKey: key) as? Int else { return }
        FileHandle.standardError.write(Data("[page \(deck.rawValue)] process \(number)\n".utf8))
    }
    #endif

    private func guardCue() {
        cuePauseGuardUntil = max(cuePauseGuardUntil, Date().addingTimeInterval(4.5))
    }

    /// Lets the advert before a waiting song run out in silence (`WaitingAdvert`). True until the song stands ready.
    private func waitsForAdvert(isAd: Bool, isAdDue: Bool, isPaused: Bool, time: Double) -> Bool {
        switch advert.look(isAd: isAd, isAdDue: isAdDue, isPaused: isPaused, time: time, start: pendingStartSeconds,
                           now: ProcessInfo.processInfo.systemUptime) {
        case .none:
            return false
        case .play:
            evaluate(WaitingAdvertScripts.play)
        case .wait:
            evaluate(WaitingAdvertScripts.staySilent)
        case .hold:
            evaluate(WaitingAdvertScripts.hold(at: pendingStartSeconds))
        case .release:
            evaluate(WaitingAdvertScripts.release)
            hasAppliedInitialSeek = true
            seekWhenOn = nil
        }
        guardCue()
        return true
    }

    /// The deck starts, or gets another song: an advert that still runs is heard, as on the site.
    private func endAdvert() {
        guard advert.isRunning else { return }
        advert.end()
        evaluate(WaitingAdvertScripts.release)
    }

    /// Position, duration, rate, volume and paused state of the active media element (any non-YouTube service).
    private static let streamProbeJS = """
    (() => {
      const v = window.__lyraActiveMedia && window.__lyraActiveMedia();
      if (!v) return { has: false };
      return {
        has: true,
        paused: !!(v.paused || v.ended),
        currentTime: isFinite(v.currentTime) ? v.currentTime : 0,
        duration: (isFinite(v.duration) && v.duration > 0) ? v.duration : 0,
        playbackRate: isFinite(v.playbackRate) ? v.playbackRate : 1,
        volume: isFinite(v.volume) ? v.volume : 1
      };
    })()
    """

    /// Poll for a non-YouTube service: transport state from the media element, title/artist/artwork from the
    /// adapter's metadata script (Media Session first), refreshed about once a second.
    private func pollStreamState() {
        let service = currentService
        let token = loadToken
        // While a service switch is still navigating, the web view shows the previous service's page:
        // its media element and Media Session belong to the old track and must not be reported as this one.
        // WKWebView's url already names the new page while the old document is still shown, so also wait
        // for the navigation to finish (streamPostLoadPending clears in handleStreamDidFinish).
        guard isOnPlayerPage(of: service), !streamPostLoadPending else { return }
        refreshStreamMetadataIfNeeded()
        webView.evaluateJavaScript(Self.streamProbeJS) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, token == self.loadToken, service == self.currentService,
                      let info = result as? [String: Any] else { return }
                let has = (info["has"] as? Bool) ?? false
                let paused = has ? ((info["paused"] as? Bool) ?? true) : true
                let currentTime = (info["currentTime"] as? NSNumber)?.doubleValue ?? 0
                let mediaDuration = (info["duration"] as? NSNumber)?.doubleValue ?? 0
                let playbackRate = has ? ((info["playbackRate"] as? NSNumber)?.doubleValue ?? 1) : (self.desiredPlaybackRate ?? 1)
                let volume = (info["volume"] as? NSNumber)?.doubleValue ?? 1
                // Cued loads have no media duration yet: fall back to the page's metadata.
                let duration = mediaDuration > 0 ? mediaDuration : self.streamMeta.duration

                if has {
                    if let want = self.desiredPlaybackRate, abs(playbackRate - want) > 1e-4 {
                        self.handle(.setPlaybackRate(want))
                    }
                    self.reapplyKeyLockIfNeeded()
                    // Keep the page's own volume where Lyra wants it (1.0: the mixer sets the level).
                    if abs(volume - self.streamVolume) > 0.01, Date().timeIntervalSince(self.lastVolumeEnforce) > 0.5 {
                        self.lastVolumeEnforce = Date()
                        self.applyStreamVolume()
                    }
                }

                var reportedPaused = paused
                var reportedTime = currentTime

                // Generic cue guard (same idea as YouTube's): within the guard window after a non-autoplay
                // load, anything that starts playing is paused again until an explicit .play arrives.
                if self.loadedTrackID != nil, !self.pendingAutoPlay, Date() < self.cuePauseGuardUntil {
                    if has && !paused {
                        self.evaluate(ServiceAdapters.adapter(for: service).pauseScript)
                    }
                    reportedPaused = true
                    if self.pendingStartSeconds > 0 && !self.hasAppliedInitialSeek {
                        reportedTime = duration > 0
                            ? min(self.pendingStartSeconds, max(0, duration - 1.0))
                            : self.pendingStartSeconds
                    }
                }

                let title = self.streamMeta.title
                let artist = self.streamMeta.artist
                let artworkURL = self.streamMeta.artworkURL
                let trackID = self.loadedTrackID
                let signature = "\(reportedPaused)|\(reportedTime)|\(duration)|\(playbackRate)|\(title)|\(artist)|\(artworkURL ?? "")|\(trackID ?? "")|\(service.rawValue)"
                guard signature != self.lastPlaybackSignature else { return }
                self.lastPlaybackSignature = signature

                self.ipcClient?.send(.playbackState(
                    deck: self.deck,
                    isPlaying: !reportedPaused,
                    currentTime: reportedTime,
                    duration: duration,
                    playbackRate: playbackRate,
                    title: title,
                    artist: artist,
                    artworkURL: artworkURL,
                    videoID: trackID,
                    service: service
                ))
            }
        }
    }

    private func refreshStreamMetadataIfNeeded() {
        guard !metaInFlight, Date().timeIntervalSince(lastMetaFetch) >= 1.0 else { return }
        metaInFlight = true
        lastMetaFetch = Date()
        let token = loadToken
        webView.evaluateJavaScript(ServiceAdapters.adapter(for: currentService).metadataScript) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.metaInFlight = false
                guard token == self.loadToken, let meta = Self.parseMetadata(result) else { return }
                self.streamMeta = meta
            }
        }
    }

    /// Parses an adapter metadata result (a JSON string or an object) into bounded plain strings.
    private static func parseMetadata(_ value: Any?) -> StreamMetadata? {
        let dictionary: [String: Any]?
        if let text = value as? String, let data = text.data(using: .utf8) {
            dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        } else {
            dictionary = value as? [String: Any]
        }
        guard let dictionary else { return nil }
        func clean(_ any: Any?) -> String {
            guard let text = any as? String else { return "" }
            return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        }
        var meta = StreamMetadata()
        meta.title = clean(dictionary["title"])
        meta.artist = clean(dictionary["artist"])
        if let art = dictionary["artworkURL"] as? String, let url = URL(string: art), url.scheme == "https" {
            meta.artworkURL = art
        }
        if let duration = (dictionary["duration"] as? NSNumber)?.doubleValue, duration.isFinite, duration > 0 {
            meta.duration = duration
        }
        return meta
    }

    // MARK: Commands

    func handle(_ command: AgentCommand) {
        switch command {
        case .loadYouTube(let videoID, let url, let autoPlay, let startSeconds):
            // The existing YouTube path, unchanged, apart from making YouTube the current service first.
            switchService(.youtubeMusic)
            loadedTrackID = nil
            signInActive = false
            loadToken &+= 1
            desiredPlaybackRate = nil
            pendingAutoPlay = autoPlay
            pendingStartSeconds = max(0, startSeconds)
            hasAppliedInitialSeek = false
            cuePauseGuardUntil = autoPlay ? .distantPast : Date().addingTimeInterval(4.5)
            youtubeExpectedVideoID = Self.isValidVideoID(videoID) ? videoID : nil
            youtubeLastTime = 0
            youtubeLastDuration = 0
            hasPageLeftSong = false
            advert = WaitingAdvert()
            showsAdvert = false
            seekWhenOn = nil
            refusal = SongRefusal()
            forgetSongPage()

            let target: URL?
            if Self.isValidVideoID(videoID) {
                let base = "https://music.youtube.com/watch?v=\(videoID)"
                let withOffset = pendingStartSeconds > 0 ? "\(base)&t=\(Int(pendingStartSeconds.rounded()))s" : base
                target = URL(string: withOffset)
            } else if let candidate = URL(string: url), StreamingService.youtubeMusic.allowsNavigation(to: candidate) {
                target = candidate
            } else {
                target = nil
            }
            if let target { openSongPage(target) }

        case .play:
            performPlay()

        case .pause:
            performPause()

        case .togglePlayPause:
            let checkScript: String
            if currentService == .youtubeMusic {
                checkScript = """
                (() => {
                  const mp = document.getElementById('movie_player');
                  const v = document.querySelector('#movie_player video, video.html5-main-video, video');
                  if (mp && typeof mp.getPlayerState === 'function') {
                    return mp.getPlayerState() === 1;
                  }
                  return v ? (!v.paused && !v.ended) : false;
                })()
                """
            } else {
                checkScript = """
                (() => {
                  const v = window.__lyraActiveMedia && window.__lyraActiveMedia();
                  return v ? (!v.paused && !v.ended) : false;
                })()
                """
            }
            webView.evaluateJavaScript(checkScript) { [weak self] result, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let isCurrentlyPlaying = (result as? Bool) ?? false
                    if isCurrentlyPlaying {
                        self.performPause()
                    } else {
                        self.performPlay()
                    }
                }
            }

        case .loadTrack(let service, let trackID, let autoPlay, let startSeconds):
            guard service.isValidTrackID(trackID) else {
                sendError("load:\(service.rawValue):invalid-track-id")
                return
            }
            if service == .youtubeMusic {
                // Route through the existing, proven YouTube load path.
                handle(.loadYouTube(videoID: trackID, url: "https://music.youtube.com/watch?v=\(trackID)",
                                    autoPlay: autoPlay, startSeconds: startSeconds))
            } else {
                loadStream(service: service, trackID: trackID, autoPlay: autoPlay, startSeconds: startSeconds)
            }

        case .syncSession(let service, let cookies, let storage):
            syncCookies(SessionSync.filterCookies(cookies, for: service))
            storageScripts[service] = SessionSync.storageInjectionScripts(for: service, storage: storage)
            installUserScripts()
            if service == .youtubeMusic { reopenWhenAnswered() }

        case .signIn(let service):
            beginSignIn(service)

        case .seek(let seconds):
            guard seconds.isFinite else { return }
            if currentService == .youtubeMusic, hasPageLeftSong {
                bringSongBack(at: seconds)
                return
            }
            if currentService == .youtubeMusic, !isOnSongPage || advert.isRunning || showsAdvert {
                // Not into the page before it, and not into an advert: the song goes there once it is on.
                pendingStartSeconds = max(0, seconds)
                seekWhenOn = WaitingSeek(to: pendingStartSeconds)
                youtubeLastTime = pendingStartSeconds
                scheduleImmediateStatePoll()
                return
            }
            if currentService != .youtubeMusic, streamPostLoadPending {
                pendingStartSeconds = max(0, seconds)   // nor into the page before it: the song starts there
                hasAppliedInitialSeek = false
                return
            }
            hasAppliedInitialSeek = true
            seekWhenOn = nil
            if currentService == .youtubeMusic {
                evaluate(youTube.seekScript(seconds: seconds))
            } else {
                evaluate(ServiceAdapters.adapter(for: currentService).seekScript(seconds: seconds))
            }
            // Always report where the seek landed, even when nothing else changed (the app may be waiting for exactly
            // that report, e.g. a silent pre-scan restoring the cue, and reports otherwise go out only on a change).
            scheduleImmediateStatePoll()

        case .setPlaybackRate(let rate):
            guard rate.isFinite, rate > 0 else { return }
            desiredPlaybackRate = rate
            // The player puts the media element's rate back to its own (1.0) on play, buffering and
            // state syncs. Remember the wanted rate in the page and re-apply it on every 'ratechange'
            // (the poll re-checks too, in case the element was swapped).
            evaluate("""
            (() => {
              window.__lyraRate = \(rate);
              const v = \(mediaLookupJS);
              if (!v) return;
              // A YouTube ad keeps its own rate (Lyra's rate comes back with the song).
              const inAd = () => {
                const mp = document.getElementById('movie_player');
                return !!(mp && mp.classList && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting')));
              };
              if (!v.__lyraRateHook) {
                v.__lyraRateHook = true;
                v.addEventListener('ratechange', () => {
                  const want = window.__lyraRate;
                  if (want && !inAd() && Math.abs(v.playbackRate - want) > 1e-4) { v.playbackRate = want; }
                  \(Self.keyLockAssertJS)
                });
              }
              if (!inAd() && Math.abs(v.playbackRate - \(rate)) > 1e-4) { v.playbackRate = \(rate); }
            })();
            """)

        case .setKeyLock(let on):
            desiredKeyLock = on
            applyKeyLock(on)

        case .setVolume(let volume):
            guard volume.isFinite else { return }
            let clamped = min(1, max(0, volume))
            streamVolume = clamped
            evaluate("(() => { const v=\(mediaLookupJS); if(v){v.volume=\(clamped);} })();")

        case .syncCookies(let cookies):
            // The legacy command carries YouTube/Google cookies only.
            syncCookies(SessionSync.filterCookies(cookies, for: .youtubeMusic))
            reopenWhenAnswered()

        case .requestState:
            lastPlaybackSignature = ""
            lastMetaFetch = .distantPast
            pollPlaybackState()

        case .showWindow(let show):
            if show {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                signInActive = false
                closeAllPopups()
                window.level = .normal
                window.orderOut(nil)
            }

        case .pulseAudioHandshake(let durationMs):
            pulseWebAudioHandshake(durationMs: durationMs)

        case .shutdown:
            processTimer?.invalidate()
            playbackTimer?.invalidate()
            ipcClient?.disconnect()
            endActivityToken()
            NSApp.terminate(nil)
        }
    }

    // MARK: The song's page

    /// The page that answers is the one of the deck's song.
    private var isOnSongPage: Bool { songPage == nil || (hasSongPageArrived && !isSongPageMissing) }

    private func forgetSongPage() {
        songPage = nil
        songNavigation = nil
        pendingStreamNavigation = nil
        streamPostLoadPending = false
        isSongPageMissing = false
        songPageWaitsForUser = false
        failedOpenings = 0
    }

    private func openSongPage(_ url: URL) {
        silencePage()
        songPage = url
        hasSongPageArrived = false
        isSongPageMissing = false
        songPageWaitsForUser = false
        #if DEBUG || LYRA_DEV_HOOKS
        // LYRA_QA_SONG_PAGES="<address> <address>": the first songs open these pages instead.
        let page = Self.testPages.isEmpty ? url : Self.testPages.removeFirst()
        #else
        let page = url
        #endif
        let navigation = webView.load(URLRequest(url: page))
        songNavigation = navigation
        if currentService != .youtubeMusic {
            pendingStreamNavigation = navigation
            streamPostLoadPending = true
        }
        let token = loadToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, token == self.loadToken, self.songNavigation === navigation, !self.isSongPageMissing else { return }
            if !self.hasSongPageArrived {
                // The connection hangs. The page may still come.
                if self.failedOpenings == 0 { self.songDoesNotComeOn(SongRefusal.unreachable) }
            } else if self.streamPostLoadPending {
                // It never reached the player, for example because the site went on to a login page.
                self.streamPostLoadPending = false
                self.sendError("adapter:\(self.currentService.rawValue):off-player")
            }
        }
    }

    /// The song before it does not play on until its page is there, nor if that page never comes.
    private func silencePage() {
        let site = StreamingService.allCases.first { isOnPlayerPage(of: $0) } ?? currentService
        evaluate(ServiceAdapters.adapter(for: site).pauseScript)
    }

    #if DEBUG || LYRA_DEV_HOOKS
    private static var testPages = (ProcessInfo.processInfo.environment["LYRA_QA_SONG_PAGES"] ?? "")
        .split(separator: " ").compactMap { URL(string: String($0)) }
    #endif

    /// A page did not open. One that only made room for the next one is no failure.
    private func pageFailed(_ navigation: WKNavigation?, _ error: Error) {
        let code = (error as NSError).code
        guard code != NSURLErrorCancelled else { return }
        guard let navigation, navigation === songNavigation else {
            sendError(error.localizedDescription)
            return
        }
        guard code == 102 else {
            songPageFailed()
            return
        }
        // It went on to a page the helper doesn't open: the site wants something first.
        isSongPageMissing = true
        songPageWaitsForUser = true
        songDoesNotComeOn(SongRefusal.elsewhere)
    }

    /// Tells the app why. The deck offers Play again, so a song that comes on after all waits for it.
    private func songDoesNotComeOn(_ code: String) {
        pendingAutoPlay = false
        guardCue()
        sendError("adapter:\(currentService.rawValue):\(code)")
    }

    /// The song's page did not open, its player never came, or it keeps crashing: the app is told once, and it is tried
    /// again until it opens or the deck gets another song.
    private func songPageFailed(_ code: String = SongRefusal.unreachable) {
        guard let songPage else { return }
        isSongPageMissing = true
        failedOpenings += 1
        if failedOpenings == 1 { songDoesNotComeOn(code) }
        let token = loadToken, wait = code == SongRefusal.crashing ? 20 : min(20, 3 * failedOpenings)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, token == self.loadToken, self.isSongPageMissing else { return }
            self.openSongPage(songPage)
        }
    }

    /// The user signed in, or answered what the site asked, on its page in the song list: a song that waited for that is
    /// opened again.
    private func reopenWhenAnswered() {
        guard currentService == .youtubeMusic, refusal.waitsForUser || songPageWaitsForUser, let songPage else { return }
        let token = loadToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))   // the cookies are being stored
            guard let self, token == self.loadToken, self.refusal.waitsForUser || self.songPageWaitsForUser else { return }
            self.refusal = SongRefusal()
            self.openSongPage(songPage)
        }
    }

    // MARK: Non-YouTube loads

    /// Loads `trackID` of a non-YouTube service through its adapter, switching the helper to that service
    /// first. The cue guard keeps a non-autoplay load paused; startSeconds is applied once media has a duration.
    private func loadStream(service: StreamingService, trackID: String, autoPlay: Bool, startSeconds: Double) {
        let adapter = ServiceAdapters.adapter(for: service)
        let start = startSeconds.isFinite ? max(0, startSeconds) : 0
        let onService = currentService == service && isOnPlayerPage(of: service)

        switchService(service)
        desiredPlaybackRate = nil
        advert = WaitingAdvert()
        pendingAutoPlay = autoPlay
        pendingStartSeconds = start
        hasAppliedInitialSeek = start <= 0
        streamSeeksIssued = 0
        streamVolume = 1.0
        cuePauseGuardUntil = autoPlay ? .distantPast : Date().addingTimeInterval(4.0)
        loadedTrackID = trackID
        streamMeta = StreamMetadata()
        lastMetaFetch = .distantPast
        lastPlaybackSignature = ""
        signInActive = false
        loadToken &+= 1
        forgetSongPage()

        switch adapter.loadPlan(trackID: trackID, autoPlay: autoPlay, startSeconds: start, pageIsOnService: onService) {
        case .navigate(let url, _):
            guard service.allowsNavigation(to: url) else {
                sendError("load:\(service.rawValue):blocked-url")
                return
            }
            openSongPage(url)
        case .script(let script):
            evaluate(script)
            beginStreamPostLoad()
        }
    }

    /// Runs when a non-YouTube navigation finishes on the service's player origin.
    private func handleStreamDidFinish(_ navigation: WKNavigation?) {
        // Only the load's own navigation counts: a late didFinish of the page being replaced (e.g. the
        // startup YouTube page) already sees the new URL in webView.url, but its document is the old one.
        if let expected = pendingStreamNavigation, navigation !== expected { return }
        guard streamPostLoadPending, isOnPlayerPage(of: currentService) else { return }
        streamPostLoadPending = false
        pendingStreamNavigation = nil
        if let script = afterLoadScript() { evaluate(script) }
        beginStreamPostLoad()
    }

    /// Puts the song on once its page is there: as the deck wants it by now, not as it was when the page was asked for.
    private func afterLoadScript() -> String? {
        guard let loadedTrackID, case .navigate(_, let script) = ServiceAdapters.adapter(for: currentService)
            .loadPlan(trackID: loadedTrackID, autoPlay: pendingAutoPlay, startSeconds: pendingStartSeconds, pageIsOnService: false)
        else { return nil }
        return script
    }

    /// After a non-YouTube load: extend the cue guard, force the player volume, apply startSeconds once the
    /// media has a duration, and see what keeps the song from playing: a missing sign-in about 3 s in, else the
    /// adapter's self-test at 5 s.
    private func beginStreamPostLoad() {
        let token = loadToken
        let service = currentService
        if !pendingAutoPlay {
            cuePauseGuardUntil = max(cuePauseGuardUntil, Date().addingTimeInterval(4.0))
        }
        applyStreamVolume()
        scheduleStreamSeek(token: token, attempt: 0)

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, token == self.loadToken, service == self.currentService else { return }
            if await self.reportsMissingSignIn(service: service) { return }
            try? await Task.sleep(for: .seconds(2))
            guard token == self.loadToken, service == self.currentService else { return }
            self.runSelfTest(service: service, token: token)
        }
    }

    /// Whether nobody is signed in on the service's page; the app is told what that means for the song.
    private func reportsMissingSignIn(service: StreamingService) async -> Bool {
        let script = ServiceAdapters.adapter(for: service).signedOutScript
        guard let code = try? await webView.evaluateJavaScript(script) as? String, !code.isEmpty, service == currentService else { return false }
        sendError("adapter:\(service.rawValue):\(Self.sanitizedCode(code))")
        return true
    }

    private func applyStreamVolume() {
        let volume = min(1, max(0, streamVolume))
        evaluate("""
        (() => { const v = window.__lyraActiveMedia && window.__lyraActiveMedia(); if (v && Math.abs(v.volume - \(volume)) > 0.001) { v.volume = \(volume); } })();
        """)
    }

    private func scheduleStreamSeek(token: Int, attempt: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 500))
            self?.attemptStreamSeek(token: token, attempt: attempt)
        }
    }

    /// Applies `pendingStartSeconds` through the adapter's own seek path once the media element reports a
    /// duration, then verifies the position (up to three seeks; the loop gives up after about 20 s).
    private func attemptStreamSeek(token: Int, attempt: Int) {
        guard token == loadToken, !hasAppliedInitialSeek, attempt < 40 else { return }
        let service = currentService
        let probe = """
        (() => {
          const v = window.__lyraActiveMedia && window.__lyraActiveMedia();
          if (!v) return { duration: 0, currentTime: 0 };
          return { duration: (isFinite(v.duration) && v.duration > 0) ? v.duration : 0,
                   currentTime: isFinite(v.currentTime) ? v.currentTime : 0 };
        })()
        """
        webView.evaluateJavaScript(probe) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, token == self.loadToken, !self.hasAppliedInitialSeek else { return }
                let info = result as? [String: Any]
                let duration = (info?["duration"] as? NSNumber)?.doubleValue ?? 0
                let current = (info?["currentTime"] as? NSNumber)?.doubleValue ?? 0
                guard duration > 0 else {
                    self.scheduleStreamSeek(token: token, attempt: attempt + 1)
                    return
                }
                let target = min(self.pendingStartSeconds, max(0, duration - 1.0))
                // A playing track keeps advancing after the seek, so allow more slack than when cued.
                let tolerance = self.pendingAutoPlay ? 2.0 : 0.8
                if abs(current - target) <= tolerance || self.streamSeeksIssued >= 3 {
                    self.hasAppliedInitialSeek = true
                    return
                }
                self.streamSeeksIssued += 1
                self.evaluate(ServiceAdapters.adapter(for: service).seekScript(seconds: target))
                self.scheduleStreamSeek(token: token, attempt: attempt + 1)
            }
        }
    }

    /// Reports "adapter:<service>:<code>" when the adapter can't find what it needs on the page.
    private func runSelfTest(service: StreamingService, token: Int) {
        webView.evaluateJavaScript(ServiceAdapters.adapter(for: service).selfTestScript) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, token == self.loadToken, service == self.currentService else { return }
                let dictionary: [String: Any]?
                if let text = result as? String, let data = text.data(using: .utf8) {
                    dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                } else {
                    dictionary = result as? [String: Any]
                }
                guard let dictionary else {
                    self.sendError("adapter:\(service.rawValue):self-test-failed")
                    return
                }
                if (dictionary["ok"] as? Bool) == true { return }
                self.sendError("adapter:\(service.rawValue):\(Self.sanitizedCode(dictionary["code"]))")
            }
        }
    }

    /// Error codes cross IPC and reach the UI: keep them short and plain.
    private static func sanitizedCode(_ raw: Any?) -> String {
        guard let text = raw as? String, !text.isEmpty, text.count <= 40 else { return "unknown" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        return text.unicodeScalars.allSatisfy { allowed.contains($0) } ? text : "unknown"
    }

    // MARK: Sign-in

    /// Shows the helper's window on the service's sign-in page (floating, centred) and brings it to the front.
    /// It hides itself again once the page reaches the service's player origin (or, for a service whose
    /// sign-in page lives on the player origin, once the adapter reports a signed-in user).
    private func beginSignIn(_ service: StreamingService) {
        switchService(service)
        // The deck's song gives way to the sign-in page.
        loadedTrackID = nil
        youtubeExpectedVideoID = nil
        forgetSongPage()
        pendingAutoPlay = false
        cuePauseGuardUntil = .distantPast
        loadToken &+= 1
        signInToken &+= 1
        signInActive = true
        webView.load(URLRequest(url: service.signInURL))
        presentSignInWindow()
        // The studio window comes up after the helper: bring the sign-in window back on top.
        let token = signInToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, self.signInActive, token == self.signInToken else { return }
            self.presentSignInWindow()
        }
        if let host = service.signInURL.host, service.isPlayerOrigin(host: host) {
            pollSignedIn(token: token, attempt: 0)
        }
    }

    private func presentSignInWindow() {
        window.setContentSize(NSSize(width: 900, height: 760))
        window.center()
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dismissSignInWindow() {
        signInActive = false
        closeAllPopups()
        window.level = .normal
        window.orderOut(nil)
    }

    /// Called at didFinish: leaving the sign-in flow for the player origin means the user is signed in.
    private func handleSignInProgress() {
        guard signInActive, let url = webView.url, let host = url.host,
              currentService.isPlayerOrigin(host: host) else { return }
        let signIn = currentService.signInURL
        if signIn.host?.lowercased() == host.lowercased() {
            return   // the sign-in page itself lives on the player origin: pollSignedIn decides
        }
        dismissSignInWindow()
    }

    /// For services whose sign-in page is on the player origin (Apple Music): ask the adapter every 2 s
    /// (up to 5 minutes) whether a user is signed in, and hide the window when so.
    private func pollSignedIn(token: Int, attempt: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.checkSignedIn(token: token, attempt: attempt)
        }
    }

    private func checkSignedIn(token: Int, attempt: Int) {
        guard signInActive, token == signInToken, window.isVisible, attempt < 150 else { return }
        let script = ServiceAdapters.adapter(for: currentService).signedInScript
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, self.signInActive, token == self.signInToken else { return }
                if (result as? Bool) == true {
                    self.dismissSignInWindow()
                } else {
                    self.pollSignedIn(token: token, attempt: attempt + 1)
                }
            }
        }
    }

    // MARK: Session sync

    /// Rebuilds the page's user scripts: the media tracker plus one document-start storage restore per
    /// synced origin (each guarded by `location.hostname`, so they are inert on every other site).
    private func installUserScripts() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(Self.mediaTrackerScript)
        for service in StreamingService.allCases {
            let scripts = storageScripts[service] ?? [:]
            for origin in scripts.keys.sorted() {
                guard let source = scripts[origin] else { continue }
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
        }
    }

    private func pulseWebAudioHandshake(durationMs: Int) {
        let clampedMs = max(100, min(5000, durationMs))
        let script = """
        (() => {
          try {
            const AC = window.AudioContext || window.webkitAudioContext;
            if (!AC) return;
            if (!window.__gdHandshakeCtx || window.__gdHandshakeCtx.state === 'closed') {
              window.__gdHandshakeCtx = new AC();
            }
            const ctx = window.__gdHandshakeCtx;
            const firePulse = () => {
              try {
                const osc = ctx.createOscillator();
                const gain = ctx.createGain();
                osc.type = 'sine';
                osc.frequency.value = 20;
                gain.gain.value = 0.0002;
                osc.connect(gain);
                gain.connect(ctx.destination);
                osc.start();
                setTimeout(() => {
                  try { osc.stop(); } catch (_) {}
                  try { osc.disconnect(); } catch (_) {}
                  try { gain.disconnect(); } catch (_) {}
                }, \(clampedMs));
              } catch (_) {}
            };
            if (ctx.state === 'suspended') {
              ctx.resume().then(firePulse).catch(() => {});
            } else {
              firePulse();
            }
          } catch (_) {}
        })();
        """
        evaluate(script)
    }

    private func endActivityToken() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func performPlay() {
        if currentService == .youtubeMusic, hasPageLeftSong { bringSongBack(at: 0) }
        endAdvert()
        pendingAutoPlay = true
        cuePauseGuardUntil = .distantPast
        // Without its page the song can't play yet: it starts when that is there (didFinish).
        if isOnSongPage, !streamPostLoadPending {
            evaluate(currentService == .youtubeMusic ? youTube.playScript : ServiceAdapters.adapter(for: currentService).playScript)
        }
        reportTransport()
    }

    /// The deck's song is over, and YouTube Music went on to one of its own. The app is told that the deck has stopped.
    private func pageLeftSong(_ videoID: String) {
        hasPageLeftSong = true
        let signature = "over|\(videoID)"
        guard signature != lastPlaybackSignature else { return }
        lastPlaybackSignature = signature
        ipcClient?.send(.playbackState(
            deck: deck, isPlaying: false, currentTime: youtubeLastDuration, duration: youtubeLastDuration,
            playbackRate: desiredPlaybackRate ?? 1, title: "", artist: "", artworkURL: nil,
            videoID: videoID, service: .youtubeMusic
        ))
    }

    /// The deck is wanted again after that: its own song is opened once more, at the speed the deck has.
    private func bringSongBack(at seconds: Double) {
        guard let videoID = youtubeExpectedVideoID else { return }
        let rate = desiredPlaybackRate
        handle(.loadYouTube(videoID: videoID, url: "", autoPlay: false, startSeconds: seconds))
        desiredPlaybackRate = rate
    }

    private func enforceCuePausedState() {
        let targetSeconds = pendingStartSeconds
        evaluate("""
        (() => {
          const mp = document.getElementById('movie_player');
          // An advert is left alone (`waitsForAdvert`).
          if (mp && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting'))) return;
          if (mp && typeof mp.pauseVideo === 'function') { mp.pauseVideo(); }
          document.querySelectorAll('video, audio').forEach(el => {
            try { el.pause(); } catch (_) {}
          });
          const v = document.querySelector('#movie_player video, video.html5-main-video, video');
          const desired = \(targetSeconds);
          if (v && desired > 0) {
            const dur = isFinite(v.duration) && v.duration > 0 ? v.duration : 0;
            const target = dur > 0 ? Math.min(desired, Math.max(0, dur - 1)) : desired;
            if (Math.abs(v.currentTime - target) > 0.8) {
              try { v.currentTime = target; } catch (_) {}
            }
          }
        })();
        """)
    }

    private func performPause() {
        pendingAutoPlay = false
        if currentService == .youtubeMusic {
            evaluate(youTube.pauseScript)
        } else {
            evaluate(ServiceAdapters.adapter(for: currentService).pauseScript)
        }
        reportTransport()
    }

    private func scheduleImmediateStatePoll(after milliseconds: Int = 80) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard let self else { return }
            self.lastPlaybackSignature = ""
            self.pollPlaybackState()
        }
    }

    /// What became of Play or Pause is told soon, and once more later: for the first 0.45 s the app shows what its button
    /// asked for, whatever the page says, and a deck that stopped in that time has nothing new to say.
    private func reportTransport() {
        scheduleImmediateStatePoll()
        scheduleImmediateStatePoll(after: 600)
    }

    private func evaluate(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    // MARK: Key lock

    /// Statement run inside a media-element event handler (where `v` is the element): re-asserts the wanted key
    /// lock. A no-op until the app has set one (`window.__lyraKeyLock` is then not a boolean).
    static let keyLockAssertJS = "if (typeof window.__lyraKeyLock === 'boolean') { const kl = window.__lyraKeyLock; "
        + "if (v.preservesPitch !== kl) { v.preservesPitch = kl; } "
        + "if ('webkitPreservesPitch' in v && v.webkitPreservesPitch !== kl) { v.webkitPreservesPitch = kl; } }"

    /// Sets `preservesPitch` (and the prefixed `webkitPreservesPitch`) on the media element now, and hooks the
    /// element's `loadstart`, `loadedmetadata`, `playing` and `ratechange` events so the wanted state survives
    /// a new load or the page's own rate changes. Idempotent.
    func keyLockScript(_ on: Bool) -> String {
        """
        (() => {
          window.__lyraKeyLock = \(on ? "true" : "false");
          const v = \(mediaLookupJS);
          if (!v) return false;
          if (!v.__lyraKeyLockHook) {
            v.__lyraKeyLockHook = true;
            ['loadstart', 'loadedmetadata', 'playing', 'ratechange'].forEach((name) => {
              v.addEventListener(name, () => {
                \(Self.keyLockAssertJS)
              });
            });
          }
          \(Self.keyLockAssertJS)
          return true;
        })();
        """
    }

    private func applyKeyLock(_ on: Bool) {
        lastKeyLockApply = Date()
        evaluate(keyLockScript(on))
    }

    /// Called from the playback polls: the page replaces its media element on a track change, so the wanted key
    /// lock is pushed again (at most once a second) whenever the app has asked for one.
    private func reapplyKeyLockIfNeeded() {
        guard let want = desiredKeyLock, Date().timeIntervalSince(lastKeyLockApply) >= 1.0 else { return }
        applyKeyLock(want)
    }

    /// Copies cookies into this helper's store. Callers pass only cookies already scoped to a service
    /// (`SessionSync.filterCookies`); values are never logged.
    private func syncCookies(_ cookies: [SerializableCookie]) {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for serializable in cookies {
            guard let cookie = serializable.httpCookie else { continue }
            store.setCookie(cookie, completionHandler: nil)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === songNavigation { hasSongPageArrived = true }
        #if DEBUG || LYRA_DEV_HOOKS
        if webView === self.webView { logPageProcess() }
        #endif
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }   // pop-ups manage themselves
        if currentService != .youtubeMusic {
            handleStreamDidFinish(navigation)
            handleSignInProgress()
            return
        }
        defer { handleSignInProgress() }
        // YouTube Music: the existing cue / autoplay logic.
        if pendingAutoPlay {
            if pendingStartSeconds > 0 && !hasAppliedInitialSeek {
                hasAppliedInitialSeek = true
                evaluate("""
                (() => {
                  const v = document.querySelector('#movie_player video, video.html5-main-video, video');
                  const desired = \(pendingStartSeconds);
                  if (v && desired > 0) {
                    const dur = isFinite(v.duration) && v.duration > 0 ? v.duration : 0;
                    const target = dur > 0 ? Math.min(desired, Math.max(0, dur - 1)) : desired;
                    if (Math.abs(v.currentTime - target) > 0.8) { try { v.currentTime = target; } catch (_) {} }
                  }
                })();
                """)
            }
            performPlay()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, self.pendingAutoPlay else { return }
                self.performPlay()
            }
        } else if Date() < cuePauseGuardUntil {
            enforceCuePausedState()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, !self.pendingAutoPlay, Date() < self.cuePauseGuardUntil else { return }
                self.enforceCuePausedState()
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        guard webView === self.webView else { return }
        pageFailed(navigation, error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard webView === self.webView else { return }
        pageFailed(navigation, error)
    }

    /// The page crashed: the deck's song is opened again, where it was.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView, currentService == .youtubeMusic, let songPage else { return }
        pendingStartSeconds = youtubeLastTime
        seekWhenOn = WaitingSeek(to: youtubeLastTime)
        advert = WaitingAdvert()
        showsAdvert = false
        refusal = SongRefusal()
        guard pageCrashes.crashed(now: ProcessInfo.processInfo.systemUptime) else {
            songPageFailed(SongRefusal.crashing)
            return
        }
        if !pendingAutoPlay { guardCue() }
        openSongPage(songPage)
    }

    // MARK: NSApplicationDelegate

    func applicationWillTerminate(_ notification: Notification) {
        processTimer?.invalidate()
        playbackTimer?.invalidate()
        ipcClient?.disconnect()
        endActivityToken()
    }
}

// MARK: - Entry point

// Deck helpers are only ever launched by Lyra. If the parent is already gone
// (re-parented to launchd), exit instead of becoming an orphan player.
let launchingParentPID = getppid()
if launchingParentPID <= 1 { exit(0) }

NSApplication.shared.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--scan") { ScanController.main(parent: launchingParentPID) }

let agentDeck = deckFromArguments()
let agentController = DeckAgentController(deck: agentDeck)
NSApplication.shared.delegate = agentController
agentController.watchParent(launchingParentPID)
NSApplication.shared.run()
