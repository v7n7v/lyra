import CLyraWinWebView
import Foundation
import LyraStreamingAdapters
import LyraCore

/// One deck's web player on Windows: the port of the Mac helper's `DeckAgentController`
/// (`Sources/LyraAgent/main.swift`), with WebView2 in place of WKWebView. Hosts YouTube Music (the shipped path)
/// or any other `StreamingService` through its `ServiceAdapter`. The helper stays on its current service and only
/// navigates when a load asks for another one. Security rules that hold for every service:
///  - main-frame navigation is limited to the current service's allow-list (`NavigationPolicy`);
///  - pop-ups exist only while the helper window is visible (an explicit sign-in) and are allow-listed;
///  - cookies and web storage are never logged, and audio is never written anywhere.
///
/// Threading: everything runs on the main thread (the Win32 message loop, `MainLoop`), except the IPC read
/// thread (its commands are posted to the main thread) and the parent-process wait (it posts too), so the class
/// is `@unchecked Sendable` and takes no locks. Members are module-internal (not `private`) only because the
/// logic is split over `DeckAgent+*.swift` files.
public final class DeckAgent: @unchecked Sendable {
    public let deck: DeckID

    let host = WebViewHost()
    var ipcClient: DeckIPCClient?

    var processTimer: UInt64 = 0
    var playbackTimer: UInt64 = 0
    var lastPIDs: [Int32] = []
    var pendingAutoPlay = false
    var pendingStartSeconds: Double = 0
    var cuePauseGuardUntil: Date = .distantPast
    var hasAppliedInitialSeek = false
    /// The rate the app asked for; re-applied when the page resets it (nil = leave the page alone).
    var desiredPlaybackRate: Double?
    /// Key lock the app asked for (nil until it does: the element keeps the browser default, pitch preserved).
    /// Survives track loads: the page swaps the media element, so it is re-applied by `reapplyKeyLockIfNeeded`.
    var desiredKeyLock: Bool?
    var lastKeyLockApply: Date = .distantPast
    var lastPlaybackSignature = ""

    // MARK: Phase D state

    /// The service whose page the helper is on (or heading to). Starts on YouTube Music.
    var currentService: StreamingService = .youtubeMusic
    let youTube = YouTubeAdapter()
    /// The loaded track's ID on `currentService` (non-YouTube; YouTube reports the page's `v=` parameter).
    var loadedTrackID: String?
    /// YouTube: the video Lyra loaded, and how far it had played. YouTube Music's own autoplay ("Up next")
    /// must never start another song on this deck: a DJ deck stops at the end of its track.
    var youtubeExpectedVideoID: String?
    var youtubeLastTime: Double = 0
    var youtubeLastDuration: Double = 0
    /// YouTube ads: whether `#movie_player` showed an ad at the last poll (internal: the shared `AgentEvent.playbackState`
    /// has no `ad` field on this branch), and the song's last known time / duration, which are reported while the ad
    /// runs (0 until a song has reported a duration).
    var youtubeAdShowing = false
    var youtubeSongTime: Double = 0
    var youtubeSongDuration: Double = 0
    /// Bumped by every load / sign-in so late async work (seek, self-test, metadata) can tell it is stale.
    var loadToken = 0
    /// A non-YouTube navigation is under way: run `pendingAfterLoadScript` and the post-load steps at didFinish.
    var streamPostLoadPending = false
    /// The navigation started by the current stream load (the finish of any other navigation is ignored).
    /// WebView2 has no navigation object to hold: the load's request token is bound to the navigation ID at its start.
    var pendingStreamNavigationToken: UInt64?
    var pendingStreamNavigationID: UInt64?
    var pendingAfterLoadScript: String?
    var streamSeeksIssued = 0
    /// Volume the page's media element is held at for non-YouTube services (1.0: level stays in Lyra's mixer).
    var streamVolume = 1.0
    var lastVolumeEnforce: Date = .distantPast

    struct StreamMetadata {
        var title = ""
        var artist = ""
        var artworkURL: String?
        var duration: Double = 0
    }
    var streamMeta = StreamMetadata()
    var lastMetaFetch: Date = .distantPast
    var metaInFlight = false

    /// Web-storage restore scripts per service, keyed by origin (see `SessionSync`). Held in memory only.
    var storageScripts: [StreamingService: [String: String]] = [:]

    var signInActive = false
    var signInToken = 0

    // MARK: WebView2 plumbing

    var requestCounter: UInt64 = 0
    /// Main-frame navigations that started (a completion without one is a same-document change, not a page load).
    var startedNavigations: Set<UInt64> = []
    /// When the allow-list last cancelled a navigation (to word the resulting error like WebKit does).
    var lastPolicyCancel: Date = .distantPast
    /// When a navigation was last requested: a load that was replaced by a newer one fails with an aborted
    /// connection in WebView2, which WebKit words as "cancelled".
    var lastNavigateRequest: Date = .distantPast
    /// An in-flight poll script (WebView2's round trip is slower than WebKit's; never stack them).
    var pollInFlightSince: Date?

    // MARK: Lifetime

    // MARK: Deck audio

    /// The Lyra process that owns the cross-process ring's name (nil: no in-page capture).
    let appPID: Int32?
    let masterDeviceID: String?
    let cueDeviceID: String?
    var deckAudio: OpaquePointer?

    var parentWatcher: ParentWatcher?
    var hasConnectedToStudio = false
    var disconnectedSince: Date?

    /// Chromium switches for a hidden player: media starts without a gesture and nothing is throttled or
    /// backgrounded because the window is not on screen. (`CalculateNativeWinOcclusion` off: Windows' own
    /// occlusion tracker must never decide the page is covered.)
    static let browserArguments = [
        "--autoplay-policy=no-user-gesture-required",
        "--disable-background-timer-throttling",
        "--disable-renderer-backgrounding",
        "--disable-backgrounding-occluded-windows",
        "--disable-features=CalculateNativeWinOcclusion"
    ].joined(separator: " ")

    public init(deck: DeckID, userDataFolder: String, appPID: Int32? = nil, masterDeviceID: String? = nil, cueDeviceID: String? = nil) {
        self.deck = deck
        self.appPID = appPID
        self.masterDeviceID = masterDeviceID
        self.cueDeviceID = cueDeviceID
        lyra_power_begin("Lyra live audio deck \(deck.rawValue)")

        host.onReady = { [weak self] hresult in self?.webViewReady(hresult) }
        host.navigationPolicy = { [weak self] url, isPopup in self?.allowsNavigation(url, isPopup: isPopup) ?? false }
        host.newWindowPolicy = { [weak self] url in self?.allowsPopup(url) ?? false }
        host.onNavigationStarted = { [weak self] id, token, redirected in self?.navigationStarted(id, token: token, redirected: redirected) }
        host.onNavigationCompleted = { [weak self] id, success, status, url in
            self?.navigationCompleted(id, success: success, status: status, url: url)
        }
        host.onProcessFailed = { [weak self] kind in self?.processFailed(kind) }

        host.start(userDataFolder: userDataFolder, browserArguments: Self.browserArguments)
        host.setTitle(Self.windowTitle(deck: deck, service: .youtubeMusic))
        // Records every audio/video element the page creates or plays (Spotify's is never in the DOM).
        host.setDocumentScripts([ServiceAdapterJS.mediaTracker] + startDeckAudio())
        if let folder = AgentTestPage.folder, let page = AgentTestPage.url {
            host.setVirtualHost(AgentTestPage.host, folder: folder)
            navigate(page, token: 0)
        } else {
            navigate(StreamingService.youtubeMusic.homeURL.absoluteString, token: 0)
        }

        startPlaybackTimer()
        connectToStudio()
    }

    static func windowTitle(deck: DeckID, service: StreamingService) -> String {
        "Lyra Deck \(deck.rawValue) — \(service.displayName)"
    }

    static func isValidVideoID(_ id: String) -> Bool {
        StreamingService.youtubeMusic.isValidTrackID(id)
    }

    // MARK: Service switching

    /// Makes `service` the helper's current service (navigation allow-list, window title, poll path).
    func switchService(_ service: StreamingService) {
        guard service != currentService else { return }
        currentService = service
        host.setTitle(Self.windowTitle(deck: deck, service: service))
        streamMeta = StreamMetadata()
        lastMetaFetch = .distantPast
        lastPlaybackSignature = ""
    }

    func isOnPlayerPage(of service: StreamingService) -> Bool {
        guard let pageHost = host.currentURL?.host else { return false }
        return service.isPlayerOrigin(host: pageHost)
    }

    /// JavaScript expression for the deck's media element. YouTube keeps its own selectors first (exactly
    /// the pre-Phase-D behaviour; the tracker is only a fallback there); other services use the tracker.
    var mediaLookupJS: String {
        if currentService == .youtubeMusic {
            return "(document.querySelector('#movie_player video, video.html5-main-video, video, audio') || (window.__lyraActiveMedia && window.__lyraActiveMedia()))"
        }
        return "((window.__lyraActiveMedia && window.__lyraActiveMedia()) || document.querySelector('video, audio'))"
    }

    func sendError(_ message: String) {
        AgentTrace.log("error -> app: \(message)")
        ipcClient?.send(.error(deck: deck, message: message))
    }

    func navigate(_ url: String, token: UInt64) {
        lastNavigateRequest = Date()
        host.navigate(url, token: token)
    }

    func evaluate(_ script: String) {
        host.evaluate(script)
    }

    // MARK: WebView events

    func webViewReady(_ hresult: Int32) {
        guard hresult != 0 else {
            AgentTrace.log("WebView2 ready")
            return
        }
        // No runtime / no window: nothing can play. Say why, then leave so the app can restart the helper.
        let code = String(UInt32(bitPattern: hresult), radix: 16, uppercase: true)
        sendError("webview:init-failed:0x\(code)")
        MainLoop.after(milliseconds: 1500) { [weak self] in self?.terminate(2) }
    }

    func processFailed(_ kind: Int32) {
        if kind == 0 {
            sendError("webview:browser-process-exited")
            MainLoop.after(milliseconds: 500) { [weak self] in self?.terminate(3) }
        } else {
            sendError("webview:renderer-process-failed")
        }
    }

    /// The navigation policy (see `NavigationPolicy`): called for every main-frame navigation of the page and of
    /// its pop-ups, redirects included.
    func allowsNavigation(_ url: String, isPopup: Bool) -> Bool {
        if !isPopup && AgentTestPage.allows(url) { return true }
        let allowed = NavigationPolicy.allowsNavigation(
            url,
            service: currentService,
            isPopup: isPopup,
            signInActive: signInActive,
            windowVisible: host.isVisible
        )
        if !allowed {
            lastPolicyCancel = Date()
            AgentTrace.log("navigation blocked: \(URL(string: url)?.host ?? "?")")
        }
        return allowed
    }

    /// Pop-ups exist only for sign-in: the helper's window is hidden during normal playback, so a background
    /// page can never open one. The new window shares the helper's cookies and is held to the allow-list plus the
    /// SSO providers.
    func allowsPopup(_ url: String) -> Bool {
        host.setPopupTitle("Sign in — \(currentService.displayName)")
        return NavigationPolicy.allowsPopup(url, service: currentService, windowVisible: host.isVisible, openPopups: host.popupCount)
    }

    func navigationStarted(_ id: UInt64, token: UInt64, redirected: Bool) {
        startedNavigations.insert(id)
        if token != 0, token == pendingStreamNavigationToken {
            pendingStreamNavigationID = id
        }
    }

    func navigationCompleted(_ id: UInt64, success: Bool, status: Int32, url: String) {
        // A completion without a start is a same-document change (history.pushState / fragment): WebKit
        // reports no didFinish for those, so neither does the helper.
        guard startedNavigations.remove(id) != nil else { return }
        if startedNavigations.count > 64 { startedNavigations.removeAll() }
        if success {
            didFinish(navigationID: id)
        } else {
            let blocked = Date().timeIntervalSince(lastPolicyCancel) < 2
            let superseded = status == 9 && Date().timeIntervalSince(lastNavigateRequest) < 5
            AgentTrace.log("navigation failed: WebErrorStatus \(status) for \(URL(string: url)?.host ?? "?")")
            sendError(superseded ? "cancelled" : NavigationErrorText.message(status: status, blockedByPolicy: blocked))
        }
    }

    /// Runs when a main-frame navigation finished loading.
    func didFinish(navigationID: UInt64) {
        AgentTrace.log("didFinish \(host.currentURL?.host ?? "?")")
        if currentService != .youtubeMusic {
            handleStreamDidFinish(navigationID: navigationID)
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
            MainLoop.after(milliseconds: 600) { [weak self] in
                guard let self, self.pendingAutoPlay else { return }
                self.performPlay()
            }
        } else if Date() < cuePauseGuardUntil {
            enforceCuePausedState()
            MainLoop.after(milliseconds: 600) { [weak self] in
                guard let self, !self.pendingAutoPlay, Date() < self.cuePauseGuardUntil else { return }
                self.enforceCuePausedState()
            }
        }
    }

    // MARK: IPC

    func connectToStudio() {
        let deck = self.deck
        let agent = self   // lives as long as the process
        let client = DeckIPCClient(socketPath: deck.socketPath) { command in
            MainLoop.post { agent.handle(command) }
        }
        ipcClient = client

        Task {
            let connected = await client.connectWithRetry(maxAttempts: 60, delayMs: 250)
            guard connected else {
                // No studio to talk to: never linger as an invisible player.
                MainLoop.post { agent.terminate(0) }
                return
            }
            // Sent from here (not the main thread) so it always precedes anything the main thread reports.
            client.send(.ready(deck: deck, pid: ProcessInfo.processInfo.processIdentifier))
            MainLoop.post { agent.studioConnected() }
        }
    }

    func studioConnected() {
        hasConnectedToStudio = true
        startProcessTimer()
        checkAudioProcesses()
    }

    func startProcessTimer() {
        MainLoop.cancel(processTimer)
        processTimer = MainLoop.every(milliseconds: 1500) { [weak self] in self?.checkAudioProcesses() }
    }

    func startPlaybackTimer() {
        MainLoop.cancel(playbackTimer)
        playbackTimer = MainLoop.every(milliseconds: 120) { [weak self] in self?.pollPlaybackState() }
    }

    /// The helper's whole process tree (the `msedgewebview2.exe` browser, renderer, GPU and utility processes):
    /// the Windows app captures the deck's audio from these.
    func checkAudioProcesses() {
        let pids = ProcessTree.descendantPIDs(of: ProcessInfo.processInfo.processIdentifier)
        guard pids != lastPIDs else { return }
        lastPIDs = pids
        ipcClient?.send(.audioProcessesChanged(deck: deck, pids: pids))
    }

    // MARK: Lifetime: never outlive the studio

    /// Exits immediately (stopping playback) when the Lyra app process ends for any reason, including a crash
    /// or force-quit. A helper whose parent is already gone exits at once.
    public func watchParent(_ parentPID: Int32) {
        guard let watcher = ParentWatcher(parentPID: parentPID) else {
            terminate(0)
        }
        parentWatcher = watcher
        let agent = self   // lives as long as the process
        watcher.notifyOnExit {
            MainLoop.post { agent.terminate(0) }
        }
    }

    /// Called from the playback poll: quit if the parent is gone or if the studio's IPC connection has been
    /// gone for a few seconds (the helper never reconnects).
    func enforceLifetime() {
        if let watcher = parentWatcher, watcher.hasExited { terminate(0) }
        guard hasConnectedToStudio, let client = ipcClient else { return }
        if client.isConnected {
            disconnectedSince = nil
        } else if let since = disconnectedSince {
            if Date().timeIntervalSince(since) > 3 { terminate(0) }
        } else {
            disconnectedSince = Date()
        }
    }

    /// Stops playback and leaves: timers off, link closed, the WebView2 closed (which ends its process tree).
    func terminate(_ code: Int32) -> Never {
        MainLoop.cancel(processTimer)
        MainLoop.cancel(playbackTimer)
        ipcClient?.disconnect()
        stopDeckAudio()
        lyra_power_end()
        host.destroy()
        exit(code)
    }
}
