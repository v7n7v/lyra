import Foundation

// The keys A, B and + that Lyra puts on every song of a streaming site's page: made and drawn once, so they look and work the
// same on YouTube Music, Apple Music and Spotify, and like the keys in Lyra's own song list. Each site's script only says
// where they go: a column of their own at the end of a list row, the corner of a card, or over a small tile while the
// pointer is on it.

extension ServicePageScripts {
    /// `text` as a JavaScript string, with its quotes.
    static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    /// The look of the keys: always there, brighter while the pointer is on their song. (It goes inside a JavaScript template
    /// literal: no backticks and no "${".)
    static let keysCSS = """
        .lyra-keys {
          display: inline-flex; align-items: center; gap: 5px; flex: none; z-index: 50;
          opacity: 0.7; transition: opacity 0.14s ease;
        }
        .lyra-keyed:hover > .lyra-keys, .lyra-keys:focus-within { opacity: 1; }
        .lyra-key {
          min-width: 30px; padding: 6px 8px; border-radius: 8px; box-sizing: border-box;
          font: 600 12px/1 -apple-system, BlinkMacSystemFont, system-ui, sans-serif; text-align: center;
          color: rgba(255, 255, 255, 0.95); cursor: pointer;
          border: 1px solid rgba(255, 255, 255, 0.24); background: rgb(34, 36, 44);
          transition: transform 0.12s ease;
        }
        .lyra-key:hover { transform: scale(1.06); }
        .lyra-key-a { border-color: rgba(122, 184, 250, 0.6); background: rgb(44, 62, 84); }
        .lyra-key-b { border-color: rgba(235, 184, 122, 0.6); background: rgb(78, 62, 42); }
        """

    /// Keys that lie over a small tile: on a plate of their own, only while the pointer is on the tile.
    static func tileKeysCSS(_ tile: String, place: String) -> String {
        """
        \(tile) > .lyra-keys {
          position: absolute; \(place)
          padding: 3px; border-radius: 11px; background: rgba(16, 18, 24, 0.92);
          opacity: 0; pointer-events: none;
        }
        \(tile):hover > .lyra-keys, \(tile) > .lyra-keys:focus-within { opacity: 1; pointer-events: auto; }
        """
    }

    /// `addKeys(row, play, add)` puts the three keys on a song: `play` is called with the deck's letter.
    static let keysJS = """
        function addKeys(row, play, add) {
          const keys = document.createElement('span');
          keys.className = 'lyra-keys';
          const all = [
            ['A', 'lyra-key lyra-key-a', \(quoted(ConsoleHints.pageKey(.a))), () => play('A')],
            ['B', 'lyra-key lyra-key-b', \(quoted(ConsoleHints.pageKey(.b))), () => play('B')],
            ['+', 'lyra-key', \(quoted(ConsoleHints.rowAdd)), add]
          ];
          for (const [label, look, meaning, press] of all) {
            const key = document.createElement('button');
            key.type = 'button';
            key.className = look;
            key.textContent = label;
            key.title = meaning;
            key.addEventListener('click', (e) => { e.stopPropagation(); e.preventDefault(); press(); });
            // The page's own handlers (play on double-click, selection) stay out of the keys.
            key.addEventListener('dblclick', (e) => { e.stopPropagation(); e.preventDefault(); });
            key.addEventListener('mousedown', (e) => e.stopPropagation());
            keys.appendChild(key);
          }
          row.classList.add('lyra-keyed');
          row.appendChild(keys);
        }
        """
}
