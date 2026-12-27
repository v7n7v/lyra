import Foundation

// Phase D shared contract (orchestrator scaffold), implemented by S2 for Apple Music and Spotify. Consumer: S3.
//
// Library page scripts: JavaScript injected (document end, main frame) into the Library's web view for
// a service's player page. They add the keys A, B and + to every song (the same three as in Lyra's own list), let
// songs be dragged to a deck, read a whole playlist for "Add all to Up next", and talk to the app ONLY through
// `window.webkit.messageHandlers.lyra.postMessage(body)` with these bodies:
//
//   { action: "load", deck: "A" | "B", trackID: String, title: String, artist: String,
//     artworkURL: String | null, autoPlay: Bool | undefined }
//   { action: "queueItems", source: String,             // playlist / album name, shown in the status line
//     items: [ { trackID: String, title: String, artist: String,
//                durationSeconds: Number | null, artworkURL: String | null } ] }
//   { action: "dragStart", title: String }   { action: "dragEnd" }
//   { action: "copyLink", url: String }
//
// `trackID` is the service's own ID (no key prefix). The app accepts messages only from
// `service.playerOrigins` main frames and validates every field (see StreamImportParser).
// The app starts the playlist scrape by evaluating `window.__lyraQueuePlaylist && window.__lyraQueuePlaylist()`;
// the page answers with one "queueItems" message, or none when the page shows no playlist/album.
// YouTube Music has a script of its own: ServicePageScripts+YouTubeMusic.swift.
//
// Design notes for the two scripts below (shared body + a small per-service config):
//  - Read-only on the page: they never make network requests and never change page state except
//    adding the keys to songs (ServicePageScripts+Keys.swift) and marking songs draggable.
//  - Rows are decorated once (a MutationObserver, throttled), but the track ID and metadata are read
//    again at click / drag time, because Spotify recycles row elements as the list scrolls.
//  - Every selector lives in the per-service config, with fallbacks; a selector that stops matching
//    makes the affordances disappear, never the page break (everything is wrapped in try/catch).

public enum ServicePageScripts {
    /// The script of `service`'s pages in the song list.
    public static func libraryScript(for service: StreamingService) -> String {
        switch service {
        case .youtubeMusic: return youtubeMusicScript
        case .appleMusic: return assemble(config: appleMusicConfig)
        case .spotify: return assemble(config: spotifyConfig)
        }
    }

    // MARK: Crate player-bar hiding (crate web views only)

    /// The crate (Library) web views are for browsing, but they can still play a preview when the DJ clicks a
    /// row or a play button in the page (the YouTube Music crate allows media without a gesture; a Spotify /
    /// Apple Music play can be audible too). The services' own bottom player bars cost a laptop screen
    /// 60-110 pt of rows, so they are hidden ONLY WHILE THE CRATE PAGE IS SILENT: every rule below is scoped
    /// under `crateSilentSelector` (`html:not(.lyra-crate-audible)`), and `crateAudibleJS` toggles that class
    /// on `<html>` while any media element is playing, so a preview always has its bar (pause button,
    /// YouTube Music's keys A, B and +) back on screen. The rules are CSS only, scoped, and harmless
    /// when a selector stops matching; nothing is removed from the DOM and no browse, search, sign-in or
    /// consent control is hidden. They are injected only by the crate's page scripts (`libraryScript`), never by
    /// the deck helpers or the AI DJ's hidden search page. Each block carries `crateHideMarker` so tests can tell the crate scripts from
    /// the others.
    public static let crateHideMarker = "lyra-crate-hide-player-bar"

    /// Class set on `<html>` while a crate page is playing audio or video.
    public static let crateAudibleClass = "lyra-crate-audible"

    /// Prefix of every hide rule: only while the page is silent.
    public static let crateSilentSelector = "html:not(.\(crateAudibleClass))"

    /// Crate page script snippet (no template literals, no backslashes: it is spliced into both a Swift
    /// string and a raw string). Capture-phase listeners on `document` track which media elements are
    /// playing (media events do not bubble but do reach a capture listener on `document`); the page also
    /// counts as audible when `navigator.mediaSession.playbackState` is 'playing' or Spotify's now-playing
    /// bar shows a pause button, which covers players that keep a detached media element. The class is
    /// removed only after a short silent delay (one event-driven timeout, no polling).
    public static let crateAudibleJS = """
        /* \(crateHideMarker) audible tracker */
        {
          const AUDIBLE_CLASS = '\(crateAudibleClass)';
          const HIDE_DELAY_MS = 2000;
          const playing = new Set();
          let hideTimer = 0;
          // Two signals: media elements seen by the capture listeners below (attached to the document only),
          // and the service's own playing state, for players that keep a detached media element.
          const audibleNow = () => {
            for (const m of Array.from(playing)) {
              if (!m.isConnected || m.paused || m.ended) playing.delete(m);
            }
            if (playing.size > 0) return true;
            try {
              if (navigator.mediaSession && navigator.mediaSession.playbackState === 'playing') return true;
            } catch (e) {}
            try {
              if (document.querySelector('[data-testid="now-playing-bar"] [data-testid="control-button-pause"], [data-testid="now-playing-bar"] [data-testid="control-button-playpause"][aria-label*="ause"]')) return true;
            } catch (e) {}
            return false;
          };
          // The class turns on at once; it turns off only after the page has stayed silent for HIDE_DELAY_MS
          // (one event-driven timeout, not a poll), so pausing or a track change does not make the bar and
          // the list jump.
          const sync = () => {
            try {
              const root = document.documentElement;
              if (audibleNow()) {
                if (hideTimer) { clearTimeout(hideTimer); hideTimer = 0; }
                root.classList.add(AUDIBLE_CLASS);
              } else if (root.classList.contains(AUDIBLE_CLASS) && !hideTimer) {
                hideTimer = setTimeout(() => {
                  hideTimer = 0;
                  try { if (!audibleNow()) document.documentElement.classList.remove(AUDIBLE_CLASS); } catch (e) {}
                }, HIDE_DELAY_MS);
              }
            } catch (e) {}
          };
          const onEvent = (e) => {
            try {
              const t = e.target;
              if (!t || (t.tagName !== 'AUDIO' && t.tagName !== 'VIDEO')) return;
              if (e.type === 'playing') playing.add(t); else playing.delete(t);
              sync();
            } catch (err) {}
          };
          for (const type of ['playing', 'pause', 'ended', 'emptied']) {
            document.addEventListener(type, onEvent, true);
          }
          // The Spotify / Apple Music scripts call this from their throttled MutationObserver scan.
          window.__lyraCrateAudibleSync = sync;
          sync();
        }
        """

    /// YouTube Music: hide the player bar and the background plate behind it, and zero the bar-height
    /// variable the layout uses to reserve bottom space (list padding, side-nav height).
    public static let youtubeMusicCrateHidePlayerBarCSS = """
        /* \(crateHideMarker) */
        \(crateSilentSelector) ytmusic-player-bar,
        \(crateSilentSelector) ytmusic-app-layout > [slot="player-bar"],
        \(crateSilentSelector) #player-bar-background {
          display: none !important;
        }
        \(crateSilentSelector),
        \(crateSilentSelector) ytmusic-app,
        \(crateSilentSelector) ytmusic-app-layout,
        \(crateSilentSelector) #layout {
          --ytmusic-player-bar-height: 0px !important;
        }
        """

    /// Spotify: hide the now-playing bar. The page grid's bottom row is `auto`, so it collapses with it.
    public static let spotifyCrateHidePlayerBarCSS = """
        /* \(crateHideMarker) */
        \(crateSilentSelector) [data-testid="now-playing-bar"],
        \(crateSilentSelector) .Root__now-playing-bar {
          display: none !important;
        }
        """

    /// Apple Music: hide the floating player bar (`div.player-bar[data-testid="player-bar"]`, holding the
    /// `chrome-player` with transport controls and volume) together with its 20 px margin. Sign-in lives
    /// outside the bar. `amp-chrome-player` stays as a fallback for older builds.
    public static let appleMusicCrateHidePlayerBarCSS = """
        /* \(crateHideMarker) */
        \(crateSilentSelector) [data-testid="player-bar"],
        \(crateSilentSelector) .player-bar.player-bar__floating-player,
        \(crateSilentSelector) amp-chrome-player {
          display: none !important;
        }
        """

    // MARK: Crate sidebar hiding (crate web views only)

    /// The streaming sites sit inside Lyra's crate, whose own sources sidebar already does the navigating, so
    /// each site's own left navigation (YouTube Music guide, Spotify "Your Library" / main nav, Apple Music
    /// sidebar) is hidden too: at 1320x840 the centre column is about 745 pt wide and those columns would
    /// take a large share of it. Unlike the player bars these do not depend on the page being silent. The
    /// rules are CSS only (nothing is removed from the DOM), they zero the layout variable that reserves the
    /// column where the site has one, and they are injected through the same crate-only scripts as the
    /// player-bar rules (`crateHideCSS(for:)`), never by the deck helpers or the AI DJ's hidden search page.
    /// Search, sign-in, consent and the top bars are never touched.
    public static let youtubeMusicCrateHideSidebarCSS = """
        /* \(crateHideMarker) sidebar */
        tp-yt-app-drawer#guide,
        ytmusic-guide-renderer,
        #guide-wrapper,
        ytmusic-app-layout > [slot="guide"],
        #mini-guide {
          display: none !important;
        }
        ytmusic-app-layout {
          --ytmusic-guide-width: 0px !important;
          --ytmusic-mini-guide-width: 0px !important;
        }
        ytmusic-app-layout #content,
        ytmusic-app-layout > [slot="content"] {
          margin-left: 0 !important;
          padding-left: 0 !important;
        }
        """

    /// Spotify: hide the left navigation / library column and give its grid column back.
    public static let spotifyCrateHideSidebarCSS = """
        /* \(crateHideMarker) sidebar */
        #Desktop_LeftSidebar_Id,
        .Root__nav-bar,
        [data-testid="left-sidebar"] {
          display: none !important;
        }
        html,
        .Root__top-container {
          --left-sidebar-width: 0px !important;
          --panel-gap: 0px !important;
        }
        """

    /// Apple Music: hide the sidebar and give its room back. Below 484 pt the site has a bar on top instead of the
    /// column.
    public static let appleMusicCrateHideSidebarCSS = """
        /* \(crateHideMarker) sidebar */
        [data-testid="navigation"],
        [data-testid="sidebar"],
        .app-container > .navigation,
        amp-sidebar {
          display: none !important;
        }
        @media (min-width: 484px) {
          .app-container {
            --web-navigation-width: 0px !important;
            grid-template-columns: 0px minmax(0, 1fr) !important;
          }
        }
        """

    /// Every crate-only hide rule for `service` (player bar while silent plus the site's own sidebar): the
    /// stylesheet the crate page scripts inject.
    public static func crateHideCSS(for service: StreamingService) -> String {
        switch service {
        case .youtubeMusic: return youtubeMusicCrateHidePlayerBarCSS + "\n" + youtubeMusicCrateHideSidebarCSS
        case .spotify: return spotifyCrateHidePlayerBarCSS + "\n" + spotifyCrateHideSidebarCSS
        case .appleMusic: return appleMusicCrateHidePlayerBarCSS + "\n" + appleMusicCrateHideSidebarCSS
        }
    }

    private static func assemble(config: String) -> String {
        "(() => {\n  'use strict';\n  if (window.__lyraLibraryInstalled) return;\n  window.__lyraLibraryInstalled = true;\n"
            + config + sharedBody + "\n" + crateAudibleJS + "\n})();\n"
    }

    // MARK: Apple Music (music.apple.com)

    /// Config for Apple Music's web app. The songs of an album, a playlist or the library are `.songs-list-row` (newer
    /// builds also tag them `data-testid="track-list-item"`); a search shows its songs as small tiles and the best ones as
    /// cards. The song's catalog ID rides on any link in it as `?i=<id>` (the album link) or `/song/<id>`; library songs
    /// carry `?i=i.<id>`.
    private static let appleMusicConfig = #"""
      const SERVICE = 'appleMusic';
      const SERVICE_NAME = 'Apple Music';
      const HOST = 'music.apple.com';
      const ID_RE = /[?&]i=(\d{1,12}|i\.[A-Za-z0-9]{6,40})(?![A-Za-z0-9.])|\/song\/(?:[^\/?#]+\/)?(\d{1,12})(?![A-Za-z0-9])/;
      const ROW_SELECTOR = '.songs-list-row, [data-testid="track-list-item"]';
      const KEY_SELECTOR = ROW_SELECTOR + ', [data-testid="track-lockup"], [data-testid="top-search-result"]';
      // The song list is a table with fixed columns: the keys get one of their own, so nothing else moves.
      const KEY_PLACES_CSS = `
        .songs-list__header::after { content: ''; display: table-cell; width: 124px; }
        .songs-list-row > .lyra-keys { display: table-cell; vertical-align: middle; text-align: right; white-space: nowrap; }
        .songs-list-row > .lyra-keys > .lyra-key + .lyra-key { margin-left: 5px; }
        [data-testid="top-search-result"] > .lyra-keys { position: absolute; top: 12px; right: 12px; }
        [data-testid="top-search-result"].lyra-keyed > .top-search-lockup__content { padding-inline-end: 124px; }
        \#(tileKeysCSS("[data-testid=\"track-lockup\"]", place: "right: 34px; top: 50%; transform: translateY(-50%);"))
      `;
      const CRATE_HIDE_CSS = `\#(appleMusicCrateHidePlayerBarCSS)\n\#(appleMusicCrateHideSidebarCSS)`;

      function rowID(row) {
        const links = row.querySelectorAll('a[href]');
        for (const a of links) {
          const m = ID_RE.exec(a.href || '');
          if (m) return m[1] || m[2];
        }
        return null;
      }

      // Apple serves cover art as <picture><source srcset="url 80w, url 160w">; the <img> is often a
      // placeholder until it scrolls into view. Take the biggest candidate and ask for a 300px version.
      function artFrom(el) {
        if (!el) return '';
        let url = '';
        const srcsetOf = n => (n && (n.getAttribute('srcset') || '')) || '';
        const sources = el.querySelectorAll('source[srcset], img[srcset]');
        for (const s of sources) {
          const parts = srcsetOf(s).split(',').map(p => p.trim().split(/\s+/)[0]).filter(Boolean);
          if (parts.length) { url = parts[parts.length - 1]; break; }
        }
        if (!url) {
          const img = el.querySelector('img');
          if (img && img.src) url = img.src;
        }
        if (url.indexOf('https://') !== 0) return '';
        return url.replace(/\/\d+x\d+[a-z]*\.(jpe?g|png|webp)(\?.*)?$/i, '/300x300bb.jpg');
      }

      function pageInfo() {
        const titleEl = document.querySelector('[data-testid="non-editable-product-title"], .headings__title, main h1, h1');
        let title = txt(titleEl);
        if (!title) title = (document.title || '').replace(/\s+on Apple Music.*$/i, '').trim();
        const subtitle = document.querySelector('.headings__subtitles, [data-testid="product-subtitles"]');
        const artistLink = subtitle && subtitle.querySelector('a');
        const header = document.querySelector('.product-page-header, [data-testid="product-header"], header');
        return {
          title,
          artist: txt(artistLink) || txt(subtitle),
          art: artFrom(header) || artFrom(document.querySelector('main'))
        };
      }

      function rowInfo(row, header) {
        const trackID = rowID(row);
        if (!trackID) return null;
        const title = txt(row.querySelector('.songs-list-row__song-name, [data-testid="track-title"], [data-testid="track-lockup-title"], [data-testid="top-search-result-title"]'));
        let artist = txt(row.querySelector('.songs-list-row__by-line, [data-testid="track-title-by-line"], [data-testid="track-lockup-subtitle"]'));
        // A card says "Song · Artist".
        if (!artist) artist = txt(row.querySelector('[data-testid="top-search-result-subtitle"]')).split('·').slice(1).join('·').trim();
        if (!artist && header) artist = header.artist;      // album pages omit the artist column
        const durationSeconds = clock(txt(row.querySelector('.songs-list-row__length, [data-testid="track-duration"], time')));
        return { trackID, title, artist, durationSeconds, artworkURL: artFrom(row) || (header ? header.art : '') };
      }

      function isQueueablePath() {
        return /\/(album|playlist|library)\//.test(location.pathname) || /\/library\/songs/.test(location.pathname);
      }

      // A library/playlist play can be audible while browsing; keep the Library quiet when loading a deck.
      function pauseLocal() {
        document.querySelectorAll('audio, video').forEach(m => { try { if (!m.paused) m.pause(); } catch (e) {} });
      }
    """#

    // MARK: Spotify (open.spotify.com)

    /// Config for Spotify's web player. Track rows are `[data-testid="tracklist-row"]`; the title is a
    /// link to `/track/<22-char id>`, artists link to `/artist/…`, and the duration is the last grid
    /// cell that reads like a clock. Spotify virtualizes long lists (only rows near the viewport exist).
    /// A search shows its best hit as a card, which can be a song.
    private static let spotifyConfig = #"""
      const SERVICE = 'spotify';
      const SERVICE_NAME = 'Spotify';
      const HOST = 'open.spotify.com';
      const ID_RE = /\/track\/([A-Za-z0-9]{22})(?![A-Za-z0-9])/;
      const ROW_SELECTOR = '[data-testid="tracklist-row"]';
      const KEY_SELECTOR = ROW_SELECTOR + ', [data-testid="top-result-card"]';
      // Rows and the line with the headings leave room for the keys at their end. A narrow row has none to spare: there the
      // keys take the place of its last column (the song's length and Spotify's own small buttons). The page itself asks for
      // 800 px; with two pages side by side the keys would be out of sight on the right.
      const KEY_PLACES_CSS = `
        body { min-width: 0 !important; }
        [data-testid="tracklist-row"], [role="row"][aria-rowindex="1"][data-preserve-tracklist-selection] { padding-right: 126px !important; }
        [data-testid="tracklist-row"] > .lyra-keys { position: absolute; right: 12px; top: 50%; transform: translateY(-50%); }
        [role="row"]:has(> [data-testid="tracklist-row"]) { container-type: inline-size; }
        @container (max-width: 520px) {
          [data-testid="tracklist-row"] { padding-right: 16px !important; }
          [data-testid="tracklist-row"] > div:last-of-type { visibility: hidden; }
        }
        @media (max-width: 588px) {
          [role="row"][aria-rowindex="1"][data-preserve-tracklist-selection] { padding-right: 16px !important; }
          [role="row"][aria-rowindex="1"][data-preserve-tracklist-selection] > div:last-of-type { visibility: hidden; }
        }
        [data-testid="top-result-card"] > .lyra-keys { position: absolute; top: 20px; right: 20px; }
      `;
      const CRATE_HIDE_CSS = `\#(spotifyCrateHidePlayerBarCSS)\n\#(spotifyCrateHideSidebarCSS)`;

      function rowID(row) {
        const links = row.querySelectorAll('a[href*="/track/"]');
        for (const a of links) {
          const m = ID_RE.exec(a.href || '');
          if (m) return m[1];
        }
        return null;
      }

      // Row thumbnails are 64px (".../ab67616d00004851…"); the 300px variant uses the 00001e02 prefix.
      function artFrom(img) {
        const url = img && img.src ? img.src : '';
        if (url.indexOf('https://') !== 0) return '';
        return url.replace(/\/image\/ab67616d0000(4851|1e02|b273)/, '/image/ab67616d00001e02');
      }

      function pageInfo() {
        const titleEl = document.querySelector('[data-testid="entityTitle"] h1, [data-testid="entityTitle"], main h1, h1');
        let title = txt(titleEl);
        if (!title) title = (document.title || '').replace(/\s*[|•\-].*Spotify.*$/i, '').trim();
        const creator = document.querySelector('[data-testid="creator-link"], main header a[href*="/artist/"]');
        const img = document.querySelector('[data-testid="entity-image"] img, [data-testid="playlist-image"] img, main header img, main img');
        return { title, artist: txt(creator), art: artFrom(img) };
      }

      function rowInfo(row, header) {
        const trackID = rowID(row);
        if (!trackID) return null;
        let title = '';
        for (const a of row.querySelectorAll('a[href*="/track/"]')) { title = txt(a); if (title) break; }
        const artists = [];
        row.querySelectorAll('a[href*="/artist/"]').forEach(a => { const t = txt(a); if (t && artists.indexOf(t) < 0) artists.push(t); });
        let artist = artists.join(', ');
        if (!artist && header) artist = header.artist;
        let durationSeconds = null;
        row.querySelectorAll('[role="gridcell"]').forEach(c => { const d = clock(txt(c)); if (d !== null) durationSeconds = d; });
        return { trackID, title, artist, durationSeconds, artworkURL: artFrom(row.querySelector('img')) || (header ? header.art : '') };
      }

      function isQueueablePath() {
        return /(^|\/)(playlist|album)\/[A-Za-z0-9]{22}/.test(location.pathname) || /\/collection\/tracks/.test(location.pathname);
      }

      // Keep the Library quiet when a track is sent to a deck: press the now-playing bar's pause button.
      function pauseLocal() {
        const b = document.querySelector('[data-testid="now-playing-bar"] [data-testid="control-button-pause"], footer [data-testid="control-button-pause"], [data-testid="now-playing-bar"] [data-testid="control-button-playpause"][aria-label*="ause"]');
        if (b) { try { b.click(); } catch (e) {} }
      }
    """#

    // MARK: Shared body

    /// Everything that is the same for both services. Expects the config's `SERVICE`, `SERVICE_NAME`, `HOST`,
    /// `ROW_SELECTOR` (the songs of a list), `KEY_SELECTOR` (every song that gets the keys), `KEY_PLACES_CSS`, `rowID`,
    /// `rowInfo`, `pageInfo`, `isQueueablePath`, `pauseLocal`.
    private static let sharedBody = #"""

      if (location.hostname !== HOST) return;

      // ---- small helpers ----------------------------------------------------------
      const sleep = ms => new Promise(r => setTimeout(r, ms));
      const txt = el => (el && (el.textContent || '').trim()) || '';
      const post = body => { try { window.webkit.messageHandlers.lyra.postMessage(body); } catch (e) {} };
      const MAX = 500;

      // "3:45" / "1:02:03" -> seconds, else null.
      function clock(text) {
        const m = (text || '').trim().match(/^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})$/);
        if (!m) return null;
        return parseInt(m[1] || '0', 10) * 3600 + parseInt(m[2], 10) * 60 + parseInt(m[3], 10);
      }

      // ---- styles -----------------------------------------------------------------
      const style = document.createElement('style');
      style.id = 'lyra-svc-style';
      style.textContent = `\#(keysCSS)` + '\n' + KEY_PLACES_CSS + '\n' + CRATE_HIDE_CSS;
      (document.head || document.documentElement).appendChild(style);

      // ---- row actions ------------------------------------------------------------
      \#(keysJS)

      // The songs of an album name neither its artist nor its cover: those come from the top of the page.
      function infoFor(row) {
        try { return rowInfo(row, isQueueablePath() ? pageInfo() : null) || null; } catch (e) { return null; }
      }

      function triggerLoad(deck, row) {
        const info = infoFor(row);
        if (!info) return;
        try { pauseLocal(); } catch (e) {}
        post({
          action: 'load', deck, trackID: info.trackID,
          title: info.title || (SERVICE_NAME + ' Track'), artist: info.artist || '',
          artworkURL: info.artworkURL || null
        });
      }

      function triggerQueue(row) {
        const info = infoFor(row);
        if (!info) return;
        post({ action: 'queueItems', source: '', items: [info] });
      }

      function payloadURL(info) {
        return 'lyra://load?service=' + encodeURIComponent(SERVICE) +
          '&v=' + encodeURIComponent(info.trackID) +
          '&title=' + encodeURIComponent(info.title || '') +
          '&artist=' + encodeURIComponent(info.artist || '') +
          '&art=' + encodeURIComponent(info.artworkURL || '');
      }

      function decorate(row) {
        try {
          if (!row || row.dataset.lyraBound === '1') return;
          if (!rowID(row)) return;               // not a playable track row (yet)
          row.dataset.lyraBound = '1';
          // Keys in a corner need a positioned ancestor; never override an existing position
          // (Spotify positions some rows itself and relies on it).
          if (getComputedStyle(row).position === 'static') row.style.position = 'relative';
          addKeys(row, (deck) => triggerLoad(deck, row), () => triggerQueue(row));

          // Drag the row onto a deck.
          row.setAttribute('draggable', 'true');
          row.addEventListener('dragstart', (e) => {
            const info = infoFor(row);
            if (!info) return;
            const payload = payloadURL(info);
            if (e.dataTransfer) {
              e.dataTransfer.effectAllowed = 'copy';
              e.dataTransfer.setData('text/uri-list', payload);
              e.dataTransfer.setData('text/plain', payload);
            }
            post({ action: 'dragStart', title: info.title || (SERVICE_NAME + ' Track') });
          });
          row.addEventListener('dragend', () => post({ action: 'dragEnd' }));
        } catch (e) { /* never break the page */ }
      }

      function scan() {
        try { document.querySelectorAll(KEY_SELECTOR).forEach(decorate); } catch (e) {}
        try { if (window.__lyraCrateAudibleSync) window.__lyraCrateAudibleSync(); } catch (e) {}
      }

      // Throttled (not debounced): both players mutate their DOM constantly (progress bars), so a
      // debounce could starve; one scan per 300 ms at most.
      let scanPending = false;
      function scheduleScan() {
        if (scanPending) return;
        scanPending = true;
        setTimeout(() => { scanPending = false; scan(); }, 300);
      }
      new MutationObserver(scheduleScan).observe(document.documentElement, { childList: true, subtree: true });
      scan();

      // ---- Add all to Up next -----------------------------------------------------
      function scrollParentOf(el) {
        for (let n = el && el.parentElement; n; n = n.parentElement) {
          const oy = getComputedStyle(n).overflowY;
          if ((oy === 'auto' || oy === 'scroll') && n.scrollHeight > n.clientHeight + 4) return n;
        }
        return null;
      }

      // Called from Swift ("Add all to Up next"). Scrolls so lazily rendered rows appear, collects
      // up to MAX tracks, then posts ONE queueItems message. Returns true when a scan started.
      window.__lyraQueuePlaylist = function () {
        if (location.hostname !== HOST || window.__lyraQueueBusy || !isQueueablePath()) return false;
        window.__lyraQueueBusy = true;
        (async () => {
          let scroller = null;
          let startTop = 0;
          try {
            // Rows may not exist yet right after navigation.
            for (let waited = 0; waited < 3000 && !document.querySelector(ROW_SELECTOR); waited += 250) await sleep(250);
            const header = pageInfo();
            const seen = new Map();
            let stable = 0;
            let lastCount = -1;
            const first = document.querySelector(ROW_SELECTOR);
            scroller = scrollParentOf(first);
            startTop = scroller ? scroller.scrollTop : (window.scrollY || 0);
            for (let pass = 0; pass < 70 && seen.size < MAX && stable < 3; pass++) {
              let lastRow = null;
              document.querySelectorAll(ROW_SELECTOR).forEach(row => {
                lastRow = row;
                if (seen.size >= MAX) return;
                const info = rowInfo(row, header);
                if (info && !seen.has(info.trackID)) seen.set(info.trackID, info);
              });
              stable = seen.size === lastCount ? stable + 1 : 0;
              lastCount = seen.size;
              if (lastRow && stable < 3 && seen.size < MAX) {
                lastRow.scrollIntoView({ block: 'end' });
                await sleep(500);
              }
            }
            if (scroller) scroller.scrollTop = startTop; else window.scrollTo(0, startTop);
            post({ action: 'queueItems', source: header.title || '', items: Array.from(seen.values()) });
          } catch (err) {
            post({ action: 'queueItems', source: '', items: [] });
          } finally {
            window.__lyraQueueBusy = false;
          }
        })();
        return true;
      };
    """#
}
