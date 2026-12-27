import SwiftUI
import AppKit
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The plain-data inputs and the action closures of the stage's AppKit views. The views
// compare their input (`Equatable`) before doing any work, so the console's frequent republishing costs nothing.

/// Wraps a waveform so two inputs compare by storage identity (never byte by byte: a waveform is hundreds of KB).
struct WaveformDataBox: Equatable {
    var data: WaveformData?

    static func == (lhs: WaveformDataBox, rhs: WaveformDataBox) -> Bool {
        switch (lhs.data, rhs.data) {
        case (nil, nil): return true
        case let (a?, b?): return a.sharesStorage(with: b)
        default: return false
        }
    }
}

/// Everything one lane draws, as plain data.
struct StageLaneInput: Equatable {
    var deck: DeckID = .a
    /// A song is on the deck. Without one the lane shows only its playhead.
    var hasSong = true
    var waveform = WaveformDataBox()
    var style: WaveformStyle = .rgb
    /// The Simple style's colour and the playhead triangle: the deck colour.
    var tint: WaveformRGB = .deckA
    /// Both decks play, or Mix now is about to begin: a planned mix can't be moved any more.
    var isMixOn = false
    /// Seconds of song time across the lane.
    var visibleSongSeconds: Double = 16
    var duration: Double = 0
    var grid: BeatGrid?
    var phrases: PhraseMap?
    var hotCues: [HotCue] = []
    var loop: WaveformLoopRegion?
    /// Mix windows to draw (already limited to what the Settings allow).
    var mixWindows: [LaneMixWindow] = []
    var showBarNumbers = true
    var isPlaying = false
    var isLocal = false
    var rate: Double = 1
    var zoom: WaveformZoom = .default
    /// A stream is loaded: silent columns mean "not learned yet" and get the quiet placeholder line.
    var isStream = false
    /// The stream's tap is running (columns are being learned).
    var tapActive = false
    var hasUsableWaveform: Bool { !(waveform.data?.isEmpty ?? true) }
    /// What the lane shows (the live fallback, the not-learned-yet placeholder, the markings): see
    /// `WaveformLanePresentation`.
    var presentation: WaveformLanePresentation {
        WaveformLanePresentation(hasWaveform: hasUsableWaveform, isStream: isStream, isLocal: isLocal,
                                 isPlaying: isPlaying, tapActive: tapActive)
    }
    var showsLiveFallback: Bool { hasSong && presentation.showsLiveFallback }
    var showsMarkings: Bool { presentation.showsMarkings }
    /// The old live lane draws its own playhead.
    var showsPlayhead: Bool { !hasSong || showsMarkings }
}

/// Everything the lane view can ask the app to do. Closures only; the view holds no view model.
struct StageLaneActions {
    var seek: @MainActor (Double) -> Void = { _ in }
    var setMixPoint: @MainActor (LaneMixWindow.Role, Double) -> Void = { _, _ in }
    var clearMixPoints: @MainActor () -> Void = {}
    var setHotCue: @MainActor (Int, Double) -> Void = { _, _ in }
    var setZoom: @MainActor (WaveformZoom?) -> Void = { _ in }
    var setStyle: @MainActor (WaveformStyle) -> Void = { _ in }
    var toggleBarNumbers: @MainActor () -> Void = {}
    var toggleMixWindow: @MainActor () -> Void = {}
    var hover: @MainActor (String?) -> Void = { _ in }
    /// Current Settings the right-click menu shows as checks.
    var style: WaveformStyle = .rgb
    var showBarNumbers = true
    var showMixWindow = true
    var hasMixPoints = false
}

/// Everything one overview draws, as plain data.
struct StageOverviewInput: Equatable {
    var deck: DeckID = .a
    var waveform = WaveformDataBox()
    var legacySlices: [WaveformSlice]?
    var style: WaveformStyle = .rgb
    var tint: WaveformRGB = .deckA
    var duration: Double = 0
    var grid: BeatGrid?
    var phrases: PhraseMap?
    var hotCues: [HotCue] = []
    var mixWindows: [LaneMixWindow] = []
    var isPlaying = false
    var isLocal = false
    /// A stream is loaded: silent columns mean "not learned yet" (see `StageLaneInput.unknownPlaceholder`).
    var unknownPlaceholder = false
}

/// Shared colours (sRGB). Light stays inside the LED lens and the lit legend: nothing here glows.
enum StageColors {
    static func cg(white: CGFloat, alpha: CGFloat) -> CGColor { NSColor(white: white, alpha: alpha).cgColor }

    static func cg(_ rgb: WaveformRGB, alpha: CGFloat = 1) -> CGColor {
        NSColor(srgbRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: alpha).cgColor
    }

    static func color(_ rgb: WaveformRGB) -> Color {
        Color(.sRGB, red: Double(rgb.r), green: Double(rgb.g), blue: Double(rgb.b), opacity: 1)
    }

    /// The lane background.
    static let laneBackground = Color(red: 0.035, green: 0.043, blue: 0.063)
    /// The end strip on an overview.
    static let endStrip = WaveformRGB(r: 1.0, g: 0.30, b: 0.74)

    /// A theme colour as a `WaveformRGB` (for the Simple style and the playhead triangle).
    static func rgb(_ color: Color) -> WaveformRGB {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.48, green: 0.72, blue: 0.98, alpha: 1)
        return WaveformRGB(r: Float(ns.redComponent), g: Float(ns.greenComponent), b: Float(ns.blueComponent))
    }
}
