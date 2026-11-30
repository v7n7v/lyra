import Foundation
import LyraCore
import LyraWinUI

// Mac: Views/Waveform/Render/WaveformTileStrip.swift. The tile strip behind one lane (waveform plan §4), on the GPU.
//
// One entry per 512 px tile. Tiles are rasterized on a background queue by LyraCore's `WaveformTileRasterizer` (plain
// premultiplied RGBA bytes: `WaveformBitmap`), uploaded once to a `GPUBitmap` on the main thread, and from then on only
// BLITTED: scrolling changes where they are drawn, never what is in them. Tiles are placed by song time, so when the zoom,
// size, style or colour changes the old tiles stay on screen, scaled, until the new ones cover the lane (no blank frames);
// tiles outside the window are released; when a waveform grows (a stream being learned) only the tiles after the first
// changed column are redone, in place.
//
// The cache key of a tile is (deck's strip, epoch = zoom step + height + style + tint + GPU device epoch, tile index):
// the strip belongs to one deck, `epoch` changes with everything that makes a tile's pixels different, and `current` is
// keyed by the tile index. A device loss bumps the GPU epoch and the tiles are rebuilt.

public typealias WaveformTileRasterFunction = @Sendable (WaveformTileRequest, WaveformData) -> WaveformBitmap

/// A serial the main actor bumps and background jobs read: a job whose serial is no longer current is skipped before it
/// rasterises (a zoom change or a new song retires everything in flight).
final class JobSerial: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

@MainActor
public final class WaveformTileStrip {
    /// What makes two tiles of the same index different.
    public struct Epoch: Equatable {
        public var zoomStep: Int
        public var heightPixels: Int
        public var style: WaveformStyle
        public var tint: WaveformRGB
        public var gpuEpoch: UInt64
    }

    final class Entry {
        let index: Int
        var startSeconds: Double
        var spanSeconds: Double
        var bitmap: GPUBitmap?
        /// Data revision of the bitmap on screen (-1: none yet).
        var renderedRevision = -1
        /// Data revision this tile must reach before it is up to date.
        var neededRevision: Int
        init(index: Int, startSeconds: Double, spanSeconds: Double, neededRevision: Int) {
            self.index = index
            self.startSeconds = startSeconds
            self.spanSeconds = spanSeconds
            self.neededRevision = neededRevision
        }
        var hasImage: Bool { bitmap != nil }
    }

    public static let maxConcurrentRenders = 3
    public static let maxStaleTiles = 24

    // Counters (tests, diagnostics).
    public private(set) var rasterizedTiles = 0
    public private(set) var uploadedTiles = 0

    // `.utility`: tiles are redrawn behind what is already on screen (stale tiles stay up until the new ones land),
    // so they never need to pre-empt the audio, UI or analysis threads.
    private static let renderQueue = DispatchQueue(label: "lyra.waveform.tiles", qos: .utility, attributes: .concurrent)

    private let rasterize: WaveformTileRasterFunction
    /// Tests set this to run rasterization inline (deterministic); the app leaves it false.
    public var runsSynchronously = false

    public private(set) var layout: WaveformTileLayout?
    private(set) var data: WaveformData?
    private var dataRevision = 0
    private var style: WaveformStyle = .rgb
    private var tint: WaveformRGB = .deckA
    private var heightPixels = 0
    public private(set) var epoch: Epoch?
    private var epochSerial = 0
    /// Song time at the strip origin (re-based so strip coordinates stay small).
    private(set) var base: Double = 0
    private(set) var current: [Int: Entry] = [:]
    private var stale: [Entry] = []
    private var inFlight: [Int: Int] = [:]               // tile index -> data revision wanted from a job (no duplicates)
    /// Jobs actually running or queued on the render queue. Counted apart from `inFlight`: that map is edited when
    /// tiles are released or the epoch changes while their jobs still run, and the cap must follow the real jobs.
    private var runningJobs = 0
    private let jobSerial = JobSerial()
    private var lastTile: ClosedRange<Int>?
    private var lastTime: Double = 0
    private weak var graphics: Graphics?

    public nonisolated init(rasterize: @escaping WaveformTileRasterFunction = { request, data in WaveformTileRasterizer().bitmap(for: request, data: data) }) {
        self.rasterize = rasterize
    }

    public var hasTiles: Bool { !current.isEmpty }
    /// Tile indices that have a bitmap on screen, ascending.
    public var readyTiles: [Int] { current.values.filter(\.hasImage).map(\.index).sorted() }
    public var wantedTiles: ClosedRange<Int>? { lastTile }
    public var staleCount: Int { stale.count }
    public var inFlightCount: Int { runningJobs }

    // MARK: Inputs

    /// New waveform. A nil or empty waveform clears the strip; otherwise the changed region is marked for a redo.
    public func setData(_ newData: WaveformData?) {
        let incoming = (newData?.isEmpty ?? true) ? nil : newData
        let old = data
        if let old, let incoming, old.sharesStorage(with: incoming) { return }
        data = incoming
        guard let new = incoming else {
            if old != nil { clearAll() }
            return
        }
        guard let old else {
            dataRevision += 1
            markDirty(from: 0)
            return
        }
        if old.columnsPerSecond != new.columnsPerSecond {
            dataRevision += 1
            markDirty(from: 0)
        } else if let first = new.firstDifferingColumn(from: old) {
            // A little slack: mip levels merge neighbouring columns, so a change can reach a few columns back.
            dataRevision += 1
            let slack = 64.0 / max(new.columnsPerSecond, 1)
            markDirty(from: max(0, Double(first) / new.columnsPerSecond - slack))
        }
        // Identical content in new storage: nothing to redo.
    }

    /// New look or geometry. Changing the zoom step, the pixel height, the style, the tint or the GPU device starts a new
    /// tile epoch: the old tiles stay (scaled) until the new ones cover the lane.
    public func configure(layout: WaveformTileLayout, heightPixels: Int, style: WaveformStyle, tint: WaveformRGB, graphics: Graphics,
                          time: Double? = nil) {
        if let time { lastTime = time }
        self.graphics = graphics
        let newEpoch = Epoch(zoomStep: layout.zoomStep, heightPixels: max(1, heightPixels), style: style, tint: tint,
                             gpuEpoch: graphics.epoch)
        self.layout = layout
        self.style = style
        self.tint = tint
        self.heightPixels = newEpoch.heightPixels
        if let old = epoch, old != newEpoch { retireCurrent() }
        epoch = newEpoch
        lastTile = nil
        update(time: lastTime, force: true)
    }

    // MARK: Per frame

    /// Makes sure the tiles around `time` exist. Per frame this is a range comparison.
    public func update(time: Double, force: Bool = false) {
        guard let layout else { return }
        lastTime = time
        if layout.needsRebase(time: time, base: base) { base = time }
        guard let data else { return }
        let song = max(data.duration, Double(data.columnCount) / max(data.columnsPerSecond, 1))
        let wanted = layout.tiles(at: time, songSeconds: song)
        if force || wanted != lastTile {
            lastTile = wanted
            reconcile(wanted: wanted, time: time)
        }
    }

    /// The device was lost and recreated: every bitmap is dead. Starts a new epoch (tiles are re-rasterized).
    public func deviceDidReset(graphics: Graphics) {
        guard let layout else { return }
        configure(layout: layout, heightPixels: heightPixels, style: style, tint: tint, graphics: graphics)
    }

    // MARK: Drawing

    /// Blits the tiles with the playhead at `time`, into a lane `laneSize` wide (points). Stale tiles first, under the
    /// current ones. Tile edges are snapped to whole device pixels so neighbours never leave a seam.
    public func draw(in canvas: Canvas, time: Double, laneHeight: Double) {
        guard let layout else { return }
        let origin = layout.stripOrigin(atTime: time, base: base)
        let scale = canvas.scale
        func snap(_ v: Double) -> Double { (v * scale).rounded() / scale }
        func blit(_ entry: Entry) {
            guard let bitmap = entry.bitmap, bitmap.isValid else { return }
            let x0 = origin + layout.stripX(forSeconds: entry.startSeconds, base: base)
            let x1 = x0 + entry.spanSeconds / layout.secondsPerPoint
            if x1 < -2 || x0 > layout.widthPoints + 2 { return }
            let l = snap(x0), r = snap(x1)
            canvas.draw(bitmap, in: Rect(l, 0, max(1 / scale, r - l), laneHeight))
        }
        for entry in stale { blit(entry) }
        for index in current.keys.sorted() { if let entry = current[index] { blit(entry) } }
    }

    // MARK: Tiles

    private func reconcile(wanted: ClosedRange<Int>?, time: Double) {
        guard let layout, let data else { return }
        guard let wanted else {
            releaseTiles(outside: nil)
            return
        }
        releaseTiles(outside: wanted)
        // Nearest the playhead first.
        let centre = layout.tileIndex(containing: time)
        for index in wanted.sorted(by: { abs($0 - centre) < abs($1 - centre) }) {
            let entry: Entry
            if let existing = current[index] {
                entry = existing
            } else {
                entry = Entry(index: index, startSeconds: layout.startSeconds(ofTile: index), spanSeconds: layout.tileSeconds,
                              neededRevision: dataRevision)
                current[index] = entry
            }
            if entry.renderedRevision < entry.neededRevision { request(entry, data: data) }
        }
        dropStaleIfCovered(time: time)
    }

    private func request(_ entry: Entry, data: WaveformData) {
        guard let layout else { return }
        if let running = inFlight[entry.index] {
            if running >= entry.neededRevision { return }
            inFlight[entry.index] = nil                   // an older revision is still rendering: its result will be ignored
        }
        guard runningJobs < Self.maxConcurrentRenders else { return }
        let tileRequest = WaveformTileRequest(tileIndex: entry.index, secondsPerPixel: layout.secondsPerPixel,
                                              widthPixels: layout.tileWidthPixels, heightPixels: heightPixels,
                                              style: style, tint: tint)
        let revision = dataRevision
        let serial = epochSerial
        let index = entry.index
        let rasterize = self.rasterize
        inFlight[index] = revision
        runningJobs += 1
        if runsSynchronously {
            let bitmap = rasterize(tileRequest, data)
            finish(index: index, serial: serial, revision: revision, bitmap: bitmap)
            return
        }
        let cancel = jobSerial
        Self.renderQueue.async { [weak self] in
            // Retired while it waited for a thread: do not rasterise (nothing will use the result).
            let bitmap: WaveformBitmap? = cancel.value == serial ? rasterize(tileRequest, data) : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finish(index: index, serial: serial, revision: revision, bitmap: bitmap) }
            }
        }
    }

    private func finish(index: Int, serial: Int, revision: Int, bitmap: WaveformBitmap?) {
        runningJobs = max(0, runningJobs - 1)            // every job that ran or was skipped frees its slot
        if inFlight[index] == revision { inFlight[index] = nil }
        defer { pump() }
        guard let bitmap else { return }                 // skipped before rasterising
        rasterizedTiles += 1
        guard serial == epochSerial, let entry = current[index], let graphics, revision > entry.renderedRevision else { return }
        guard bitmap.width > 0, let uploaded = GPUBitmap(graphics: graphics, pixels: bitmap.pixels, width: bitmap.width,
                                                         height: bitmap.height, scale: layout?.scale ?? 1) else { return }
        entry.bitmap = uploaded
        entry.renderedRevision = revision
        uploadedTiles += 1
        dropStaleIfCovered(time: lastTime)
        graphicsNeedsFrame?()
    }

    /// Called after a tile landed (the owning view asks for a frame).
    public var graphicsNeedsFrame: (@MainActor () -> Void)?

    /// Starts whatever is still waiting (the concurrency limit or a new revision held it back).
    private func pump() {
        guard let data, let layout else { return }
        let centre = layout.tileIndex(containing: lastTime)
        let waiting = current.values.filter { $0.renderedRevision < $0.neededRevision && inFlight[$0.index] == nil }
            .sorted { abs($0.index - centre) < abs($1.index - centre) }
        for entry in waiting {
            guard runningJobs < Self.maxConcurrentRenders else { break }
            request(entry, data: data)
        }
    }

    private func markDirty(from seconds: Double) {
        for entry in current.values where entry.startSeconds + entry.spanSeconds > seconds {
            entry.neededRevision = dataRevision
        }
        lastTile = nil
        update(time: lastTime, force: true)
        pump()
    }

    private func releaseTiles(outside wanted: ClosedRange<Int>?) {
        for (index, _) in current where wanted.map({ !$0.contains(index) }) ?? true {
            inFlight[index] = nil
            current[index] = nil
        }
    }

    /// Epoch change: what is on screen becomes stale (kept, under the new tiles); renders in flight are dropped.
    private func retireCurrent() {
        inFlight.removeAll()
        for entry in current.values {
            if let bitmap = entry.bitmap, bitmap.isValid { stale.append(entry) }
        }
        current.removeAll()
        epochSerial += 1
        jobSerial.value = epochSerial
        while stale.count > Self.maxStaleTiles { stale.removeFirst() }
    }

    private func dropStaleIfCovered(time: Double) {
        guard !stale.isEmpty, let layout, let data else { return }
        let song = max(data.duration, Double(data.columnCount) / max(data.columnsPerSecond, 1))
        if let required = layout.requiredTiles(at: time, songSeconds: song) {
            for index in required {
                guard let entry = current[index], entry.hasImage else { return }
            }
        }
        stale.removeAll()
    }

    private func clearAll() {
        inFlight.removeAll()
        current.removeAll()
        stale.removeAll()
        epochSerial += 1
        jobSerial.value = epochSerial
        lastTile = nil
    }

    /// Bytes of GPU memory the strip holds (RGBA tiles), for the budget check.
    public var gpuBytes: Int {
        let all = Array(current.values) + stale
        return all.reduce(0) { $0 + (($1.bitmap?.pixelSize).map { $0.width * $0.height * 4 } ?? 0) }
    }
}
