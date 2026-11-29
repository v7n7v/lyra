#if os(Windows)
import Foundation
import CLyraWinAudio

/// Calls `body` with `url`'s file path as a NUL-terminated UTF-16 string in Windows form
/// (`C:\dir\file.mp3`), which is what the C audio layer's decoder and tag reader take.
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
    path = path.replacingOccurrences(of: "/", with: "\\")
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
