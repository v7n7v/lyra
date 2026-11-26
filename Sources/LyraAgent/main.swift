import AppKit
import Foundation
import LyraCore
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

@MainActor
final class DeckAgentController: NSObject, WKNavigationDelegate, NSApplicationDelegate {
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
    private var lastPlaybackSignature = ""
    private var activityToken: NSObjectProtocol?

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
        if Self.isSpike(deck) {
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.spikeMediaTracker, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }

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
        let spike = Self.isSpike(deck) ? Self.spikeService.flatMap { Self.spikeServices[$0] } : nil
        window.title = spike.map { "Lyra Deck \(deck.rawValue) — \($0.name) (test)" } ?? "Lyra Deck \(deck.rawValue) — YouTube Music"
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.center()
        window.orderOut(nil)
        self.window = window

        super.init()

        webView.navigationDelegate = self
        if let spike {
            webView.load(URLRequest(url: URL(string: spike.url)!))
            window.makeKeyAndOrderFront(nil)           // visible, so the user can sign in
            NSApp.activate(ignoringOtherApps: true)
            // The studio window comes up after the helper: bring the sign-in window back on top.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                MainActor.assumeIsolated {
                    self?.window.setContentSize(NSSize(width: 900, height: 760))
                    self?.window.center()
                    self?.window.level = .floating
                    self?.window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            startSpikeProbe()
        } else {
            webView.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
        }

        startPlaybackTimer()
        connectToStudio()
    }

    // MARK: Navigation policy

    /// The agent only ever hosts YouTube Music (plus Google sign-in/consent).
    static func isAllowedNavigation(_ url: URL) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        let domains = spikeService.flatMap { spikeServices[$0]?.domains }
            ?? ["youtube.com", "youtu.be", "google.com", "googleusercontent.com"]
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: Streaming-service test (dev builds only)

    #if DEBUG || LYRA_DEV_HOOKS
    /// LYRA_SPIKE_SERVICE=applemusic or spotify: Deck A hosts that web player instead of YouTube Music, to test whether
    /// another streaming web player can drive a deck (copy-protected playback, capture, rate).
    nonisolated static let spikeService = ProcessInfo.processInfo.environment["LYRA_SPIKE_SERVICE"]
    #else
    nonisolated static let spikeService: String? = nil
    #endif
    static func isSpike(_ deck: DeckID) -> Bool { spikeService.map { spikeServices[$0] != nil } == true && deck == .a }

    /// Test services: start page, window name and the only domains the page may navigate to.
    nonisolated static let spikeServices: [String: (url: String, name: String, domains: [String])] = [
        "applemusic": ("https://music.apple.com", "Apple Music",
                       ["apple.com", "mzstatic.com", "apple-cloudkit.com", "icloud.com", "cdn-apple.com", "aaplimg.com"]),
        // Spotify's sign-in can hand off to Google, Apple or Facebook.
        "spotify": ("https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F", "Spotify",
                    ["spotify.com", "scdn.co", "spotifycdn.com", "spotifycdn.net", "pscdn.co", "spotify.net",
                     "google.com", "gstatic.com", "apple.com", "facebook.com"]),
    ]

    /// Injected at document start in test mode: remembers every audio/video element the page creates or
    /// plays, including ones never attached to the DOM, and exposes the one that is playing.
    static let spikeMediaTracker = """
    (() => {
      const seen = new Set();
      const origPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () { seen.add(this); return origPlay.apply(this, arguments); };
      const origCreate = Document.prototype.createElement;
      Document.prototype.createElement = function (tag, opts) {
        const el = origCreate.call(this, tag, opts);
        if (/^(audio|video)$/i.test(String(tag))) seen.add(el);
        return el;
      };
      window.__lyraAllMedia = () => Array.from(new Set([...document.querySelectorAll('audio, video'), ...seen]));
      window.__lyraActiveMedia = () => {
        const all = window.__lyraAllMedia();
        return all.find(e => !e.paused && !e.ended) || all.find(e => e.currentTime > 0) || all[0] || null;
      };
    })();
    """

    private var spikeTimer: Timer?
    private var spikeLastLine = ""

    private func startSpikeProbe() {
        spikeTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.spikeTick() }
        }
    }

    private func spikeLog(_ text: String) {
        FileHandle.standardError.write(Data("[spike \(deck.rawValue)] \(text)\n".utf8))
    }

    private var spikeProbedDRM = false

    private func spikeTick() {
        if !spikeProbedDRM, webView.url != nil, !webView.isLoading {
            spikeProbedDRM = true
            let probe = """
            const out = { MediaKeys: typeof window.MediaKeys, WebKitMediaKeys: typeof window.WebKitMediaKeys,
                          requestMediaKeySystemAccess: typeof navigator.requestMediaKeySystemAccess };
            const cfg = [{ initDataTypes: ['skd', 'sinf', 'cenc', 'keyids'],
                           audioCapabilities: [{ contentType: 'audio/mp4; codecs="mp4a.40.2"' }] }];
            for (const ks of ['com.apple.fps', 'com.apple.fps.1_0', 'com.apple.fps.2_0', 'com.apple.fps.3_0',
                              'com.widevine.alpha', 'org.w3.clearkey']) {
              try { await navigator.requestMediaKeySystemAccess(ks, cfg); out[ks] = 'yes'; }
              catch (e) { out[ks] = 'no (' + (e && e.name) + ')'; }
            }
            try { out.legacyFPS = window.WebKitMediaKeys ? WebKitMediaKeys.isTypeSupported('com.apple.fps.1_0', 'audio/mp4') : 'n/a'; }
            catch (e) { out.legacyFPS = 'error'; }
            return JSON.stringify(out);
            """
            webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { [weak self] result in
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let value): self?.spikeLog("DRM support: \(value)")
                    case .failure(let error): self?.spikeLog("DRM probe failed: \(error.localizedDescription)")
                    }
                }
            }
        }
        let media = """
        (() => {
          const els = window.__lyraAllMedia ? window.__lyraAllMedia() : Array.from(document.querySelectorAll('audio, video'));
          const list = els.map(e => ({ tag: e.tagName.toLowerCase(), paused: e.paused,
            t: Math.round(e.currentTime * 10) / 10, dur: isFinite(e.duration) ? Math.round(e.duration) : null,
            rate: e.playbackRate, src: (e.currentSrc || '').slice(0, 24), encrypted: !!(e.mediaKeys || e.webkitKeys),
            inPage: e.isConnected,
            volume: e.volume, muted: e.muted }));
          const now = (navigator.mediaSession && navigator.mediaSession.metadata)
            ? navigator.mediaSession.metadata.title + ' — ' + navigator.mediaSession.metadata.artist : '';
          return JSON.stringify({ page: location.pathname.slice(0, 40), nowPlaying: now, media: list });
        })()
        """
        webView.evaluateJavaScript(media) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, let line = value as? String, line != self.spikeLastLine else { return }
                self.spikeLastLine = line
                self.spikeLog(line)
            }
        }
    }

    static func isValidVideoID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame, let url = navigationAction.request.url, !Self.isAllowedNavigation(url) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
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
        let script = """
        (() => {
          const mp = document.getElementById('movie_player');
          const v = (window.__lyraActiveMedia && window.__lyraActiveMedia())
            || document.querySelector('#movie_player video, video.html5-main-video, video');
          const el = v || document.querySelector('video, audio');
          const isPlaying = (mp && typeof mp.getPlayerState === 'function')
            ? (mp.getPlayerState() === 1)
            : (el ? (!el.paused && !el.ended) : false);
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
          if (!title && document.title) {
            title = document.title.replace(/ - YouTube Music$/, '').trim();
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
            artworkURL: artworkEl ? (artworkEl.src || null) : null,
            videoID: videoID
          };
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, let info = result as? [String: Any] else { return }
                let paused = (info["paused"] as? Bool) ?? true
                let currentTime = (info["currentTime"] as? NSNumber)?.doubleValue ?? 0
                let duration = (info["duration"] as? NSNumber)?.doubleValue ?? 0
                let playbackRate = (info["playbackRate"] as? NSNumber)?.doubleValue ?? 1
                if let want = self.desiredPlaybackRate, abs(playbackRate - want) > 1e-4 {
                    self.handle(.setPlaybackRate(want))
                }
                let title = (info["title"] as? String) ?? ""
                let artist = (info["artist"] as? String) ?? ""
                let artworkURL = info["artworkURL"] as? String
                let videoID = info["videoID"] as? String

                var reportedPaused = paused
                var reportedTime = currentTime

                // Cue-on-load guard: keep track silent & paused at pendingStartSeconds
                // until an explicit .play command arrives.
                if !self.pendingAutoPlay && Date() < self.cuePauseGuardUntil {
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

                // Avoid spamming identical idle polls while keeping playing
                // decks responsive (currentTime advances, so those differ).
                let signature = "\(reportedPaused)|\(reportedTime)|\(duration)|\(playbackRate)|\(title)|\(artist)|\(artworkURL ?? "")|\(videoID ?? "")"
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
                    artworkURL: (artworkURL?.isEmpty == true) ? nil : artworkURL,
                    videoID: (videoID?.isEmpty == true) ? nil : videoID,
                    service: .youtubeMusic          // Phase D: S1 reports the adapter's service
                ))
            }
        }
    }

    // MARK: Commands

    func handle(_ command: AgentCommand) {
        switch command {
        case .loadYouTube(let videoID, let url, let autoPlay, let startSeconds):
            if Self.isSpike(deck) { return }            // the test page stays on the service under test
            desiredPlaybackRate = nil
            pendingAutoPlay = autoPlay
            pendingStartSeconds = max(0, startSeconds)
            hasAppliedInitialSeek = false
            cuePauseGuardUntil = autoPlay ? .distantPast : Date().addingTimeInterval(4.5)

            let target: URL?
            if Self.isValidVideoID(videoID) {
                let base = "https://music.youtube.com/watch?v=\(videoID)"
                let withOffset = pendingStartSeconds > 0 ? "\(base)&t=\(Int(pendingStartSeconds.rounded()))s" : base
                target = URL(string: withOffset)
            } else if let candidate = URL(string: url), Self.isAllowedNavigation(candidate) {
                target = candidate
            } else {
                target = nil
            }
            if let target {
                webView.load(URLRequest(url: target))
            }

        case .play:
            performPlay()

        case .pause:
            performPause()

        case .togglePlayPause:
            let checkScript = """
            (() => {
              const mp = document.getElementById('movie_player');
              const v = document.querySelector('#movie_player video, video.html5-main-video, video');
              if (mp && typeof mp.getPlayerState === 'function') {
                return mp.getPlayerState() === 1;
              }
              return v ? (!v.paused && !v.ended) : false;
            })()
            """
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
            // Phase D scaffold: YouTube goes through the existing path; S1 implements the adapters.
            if service == .youtubeMusic, Self.isValidVideoID(trackID) {
                handle(.loadYouTube(videoID: trackID, url: "https://music.youtube.com/watch?v=\(trackID)",
                                    autoPlay: autoPlay, startSeconds: startSeconds))
            }

        case .syncSession(let service, let cookies, _):
            // Phase D scaffold: cookies only (S1 adds web storage and per-service scoping).
            if service == .youtubeMusic { syncCookies(cookies) }

        case .signIn:
            // Phase D scaffold: S1 navigates to `service.signInURL` and shows the window.
            break

        case .seek(let seconds):
            hasAppliedInitialSeek = true
            evaluate("const v=document.querySelector('#movie_player video, video.html5-main-video, video, audio'); if(v){v.currentTime=\(seconds);}")

        case .setPlaybackRate(let rate):
            guard rate.isFinite, rate > 0 else { return }
            desiredPlaybackRate = rate
            // YouTube Music's player puts the <video> rate back to its own (1.0) on play, buffering and
            // state syncs. Remember the wanted rate in the page and re-apply it on every 'ratechange'
            // (the poll below re-checks too, in case the element was swapped).
            evaluate("""
            (() => {
              window.__lyraRate = \(rate);
              const v = (window.__lyraActiveMedia && window.__lyraActiveMedia())
                || document.querySelector('#movie_player video, video.html5-main-video, video, audio');
              if (!v) return;
              if (!v.__lyraRateHook) {
                v.__lyraRateHook = true;
                v.addEventListener('ratechange', () => {
                  const want = window.__lyraRate;
                  if (want && Math.abs(v.playbackRate - want) > 1e-4) { v.playbackRate = want; }
                });
              }
              if (Math.abs(v.playbackRate - \(rate)) > 1e-4) { v.playbackRate = \(rate); }
            })();
            """)

        case .setVolume(let volume):
            let clamped = min(1, max(0, volume))
            evaluate("const v=document.querySelector('#movie_player video, video.html5-main-video, video, audio'); if(v){v.volume=\(clamped);}")

        case .syncCookies(let cookies):
            syncCookies(cookies)

        case .requestState:
            lastPlaybackSignature = ""
            pollPlaybackState()

        case .showWindow(let show):
            if show {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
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
        pendingAutoPlay = true
        cuePauseGuardUntil = .distantPast
        evaluate("""
        (() => {
          const mp = document.getElementById('movie_player');
          if (mp && typeof mp.playVideo === 'function') { mp.playVideo(); }
          const v = document.querySelector('#movie_player video, video.html5-main-video, video');
          if (v && v.paused) { v.play().catch(() => {}); }
        })();
        """)
        scheduleImmediateStatePoll()
    }

    private func enforceCuePausedState() {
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

    private func performPause() {
        pendingAutoPlay = false
        evaluate("""
        (() => {
          const mp = document.getElementById('movie_player');
          if (mp && typeof mp.pauseVideo === 'function') { mp.pauseVideo(); }
          document.querySelectorAll('video, audio').forEach(el => {
            try { el.pause(); } catch (_) {}
          });
          setTimeout(() => {
            try {
              const mpCheck = document.getElementById('movie_player');
              const vCheck = document.querySelector('#movie_player video, video.html5-main-video, video');
              const stillPlaying = (mpCheck && typeof mpCheck.getPlayerState === 'function')
                ? (mpCheck.getPlayerState() === 1)
                : (vCheck ? !vCheck.paused : false);
              if (stillPlaying) {
                const btn = document.querySelector('ytmusic-player-bar #play-pause-button, ytmusic-player-bar tp-yt-paper-icon-button.play-pause-button');
                if (btn) btn.click();
              }
            } catch (_) {}
          }, 50);
        })();
        """)
        scheduleImmediateStatePoll()
    }

    private func scheduleImmediateStatePoll() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            self.lastPlaybackSignature = ""
            self.pollPlaybackState()
        }
    }

    private func evaluate(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func syncCookies(_ cookies: [SerializableCookie]) {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for serializable in cookies {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: serializable.name,
                .value: serializable.value,
                .domain: serializable.domain,
                .path: serializable.path.isEmpty ? "/" : serializable.path
            ]
            if serializable.isSecure {
                properties[.secure] = "TRUE"
            }
            if let expiresDate = serializable.expiresDate {
                properties[.expires] = expiresDate
            }
            guard let cookie = HTTPCookie(properties: properties) else { continue }
            store.setCookie(cookie, completionHandler: nil)
        }
    }

    // MARK: WKNavigationDelegate

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.pendingAutoPlay {
                if self.pendingStartSeconds > 0 && !self.hasAppliedInitialSeek {
                    self.hasAppliedInitialSeek = true
                    self.evaluate("""
                    (() => {
                      const v = document.querySelector('#movie_player video, video.html5-main-video, video');
                      const desired = \(self.pendingStartSeconds);
                      if (v && desired > 0) {
                        const dur = isFinite(v.duration) && v.duration > 0 ? v.duration : 0;
                        const target = dur > 0 ? Math.min(desired, Math.max(0, dur - 1)) : desired;
                        if (Math.abs(v.currentTime - target) > 0.8) { try { v.currentTime = target; } catch (_) {} }
                      }
                    })();
                    """)
                }
                self.performPlay()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard let self, self.pendingAutoPlay else { return }
                    self.performPlay()
                }
            } else if Date() < self.cuePauseGuardUntil {
                self.enforceCuePausedState()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard let self, !self.pendingAutoPlay, Date() < self.cuePauseGuardUntil else { return }
                    self.enforceCuePausedState()
                }
            }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.ipcClient?.send(.error(deck: self.deck, message: error.localizedDescription))
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.ipcClient?.send(.error(deck: self.deck, message: error.localizedDescription))
        }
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

let agentDeck = deckFromArguments()
NSApplication.shared.setActivationPolicy(.accessory)
let agentController = DeckAgentController(deck: agentDeck)
NSApplication.shared.delegate = agentController
agentController.watchParent(launchingParentPID)
NSApplication.shared.run()
