import AppKit
import QuartzCore
import LyraCore

// Overhaul ownership: U6 (wave 2). The song table's row and cells. One light view per cell, drawn once when a row
// is configured (the layer keeps the bitmap, so scrolling only moves it); no per-frame redraw, no shadows, no blur.
// The mini waveform is a layer whose contents is a finished `CGImage`.

/// What a cell needs to draw a row, all pre-formatted (`SongTableRow`) plus the table's settings.
struct SongCellContext {
    var theme: StudioColorTheme
    var showsPlayedTime: Bool
    var now: Date
}

// MARK: - Row view

/// Draws the flat row background (hover, selection), the deck-coloured edge of a loaded song and a hairline.
/// No tint, no glow: the selected row is only slightly lighter.
@MainActor
final class SongRowView: NSTableRowView {
    var deckEdge: NSColor? { didSet { if deckEdge != oldValue { needsDisplay = true } } }
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    var summary = ""

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        deckEdge = nil
        for sub in subviews where sub is SongKeycapHost { sub.removeFromSuperview() }
    }

    /// The keys take the click even when the row's cells were added after them (each time the table loads its rows again),
    /// and so lie above them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let keys = subviews.first(where: { $0 is SongKeycapHost }), let hit = keys.hitTest(convert(point, from: superview)) {
            return hit
        }
        return super.hitTest(point)
    }

    override func drawBackground(in dirtyRect: NSRect) {}

    override func drawSelection(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        if isSelected || isHovered {
            (isSelected ? SongTablePalette.selectedFill : SongTablePalette.hoverFill).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
        } else {
            SongTablePalette.hairline.setFill()
            NSRect(x: 12, y: bounds.maxY - 0.5, width: bounds.width - 24, height: 0.5).fill()
        }
        if let deckEdge {
            deckEdge.setFill()
            let edge = NSRect(x: 0, y: 8, width: SongTableMetrics.edgeWidth, height: bounds.height - 16)
            NSBezierPath(roundedRect: edge, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { summary }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
}

// MARK: - Cells

/// One cell of one column. The text columns draw into their own bitmap; the waveform column is a layer.
@MainActor
class SongCellView: NSView {
    let column: SongTableColumn
    var row: SongTableRow?
    var context = SongCellContext(theme: .prismNeon, showsPlayedTime: false, now: Date())

    init(column: SongTableColumn) {
        self.column = column
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { false }

    var dim: CGFloat { (row?.isPlayed ?? false) ? SongTablePalette.playedAlpha : 1 }

    /// Hands the cell a row. Redraws only when something it shows changed.
    func configure(row: SongTableRow, context: SongCellContext) {
        let changed = self.row != row || self.context.theme != context.theme || self.context.showsPlayedTime != context.showsPlayedTime
        self.row = row
        self.context = context
        if changed { rowDidChange() }
    }

    func rowDidChange() {
        needsDisplay = true
        updateToolTip()
    }

    func updateToolTip() {
        guard let row else { toolTip = nil; return }
        switch column {
        case .bpm: toolTip = row.bpmDeltaHelp.isEmpty ? nil : row.bpmDeltaHelp
        case .key: toolTip = row.keyLightHelp
        default: toolTip = nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        switch column {
        case .position: drawPosition(row)
        case .bpm: drawBPM(row)
        case .key: drawKey(row)
        case .time: drawTime(row)
        case .energy: drawEnergy(row)
        case .source: drawSource(row)
        case .track, .waveform: break
        }
    }

    // MARK: Text helpers

    private func centredRect(height: CGFloat, inset: CGFloat = SongTableMetrics.inset) -> NSRect {
        NSRect(x: inset, y: (bounds.height - height) / 2, width: max(0, bounds.width - inset * 2), height: height)
    }

    private func drawPosition(_ row: SongTableRow) {
        let attributes = SongTableText.dimmed(SongTableText.position, by: dim)
        NSString(string: "\(row.position)").draw(in: centredRect(height: 15, inset: 2), withAttributes: attributes)
    }

    private func drawBPM(_ row: SongTableRow) {
        let hasDelta = !row.bpmDeltaText.isEmpty
        let top = hasDelta ? 7.0 : (bounds.height - 16) / 2
        let area = NSRect(x: 4, y: top, width: bounds.width - 12, height: 16)
        NSString(string: row.bpmText).draw(in: area, withAttributes: SongTableText.dimmed(SongTableText.bpm, by: dim))
        if hasDelta {
            let color = SongTablePalette.tempoTextColor(row.tempoLight)
            let deltaArea = NSRect(x: 4, y: 23, width: bounds.width - 12, height: 14)
            NSString(string: row.bpmDeltaText).draw(in: deltaArea,
                                                    withAttributes: SongTableText.dimmed(SongTableText.delta(color: color), by: dim))
        }
    }

    private func drawKey(_ row: SongTableRow) {
        let lens = NSRect(x: SongTableMetrics.inset, y: (bounds.height - 7) / 2, width: 7, height: 7)
        SongCellView.drawKeyLight(row.keyLight, in: lens, alpha: dim)
        let area = NSRect(x: SongTableMetrics.inset + 14, y: (bounds.height - 15) / 2, width: max(0, bounds.width - 30), height: 15)
        NSString(string: row.keyText).draw(in: area, withAttributes: SongTableText.dimmed(SongTableText.key, by: dim))
    }

    private func drawTime(_ row: SongTableRow) {
        let area = NSRect(x: 4, y: (bounds.height - 15) / 2, width: bounds.width - 12, height: 15)
        NSString(string: row.timeText).draw(in: area, withAttributes: SongTableText.dimmed(SongTableText.time, by: dim))
    }

    private func drawEnergy(_ row: SongTableRow) {
        let segmentWidth: CGFloat = 5, gap: CGFloat = 2, height: CGFloat = 11
        let y = (bounds.height - height) / 2
        for i in 0..<5 {
            let rect = NSRect(x: SongTableMetrics.inset + CGFloat(i) * (segmentWidth + gap), y: y, width: segmentWidth, height: height)
            let color = i < row.energySegments ? SongTablePalette.segmentOn : SongTablePalette.segmentOff
            color.withAlphaComponent(color.alphaComponent * dim).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        }
    }

    private func drawSource(_ row: SongTableRow) {
        let area = NSRect(x: SongTableMetrics.inset, y: (bounds.height - 13) / 2, width: max(0, bounds.width - 12), height: 13)
        NSString(string: ConsoleWords.origin(row.result.record.source)).draw(in: area, withAttributes: SongTableText.dimmed(SongTableText.source, by: dim))
    }

    // MARK: The key light

    /// A small lens: bright with a lighter top when lit (green fits, amber lifts), a plain grey dot for a clash and a
    /// hollow ring when unknown. The light stays inside the lens (no bloom, nothing cast on the row).
    static func drawKeyLight(_ light: KeyFitLight, in rect: NSRect, alpha: CGFloat) {
        let path = NSBezierPath(ovalIn: rect)
        switch light {
        case .fits, .lifts:
            let base = light == .fits ? SongTablePalette.green : SongTablePalette.amber
            let top = base.blended(withFraction: 0.55, of: .white) ?? base
            NSGradient(colors: [top.withAlphaComponent(alpha), base.withAlphaComponent(alpha)])?.draw(in: path, angle: 90)
            base.withAlphaComponent(0.9 * alpha).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        case .clashes:
            SongTablePalette.grey.withAlphaComponent(SongTablePalette.grey.alphaComponent * alpha).setFill()
            path.fill()
        case .unknown:
            NSColor(white: 1, alpha: 0.28 * alpha).setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        }
    }
}

// MARK: - Track cell

/// Artwork, title, artist, and the A and B keys: a picture of them, until the row has the real ones (`SongKeycapHost`).
/// The text always stops before the keys, so it does not move when the pointer arrives.
@MainActor
final class SongTrackCellView: SongCellView {
    var artwork: SongArtwork?
    var keycapsShown = false { didSet { if keycapsShown != oldValue { needsDisplay = true } } }

    static let keycapReserve: CGFloat = SongKeycapHost.width + 14
    /// From the column's right edge to the keys.
    static let keycapInset: CGFloat = 10

    init() { super.init(column: .track) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let record = row.result.record
        let dim = self.dim
        let inset = SongTableMetrics.inset

        // Artwork (or a plain tile with a note).
        let art = NSRect(x: inset, y: (bounds.height - SongTableMetrics.artworkSize) / 2,
                         width: SongTableMetrics.artworkSize, height: SongTableMetrics.artworkSize)
        drawArtwork(in: art, record: record, alpha: dim)

        let textX = art.maxX + 10
        let width = max(0, bounds.width - textX - Self.keycapReserve)
        let title = record.title.isEmpty ? "Unknown Track" : record.title
        NSString(string: title).draw(in: NSRect(x: textX, y: 6, width: width, height: 17),
                                     withAttributes: SongTableText.dimmed(SongTableText.title, by: dim))
        let artist = subtitle(row, record: record)
        if !artist.isEmpty {
            NSString(string: artist).draw(in: NSRect(x: textX, y: 23, width: width, height: 14),
                                          withAttributes: SongTableText.dimmed(SongTableText.artist, by: dim))
        }

        if !keycapsShown, let keys = SongKeycapPicture.image(theme: context.theme, loadedOn: row.loadedOn,
                                                             scale: window?.backingScaleFactor ?? 2) {
            let place = NSRect(x: bounds.width - Self.keycapInset - SongKeycapHost.width,
                               y: (bounds.height - SongKeycapHost.height) / 2,
                               width: SongKeycapHost.width, height: SongKeycapHost.height)
            keys.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func subtitle(_ row: SongTableRow, record: TrackRecord) -> String {
        guard context.showsPlayedTime, let played = record.lastPlayedAt else {
            return row.isPlayed ? ConsoleWords.played(artist: record.artist) : record.artist
        }
        let when = SongTableFormat.playedText(played, now: context.now)
        return record.artist.isEmpty ? when : "\(record.artist) · \(when)"
    }

    private func drawArtwork(in rect: NSRect, record: TrackRecord, alpha: CGFloat) {
        let clip = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        if let image = artwork?.image(for: record.artworkURL) {
            NSGraphicsContext.saveGraphicsState()
            clip.addClip()
            // Aspect fill, centred (a 16:9 video thumbnail is cropped to its middle).
            let size = image.size
            let scale = max(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
            let drawn = NSSize(width: size.width * scale, height: size.height * scale)
            let target = NSRect(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 1, alpha: 0.08 * alpha).setStroke()
            clip.lineWidth = 0.5
            clip.stroke()
        } else {
            SongTablePalette.tile.withAlphaComponent(SongTablePalette.tile.alphaComponent * alpha).setFill()
            clip.fill()
            if let tinted = Self.noteImage(dimmed: alpha < 1) {
                let size = tinted.size
                tinted.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    /// The note on a tile without artwork: made once per brightness (normal, dimmed), never per row.
    private static var noteImages: [Bool: NSImage] = [:]

    private static func noteImage(dimmed: Bool) -> NSImage? {
        if let cached = noteImages[dimmed] { return cached }
        guard let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) else { return nil }
        let tinted = note.tinted(NSColor(white: 1, alpha: dimmed ? 0.30 * SongTablePalette.playedAlpha : 0.30))
        noteImages[dimmed] = tinted
        return tinted
    }
}

// MARK: - Waveform cell

/// The mini waveform: a layer holding a finished image, or a flat line while there is none. Nothing is drawn here.
@MainActor
final class SongWaveformCellView: SongCellView {
    private let waveLayer = CALayer()
    private let lineLayer = CALayer()
    var provider: SongMiniWaveforms?
    var style: WaveformStyle = .rgb
    /// The song this cell asked a picture for and has not got yet; withdrawn when the cell shows another song or
    /// leaves the table, so a fast scroll never leaves a backlog of pictures nobody looks at.
    private var waitingFor: String?

    init() {
        super.init(column: .waveform)
        waveLayer.contentsGravity = .resize
        waveLayer.magnificationFilter = .linear
        waveLayer.minificationFilter = .trilinear
        waveLayer.actions = ["contents": NSNull(), "opacity": NSNull(), "bounds": NSNull(), "position": NSNull()]
        lineLayer.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
        lineLayer.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(lineLayer)
        layer?.addSublayer(waveLayer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let area = CGRect(x: SongTableMetrics.inset, y: (bounds.height - SongTableMetrics.waveformHeight) / 2,
                          width: max(0, bounds.width - SongTableMetrics.inset * 2), height: SongTableMetrics.waveformHeight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveLayer.frame = area
        lineLayer.frame = CGRect(x: area.minX, y: area.midY - 0.5, width: area.width, height: 1)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        waveLayer.contentsScale = scale
        lineLayer.contentsScale = scale
    }

    override func rowDidChange() {
        guard let row else { return }
        applyImage(for: row)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        withdrawRequest()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { withdrawRequest() }
    }

    private func withdrawRequest() {
        guard let waitingFor else { return }
        provider?.cancel(id: waitingFor)
        self.waitingFor = nil
    }

    func applyImage(for row: SongTableRow) {
        let id = row.result.record.id
        if let waitingFor, waitingFor != id { provider?.cancel(id: waitingFor) }
        let image = provider?.image(for: row.result.record, style: style)
        // Every song is looked up (local files by the file, streams in the learned store), so a missing picture may
        // be on its way whatever the record's waveform flag says.
        waitingFor = image == nil ? id : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveLayer.contents = image
        waveLayer.isHidden = image == nil
        lineLayer.isHidden = image != nil
        let alpha = Float(dim)
        waveLayer.opacity = alpha
        lineLayer.opacity = alpha
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {}
}

// MARK: - Helpers

extension NSImage {
    /// The image painted in one colour (template symbols).
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return image
    }
}
