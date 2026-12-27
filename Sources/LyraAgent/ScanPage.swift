import AppKit
import Foundation
import LyraCore
import LyraDSP
import WebKit

/// The scanner's YouTube Music page. It starts out silenced from the inside (`holdScript`) and stays so until the
/// scanner's tap has proved that it, and not the speakers, gets the sound.
@MainActor
final class ScanPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// The page's real volume, whatever it thinks it is: the tap hears it just as well, and should anything ever go
    /// wrong, a whisper is all that gets out.
    static let volume = 0.02

    /// What the page says about its song.
    struct State {
        /// Seconds on `ScanTap.hostSeconds()`'s clock at which this was true.
        var host: Double
        var position: Double
        var duration: Double
        var rate: Double
        var isPaused: Bool
        var isSeeking: Bool
        var isReady: Bool
        var isAdvert: Bool
        /// Silenced from the inside.
        var isHeld: Bool
        /// The level the page chose for this song (YouTube turns loud songs down).
        var level: Double
        var videoID: String
        var title: String
        /// YouTube's word for whether it will play this song ("OK", "LOGIN_REQUIRED", …), empty while loading.
        var playability: String
    }

    let webView: WKWebView
    private let window: NSWindow
    /// Seconds to add to the page's idea of the time of day, should the Mac's clock have been set since it was opened.
    private var clockCorrection = 0.0
    private(set) var loadFailed = false
    /// The song's page is there. Until then the page before it still answers every question.
    private(set) var hasArrived = false
    private var arriving: WKNavigation?

    /// `cookies`: the user's session, kept in memory only. Without it the page is signed out, in a store of its own.
    init(cookies: [SerializableCookie]?) async {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        // Nobody ever sees this page. WebKit would put it to sleep between two questions, and its song would never start.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        configuration.websiteDataStore = cookies == nil ? .default() : .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.holdScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        webView = WKWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.orderOut(nil)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        for cookie in SessionSync.filterCookies(cookies ?? [], for: .youtubeMusic) {
            guard let made = cookie.httpCookie else { continue }
            await configuration.websiteDataStore.httpCookieStore.setCookie(made)
        }
    }

    func load(videoID: String) {
        guard StreamingService.youtubeMusic.isValidTrackID(videoID),
              let url = URL(string: "https://music.youtube.com/watch?v=\(videoID)") else { loadFailed = true; return }
        loadFailed = false
        hasArrived = false
        clockCorrection = 0
        arriving = webView.load(URLRequest(url: url))
    }

    func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.contentView = nil
        window.close()
    }

    /// YouTube shows something else than its player: a consent or sign-in page, which is not the scanner's to answer.
    var isElsewhere: Bool {
        !webView.isLoading && !StreamingService.youtubeMusic.isPlayerOrigin(host: webView.url?.host ?? "")
    }

    /// The process that plays this page's sound, once there is one (WebKit keeps it apart from the page's own).
    var audioProcess: pid_t? {
        let key = "_gpuProcessIdentifier"
        guard webView.responds(to: NSSelectorFromString(key)), let pid = (webView.value(forKey: key) as? NSNumber)?.int32Value,
              pid > 0 else { return nil }
        return pid
    }

    // MARK: Talking to the page

    /// Asks the page as if nobody had touched it. The ordinary way counts as a person's click, and the player a person
    /// clicked last is the one WebKit offers macOS as "now playing" (`standIn` in `holdScript`).
    @discardableResult
    func run(_ script: String) async -> Any? {
        let untouched = NSSelectorFromString("_evaluateJavaScriptWithoutUserGesture:completionHandler:")
        guard webView.responds(to: untouched) else { return await touch(script) }
        return await withCheckedContinuation { continuation in
            let answer: @convention(block) (Any?, Error?) -> Void = { value, _ in
                nonisolated(unsafe) let value = value
                continuation.resume(returning: value)
            }
            webView.perform(untouched, with: script, with: unsafeBitCast(answer, to: AnyObject.self))
        }
    }

    /// Asks the page as a person's click would.
    private func touch(_ script: String) async -> Any? {
        try? await webView.evaluateJavaScript(script)
    }

    func state() async -> State? {
        let before = ScanTap.hostSeconds()
        let answer = await run(Self.stateScript)
        let after = ScanTap.hostSeconds()
        guard let values = answer as? [Any], values.count == 13 else { return nil }
        func number(_ i: Int) -> Double { (values[i] as? NSNumber)?.doubleValue ?? 0 }
        func flag(_ i: Int) -> Bool { number(i) != 0 }
        // The page counts from the time of day it was opened, in whole milliseconds twice over: half of each is missing
        // on average. That is steadier than guessing when, between `before` and `after`, it answered.
        var host = number(0) / 1000 + 0.001 + Self.hostSecondsMinusTimeOfDay() + clockCorrection
        if host < before - 0.003 || host > after + 0.003 {
            let middle = (before + after) / 2
            clockCorrection += middle - host
            host = middle
        }
        return State(host: host, position: number(1), duration: number(2), rate: number(3),
                     isPaused: flag(4), isSeeking: flag(5), isReady: number(6) >= 3, isAdvert: flag(7), isHeld: flag(8),
                     level: number(9), videoID: values[10] as? String ?? "", title: values[11] as? String ?? "",
                     playability: values[12] as? String ?? "")
    }

    private static func hostSecondsMinusTimeOfDay() -> Double {
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        return ScanTap.hostSeconds() - (Double(now.tv_sec) + Double(now.tv_nsec) / 1e9)
    }

    /// Silences the page from the inside, or lets it sound (at `volume`).
    func hold(_ on: Bool) async -> Bool {
        (await touch("window.__lyraHold ? __lyraHold.\(on ? "on" : "off")() : null") as? NSNumber)?.boolValue == on
    }

    func pause() async {
        await run("(() => { window.__lyraScan = null; const v = \(Self.media); if (v) v.pause(); return 1; })()")
    }

    /// Stops at `position`, ready to play `rate` times faster with the pitch left to rise.
    func cue(at position: Double, rate: Double) async {
        await run("""
        (() => { window.__lyraScan = null; const v = \(Self.media); if (!v) return 0;
          v.pause(); v.preservesPitch = false; v.playbackRate = \(rate); v.currentTime = \(position); return 1; })()
        """)
    }

    /// Plays on, and never into the next song.
    func play(rate: Double) async {
        await run("""
        (() => { const v = \(Self.media); if (!v) return 0;
          window.__lyraScan = { rate: \(rate) };
          if (!window.__lyraScanGuard) window.__lyraScanGuard = setInterval(() => \(Self.endGuard), 25);
          v.preservesPitch = false; v.playbackRate = \(rate); v.play().catch(() => {});
          if (window.__lyraHold) __lyraHold.standIn(); return 1; })()
        """)
    }

    /// Lets an advert run its course at its own speed.
    func playAdvert() async {
        await run("(() => { window.__lyraScan = null; const v = \(Self.media); if (v) { v.playbackRate = 1; v.play().catch(() => {}); } return 1; })()")
    }

    /// A short tone far below hearing, to find out who hears this page.
    func pulse() async {
        await run("""
        (() => { const c = window.__lyraPulse || (window.__lyraPulse = new AudioContext());
          const go = () => { const o = c.createOscillator(), g = c.createGain(); o.frequency.value = 200; g.gain.value = 0.0002;
            o.connect(g); g.connect(c.destination); o.start(); o.stop(c.currentTime + 0.35); };
          c.state === 'running' ? go() : c.resume().then(go); return 1; })()
        """)
    }

    /// The pulse's audio context goes to sleep again, so that only the song makes sound.
    func endPulse() async {
        await run("window.__lyraPulse && __lyraPulse.suspend(); 1")
    }

    private static let media = "(document.querySelector('#movie_player video') || document.querySelector('video'))"

    /// Stops just before the end: the page would go on to its next song.
    private static let endGuard = """
    { const v = \(media), mp = document.getElementById('movie_player');
      const ad = mp && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting'));
      if (window.__lyraScan && v && !ad && !v.paused && v.duration > 5 && v.duration - v.currentTime < 0.35) v.pause(); }
    """

    private static let stateScript = """
    (() => { const v = \(media), mp = document.getElementById('movie_player'), h = window.__lyraHold;
      \(endGuard)
      let id = '', play = '';
      try { id = (mp.getVideoData() || {}).video_id || ''; } catch (e) {}
      try { play = (mp.getPlayerResponse().playabilityStatus || {}).status || ''; } catch (e) {}
      return [performance.timeOrigin + performance.now(), v ? v.currentTime : 0, v && isFinite(v.duration) ? v.duration : 0, v ? v.playbackRate : 0,
        !v || v.paused ? 1 : 0, v && v.seeking ? 1 : 0, v ? v.readyState : 0,
        mp && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting')) ? 1 : 0,
        !h || h.held ? 1 : 0, v ? v.volume : 1, id, document.title.slice(0, 120), play]; })()
    """

    /// Runs before the page's own scripts. Every media element is really muted while held, and really at `volume` ever
    /// after, while the page keeps reading back what it set itself.
    ///
    /// The song must not be macOS's "now playing" either: Control Center would show it, media keys would play and pause
    /// it instead of a deck, and headphones nobody wears would pause it at once. WebKit reports one player of a page, the
    /// one a person touched last. So a silent one that never plays gets that touch, and should a command still arrive,
    /// nothing answers it.
    private static let holdScript = """
    (() => {
      if (window.__lyraHold) return;
      const proto = HTMLMediaElement.prototype, quiet = \(volume);
      const M = Object.getOwnPropertyDescriptor(proto, 'muted'), V = Object.getOwnPropertyDescriptor(proto, 'volume');
      const muted = new WeakMap(), level = new WeakMap(), seen = new Set();
      let held = true;
      const see = (el) => {
        for (const r of seen) { const e = r.deref(); if (!e) seen.delete(r); else if (e === el) return; }
        seen.add(new WeakRef(el));
      };
      const press = (el) => {
        see(el);
        if (Math.abs(V.get.call(el) - quiet) > 1e-6) V.set.call(el, quiet);
        if (held && !M.get.call(el)) M.set.call(el, true);
      };
      Object.defineProperty(proto, 'muted', { configurable: false, enumerable: true,
        get() { return muted.has(this) ? muted.get(this) : false; },
        set(v) { see(this); muted.set(this, !!v); M.set.call(this, held || !!v); } });
      Object.defineProperty(proto, 'volume', { configurable: false, enumerable: true,
        get() { return level.has(this) ? level.get(this) : 1; },
        set(v) { v = Number(v); if (!(v >= 0 && v <= 1)) return V.set.call(this, v);
          const was = level.has(this) ? level.get(this) : 1; level.set(this, v); press(this);
          if (was !== v) setTimeout(() => this.dispatchEvent(new Event('volumechange')), 0); } });
      const play = proto.play, pause = proto.pause;
      proto.play = function () { press(this); return play.apply(this, arguments); };
      const create = Document.prototype.createElement;
      Document.prototype.createElement = function (tag, options) {
        const el = create.call(this, tag, options);
        if (el instanceof HTMLMediaElement) press(el);
        return el;
      };
      for (const type of ['loadstart', 'loadedmetadata', 'play', 'playing'])
        document.addEventListener(type, (e) => { if (e.target instanceof HTMLMediaElement) press(e.target); }, true);
      const each = (f) => { document.querySelectorAll('audio, video').forEach(see); for (const r of seen) { const e = r.deref(); if (e) f(e); } };
      let silent = null;
      const standIn = () => {
        if (!silent) {
          const bytes = new Uint8Array(8044).fill(128), v = new DataView(bytes.buffer);   // a second of silence
          [[0, 'RIFF'], [8, 'WAVE'], [12, 'fmt '], [36, 'data']].forEach(([at, tag]) => { for (let i = 0; i < 4; i++) bytes[at + i] = tag.charCodeAt(i); });
          [[4, 8036], [16, 16], [24, 8000], [28, 8000], [40, 8000]].forEach(([at, n]) => v.setUint32(at, n, true));
          [[20, 1], [22, 1], [32, 1], [34, 8]].forEach(([at, n]) => v.setUint16(at, n, true));
          silent = create.call(document, 'audio');
          silent.preload = 'auto';
          silent.src = URL.createObjectURL(new Blob([bytes], { type: 'audio/wav' }));
        }
        M.set.call(silent, held);
        pause.call(silent);
      };
      try {
        const keys = navigator.mediaSession, shared = MediaSession.prototype, answer = shared.setActionHandler;
        for (const key of ['play', 'pause', 'stop', 'seekbackward', 'seekforward', 'seekto', 'previoustrack', 'nexttrack'])
          try { answer.call(keys, key, () => {}); } catch (e) {}
        shared.setActionHandler = shared.setPositionState = () => {};
        for (const word of ['metadata', 'playbackState']) Object.defineProperty(shared, word, { get: () => null, set() {} });
      } catch (e) {}
      window.__lyraHold = { standIn,
        on: () => { held = true; each(press); standIn(); return held; },
        off: () => { held = false; standIn(); each((el) => { press(el); M.set.call(el, muted.get(el) === true); }); return held; },
        get held() { return held; } };
    })();
    """

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame ?? true, let url = action.request.url else { return decisionHandler(.allow) }
        decisionHandler(StreamingService.youtubeMusic.allowsNavigation(to: url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === arriving { hasArrived = true }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { loadFailed = true }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadFailed = true }
}

extension SerializableCookie {
    var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path.isEmpty ? "/" : path
        ]
        if isSecure { properties[.secure] = "TRUE" }
        if let expiresDate { properties[.expires] = expiresDate }
        return HTTPCookie(properties: properties)
    }
}
