#if os(Windows)
import Foundation
import CLyraWinAudio

/// Win32 path limit: most APIs reject a path of MAX_PATH (260, including the terminator) or more unless it
/// carries the `\\?\` extended-length prefix. 248 is the (older) limit for directory names, so the prefix
/// is added from there on, which also covers a file inside a deep folder.
let lyraExtendedPathThreshold = 248

/// `path` (already backslash-separated and absolute) with the `\\?\` prefix when it is long: drive paths
/// become `\\?\C:\...`, UNC paths `\\?\UNC\server\share\...`. Short, relative and already-prefixed paths
/// are returned unchanged (the prefix turns off Win32 path normalisation, so it is only safe on a path
/// that is already normalised).
func lyraExtendedLengthPath(_ path: String) -> String {
    guard path.utf16.count >= lyraExtendedPathThreshold, !path.hasPrefix("\\\\?\\"), !path.hasPrefix("\\\\.\\") else {
        return path
    }
    if path.hasPrefix("\\\\") { return "\\\\?\\UNC\\" + path.dropFirst(2) }
    let scalars = Array(path.unicodeScalars)
    if scalars.count > 3, scalars[1] == ":", scalars[2] == "\\" { return "\\\\?\\" + path }
    return path
}

/// Calls `body` with `url`'s file path as a NUL-terminated UTF-16 string in Windows form
/// (`C:\dir\file.mp3`; the extended-length form for a long path), which is what the C audio layer's
/// decoder and tag reader take.
func lyraWithWidePath<R>(_ url: URL, _ body: (UnsafePointer<wchar_t>) throws -> R) rethrows -> R {
    var path = url.withUnsafeFileSystemRepresentation { pointer -> String in
        guard let pointer else { return url.path }
        return String(cString: pointer)
    }
    // A file URL's path can come back as "/C:/dir/file" (URL form) rather than "C:\dir\file".
    let scalars = Array(path.unicodeScalars)
    if scalars.count > 2, scalars[0] == "/", scalars[2] == ":" {
        path.removeFirst()
    }
    path = lyraExtendedLengthPath(path.replacingOccurrences(of: "/", with: "\\"))
    let wide = Array(path.utf16) + [0]
    return try wide.withUnsafeBufferPointer { buffer in
        try buffer.baseAddress!.withMemoryRebound(to: wchar_t.self, capacity: wide.count) { try body($0) }
    }
}

/// A Media Foundation / WASAPI layer failure as an `NSError` (domain `LyraWinAudio`, code = the HRESULT).
func lyraWinAudioError(_ what: String, hresult: Int32) -> NSError {
    let hex = String(UInt32(bitPattern: hresult), radix: 16, uppercase: true)
    return NSError(domain: "LyraWinAudio", code: Int(hresult), userInfo: [
        NSLocalizedDescriptionKey: "\(what) (HRESULT 0x\(hex))"
    ])
}
#endif
