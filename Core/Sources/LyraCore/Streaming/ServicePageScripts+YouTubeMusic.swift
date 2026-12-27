import Foundation

// The script of the YouTube Music pages in the song list: the keys A, B and + on every song (the same three as in Lyra's own
// list), a right-click menu, dragging a song out, and "Add all to Up next". It speaks to the app with the messages described
// in ServicePageScripts.swift (`videoID` instead of `trackID`).

extension ServicePageScripts {
    public static let youtubeMusicScript = """
        (() => {
          if (location.hostname !== 'music.youtube.com') return;
          if (window.__lyraInjected) return;
          window.__lyraInjected = true;

          const style = document.createElement('style');
          style.textContent = `
            \(keysCSS)
            ytmusic-responsive-list-item-renderer > .lyra-keys, ytmusic-list-item-renderer > .lyra-keys { margin-left: 8px; }
            ytmusic-two-row-item-renderer { position: relative; }
            \(tileKeysCSS("ytmusic-two-row-item-renderer", place: "top: 8px; right: 8px;"))
            #gd-context-menu {
              position: fixed;
              z-index: 2147483647;
              min-width: 210px;
              padding: 6px;
              border-radius: 14px;
              background: rgb(34, 36, 44);
              border: 1px solid rgba(255, 255, 255, 0.22);
              box-shadow: 0 14px 36px rgba(0, 0, 0, 0.52);
              color: #fff;
              font: 500 12.5px/1.2 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
              display: none;
            }
            .gd-ctx-header {
              padding: 5px 10px 7px;
              font-size: 11px;
              font-weight: 600;
              color: rgba(255,255,255,0.58);
              border-bottom: 1px solid rgba(255,255,255,0.10);
              margin-bottom: 4px;
              max-width: 230px;
              overflow: hidden;
              text-overflow: ellipsis;
              white-space: nowrap;
            }
            .gd-ctx-item {
              display: flex;
              align-items: center;
              justify-content: space-between;
              width: 100%;
              padding: 7px 10px;
              border: none;
              border-radius: 9px;
              background: transparent;
              color: rgba(255,255,255,0.94);
              font: inherit;
              text-align: left;
              cursor: pointer;
            }
            .gd-ctx-item:hover {
              background: rgba(255, 255, 255, 0.14);
            }
            .gd-ctx-sep {
              height: 1px;
              background: rgba(255,255,255,0.10);
              margin: 4px 6px;
            }
            \(youtubeMusicCrateHidePlayerBarCSS)
            \(youtubeMusicCrateHideSidebarCSS)
          `;
          (document.head || document.documentElement).appendChild(style);

          \(crateAudibleJS)

          \(keysJS)

          const ROW_SELECTOR = 'ytmusic-responsive-list-item-renderer, ytmusic-list-item-renderer, ytmusic-two-row-item-renderer, ytmusic-player-bar';

          function videoIDFrom(root){
            if (!root) return null;
            const link = root.querySelector('a[href*="watch?v="], a[href*="youtu.be/"]');
            let href = link && link.href ? link.href : '';
            if (!href && root.tagName === 'YTMUSIC-PLAYER-BAR') {
              href = location.href;
            }
            if (!href) return null;
            const m = href.match(/[?&]v=([A-Za-z0-9_-]{11})/) || href.match(/youtu\\.be\\/([A-Za-z0-9_-]{11})/);
            return m ? m[1] : null;
          }

          function lyraPayloadURL(song){
            return 'lyra://load?v=' + encodeURIComponent(song.videoID) +
              '&title=' + encodeURIComponent(song.title) +
              '&artist=' + encodeURIComponent(song.artist) +
              '&art=' + encodeURIComponent(song.artworkURL);
          }

          // Whether the song starts or waits is the app's decision, as with A and B in its own list.
          function putOnDeck(deck, root){
            const song = songOf(root);
            if (!song) return;
            const previewMedia = document.querySelector('video, audio');
            if (previewMedia && !previewMedia.paused) { previewMedia.pause(); }
            window.webkit.messageHandlers.lyra.postMessage(Object.assign({ action: 'load', deck }, song));
          }

          function addToUpNext(root){
            const song = songOf(root);
            if (song) postQueueItems([song], '');
          }

          let ctxMenu = null;
          function closeContextMenu(){
            if (ctxMenu) ctxMenu.style.display = 'none';
          }

          function ensureContextMenu(){
            if (ctxMenu) return ctxMenu;
            ctxMenu = document.createElement('div');
            ctxMenu.id = 'gd-context-menu';
            document.body.appendChild(ctxMenu);
            document.addEventListener('click', closeContextMenu);
            document.addEventListener('scroll', closeContextMenu, true);
            document.addEventListener('keydown', (e) => {
              if (e.key === 'Escape') closeContextMenu();
            });
            return ctxMenu;
          }

          function openContextMenu(x, y, root){
            const id = videoIDFrom(root);
            if (!id) return false;
            const menu = ensureContextMenu();
            menu.replaceChildren();   // the page forbids innerHTML

            const header = document.createElement('div');
            header.className = 'gd-ctx-header';
            header.textContent = songOf(root).title;
            menu.appendChild(header);

            const items = [
              { label: 'Play on Deck A', fn: () => putOnDeck('A', root) },
              { label: 'Play on Deck B', fn: () => putOnDeck('B', root) },
              { label: 'Add to Up Next', fn: () => addToUpNext(root) }
            ];
            for (const item of items) {
              const btn = document.createElement('button');
              btn.className = 'gd-ctx-item';
              btn.textContent = item.label;
              btn.onclick = (e) => {
                e.stopPropagation();
                closeContextMenu();
                item.fn();
              };
              menu.appendChild(btn);
            }

            const sep = document.createElement('div');
            sep.className = 'gd-ctx-sep';
            menu.appendChild(sep);

            const copyBtn = document.createElement('button');
            copyBtn.className = 'gd-ctx-item';
            copyBtn.textContent = 'Copy Link';
            copyBtn.onclick = (e) => {
              e.stopPropagation();
              closeContextMenu();
              const ytURL = 'https://music.youtube.com/watch?v=' + id;
              window.webkit.messageHandlers.lyra.postMessage({ action: 'copyLink', url: ytURL });
              if (navigator.clipboard && navigator.clipboard.writeText) {
                navigator.clipboard.writeText(ytURL).catch(() => {});
              }
            };
            menu.appendChild(copyBtn);

            menu.style.display = 'block';
            const rect = menu.getBoundingClientRect();
            // clientWidth: beside the scroll bar, not under it.
            const posX = Math.min(x, Math.max(8, document.documentElement.clientWidth - rect.width - 10));
            const posY = Math.min(y, Math.max(8, window.innerHeight - rect.height - 10));
            menu.style.left = posX + 'px';
            menu.style.top = posY + 'px';
            return true;
          }

          function bindRowInteractions(root){
            if (!root || root.dataset.gdBound === '1') return;
            const id = videoIDFrom(root);
            if (!id) return;
            root.dataset.gdBound = '1';

            // 1. The keys
            if (!root.querySelector('.lyra-keys')) addKeys(root, (deck) => putOnDeck(deck, root), () => addToUpNext(root));

            // 2. Right-Click Context Menu
            root.addEventListener('contextmenu', (e) => {
              if (openContextMenu(e.clientX, e.clientY, root)) {
                e.preventDefault();
                e.stopPropagation();
              }
            });

            // 3. Drag-and-Drop Support
            root.setAttribute('draggable', 'true');
            root.addEventListener('dragstart', (e) => {
              const song = songOf(root);
              if (!song) return;
              const payload = lyraPayloadURL(song);
              if (e.dataTransfer) {
                e.dataTransfer.effectAllowed = 'copy';
                e.dataTransfer.setData('text/uri-list', payload);
                e.dataTransfer.setData('text/plain', payload);
              }
              window.webkit.messageHandlers.lyra.postMessage({ action: 'dragStart', title: song.title });
            });
            root.addEventListener('dragend', () => {
              window.webkit.messageHandlers.lyra.postMessage({ action: 'dragEnd' });
            });
          }

          // ---- What a row says -------------------------------------------------
          const QUEUE_MAX = 500;
          const NOT_AN_ARTIST = /^(song|video|single|album|ep|playlist|artist|episode|podcast)$/i;
          const PLAY_COUNT = /^[\\d.,]+[KMB]?\\s+(plays|views)$/i;

          function parseDuration(text){
            const m = (text || '').trim().match(/^(?:(\\d{1,2}):)?(\\d{1,2}):(\\d{2})$/);
            if (!m) return null;
            return parseInt(m[1] || '0', 10) * 3600 + parseInt(m[2], 10) * 60 + parseInt(m[3], 10);
          }

          function queueTextOf(el){
            return (el && (el.textContent || '').trim()) || '';
          }

          function pageHeaderInfo(){
            const h = document.querySelector('ytmusic-responsive-header-renderer, ytmusic-detail-header-renderer, ytmusic-immersive-header-renderer, ytmusic-editable-playlist-detail-header-renderer');
            if (!h) return { title: '', artist: '', art: '' };
            // The big picture is the cover; a small one beside the artist's name shows the artist.
            const img = Array.from(h.querySelectorAll('img')).sort((a, b) => b.clientWidth - a.clientWidth)[0];
            return {
              title: queueTextOf(h.querySelector('h1 yt-formatted-string, h1, .title')),
              artist: queueTextOf(h.querySelector('a[href*="channel/"]')),
              art: img && img.src && img.src.indexOf('https://') === 0 ? img.src : ''
            };
          }

          // The rows of an album name neither the artist nor a cover: the top of its page does. (The top of a playlist names
          // whoever made the list, which says nothing about its songs.)
          function albumInfo(){
            const isAlbum = /^\\/browse\\/MPRE/.test(location.pathname) || /[?&]list=OLAK/.test(location.search);
            return isAlbum ? pageHeaderInfo() : null;
          }

          // The song of a row, a cover or the player bar, as the page shows it; null when there is no playable video.
          function songOf(row, album = albumInfo()){
            const videoID = videoIDFrom(row);
            if (!videoID) return null;
            const titleEl = row.querySelector('.title-column yt-formatted-string.title, .title-column .title, yt-formatted-string.title, .title');
            const title = queueTextOf(titleEl) || queueTextOf(row.querySelector('[class*="title"]')) || 'YouTube Track';

            // Playlists have an Artist and an Album column; search rows have one "Song • Artist • Album • 3:45" line, and
            // so have covers and the player bar.
            let artist = '';
            let durationSeconds = null;
            const columns = row.querySelectorAll('.secondary-flex-columns yt-formatted-string, .secondary-flex-columns .byline');
            const secondary = columns.length ? columns : row.querySelectorAll('.byline, .subtitle');
            secondary.forEach((el, index) => {
              queueTextOf(el).split('\\u2022').map(s => s.trim()).filter(Boolean).forEach(part => {
                const d = parseDuration(part);
                if (d !== null) { if (durationSeconds === null) durationSeconds = d; return; }
                if (index === 0 && !artist && !NOT_AN_ARTIST.test(part) && !PLAY_COUNT.test(part)) artist = part;
              });
            });
            if (durationSeconds === null) {
              durationSeconds = parseDuration(queueTextOf(row.querySelector('.fixed-columns yt-formatted-string, .fixed-column, yt-formatted-string.fixed-column')));
            }
            if (!artist && album) artist = album.artist;
            if (!artist) artist = artistOfCard(row);

            const img = row.querySelector('img');
            let artworkURL = img && img.src && img.src.indexOf('https://') === 0 ? img.src : '';
            if (!artworkURL && album) artworkURL = album.art;
            if (!artworkURL) artworkURL = 'https://i.ytimg.com/vi/' + videoID + '/hqdefault.jpg';
            return { videoID, title, artist, durationSeconds, artworkURL };
          }

          // The card at the top of a search lists an artist's songs without repeating the name.
          function artistOfCard(row){
            const card = row.closest('ytmusic-card-shelf-renderer');
            const link = card && (card.querySelector('.title a[href], a.title[href]') || card.querySelector('a[href]'));
            const isArtist = /(^|\\/)(channel\\/|@)/.test((link && link.getAttribute('href')) || '');
            return isArtist ? queueTextOf(card.querySelector('.title')) : '';
          }

          function postQueueItems(items, source){
            window.webkit.messageHandlers.lyra.postMessage({ action: 'queueItems', source: source || '', items });
          }

          function isQueueablePage(){
            const p = location.pathname;
            return p === '/playlist' || p === '/library/songs' || /^\\/browse\\/(MPRE|VL|OLAK)/.test(p);
          }

          // Called from Swift ("Add all to Up next"). Scrolls the page so lazily loaded
          // rows appear, collects up to QUEUE_MAX tracks, then posts them back through the bridge.
          // Returns true when a scan started.
          window.__lyraQueuePage = function(){
            if (location.hostname !== 'music.youtube.com' || !isQueueablePage() || window.__lyraQueueBusy) return false;
            window.__lyraQueueBusy = true;
            (async () => {
              try {
                const header = pageHeaderInfo();
                const album = albumInfo();
                const seen = new Map();
                let stable = 0;
                let lastCount = -1;
                let firstRow = null;
                for (let pass = 0; pass < 40 && seen.size < QUEUE_MAX && stable < 3; pass++) {
                  let lastRow = null;
                  document.querySelectorAll('ytmusic-responsive-list-item-renderer').forEach(row => {
                    firstRow = firstRow || row;
                    lastRow = row;
                    if (seen.size >= QUEUE_MAX) return;
                    const info = songOf(row, album);
                    if (info && !seen.has(info.videoID)) seen.set(info.videoID, info);
                  });
                  stable = seen.size === lastCount ? stable + 1 : 0;
                  lastCount = seen.size;
                  if (lastRow && stable < 3 && seen.size < QUEUE_MAX) {
                    lastRow.scrollIntoView({ block: 'end' });
                    await new Promise(resolve => setTimeout(resolve, 450));
                  }
                }
                if (firstRow) firstRow.scrollIntoView({ block: 'start' });
                postQueueItems(Array.from(seen.values()), header.title);
              } catch (err) {
                postQueueItems([], '');
              } finally {
                window.__lyraQueueBusy = false;
              }
            })();
            return true;
          };
          // ----------------------------------------------------------------------

          function scan(){
            if (location.hostname !== 'music.youtube.com') return;
            document.querySelectorAll(ROW_SELECTOR).forEach(bindRowInteractions);
          }

          let scanTimer = null;
          function scheduleScan(){
            if (scanTimer) clearTimeout(scanTimer);
            scanTimer = setTimeout(() => {
              scanTimer = null;
              scan();
            }, 250);
          }

          new MutationObserver(scheduleScan).observe(document.documentElement, { childList: true, subtree: true });
          scan();
        })();
        """
}
