import Foundation

/// Whether `path` is an absolute file path on this platform. macOS: starts with "/". Windows: a drive path
/// (`C:\x`, `C:/x`), a UNC path (`\\server\share`), or the URL form Foundation sometimes returns (`/C:/x`).
/// The overhaul's crate/track validation used `hasPrefix("/")`, which rejects every Windows path.
public func lyraIsAbsolutePath(_ path: String) -> Bool {
#if os(Windows)
    let s = Array(path.unicodeScalars)
    if s.count >= 3, s[1] == ":", s[2] == "\\" || s[2] == "/",
       (s[0].value >= 65 && s[0].value <= 90) || (s[0].value >= 97 && s[0].value <= 122) { return true }
    if s.count >= 3, s[0] == "\\", s[1] == "\\" { return true }
    return path.hasPrefix("/")
#else
    return path.hasPrefix("/")
#endif
}
