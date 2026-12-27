import AppKit
import LyraCore

// Overhaul ownership: U6 (wave 2). The song table's header: small spaced capitals on the panel, a hairline under
// them and a quiet arrow on the sorted column (crate plan §3, concept image). A click sorts by that column
// (`SongTableSortRule`); the controller handles the click through the table delegate.

@MainActor
final class SongHeaderCell: NSTableHeaderCell {
    var column: SongTableColumn = .position
    /// nil = not the sorted column; true = low to high.
    var sortIndicator: Bool?

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let spec = SongTableMetrics.spec(column)
        let sorted = sortIndicator != nil
        let color = sorted ? SongTablePalette.secondary : SongTablePalette.tertiary
        let text = NSString(string: stringValue)
        let attributes = SongTableText.attributes(size: 9.5, weight: .semibold, color: color, alignment: spec.alignment, kern: 0.9)
        let size = text.size(withAttributes: attributes)
        let arrowWidth: CGFloat = sorted ? 10 : 0
        let inset = SongTableMetrics.inset
        let y = cellFrame.minY + (cellFrame.height - size.height) / 2 + 1

        var textRect = NSRect(x: cellFrame.minX + inset, y: y, width: max(0, cellFrame.width - inset * 2 - arrowWidth), height: size.height)
        switch spec.alignment {
        case .right:
            textRect.origin.x = cellFrame.minX + inset
            textRect.size.width = max(0, cellFrame.width - inset * 2 - arrowWidth)
        case .center:
            textRect = NSRect(x: cellFrame.minX + 2, y: y, width: max(0, cellFrame.width - 4), height: size.height)
        default: break
        }
        text.draw(in: textRect, withAttributes: attributes)
        if column == .track { nameRowKeys(cellFrame, y: y) }

        if let ascending = sortIndicator {
            let textWidth = min(size.width, textRect.width)
            let originX: CGFloat
            switch spec.alignment {
            case .right: originX = cellFrame.maxX - inset - 7
            case .center: originX = cellFrame.midX + textWidth / 2 + 3
            default: originX = textRect.minX + textWidth + 5
            }
            let midY = cellFrame.midY + 1
            let path = NSBezierPath()
            if ascending {
                path.move(to: NSPoint(x: originX, y: midY + 2))
                path.line(to: NSPoint(x: originX + 3.5, y: midY - 2))
                path.line(to: NSPoint(x: originX + 7, y: midY + 2))
            } else {
                path.move(to: NSPoint(x: originX, y: midY - 2))
                path.line(to: NSPoint(x: originX + 3.5, y: midY + 2))
                path.line(to: NSPoint(x: originX + 7, y: midY - 2))
            }
            color.setStroke()
            path.lineWidth = 1.3
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    /// "PLAY ON" over the A and B keys, "ADD" over +.
    private func nameRowKeys(_ cellFrame: NSRect, y: CGFloat) {
        let attributes = SongTableText.attributes(size: 9.5, weight: .semibold, color: SongTablePalette.tertiary, alignment: .left, kern: 0.9)
        let left = cellFrame.maxX - SongTrackCellView.keycapInset - SongKeycapHost.width
        for (title, middle) in [("PLAY ON", SongKeycapHost.decksMiddle), ("ADD", SongKeycapHost.queueMiddle)] {
            let text = NSString(string: title)
            text.draw(at: NSPoint(x: left + middle - text.size(withAttributes: attributes).width / 2, y: y), withAttributes: attributes)
        }
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {}
}

@MainActor
final class SongHeaderView: NSTableHeaderView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: What a heading means, on the console's top line

    private static let hintID = "song table heading"
    private var hintArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hintArea { removeTrackingArea(hintArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hintArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let index = column(at: convert(event.locationInWindow, from: nil))
        guard let table = tableView, table.tableColumns.indices.contains(index),
              let column = SongTableColumn(rawValue: table.tableColumns[index].identifier.rawValue) else {
            return ConsoleHintModel.shared.leave(Self.hintID)
        }
        ConsoleHintModel.shared.enter(Self.hintID, ConsoleHints.heading(column))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        ConsoleHintModel.shared.leave(Self.hintID)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let table = tableView else { return }
        for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
            let rect = headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            column.headerCell.draw(withFrame: rect, in: self)
        }
        SongTablePalette.hairline.setFill()
        NSRect(x: 8, y: bounds.maxY - 0.5, width: max(0, bounds.width - 16), height: 0.5).fill()
    }
}
