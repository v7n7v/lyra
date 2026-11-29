/// Pure scrolling maths for virtualised lists.
public enum ListMath {
    /// Rows intersecting the viewport [offset, offset + viewport).
    public static func visibleRange(offset: Double, viewport: Double, rowHeight: Double, count: Int) -> Range<Int> {
        guard count > 0, rowHeight > 0, viewport > 0 else { return 0..<0 }
        let first = max(0, min(count - 1, Int((offset / rowHeight).rounded(.down))))
        let last = max(first, min(count - 1, Int(((offset + viewport) / rowHeight).rounded(.up)) - 1))
        return first..<(last + 1)
    }
    public static func maxOffset(count: Int, rowHeight: Double, viewport: Double) -> Double {
        max(0, Double(count) * rowHeight - viewport)
    }
    /// Scrollbar thumb (start, length) within a track of `trackLength`.
    public static func thumb(offset: Double, count: Int, rowHeight: Double, viewport: Double, trackLength: Double, minThumb: Double = 24) -> (start: Double, length: Double)? {
        let content = Double(count) * rowHeight
        guard content > viewport, content > 0 else { return nil }
        let len = max(minThumb, trackLength * viewport / content)
        let maxOff = content - viewport
        return (maxOff > 0 ? (trackLength - len) * offset / maxOff : 0, len)
    }
    /// Offset that brings row `index` fully into view with the least movement.
    public static func offset(toReveal index: Int, current: Double, viewport: Double, rowHeight: Double) -> Double {
        let top = Double(index) * rowHeight
        if top < current { return top }
        if top + rowHeight > current + viewport { return top + rowHeight - viewport }
        return current
    }
}

/// A virtualised list: only rows intersecting the viewport are drawn, so a million rows cost the same as ten.
public final class ScrollList: View {
    public typealias RowDrawer = (_ canvas: Canvas, _ index: Int, _ rect: Rect, _ isSelected: Bool, _ isHovered: Bool) -> Void

    public var rowCount: Int { didSet { clampOffset(); setNeedsDisplay() } }
    public var rowHeight: Double { didSet { clampOffset(); setNeedsDisplay() } }
    public var drawRow: RowDrawer?
    public var selectedIndex: Int? { didSet { if selectedIndex != oldValue { setNeedsDisplay() } } }
    public var onSelect: ((Int) -> Void)?
    public var onActivate: ((Int) -> Void)?       // double-click / Return
    public private(set) var scrollOffset = 0.0
    /// Rows drawn in the most recent frame (for tests of virtualisation).
    public private(set) var lastDrawnRows: Range<Int> = 0..<0

    private var hoverIndex: Int?
    private var draggingThumb = false
    private var thumbGrab = 0.0
    private static let barWidth = 8.0

    public init(frame: Rect, rowCount: Int = 0, rowHeight: Double = 28) {
        self.rowCount = rowCount
        self.rowHeight = rowHeight
        super.init(frame: frame)
        clipsToBounds = true
    }

    public override var acceptsFirstResponder: Bool { true }

    public var viewport: Double { bounds.height }
    public var maxOffset: Double { ListMath.maxOffset(count: rowCount, rowHeight: rowHeight, viewport: viewport) }

    public func setScrollOffset(_ o: Double) {
        let n = clamp(o, 0, maxOffset)
        if n != scrollOffset { scrollOffset = n; setNeedsDisplay() }
    }
    private func clampOffset() { scrollOffset = clamp(scrollOffset, 0, maxOffset) }
    public override func frameSizeDidChange() { clampOffset() }

    public func scrollToReveal(_ index: Int) {
        setScrollOffset(ListMath.offset(toReveal: index, current: scrollOffset, viewport: viewport, rowHeight: rowHeight))
    }

    public func row(at p: Point) -> Int? {
        guard bounds.contains(p) else { return nil }
        let i = Int(((p.y + scrollOffset) / rowHeight).rounded(.down))
        return i >= 0 && i < rowCount ? i : nil
    }

    private var thumbRect: Rect? {
        guard let t = ListMath.thumb(offset: scrollOffset, count: rowCount, rowHeight: rowHeight, viewport: viewport, trackLength: bounds.height) else { return nil }
        return Rect(bounds.width - ScrollList.barWidth - 2, t.start, ScrollList.barWidth, t.length)
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 8, Color(hex: 0x15171C))
        let range = ListMath.visibleRange(offset: scrollOffset, viewport: viewport, rowHeight: rowHeight, count: rowCount)
        lastDrawnRows = range
        for i in range {
            let r = Rect(0, Double(i) * rowHeight - scrollOffset, bounds.width, rowHeight)
            let selected = i == selectedIndex
            if selected { canvas.fillRect(r, Theme.accentA.withAlpha(0.22)) }
            else if i == hoverIndex { canvas.fillRect(r, Color(1, 1, 1, 0.04)) }
            drawRow?(canvas, i, r, selected, i == hoverIndex)
        }
        if let t = thumbRect {
            canvas.fillRoundedRect(t, radius: 4, draggingThumb ? Color(hex: 0x6B6F7B) : Color(hex: 0x484B56))
        }
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 7.5, isFirstResponder ? Theme.accentA : Theme.flatBorder, width: 1)
    }

    // MARK: Interaction

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        setScrollOffset(scrollOffset - e.dy * rowHeight * 3 * (e.modifiers.contains(.shift) ? 0.25 : 1))
        return true
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let i = row(at: e.location)
        if i != hoverIndex { hoverIndex = i; setNeedsDisplay() }
    }
    public override func mouseExited() { hoverIndex = nil; setNeedsDisplay() }

    public override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left else { return }
        if let t = thumbRect, e.location.x >= t.x - 4 {
            draggingThumb = true
            if t.contains(e.location) || e.location.y >= t.y && e.location.y <= t.maxY { thumbGrab = e.location.y - t.y }
            else {
                thumbGrab = t.height / 2
                dragThumb(to: e.location.y)
            }
            setNeedsDisplay()
            return
        }
        if let i = row(at: e.location) {
            selectedIndex = i
            onSelect?(i)
            if e.clickCount >= 2 { onActivate?(i) }
        }
    }

    private func dragThumb(to y: Double) {
        guard let t = ListMath.thumb(offset: scrollOffset, count: rowCount, rowHeight: rowHeight, viewport: viewport, trackLength: bounds.height) else { return }
        let free = bounds.height - t.length
        guard free > 0 else { return }
        setScrollOffset((y - thumbGrab) / free * maxOffset)
    }

    public override func mouseDragged(_ e: MouseEvent) { if draggingThumb { dragThumb(to: e.location.y) } }
    public override func mouseUp(_ e: MouseEvent) { if draggingThumb { draggingThumb = false; setNeedsDisplay() } }
    public override func mouseCancelled() { draggingThumb = false }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        guard rowCount > 0 else { return false }
        let page = max(1, Int(viewport / rowHeight) - 1)
        var target = selectedIndex ?? -1
        switch e.keyCode {
        case Key.down: target = min(rowCount - 1, target + 1)
        case Key.up: target = max(0, (selectedIndex ?? 1) - 1)
        case Key.pageDown: target = min(rowCount - 1, target + page)
        case Key.pageUp: target = max(0, (selectedIndex ?? 0) - page)
        case Key.home: target = 0
        case Key.end: target = rowCount - 1
        case Key.return: if let s = selectedIndex { onActivate?(s) }; return true
        default: return false
        }
        selectedIndex = target
        scrollToReveal(target)
        onSelect?(target)
        return true
    }
}
