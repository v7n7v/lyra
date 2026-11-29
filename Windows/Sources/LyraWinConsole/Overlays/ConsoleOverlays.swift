import Foundation
import LyraWinUI
import LyraWinAppModel

/// Settings, the AI DJ setup sheet, Learn Lyra and other overlays that float over the console. They show and hide
/// themselves from StudioViewModel state, so the shell only attaches them once. Placeholder until they land.
public enum ConsoleOverlays {
    public static func attach(to root: View, model: StudioViewModel) {}
}
