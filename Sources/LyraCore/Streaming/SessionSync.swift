import Foundation

// Phase D: session sync between the Library and the deck helpers (owner: S1).
//
// What crosses IPC is limited to one service's session: cookies whose domain is inside
// `service.sessionDomains`, and web storage for `service.playerOrigins` only. These pure functions do the
// scoping and build the document-start script that restores web storage in a helper, so they can be unit
// tested without WebKit. Nothing here logs, prints or persists a cookie or storage value.

public enum SessionSync {
    /// Upper bounds for storage that is installed into a helper page (defence in depth: the sender is our
    /// own app, but a malformed payload must not turn into a huge script).
    public static let maxStorageKeysPerOrigin = 200
    public static let maxStorageKeyLength = 256
    public static let maxStorageValueLength = 200_000

    /// Cookies that may be copied into a helper for `service` (domain inside the service's session domains).
    public static func filterCookies(_ cookies: [SerializableCookie], for service: StreamingService) -> [SerializableCookie] {
        cookies.filter { !$0.name.isEmpty && service.isSessionCookieDomain($0.domain) }
    }

    /// Web storage that may be installed for `service`: only origins in `service.playerOrigins` (compared
    /// case-insensitively; the key is normalised to lowercase), with bounded keys and values.
    public static func filterStorage(
        _ storage: [String: [String: String]],
        for service: StreamingService
    ) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for (origin, items) in storage {
            let host = origin.lowercased()
            guard service.playerOrigins.contains(host) else { continue }
            var kept: [String: String] = result[host] ?? [:]
            // Sorted so that, when the cap is hit, the result is deterministic.
            for key in items.keys.sorted() where kept.count < maxStorageKeysPerOrigin {
                guard !key.isEmpty, key.count <= maxStorageKeyLength,
                      let value = items[key], value.count <= maxStorageValueLength else { continue }
                kept[key] = value
            }
            if !kept.isEmpty { result[host] = kept }
        }
        return result
    }

    /// One document-start script per allowed origin present in `storage` (after `filterStorage`).
    /// Returns `[origin: script source]`.
    public static func storageInjectionScripts(
        for service: StreamingService,
        storage: [String: [String: String]]
    ) -> [String: String] {
        var scripts: [String: String] = [:]
        for (origin, items) in filterStorage(storage, for: service) {
            if let script = storageInjectionScript(origin: origin, items: items) { scripts[origin] = script }
        }
        return scripts
    }

    /// A script (to run at document start, in all frames) that writes `items` into `localStorage` only when
    /// `location.hostname` is exactly `origin`, skipping keys whose value is already equal. Strings are
    /// embedded as JSON literals (see `scriptLiteral`); the pairs travel as an array, so a key such as
    /// "__proto__" is just data. Returns nil for an empty host or empty items.
    public static func storageInjectionScript(origin: String, items: [String: String]) -> String? {
        let host = origin.lowercased()
        guard !host.isEmpty, !items.isEmpty else { return nil }
        let pairs = items.keys.sorted().map { key in
            "[\(scriptLiteral(key)),\(scriptLiteral(items[key] ?? ""))]"
        }.joined(separator: ",")
        return """
        (() => {
          try {
            if (location.hostname !== \(scriptLiteral(host))) return;
            const pairs = [\(pairs)];
            for (const [k, v] of pairs) {
              try { if (localStorage.getItem(k) !== v) localStorage.setItem(k, v); } catch (_) {}
            }
          } catch (_) {}
        })();
        """
    }

    /// A JSON string literal that is also safe inside an inline `<script>`/script source: `<` and `>` are
    /// escaped (so `</script>` can never appear), as are U+2028/U+2029 and `&`.
    public static func scriptLiteral(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        var json = String(decoding: data, as: UTF8.self)
        for (raw, escaped) in [("<", "\\u003c"), (">", "\\u003e"), ("&", "\\u0026"),
                               ("\u{2028}", "\\u2028"), ("\u{2029}", "\\u2029")] {
            json = json.replacingOccurrences(of: raw, with: escaped)
        }
        return json
    }
}
