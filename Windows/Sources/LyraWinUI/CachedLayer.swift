/// The pure bookkeeping behind a cached layer: when does it need re-rendering? Separate from the GPU so it
/// can be unit tested and shared.
public struct CacheState: Equatable {
    public private(set) var dirty = true
    public private(set) var epoch: UInt64 = 0
    public private(set) var scale: Double = 0
    public private(set) var size: Size = .zero
    public private(set) var renderCount = 0
    public init() {}

    public mutating func invalidate() { dirty = true }

    public func needsRender(epoch: UInt64, scale: Double, size: Size, bitmapValid: Bool) -> Bool {
        dirty || !bitmapValid || self.epoch != epoch || self.scale != scale || self.size != size
    }

    public mutating func didRender(epoch: UInt64, scale: Double, size: Size) {
        dirty = false
        self.epoch = epoch
        self.scale = scale
        self.size = size
        renderCount += 1
    }
}

/// Static content rendered once into a GPU bitmap and blitted every frame. It re-renders only when
/// invalidated, resized, the display scale changes, or the device was lost and recreated.
public final class CachedLayer {
    public var size: Size {
        didSet { if size != oldValue { state.invalidate() } }
    }
    public private(set) var state = CacheState()
    private var bitmap: GPUBitmap?
    private let content: (Canvas, Size) -> Void

    public var renderCount: Int { state.renderCount }

    public init(size: Size = .zero, content: @escaping (Canvas, Size) -> Void) {
        self.size = size
        self.content = content
    }

    public func invalidate() { state.invalidate() }

    /// Renders if needed. Must be called outside a window's frame (the view tree's `prepare` pass).
    /// Returns true if it rendered.
    @discardableResult
    public func prepare(graphics: Graphics, scale: Double) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let valid = bitmap?.isValid ?? false
        guard state.needsRender(epoch: graphics.epoch, scale: scale, size: size, bitmapValid: valid) else { return false }
        if bitmap == nil || bitmap!.size != size || bitmap!.scale != scale || !valid {
            bitmap = GPUBitmap(graphics: graphics, size: size, scale: scale)
        }
        guard let bitmap else { return false }
        let sz = size
        let ok = bitmap.render(clear: .clear) { [content] c in
            content(Canvas(graphics: c.graphics, originX: 0, originY: 0, scale: scale), sz)
        }
        if ok { state.didRender(epoch: graphics.epoch, scale: scale, size: size) }
        return ok
    }

    /// Blits the cached bitmap with its top-left at `p` (snapped to whole device pixels).
    public func draw(in canvas: Canvas, at p: Point = .zero, opacity: Double = 1) {
        guard let bitmap, bitmap.isValid, !state.dirty else { return }
        canvas.draw(bitmap, at: p, opacity: opacity)
    }

    public var bitmapForTesting: GPUBitmap? { bitmap }
}
