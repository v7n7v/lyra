import Foundation
import LyraCore

// Small stand-ins for the Apple APIs the Mac view model uses directly.

#if !canImport(QuartzCore)
/// `CFTimeInterval`: seconds as a Double (QuartzCore on the Mac).
public typealias CFTimeInterval = Double

/// `CACurrentMediaTime()`: a monotonic clock in seconds, unaffected by wall-clock changes
/// (the Mac's mach absolute time; here the process uptime clock).
@inline(__always)
func CACurrentMediaTime() -> CFTimeInterval {
    ProcessInfo.processInfo.systemUptime
}
#endif

/// Where the Windows app keeps its files.
///
/// - `settings`: `%APPDATA%\Lyra` (roaming): small user data that should follow the user.
/// - `caches`: `%LOCALAPPDATA%\Lyra` (local): rebuildable data.
///
/// LyraCore's own stores (settings.json, queue.json, cues, crates) resolve through `LyraPaths.applicationSupport`
/// (the Foundation application-support directory), which is left as is; this type is for what this module
/// adds (MIDI bindings, caches) and for the app host to show the user where things live.
public enum LyraWinPaths {
    public static var settings: URL { directory(env: "APPDATA", fallback: ".config") }
    public static var caches: URL { directory(env: "LOCALAPPDATA", fallback: ".cache") }

    private static func directory(env: String, fallback: String) -> URL {
        let fm = FileManager.default
        let base: URL
        if let value = ProcessInfo.processInfo.environment[env], !value.isEmpty {
            base = URL(fileURLWithPath: value, isDirectory: true)
        } else {
            base = fm.homeDirectoryForCurrentUser.appendingPathComponent(fallback, isDirectory: true)
        }
        let url = base.appendingPathComponent("Lyra", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Where the app's own data files live. Normally LyraCore's application-support folder (`LyraPaths`); the
/// `LYRA_DATA_DIR` environment variable replaces that folder (settings, queue, cues, crates, MIDI bindings, preferences,
/// narration) so a run can use a throwaway location without touching the user's real data. With the override set, secrets
/// are kept in memory only (nothing reaches the Credential Manager). The deck helpers' browser profiles have their own
/// override (`LYRA_WEBVIEW2_USER_DATA`).
public enum LyraDataLocation {
    public static let environmentVariable = "LYRA_DATA_DIR"

    /// The override folder (created on first use), or nil in a normal run.
    public static func override(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let value = environment[environmentVariable]?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        let url = URL(fileURLWithPath: value, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `name` inside the override folder, else inside LyraCore's application-support folder.
    public static func file(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        (override(environment: environment) ?? LyraPaths.applicationSupport).appendingPathComponent(name)
    }
}
