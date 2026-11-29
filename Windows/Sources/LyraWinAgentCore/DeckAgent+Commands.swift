import CLyraWinWebView
import Foundation
import LyraStreamingAdapters
import LyraCore
import LyraWinSessionExport

// Commands from the app, non-YouTube loads, sign-in, session sync, key lock and the audio handshake.
extension DeckAgent {
    // MARK: Commands

    func handle(_ command: AgentCommand) {
        switch command {
        case .loadYouTube(let videoID, let url, let autoPlay, let startSeconds):
            // The existing YouTube path, unchanged, apart from making YouTube the current service first.
            switchService(.youtubeMusic)
            loadedTrackID = nil
            pendingAfterLoadScript = nil
            streamPostLoadPending = false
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
            youtubeAdShowing = false
            youtubeSongTime = 0
            youtubeSongDuration = 0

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
            if let target {
                navigate(target.absoluteString, token: 0)
            }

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
            host.evaluate(checkScript) { [weak self] result in
                guard let self else { return }
                let isCurrentlyPlaying = ScriptResult.bool(result) ?? false
                if isCurrentlyPlaying {
                    self.performPause()
                } else {
                    self.performPlay()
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
            // An empty sync is the app asking for this helper's session (see SessionExport).
            if SessionExport.requestedService(command) != nil {
                exportSession(service, reason: .state)
                return
            }
            syncCookies(SessionSync.filterCookies(cookies, for: service))
            storageScripts[service] = SessionSync.storageInjectionScripts(for: service, storage: storage)
            installUserScripts()

        case .signIn(let service):
            beginSignIn(service)

        case .seek(let seconds):
            guard seconds.isFinite else { return }
            hasAppliedInitialSeek = true
            if currentService == .youtubeMusic {
                evaluate(youTube.seekScript(seconds: seconds))
            } else {
                evaluate(ServiceAdapters.adapter(for: currentService).seekScript(seconds: seconds))
            }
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
              if (!v.__lyraRateHook) {
                v.__lyraRateHook = true;
                v.addEventListener('ratechange', () => {
                  if (\(Self.adShowingJS)) return;   // an ad's element keeps its own rate
                  const want = window.__lyraRate;
                  if (want && Math.abs(v.playbackRate - want) > 1e-4) { v.playbackRate = want; }
                  \(Self.keyLockAssertJS)
                });
              }
              if (!\(Self.adShowingJS) && Math.abs(v.playbackRate - \(rate)) > 1e-4) { v.playbackRate = \(rate); }
            })();
            """)

        case .setKeyLock(let on):
            desiredKeyLock = on
            applyKeyLock(on, report: true)

        case .setVolume(let volume):
            guard volume.isFinite else { return }
            let clamped = min(1, max(0, volume))
            streamVolume = clamped
            evaluate("const v=\(mediaLookupJS); if(v){v.volume=\(clamped);}")

        case .syncCookies(let cookies):
            // The legacy command carries YouTube/Google cookies only.
            syncCookies(SessionSync.filterCookies(cookies, for: .youtubeMusic))

        case .requestState:
            lastPlaybackSignature = ""
            lastMetaFetch = .distantPast
            pollPlaybackState()

        case .showWindow(let show):
            if show {
                host.show(width: 640, height: 480, topmost: false)
            } else {
                signInActive = false
                host.closePopups()
                host.hide()
            }

        case .pulseAudioHandshake(let durationMs):
            pulseWebAudioHandshake(durationMs: durationMs)

        case .shutdown:
            terminate(0)
        }
    }

    // MARK: Non-YouTube loads

    /// Loads `trackID` of a non-YouTube service through its adapter, switching the helper to that service
    /// first. The cue guard keeps a non-autoplay load paused; startSeconds is applied once media has a duration.
    func loadStream(service: StreamingService, trackID: String, autoPlay: Bool, startSeconds: Double) {
        let adapter = ServiceAdapters.adapter(for: service)
        let start = startSeconds.isFinite ? max(0, startSeconds) : 0
        let onService = currentService == service && isOnPlayerPage(of: service)

        switchService(service)
        desiredPlaybackRate = nil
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
        pendingAfterLoadScript = nil
        streamPostLoadPending = false
        pendingStreamNavigationToken = nil
        pendingStreamNavigationID = nil
        loadToken &+= 1

        switch adapter.loadPlan(trackID: trackID, autoPlay: autoPlay, startSeconds: start, pageIsOnService: onService) {
        case .navigate(let url, let afterLoadScript):
            guard service.allowsNavigation(to: url) else {
                sendError("load:\(service.rawValue):blocked-url")
                return
            }
            pendingAfterLoadScript = afterLoadScript
            streamPostLoadPending = true
            requestCounter &+= 1
            pendingStreamNavigationToken = requestCounter
            navigate(url.absoluteString, token: requestCounter)
            // If the page never reaches the player (for example a redirect to a login page), say so.
            let token = loadToken
            MainLoop.after(milliseconds: 20_000) { [weak self] in
                guard let self, token == self.loadToken, self.streamPostLoadPending else { return }
                self.streamPostLoadPending = false
                self.sendError("adapter:\(service.rawValue):off-player")
            }
        case .script(let script):
            evaluate(script)
            beginStreamPostLoad()
        }
    }

    /// Runs when a non-YouTube navigation finishes on the service's player origin.
    func handleStreamDidFinish(navigationID: UInt64) {
        // Only the load's own navigation counts: a late finish of the page being replaced (e.g. the
        // startup YouTube page) already sees the new URL, but its document is the old one.
        if pendingStreamNavigationToken != nil, navigationID != pendingStreamNavigationID { return }
        guard streamPostLoadPending, isOnPlayerPage(of: currentService) else { return }
        streamPostLoadPending = false
        pendingStreamNavigationToken = nil
        pendingStreamNavigationID = nil
        if let script = pendingAfterLoadScript {
            pendingAfterLoadScript = nil
            evaluate(script)
        }
        beginStreamPostLoad()
    }

    /// After a non-YouTube load: extend the cue guard, force the player volume, apply startSeconds once the
    /// media has a duration, and run the adapter self-test about 5 s in.
    func beginStreamPostLoad() {
        let token = loadToken
        let service = currentService
        if !pendingAutoPlay {
            cuePauseGuardUntil = max(cuePauseGuardUntil, Date().addingTimeInterval(4.0))
        }
        applyStreamVolume()
        scheduleStreamSeek(token: token, attempt: 0)

        MainLoop.after(milliseconds: 5000) { [weak self] in
            guard let self, token == self.loadToken, service == self.currentService else { return }
            self.runSelfTest(service: service, token: token)
        }
    }

    func applyStreamVolume() {
        let volume = min(1, max(0, streamVolume))
        evaluate("""
        (() => { const v = window.__lyraActiveMedia && window.__lyraActiveMedia(); if (v && Math.abs(v.volume - \(volume)) > 0.001) { v.volume = \(volume); } })();
        """)
    }

    func scheduleStreamSeek(token: Int, attempt: Int) {
        MainLoop.after(milliseconds: attempt == 0 ? 250 : 500) { [weak self] in
            self?.attemptStreamSeek(token: token, attempt: attempt)
        }
    }

    /// Applies `pendingStartSeconds` through the adapter's own seek path once the media element reports a
    /// duration, then verifies the position (up to three seeks; the loop gives up after about 20 s).
    func attemptStreamSeek(token: Int, attempt: Int) {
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
        host.evaluate(probe) { [weak self] result in
            guard let self, token == self.loadToken, !self.hasAppliedInitialSeek else { return }
            let info = result as? [String: Any]
            let duration = ScriptResult.double(info?["duration"]) ?? 0
            let current = ScriptResult.double(info?["currentTime"]) ?? 0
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

    /// Reports "adapter:<service>:<code>" when the adapter can't find what it needs on the page.
    func runSelfTest(service: StreamingService, token: Int) {
        host.evaluate(ServiceAdapters.adapter(for: service).selfTestScript) { [weak self] result in
            guard let self, token == self.loadToken, service == self.currentService else { return }
            guard let dictionary = ScriptResult.dictionary(result) else {
                self.sendError("adapter:\(service.rawValue):self-test-failed")
                return
            }
            if ScriptResult.bool(dictionary["ok"]) == true { return }
            self.sendError("adapter:\(service.rawValue):\(Self.sanitizedCode(dictionary["code"]))")
        }
    }

    /// Error codes cross IPC and reach the UI: keep them short and plain.
    static func sanitizedCode(_ raw: Any?) -> String {
        guard let text = raw as? String, !text.isEmpty, text.count <= 40 else { return "unknown" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        return text.unicodeScalars.allSatisfy { allowed.contains($0) } ? text : "unknown"
    }

    // MARK: Sign-in

    /// Shows the helper's window on the service's sign-in page (topmost, centred) and brings it to the front.
    /// It hides itself again once the page reaches the service's player origin (or, for a service whose
    /// sign-in page lives on the player origin, once the adapter reports a signed-in user).
    func beginSignIn(_ service: StreamingService) {
        switchService(service)
        loadedTrackID = nil
        pendingAfterLoadScript = nil
        streamPostLoadPending = false
        pendingAutoPlay = false
        cuePauseGuardUntil = .distantPast
        loadToken &+= 1
        signInToken &+= 1
        signInActive = true
        navigate(service.signInURL.absoluteString, token: 0)
        presentSignInWindow()
        // The studio window comes up after the helper: bring the sign-in window back on top.
        let token = signInToken
        MainLoop.after(milliseconds: 1500) { [weak self] in
            guard let self, self.signInActive, token == self.signInToken else { return }
            self.presentSignInWindow()
        }
        if let signInHost = service.signInURL.host, service.isPlayerOrigin(host: signInHost) {
            pollSignedIn(token: token, attempt: 0)
        }
    }

    func presentSignInWindow() {
        host.show(width: 900, height: 760, topmost: true)
    }

    func dismissSignInWindow() {
        let wasSigningIn = signInActive
        signInActive = false
        // The user just signed in here: hand the session to the app so the other deck gets it too. The cookies are
        // written during the redirects that led here; a short wait lets the last ones land.
        if wasSigningIn {
            let service = currentService
            MainLoop.after(milliseconds: 1500) { [weak self] in self?.exportSession(service, reason: .signIn) }
        }
        host.closePopups()
        host.hide()
    }

    /// Called at didFinish: leaving the sign-in flow for the player origin means the user is signed in.
    func handleSignInProgress() {
        guard signInActive, let url = host.currentURL, let pageHost = url.host,
              currentService.isPlayerOrigin(host: pageHost) else { return }
        let signIn = currentService.signInURL
        if signIn.host?.lowercased() == pageHost.lowercased() {
            return   // the sign-in page itself lives on the player origin: pollSignedIn decides
        }
        dismissSignInWindow()
    }

    /// For services whose sign-in page is on the player origin (Apple Music): ask the adapter every 2 s
    /// (up to 5 minutes) whether a user is signed in, and hide the window when so.
    func pollSignedIn(token: Int, attempt: Int) {
        MainLoop.after(milliseconds: 2000) { [weak self] in
            self?.checkSignedIn(token: token, attempt: attempt)
        }
    }

    func checkSignedIn(token: Int, attempt: Int) {
        guard signInActive, token == signInToken, host.isVisible, attempt < 150 else { return }
        let script = ServiceAdapters.adapter(for: currentService).signedInScript
        host.evaluate(script) { [weak self] result in
            guard let self, self.signInActive, token == self.signInToken else { return }
            if ScriptResult.bool(result) == true {
                self.dismissSignInWindow()
            } else {
                self.pollSignedIn(token: token, attempt: attempt + 1)
            }
        }
    }

    // MARK: Session sync

    /// Rebuilds the page's document-start scripts: the media tracker plus one storage restore per synced
    /// origin (each guarded by `location.hostname`, so they are inert on every other site).
    func installUserScripts() {
        var scripts = [ServiceAdapterJS.mediaTracker]
        for service in StreamingService.allCases {
            let perOrigin = storageScripts[service] ?? [:]
            for origin in perOrigin.keys.sorted() {
                guard let source = perOrigin[origin] else { continue }
                scripts.append(source)
            }
        }
        host.setDocumentScripts(scripts)
    }

    /// Copies cookies into this helper's profile. Callers pass only cookies already scoped to a service
    /// (`SessionSync.filterCookies`); values are never logged.
    func syncCookies(_ cookies: [SerializableCookie]) {
        host.addCookies(cookies)
    }

    /// Sends this profile's cookies for `service` (scoped to its session domains) to the app, which copies them into
    /// the other deck's profile. Values are never logged.
    func exportSession(_ service: StreamingService, reason: SessionExport.Reason) {
        host.allCookies { [weak self] all in
            guard let self else { return }
            let reply = SessionExport.Reply(service: service, reason: reason, cookies: all)
            guard let message = SessionExport.message(reply) else { return }
            AgentTrace.log("session export: \(SessionSync.filterCookies(all, for: service).count) cookies (\(reason.rawValue))")
            self.ipcClient?.send(.error(deck: self.deck, message: message))
        }
    }

    // MARK: Audio handshake

    func pulseWebAudioHandshake(durationMs: Int) {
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

    // MARK: Transport

    func performPlay() {
        pendingAutoPlay = true
        cuePauseGuardUntil = .distantPast
        if currentService == .youtubeMusic {
            evaluate(youTube.playScript)
        } else {
            evaluate(ServiceAdapters.adapter(for: currentService).playScript)
        }
        scheduleImmediateStatePoll()
    }

    func enforceCuePausedState() {
        let targetSeconds = pendingStartSeconds
        evaluate("""
        (() => {
          const mp = document.getElementById('movie_player');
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

    func performPause() {
        pendingAutoPlay = false
        if currentService == .youtubeMusic {
            evaluate(youTube.pauseScript)
        } else {
            evaluate(ServiceAdapters.adapter(for: currentService).pauseScript)
        }
        scheduleImmediateStatePoll()
    }

    func scheduleImmediateStatePoll() {
        MainLoop.after(milliseconds: 80) { [weak self] in
            guard let self else { return }
            self.lastPlaybackSignature = ""
            self.pollPlaybackState()
        }
    }

    // MARK: Key lock

    /// JavaScript expression: true while YouTube's player shows an ad (`#movie_player` has `ad-showing` or
    /// `ad-interrupting`). Rate and key lock are not forced on an ad's element.
    static let adShowingJS = "(() => { const p = document.getElementById('movie_player'); "
        + "return !!(p && p.classList && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'))); })()"

    /// Statement run inside a media-element event handler (where `v` is the element): re-asserts the wanted key
    /// lock. A no-op until the app has set one (`window.__lyraKeyLock` is then not a boolean).
    static let keyLockAssertJS = "if (!" + adShowingJS + " && typeof window.__lyraKeyLock === 'boolean') { const kl = window.__lyraKeyLock; "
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

    func applyKeyLock(_ on: Bool, report: Bool = false) {
        lastKeyLockApply = Date()
        evaluate(keyLockScript(on))
        if report && AgentTrace.enabled {
            // Diagnostics only: what the media element ended up with (key lock, rate, decoded audio, visibility).
            host.evaluate("""
            (() => { const v = \(mediaLookupJS); return JSON.stringify(v ? { preservesPitch: v.preservesPitch, rate: v.playbackRate,
              paused: v.paused, decodedAudioBytes: v.webkitAudioDecodedByteCount || 0, visibility: document.visibilityState } : null); })()
            """) { result in
                AgentTrace.log("key lock \(on) -> element \(result.map { "\($0)" } ?? "none")")
            }
        }
    }

    /// Called from the playback polls: the page replaces its media element on a track change, so the wanted key
    /// lock is pushed again (at most once a second) whenever the app has asked for one.
    func reapplyKeyLockIfNeeded() {
        guard let want = desiredKeyLock, Date().timeIntervalSince(lastKeyLockApply) >= 1.0 else { return }
        applyKeyLock(want)
    }
}
