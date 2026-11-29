import Foundation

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
