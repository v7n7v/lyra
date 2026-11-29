import Foundation
#if canImport(CoreAudio)
import CoreAudio
#endif
import LyraCore

/// Describes a macOS CoreAudio output device for Master or Headphone Cue routing.
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let outputChannels: Int
    public let sampleRate: Double

    public init(id: AudioDeviceID, uid: String, name: String, outputChannels: Int, sampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.outputChannels = outputChannels
        self.sampleRate = sampleRate
    }
}

/// Real-time controllable parameters for a single DJ deck channel.
public struct DeckChannelParams: Sendable, Equatable {
    /// Input gain trim in dB (-12 ... +12)
    public var trimDB: Float
    /// 3-band isolator EQ linear gain (0.0 = full kill, 1.0 = 0 dB center, 2.0 = +6 dB boost)
    public var eqLow: Float
    public var eqMid: Float
    public var eqHigh: Float
    /// Instant kill switches for each EQ band
    public var killLow: Bool
    public var killMid: Bool
    public var killHigh: Bool
    /// Bi-polar DJ filter (-1.0 = full LPF 120Hz, 0.0 = bypass, +1.0 = full HPF 12kHz)
    public var filter: Float
    /// Filter resonance Q (0.7 ... 4.0)
    public var filterResonance: Float
    /// Channel vertical fader (0.0 ... 1.0)
    public var channelFader: Float
    /// Send to Headphone Cue bus
    public var cueEnabled: Bool
    /// Active FX mode & wet mix (0.0 ... 1.0) + Echo freeze
    public var fxMode: DeckFXMode
    public var fxWet: Float
    public var fxEnabled: Bool
    public var fxBeatFraction: Double // e.g., 0.5, 0.75, 1.0 beats

    public init(
        trimDB: Float = 0,
        eqLow: Float = 1.0,
        eqMid: Float = 1.0,
        eqHigh: Float = 1.0,
        killLow: Bool = false,
        killMid: Bool = false,
        killHigh: Bool = false,
        filter: Float = 0.0,
        filterResonance: Float = 1.4,
        channelFader: Float = 0.85,
        cueEnabled: Bool = false,
        fxMode: DeckFXMode = .echoOut,
        fxWet: Float = 0.35,
        fxEnabled: Bool = false,
        fxBeatFraction: Double = 0.75
    ) {
        self.trimDB = trimDB
        self.eqLow = eqLow
        self.eqMid = eqMid
        self.eqHigh = eqHigh
        self.killLow = killLow
        self.killMid = killMid
        self.killHigh = killHigh
        self.filter = filter
        self.filterResonance = filterResonance
        self.channelFader = channelFader
        self.cueEnabled = cueEnabled
        self.fxMode = fxMode
        self.fxWet = fxWet
        self.fxEnabled = fxEnabled
        self.fxBeatFraction = fxBeatFraction
    }
}

/// Master mixer section parameters.
public struct MasterMixerParams: Sendable, Equatable {
    /// Crossfader position (-1.0 = 100% Deck A, 0.0 = Center, +1.0 = 100% Deck B)
    public var crossfader: Float
    public var crossfaderCurve: CrossfaderCurve
    /// Master output volume (0.0 ... 1.25)
    public var masterVolume: Float
    /// Headphone Cue output volume (0.0 ... 1.25)
    public var cueVolume: Float
    /// Headphone Cue/Master blend (0.0 = 100% Cue, 1.0 = 100% Master)
    public var cueMasterMix: Float

    public init(
        crossfader: Float = 0.0,
        crossfaderCurve: CrossfaderCurve = .constantPower,
        masterVolume: Float = 0.9,
        cueVolume: Float = 0.85,
        cueMasterMix: Float = 0.25
    ) {
        self.crossfader = crossfader
        self.crossfaderCurve = crossfaderCurve
        self.masterVolume = masterVolume
        self.cueVolume = cueVolume
        self.cueMasterMix = cueMasterMix
    }
}

/// Crossfader gain calculator (pure function, real-time safe and unit-testable).
public enum CrossfaderMath {
    /// Returns (gainA, gainB) in [0, 1] for crossfader position x in [-1, 1].
    @inline(__always)
    public static func gains(position x: Float, curve: CrossfaderCurve) -> (Float, Float) {
        let clamped = max(-1.0 as Float, min(1.0 as Float, x))
        let t = (clamped + 1.0) * 0.5 // 0 = A, 1 = B
        switch curve {
        case .smoothBlend:
            return (1.0 - t, t)
        case .constantPower:
            let angle = t * (.pi * 0.5)
            return (cosf(angle), sinf(angle))
        case .sharpCut:
            // Fast 10% ramp at each edge, full volume in the middle
            let gainA: Float = t < 0.9 ? 1.0 : max(0.0, (1.0 - t) / 0.1)
            let gainB: Float = t > 0.1 ? 1.0 : max(0.0, t / 0.1)
            return (gainA, gainB)
        }
    }
}

/// Telemetry snapshot emitted at ~60Hz for the UI.
public struct EngineTelemetrySnapshot: Sendable {
    public var deckA: DeckMeterSnapshot
    public var deckB: DeckMeterSnapshot
    public var masterPeakLeft: Float
    public var masterPeakRight: Float
    public var latestSliceA: WaveformSlice
    public var latestSliceB: WaveformSlice
    public var isRecording: Bool
    public var recordingDuration: Double

    public init(
        deckA: DeckMeterSnapshot = DeckMeterSnapshot(),
        deckB: DeckMeterSnapshot = DeckMeterSnapshot(),
        masterPeakLeft: Float = 0,
        masterPeakRight: Float = 0,
        latestSliceA: WaveformSlice = WaveformSlice(),
        latestSliceB: WaveformSlice = WaveformSlice(),
        isRecording: Bool = false,
        recordingDuration: Double = 0
    ) {
        self.deckA = deckA
        self.deckB = deckB
        self.masterPeakLeft = masterPeakLeft
        self.masterPeakRight = masterPeakRight
        self.latestSliceA = latestSliceA
        self.latestSliceB = latestSliceB
        self.isRecording = isRecording
        self.recordingDuration = recordingDuration
    }
}

/// Pre-scanned waveform overview for a loaded local audio file.
public struct LocalTrackOverview: Sendable {
    public var path: String
    public var title: String
    public var artist: String
    public var duration: Double
    public var slices: [WaveformSlice]
    public var estimatedBPM: Double

    public init(
        path: String,
        title: String,
        artist: String,
        duration: Double,
        slices: [WaveformSlice],
        estimatedBPM: Double
    ) {
        self.path = path
        self.title = title
        self.artist = artist
        self.duration = duration
        self.slices = slices
        self.estimatedBPM = estimatedBPM
    }
}
