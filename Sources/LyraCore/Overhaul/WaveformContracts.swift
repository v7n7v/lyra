import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Overhaul FROZEN contracts: waveforms (C7, waveform plan W0). Nobody edits this file during the waves.
// Implemented by: E3 (analysis, cache, stream learning), E4 (tile rendering, colour), U4 (stage, settings UI).
// `WaveformData` itself lives in Waveform/WaveformData.swift (also frozen). See docs/plans/overhaul-ownership.md.

// MARK: - Display settings (persisted in StudioSettings.waveform)

/// How the lanes, overviews and mini waveforms are coloured (owner decision 2026-11-28: RGB is the default).
public enum WaveformStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Colour = frequency (bass red, mids green, highs blue, white when all three are strong). Default.
    case rgb
    /// Bass, mids and highs drawn as stacked envelopes.
    case threeBand
    /// One colour per deck (blue A, orange B).
    case simple

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rgb: return "RGB"
        case .threeBand: return "3-band"
        case .simple: return "Simple"
        }
    }
}

/// Lane zoom in bars (both lanes zoom together). Without a tempo the lane uses `fallbackSeconds`.
public enum WaveformZoom: Int, Codable, Sendable, CaseIterable, Identifiable {
    case bars2 = 2
    case bars4 = 4
    case bars8 = 8
    case bars16 = 16

    public var id: Int { rawValue }
    public static let `default`: WaveformZoom = .bars8

    /// Seconds the whole lane width shows at `bpm` (4 beats per bar); `fallbackSeconds` without a tempo.
    public func visibleSeconds(bpm: Double?) -> Double {
        guard let bpm, bpm.isFinite, bpm > 0 else { return fallbackSeconds }
        return Double(rawValue) * 4 * 60 / bpm
    }

    /// Lane width in seconds when no tempo is known.
    public var fallbackSeconds: Double {
        switch self {
        case .bars2: return 4
        case .bars4: return 8
        case .bars8: return 16
        case .bars16: return 32
        }
    }

    public var zoomedIn: WaveformZoom { WaveformZoom.allCases.last { $0.rawValue < rawValue } ?? self }
    public var zoomedOut: WaveformZoom { WaveformZoom.allCases.first { $0.rawValue > rawValue } ?? self }
}

/// Waveform options in Settings (waveform plan §6). Decoded field by field so older files keep everything.
public struct WaveformDisplaySettings: Codable, Sendable, Equatable {
    public var style: WaveformStyle
    public var defaultZoom: WaveformZoom
    public var showBarNumbers: Bool
    public var showMixWindow: Bool

    public init(style: WaveformStyle = .rgb, defaultZoom: WaveformZoom = .default,
                showBarNumbers: Bool = true, showMixWindow: Bool = true) {
        self.style = style
        self.defaultZoom = defaultZoom
        self.showBarNumbers = showBarNumbers
        self.showMixWindow = showMixWindow
    }

    private enum CodingKeys: String, CodingKey { case style, defaultZoom, showBarNumbers, showMixWindow }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WaveformDisplaySettings()
        let styleName = (try? c.decodeIfPresent(String.self, forKey: .style)) ?? nil
        let zoom = (try? c.decodeIfPresent(Int.self, forKey: .defaultZoom)) ?? nil
        self.init(
            style: styleName.flatMap(WaveformStyle.init(rawValue:)) ?? d.style,
            defaultZoom: zoom.flatMap(WaveformZoom.init(rawValue:)) ?? d.defaultZoom,
            showBarNumbers: ((try? c.decodeIfPresent(Bool.self, forKey: .showBarNumbers)) ?? nil) ?? d.showBarNumbers,
            showMixWindow: ((try? c.decodeIfPresent(Bool.self, forKey: .showMixWindow)) ?? nil) ?? d.showMixWindow
        )
    }
}

// MARK: - Analysis and cache (E3)

/// Identifies one audio file's analysis in the cache: content hash + size + modification time + format version.
public struct WaveformCacheKey: Hashable, Sendable, Codable {
    /// Hex digest of (part of) the file's content. Only [0-9a-f] is kept, at most 64 characters.
    public var contentHash: String
    public var byteSize: Int64
    /// Seconds since 1970.
    public var modificationTime: Double
    public var formatVersion: Int

    public init(contentHash: String, byteSize: Int64, modificationTime: Double,
                formatVersion: Int = WaveformData.formatVersion) {
        self.contentHash = String(contentHash.lowercased().filter { $0.isHexDigit }.prefix(64))
        self.byteSize = max(0, byteSize)
        self.modificationTime = modificationTime.isFinite ? modificationTime : 0
        self.formatVersion = formatVersion
    }

    /// A file name that is safe on every file system (no user text in it).
    public var fileName: String {
        "\(contentHash.isEmpty ? "nohash" : contentHash)-\(byteSize)-\(Int64(modificationTime))-v\(formatVersion).lywf"
    }
}

/// Full-resolution analysis of a local file (LR4 bands at 250 Hz / 2.5 kHz, peak + RMS per band at
/// `WaveformData.columnsPerSecond`). Runs off the main thread; reports progress 0…1; cancellable.
public protocol WaveformAnalyzing: Sendable {
    func analyze(fileURL: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> WaveformData
}

/// The per-file waveform cache in Application Support (least-recently-used trim past `maximumBytes`).
public protocol WaveformCaching: AnyObject, Sendable {
    /// Default size cap (500 MB).
    static var maximumBytes: Int64 { get }
    func waveform(for key: WaveformCacheKey) -> WaveformData?
    func store(_ waveform: WaveformData, for key: WaveformCacheKey)
    /// Deletes least-recently-used entries until the cache is at most `bytes`.
    func trim(toBytes bytes: Int64)
}

/// Learns a stream's waveform at full resolution from the tap while it plays (main actor side; the capture
/// path only fills lock-free buffers). Learned waveforms replace the 360-slice `learnedWaveform`.
@MainActor
public protocol WaveformStreamLearning: AnyObject {
    /// Starts learning `trackID` (duration in seconds), continuing from an earlier learned waveform if any.
    func begin(trackID: String, duration: Double, existing: WaveformData?)
    /// Adds columns measured from `seconds` on (song time).
    func record(columns: [WaveformColumn], startingAt seconds: Double)
    /// What has been learned so far (nil before `begin`).
    var current: WaveformData? { get }
    /// Ends learning and returns the waveform to persist (nil when nothing new was learned).
    func finish() -> WaveformData?
}

// MARK: - Rendering (E4)

/// A linear RGB colour, 0…1 per channel. Plain data so LyraCore can rasterize without AppKit.
public struct WaveformRGB: Hashable, Sendable {
    public var r: Float
    public var g: Float
    public var b: Float

    public init(r: Float, g: Float, b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// The band colours of the RGB style (waveform plan §2).
    public static let bass = WaveformRGB(r: 1.0, g: 0x3A / 255, b: 0x2A / 255)     // #FF3A2A
    public static let mids = WaveformRGB(r: 0x2E / 255, g: 0xE2 / 255, b: 0x70 / 255) // #2EE270
    public static let highs = WaveformRGB(r: 0x40 / 255, g: 0x92 / 255, b: 1.0)    // #4092FF
    /// The Simple style's deck colours.
    public static let deckA = WaveformRGB(r: 0.25, g: 0.57, b: 1.0)
    public static let deckB = WaveformRGB(r: 1.0, g: 0.6, b: 0.2)
}

/// One background-rasterized tile of a lane: `widthPixels` columns, one per device pixel, starting at
/// `tileIndex * widthPixels * secondsPerPixel` seconds of song time.
public struct WaveformTileRequest: Hashable, Sendable {
    /// Device pixels per tile (512 at the current zoom, waveform plan §4).
    public static let standardWidth = 512

    public var tileIndex: Int
    public var secondsPerPixel: Double
    public var widthPixels: Int
    public var heightPixels: Int
    public var style: WaveformStyle
    /// Colour for the Simple style (the deck colour).
    public var tint: WaveformRGB

    public init(tileIndex: Int, secondsPerPixel: Double, widthPixels: Int = WaveformTileRequest.standardWidth,
                heightPixels: Int, style: WaveformStyle, tint: WaveformRGB) {
        self.tileIndex = tileIndex
        self.secondsPerPixel = secondsPerPixel.isFinite && secondsPerPixel > 0 ? secondsPerPixel : 1.0 / 150
        self.widthPixels = max(1, widthPixels)
        self.heightPixels = max(1, heightPixels)
        self.style = style
        self.tint = tint
    }

    /// Song time covered by the tile.
    public var startSeconds: Double { Double(tileIndex) * Double(widthPixels) * secondsPerPixel }
    public var endSeconds: Double { startSeconds + Double(widthPixels) * secondsPerPixel }
}

/// Rasterizes waveform tiles into `CGImage`s. Pure and thread-safe: called on a background queue, never on the
/// main thread per frame. The returned image is `widthPixels × heightPixels`, transparent where silent,
/// with no glow or shadow (the light rule).
public protocol WaveformTileRendering: Sendable {
#if canImport(CoreGraphics)
    func render(_ request: WaveformTileRequest, data: WaveformData) -> CGImage?
#endif
    /// Windows/portable path: the tile as raw premultiplied RGBA bytes (the CGImage is just a wrap of this).
    func bitmap(for request: WaveformTileRequest, data: WaveformData) -> WaveformBitmap
}
