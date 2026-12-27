import Foundation

/// The page script the hidden resolver web view runs (as an expression, once per poll) on a
/// music.youtube.com/search page. It only reads: it never clicks, scrolls or posts a message.
///
/// It returns a JSON string `{"state","q","rows":[...]}`:
/// - state `loading` (no shelves yet), `ready` (rows found), `empty` (a "no results" message) or
///   `interstitial` (a consent page or any host other than music.youtube.com);
/// - q is the page's `q` parameter, so a stale page from the previous search can be told apart;
/// - each row is `{videoID,title,artist,album,durationText,playsText,shelf}` with shelf one of
///   `songs`, `videos`, `topResult` (only when the top card is a song) or `other`.
///
/// Everything it returns is untrusted: `SearchPageSnapshot.decode` validates IDs, caps lengths and
/// parses durations on the Swift side. Row structure follows the page script that already reads
/// playlists in SharedYTMusicWebStore (`.title-column`, `.secondary-flex-columns`, "N plays" parts).
enum YouTubeMusicSearchScript {
    static let source = #"""
    (() => {
      try {
        const out = { state: 'loading', q: null, rows: [] };
        const host = location.hostname || '';
        if (host) {
          try { out.q = new URLSearchParams(location.search).get('q'); } catch (e) {}
        }
        if (!host) return JSON.stringify(out);
        if (host !== 'music.youtube.com' || document.querySelector('form[action*="consent"]')) {
          out.state = 'interstitial';
          return JSON.stringify(out);
        }
        if (location.pathname !== '/search') return JSON.stringify(out);

        const DURATION = /^(?:\d{1,2}:)?\d{1,3}:\d{2}$/;
        const PLAYS = /^[\d.,]+\s?[KMBkmb]?\s+(plays?|views?)$/i;
        const KIND = /^(song|video|single|album|ep|playlist|artist|episode|podcast|profile)$/i;
        const OTHER_SHELF = /^(albums?|artists?|playlists?|featured playlists?|community playlists?|profiles?|podcasts?|episodes?)$/i;

        const clean = t => (t || '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 200);
        const textOf = el => clean(el && el.textContent);
        const videoIDFrom = root => {
          const link = root && root.querySelector('a[href*="watch?v="]');
          const m = link && link.href && link.href.match(/[?&]v=([A-Za-z0-9_-]{11})/);
          return m ? m[1] : null;
        };

        // The bullet-separated parts of a subtitle: "Song • Artist • Album • 3:45".
        const partsOf = container => {
          if (!container) return [];
          const leaves = Array.from(container.querySelectorAll('yt-formatted-string')).filter(e => !e.querySelector('yt-formatted-string'));
          const texts = leaves.length ? leaves.map(e => e.textContent) : [container.textContent];
          const parts = [];
          texts.forEach(t => (t || '').split('•').forEach(p => { p = clean(p); if (p) parts.push(p); }));
          return parts;
        };

        // Sorts the parts into kind, duration, plays text and the leftover [artist, album].
        const classify = parts => {
          let kind = '', duration = '', plays = '';
          const rest = [];
          parts.forEach((p, i) => {
            if (i === 0 && KIND.test(p)) { kind = p.toLowerCase(); return; }
            if (DURATION.test(p)) { if (!duration) duration = p; return; }
            if (PLAYS.test(p)) { if (!plays) plays = p; return; }
            rest.push(p);
          });
          return { kind, duration, plays, artist: rest[0] || '', album: rest[1] || '' };
        };

        const rows = [];
        const push = (videoID, title, info, shelf) => {
          if (!videoID || !title || rows.length >= 60) return;
          rows.push({ videoID, title, artist: info.artist, album: info.album, durationText: info.duration, playsText: info.plays, shelf });
        };

        const shelfTitleOf = shelf => {
          const candidates = shelf.querySelectorAll('h2, yt-formatted-string.title, .title');
          for (const el of candidates) {
            if (el.closest('ytmusic-responsive-list-item-renderer')) continue;
            const t = textOf(el);
            if (t) return t;
          }
          return '';
        };

        const shelves = document.querySelectorAll('ytmusic-card-shelf-renderer, ytmusic-shelf-renderer');
        shelves.forEach(shelf => {
          if (shelf.tagName === 'YTMUSIC-CARD-SHELF-RENDERER') {
            // The top result card: only counted when it is a song (or a video, treated as one).
            const info = classify(partsOf(shelf.querySelector('.subtitle')));
            const title = textOf(shelf.querySelector('.title'));
            if (info.kind === 'song') push(videoIDFrom(shelf), title, info, 'topResult');
            else if (info.kind === 'video') push(videoIDFrom(shelf), title, info, 'videos');
            return;
          }
          const name = shelfTitleOf(shelf);
          let shelfKind = /^songs?$/i.test(name) ? 'songs' : /^videos?$/i.test(name) ? 'videos' : 'other';
          const items = Array.from(shelf.querySelectorAll('ytmusic-responsive-list-item-renderer')).slice(0, 25);
          if (shelfKind === 'other' && !OTHER_SHELF.test(name)) {
            // A shelf title in another language: wide thumbnails mean videos, square ones songs.
            const img = items.length ? items[0].querySelector('img') : null;
            const w = img ? (img.naturalWidth || img.width) : 0, h = img ? (img.naturalHeight || img.height) : 0;
            if (w && h && items.some(r => videoIDFrom(r))) shelfKind = (w / h) >= 1.4 ? 'videos' : 'songs';
          }
          items.forEach(row => {
            const videoID = videoIDFrom(row);
            if (!videoID) return;
            const title = textOf(row.querySelector('.title-column yt-formatted-string.title, .title-column .title, yt-formatted-string.title, .title'));
            const info = classify(partsOf(row.querySelector('.secondary-flex-columns')));
            push(videoID, title, info, shelfKind);
          });
        });

        if (rows.length) {
          out.state = 'ready';
          out.rows = rows;
        } else if (document.querySelector('ytmusic-message-renderer')) {
          out.state = 'empty';
        }
        return JSON.stringify(out);
      } catch (err) {
        return JSON.stringify({ state: 'loading', q: null, rows: [] });
      }
    })()
    """#
}
