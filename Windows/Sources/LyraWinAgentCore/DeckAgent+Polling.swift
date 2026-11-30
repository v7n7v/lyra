import Foundation
import LyraStreamingAdapters
import LyraCore

// Playback polling (every 0.12 s): the YouTube Music poll and the generic stream poll. Same scripts, same
// guards, same signature de-duplication as the Mac helper.
extension DeckAgent {
    func pollPlaybackState() {
        enforceLifetime()
        if currentService == .youtubeMusic {
            pollYouTubeState()
        } else {
            pollStreamState()
        }
    }

    /// Skips a poll while the previous script has not answered yet (WebView2's script round trip is slower than
    /// WebKit's, and a busy page would otherwise queue them up); gives up on an answer after a second.
    private func beginPoll() -> Bool {
        if let since = pollInFlightSince, Date().timeIntervalSince(since) < 1.0 { return false }
        pollInFlightSince = Date()
        return true
    }

    /// The shipped YouTube Music poll. Unchanged except that the element lookup tries YouTube's own
    /// selectors before the tracker, and the event carries the service.
    func pollYouTubeState() {
        guard beginPoll() else { return }
        let script = """
        (() => {
          // Hold every song a fraction before its end, so YouTube Music's autoplay never starts the next one
          // on this deck (installed once per page; the page is a single-page app, so it survives song changes).
          if (!window.__lyraEndHold) {
            window.__lyraEndHold = setInterval(() => {
              const v = document.querySelector('#movie_player video, video.html5-main-video, video');
              if (!v || v.paused || !isFinite(v.duration) || v.duration < 5) return;
              // An ad is never held: it has to run to its end for the song to start (without an account a
              // pre-roll ad plays first; holding it at its last 0.3 s would leave the deck stuck there).
              const pl = document.getElementById('movie_player');
              if (pl && pl.classList && (pl.classList.contains('ad-showing') || pl.classList.contains('ad-interrupting'))) return;
              if (v.duration - v.currentTime < 0.3) {
                try { v.pause(); } catch (_) {}
                const p = document.getElementById('movie_player');
                if (p && typeof p.pauseVideo === 'function') { try { p.pauseVideo(); } catch (_) {} }
              }
            }, 100);
          }
          const mp = document.getElementById('movie_player');
          const v = document.querySelector('#movie_player video, video.html5-main-video, video')
            || (window.__lyraActiveMedia && window.__lyraActiveMedia());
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
            title = document.title.replace(/ [-|] YouTube Music$/, '').trim();
            if (title === 'YouTube Music') title = '';
          }
          // An ad runs in the same player: its element's time, duration and rate are not the song's.
          const ad = !!(mp && mp.classList && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting')));
          return {
            ad: ad,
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
        host.evaluate(script) { [weak self] result in
            guard let self else { return }
            self.pollInFlightSince = nil
            guard self.currentService == .youtubeMusic, let info = result as? [String: Any] else { return }
            let paused = ScriptResult.bool(info["paused"]) ?? true
            let ad = ScriptResult.bool(info["ad"]) ?? false
            let adEnded = self.youtubeAdShowing && !ad
            self.youtubeAdShowing = ad
            let elementTime = ScriptResult.double(info["currentTime"]) ?? 0
            let elementDuration = ScriptResult.double(info["duration"]) ?? 0
            let elementRate = ScriptResult.double(info["playbackRate"]) ?? 1
            // During an ad the element is the ad's: report the SONG's last known time and duration (0 when none is
            // known yet, never the ad's) and the WANTED rate (so the app does not keep re-sending it).
            let currentTime: Double
            let duration: Double
            if ad {
                currentTime = self.youtubeSongTime
                duration = self.youtubeSongDuration
            } else {
                currentTime = elementTime
                duration = elementDuration
                self.youtubeSongTime = elementTime
                if elementDuration > 0 { self.youtubeSongDuration = elementDuration }
            }
            let playbackRate = (ad || adEnded) ? (self.desiredPlaybackRate ?? elementRate) : elementRate
            if ad {
                // Lyra's rate and key lock are never forced on the ad element.
            } else if adEnded {
                // The song is back: put the wanted rate and key lock on the element at once.
                if let want = self.desiredPlaybackRate { self.handle(.setPlaybackRate(want)) }
                if let keyLock = self.desiredKeyLock { self.applyKeyLock(keyLock) }
            } else {
                if let want = self.desiredPlaybackRate, abs(elementRate - want) > 1e-4 {
                    self.handle(.setPlaybackRate(want))
                }
                self.reapplyKeyLockIfNeeded()
            }
            let title = (info["title"] as? String) ?? ""
            let artist = (info["artist"] as? String) ?? ""
            let artworkURL = info["artworkURL"] as? String
            let videoID = info["videoID"] as? String

            // Backstop for YouTube's autoplay: the page moved on to another song by itself right after the
            // loaded one ended. Pause it and keep reporting nothing new; the deck stays on its finished song.
            if let expected = self.youtubeExpectedVideoID, let videoID, !videoID.isEmpty, videoID != expected,
               Date() >= self.cuePauseGuardUntil {
                let endedJustBefore = self.youtubeLastDuration > 0
                    && self.youtubeLastTime >= self.youtubeLastDuration - 4
                if endedJustBefore {
                    if !paused { self.host.evaluate(self.youTube.pauseScript) }
                    return
                }
                // Not at an end: YouTube swapped in its own ID for the same song (song vs. video); adopt it.
                self.youtubeExpectedVideoID = videoID
            }
            if videoID == self.youtubeExpectedVideoID, !ad {
                self.youtubeLastTime = currentTime
                if duration > 0 { self.youtubeLastDuration = duration }
            }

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
                if (!paused || needsSeek) && !ad {   // an ad is left alone: it has to run for the song to start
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

            self.deckAudioTick(playing: !reportedPaused)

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
                service: .youtubeMusic
            ))
        }
    }

    /// Position, duration, rate, volume and paused state of the active media element (any non-YouTube service).
    static let streamProbeJS = """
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
    func pollStreamState() {
        let service = currentService
        let token = loadToken
        // While a service switch is still navigating, the page shows the previous service's document:
        // its media element and Media Session belong to the old track and must not be reported as this one.
        // The page's URL already names the new page while the old document is still shown, so also wait
        // for the navigation to finish (streamPostLoadPending clears in handleStreamDidFinish).
        guard isOnPlayerPage(of: service), !streamPostLoadPending else { return }
        refreshStreamMetadataIfNeeded()
        guard beginPoll() else { return }
        host.evaluate(Self.streamProbeJS) { [weak self] result in
            guard let self else { return }
            self.pollInFlightSince = nil
            guard token == self.loadToken, service == self.currentService,
                  let info = result as? [String: Any] else { return }
            let has = ScriptResult.bool(info["has"]) ?? false
            let paused = has ? (ScriptResult.bool(info["paused"]) ?? true) : true
            let currentTime = ScriptResult.double(info["currentTime"]) ?? 0
            let mediaDuration = ScriptResult.double(info["duration"]) ?? 0
            let playbackRate = has ? (ScriptResult.double(info["playbackRate"]) ?? 1) : (self.desiredPlaybackRate ?? 1)
            let volume = ScriptResult.double(info["volume"]) ?? 1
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

            self.deckAudioTick(playing: !reportedPaused)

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

    func refreshStreamMetadataIfNeeded() {
        guard !metaInFlight, Date().timeIntervalSince(lastMetaFetch) >= 1.0 else { return }
        metaInFlight = true
        lastMetaFetch = Date()
        let token = loadToken
        host.evaluate(ServiceAdapters.adapter(for: currentService).metadataScript) { [weak self] result in
            guard let self else { return }
            self.metaInFlight = false
            guard token == self.loadToken, let meta = Self.parseMetadata(result) else { return }
            self.streamMeta = meta
        }
    }

    /// Parses an adapter metadata result (a JSON string or an object) into bounded plain strings.
    static func parseMetadata(_ value: Any?) -> StreamMetadata? {
        guard let dictionary = ScriptResult.dictionary(value) else { return nil }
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
        if let duration = ScriptResult.double(dictionary["duration"]), duration.isFinite, duration > 0 {
            meta.duration = duration
        }
        return meta
    }
}
