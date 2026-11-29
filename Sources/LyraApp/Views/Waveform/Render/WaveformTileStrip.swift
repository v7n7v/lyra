import AppKit
import QuartzCore
import LyraCore

// Overhaul ownership: E4 (wave 1); U4 owns it in wave 2. The tile strip behind `WaveformTileLane` (waveform plan §4).
//
// One `CALayer` per 512 px tile, each holding a `CGImage` that was rasterized on a background queue. During playback
// only `container.position` changes (one transform on the render server); nothing is drawn per frame. Tiles are
// placed by song time, so when the zoom, size, style or colour changes the old tiles stay on screen, scaled to the
// new geometry, until the new ones cover the lane (no blank frames). Tiles outside the window are released. When
// the waveform grows (a stream being learned) only the tiles after the first changed column are redone, in place.

@MainActor
final class WaveformTileStrip {
    /// Moves with the song; holds every tile layer. Origin at the top-left of the lane.
    let container = CALayer()

    private final class Entry {
        let index: Int
        let layer = CALayer()
        var startSeconds: Double
        var spanSeconds: Double
        /// Data revision of the image on screen (-1: none yet).
        var renderedRevision = -1
        /// Data revision this tile must reach before it is up to date.
        var neededRevision: Int
        var hasImage = false
        init(index: Int, startSeconds: Double, spanSeconds: Double, neededRevision: Int) {
            self.index = index
            self.startSeconds = startSeconds
            self.spanSeconds = spanSeconds
            self.neededRevision = neededRevision
            layer.anchorPoint = .zero
            layer.contentsGravity = .resize
            layer.magnificationFilter = .linear
            layer.minificationFilter = .linear
            layer.isOpaque = false
            layer.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "contents": NSNull(),
                             "hidden": NSNull(), "opacity": NSNull(), "sublayers": NSNull()]
        }
    }

    private struct Epoch: Equatable {
        var zoomStep: Int
        var heightPixels: Int
        var style: WaveformStyle
        var tint: WaveformRGB
    }

    /// Wraps the rasterized image for the hop back to the main actor. `CGImage` is immutable.
    private struct RenderedTile: @unchecked Sendable {
        var image: CGImage?
    }

    private static let maxConcurrentRenders = 3
    private static let maxStaleTiles = 24

    private let rasterizer = WaveformTileRasterizer()
    private(set) var layout: WaveformTileLayout?
    private var data: WaveformData?
    private var dataRevision = 0
    private var style: WaveformStyle = .rgb
    private var tint: WaveformRGB = .deckA
    private var heightPixels = 0
    private var epoch: Epoch?
    private var epochSerial = 0
    private var base: Double = 0
    private var current: [Int: Entry] = [:]
    private var stale: [Entry] = []
    private var inFlight: [Int: (task: Task<Void, Never>, revision: Int)] = [:]
    private var lastTile: ClosedRange<Int>?
    private var lastTime: Double = 0

    init() {
        container.anchorPoint = .zero
        container.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "sublayers": NSNull()]
    }

    var hasTiles: Bool { !current.isEmpty }

    // MARK: Inputs

    /// New waveform. A nil or empty waveform clears the strip; otherwise the changed region is marked for a redo.
    func setData(_ newData: WaveformData?) {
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

    /// New look or geometry. Changing the zoom step, the pixel height, the style or the tint starts a new tile epoch:
    /// the old tiles stay (scaled) until the new ones cover the lane.
    func configure(layout: WaveformTileLayout, heightPixels: Int, style: WaveformStyle, tint: WaveformRGB) {
        let newEpoch = Epoch(zoomStep: layout.zoomStep, heightPixels: max(1, heightPixels), style: style, tint: tint)
        let geometryChanged = self.layout != layout
        self.layout = layout
        self.style = style
        self.tint = tint
        self.heightPixels = newEpoch.heightPixels
        if let old = epoch, old != newEpoch {
            retireCurrent()
        }
        epoch = newEpoch
        if geometryChanged || !stale.isEmpty || !current.isEmpty {
            repositionAll()
        }
        lastTile = nil
        update(time: lastTime, force: true)
    }

    // MARK: Per frame

    /// Moves the strip so `time` is under the playhead and makes sure the tiles around it exist. Per frame this is
    /// one layer position plus a range comparison.
    func update(time: Double, force: Bool = false) {
        guard let layout else { return }
        lastTime = time
        if layout.needsRebase(time: time, base: base) {
            base = time
            repositionAll()
        }
        container.position = CGPoint(x: layout.stripOrigin(atTime: time, base: base), y: 0)
        guard let data else { return }
        let song = max(data.duration, Double(data.columnCount) / max(data.columnsPerSecond, 1))
        let wanted = layout.tiles(at: time, songSeconds: song)
        if force || wanted != lastTile {
            lastTile = wanted
            reconcile(wanted: wanted, time: time, songSeconds: song)
        }
    }

    // MARK: Tiles

    private func reconcile(wanted: ClosedRange<Int>?, time: Double, songSeconds: Double) {
        guard let layout, let data else { return }
        guard let wanted else {
            releaseTiles(outside: nil)
            return
        }
        releaseTiles(outside: wanted)
        // Nearest the playhead first.
        let centre = layout.tileIndex(containing: time)
        let order = wanted.sorted { abs($0 - centre) < abs($1 - centre) }
        for index in order {
            let entry: Entry
            if let existing = current[index] {
                entry = existing
            } else {
                entry = Entry(index: index, startSeconds: layout.startSeconds(ofTile: index),
                              spanSeconds: layout.tileSeconds, neededRevision: dataRevision)
                current[index] = entry
            }
            if entry.renderedRevision < entry.neededRevision {
                request(entry, data: data)
            }
        }
        dropStaleIfCovered(time: time, songSeconds: songSeconds)
    }

    private func request(_ entry: Entry, data: WaveformData) {
        guard let layout else { return }
        if let running = inFlight[entry.index] {
            if running.revision >= entry.neededRevision { return }
            running.task.cancel()
            inFlight[entry.index] = nil
        }
        guard inFlight.count < Self.maxConcurrentRenders else { return }
        let tileRequest = WaveformTileRequest(tileIndex: entry.index, secondsPerPixel: layout.secondsPerPixel,
                                              widthPixels: layout.tileWidthPixels, heightPixels: heightPixels,
                                              style: style, tint: tint)
        let revision = dataRevision
        let serial = epochSerial
        let index = entry.index
        let rasterizer = self.rasterizer
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            if Task.isCancelled { return }
            let image = RenderedTile(image: rasterizer.render(tileRequest, data: data))
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                self?.finish(index: index, serial: serial, revision: revision, image: image.image)
            }
        }
        inFlight[index] = (task, revision)
    }

    private func finish(index: Int, serial: Int, revision: Int, image: CGImage?) {
        if let running = inFlight[index], running.revision == revision { inFlight[index] = nil }
        defer { pump() }
        guard serial == epochSerial, let entry = current[index], let image else { return }
        guard revision > entry.renderedRevision else { return }
        entry.layer.contents = image
        entry.hasImage = true
        entry.renderedRevision = revision
        if entry.layer.superlayer == nil {
            entry.layer.zPosition = 0
            place(entry)
            container.addSublayer(entry.layer)
        }
        if let layout, let data {
            let song = max(data.duration, Double(data.columnCount) / max(data.columnsPerSecond, 1))
            dropStaleIfCovered(time: lastTime, songSeconds: song, layout: layout)
        }
    }

    /// Starts whatever is still waiting (the concurrency limit or a new revision held it back).
    private func pump() {
        guard let data, let layout else { return }
        let centre = layout.tileIndex(containing: lastTime)
        let waiting = current.values.filter { $0.renderedRevision < $0.neededRevision && inFlight[$0.index] == nil }
            .sorted { abs($0.index - centre) < abs($1.index - centre) }
        for entry in waiting {
            guard inFlight.count < Self.maxConcurrentRenders else { break }
            request(entry, data: data)
        }
    }

    private func markDirty(from seconds: Double) {
        for entry in current.values where entry.startSeconds + entry.spanSeconds > seconds {
            entry.neededRevision = dataRevision
        }
        for (index, running) in inFlight where running.revision < dataRevision {
            if let entry = current[index], entry.startSeconds + entry.spanSeconds > seconds {
                running.task.cancel()
                inFlight[index] = nil
            }
        }
        lastTile = nil
        update(time: lastTime, force: true)
        pump()
    }

    private func releaseTiles(outside wanted: ClosedRange<Int>?) {
        for (index, entry) in current where wanted.map({ !$0.contains(index) }) ?? true {
            entry.layer.removeFromSuperlayer()
            entry.layer.contents = nil
            inFlight[index]?.task.cancel()
            inFlight[index] = nil
            current[index] = nil
        }
    }

    /// Epoch change: what is on screen becomes stale (kept, under the new tiles); renders in flight are dropped.
    private func retireCurrent() {
        for (_, running) in inFlight { running.task.cancel() }
        inFlight.removeAll()
        for entry in current.values {
            if entry.hasImage {
                entry.layer.zPosition = -1
                stale.append(entry)
            } else {
                entry.layer.removeFromSuperlayer()
            }
        }
        current.removeAll()
        epochSerial += 1
        while stale.count > Self.maxStaleTiles {
            let dropped = stale.removeFirst()
            dropped.layer.removeFromSuperlayer()
            dropped.layer.contents = nil
        }
    }

    private func dropStaleIfCovered(time: Double, songSeconds: Double, layout: WaveformTileLayout? = nil) {
        guard !stale.isEmpty, let layout = layout ?? self.layout else { return }
        if let required = layout.requiredTiles(at: time, songSeconds: songSeconds) {
            for index in required {
                guard let entry = current[index], entry.hasImage else { return }
            }
        }
        for entry in stale {
            entry.layer.removeFromSuperlayer()
            entry.layer.contents = nil
        }
        stale.removeAll()
    }

    private func clearAll() {
        for (_, running) in inFlight { running.task.cancel() }
        inFlight.removeAll()
        for entry in current.values {
            entry.layer.removeFromSuperlayer()
            entry.layer.contents = nil
        }
        for entry in stale {
            entry.layer.removeFromSuperlayer()
            entry.layer.contents = nil
        }
        current.removeAll()
        stale.removeAll()
        epochSerial += 1
        lastTile = nil
    }

    // MARK: Placement

    private func place(_ entry: Entry) {
        guard let layout else { return }
        let x = layout.stripX(forSeconds: entry.startSeconds, base: base)
        let width = entry.spanSeconds / layout.secondsPerPoint
        let height = Double(heightPixels) / layout.scale
        entry.layer.frame = CGRect(x: x, y: 0, width: width, height: height)
        entry.layer.contentsScale = CGFloat(layout.scale)
    }

    private func repositionAll() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in current.values where entry.layer.superlayer != nil { place(entry) }
        for entry in stale { place(entry) }
        CATransaction.commit()
    }
}
