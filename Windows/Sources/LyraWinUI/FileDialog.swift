import Foundation
import CLyraWinUI

/// The system file / folder picker (`IFileOpenDialog`). Modal: it runs its own message loop until the user chooses or
/// cancels, like the Mac's `NSOpenPanel.runModal()`.
public enum FileDialog {
    /// Splits the native layer's answer (absolute UTF-8 paths, one per line) into paths. Blank lines are dropped.
    public static func parse(_ joined: String?) -> [String] {
        guard let joined else { return [] }
        // "\r\n" is one Character in Swift, so normalise it before splitting on newlines.
        return joined.replacingOccurrences(of: "\r", with: "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Asks the user for audio files (`folders: false`) or folders (`folders: true`). Empty when cancelled and for a
    /// headless window (tests and offscreen rendering never open a dialog).
    @MainActor
    public static func open(from window: Window?, folders: Bool, multiple: Bool = true, title: String? = nil) -> [String] {
        if let window, window.isHeadless { return [] }
        let handle = window.flatMap { $0.dialogHandle }
        let raw: UnsafeMutablePointer<CChar>? = (title ?? "").withCString { t in
            lw_dialog_open(handle, folders ? 1 : 0, multiple ? 1 : 0, t)
        }
        guard let raw else { return [] }
        defer { lw_free(raw) }
        return parse(String(cString: raw))
    }
}
