import CLyraWinUI

/// A rounded clip for content that fills a rectangle and moves every frame (waveform lanes, overviews).
///
/// A rounded clip is a Direct2D layer: an offscreen pass that costs far more than everything drawn inside a lane. When the live
/// frame has the window snapshot underneath (`Canvas.backdrop`), the clip is a plain rectangle instead and the four corners are
/// painted afterwards with what the snapshot holds there (anti-aliased once, so the result is the rounded clip's). That corner
/// frame is rasterized once per snapshot version into a bitmap of the rectangle's size (`prepare`, outside the frame) and costs
/// one bitmap draw per frame; on the one frame where it is out of date, the corners are painted straight from the snapshot.
/// Offscreen renders (no snapshot) use the layer.
@MainActor
public final class RoundedCorners {
    private struct Key {
        var x: Double, y: Double, w: Double, h: Double, radius: Double, scale: Double
        var generation: UInt64, epoch: UInt64
    }
    private var bitmap: GPUBitmap?
    private var baked: Key?
    private var pushedRect = Rect.zero
    private var pushedRadius = 0.0
    private var pushedWithBackdrop = false
    /// How many times the corner frame was rasterized (tests, diagnostics).
    public private(set) var bakeCount = 0

    public init() {}

    /// Brings the corner frame up to date for `view`'s local rectangle `rect`. Call from `View.prepare`.
    public func prepare(view: View, rect: Rect, radius: Double, graphics: Graphics, scale: Double) {
        guard let window = view.window, let backdrop = window.backdrop, rect.width > 2, rect.height > 2, radius > 0 else { return }
        let o = view.convertToWindow(rect.origin)
        let key = Key(x: o.x, y: o.y, w: rect.width, h: rect.height, radius: radius, scale: scale,
                      generation: window.backdropGeneration, epoch: graphics.epoch)
        if let b = baked, abs(b.x - key.x) < 0.001, abs(b.y - key.y) < 0.001, b.w == key.w, b.h == key.h, b.radius == key.radius,
           b.scale == key.scale, b.generation == key.generation, b.epoch == key.epoch, bitmap?.isValid ?? false { return }
        if bitmap == nil || bitmap!.size != rect.size || bitmap!.scale != scale || !bitmap!.isValid {
            bitmap = GPUBitmap(graphics: graphics, size: rect.size, scale: scale)
        }
        guard let bitmap else { return }
        let ok = bitmap.render(clear: .clear) { c in
            lw_fill_corners_from_backdrop(c.graphics.handle, backdrop.handle, 0, 0, Float(o.x), Float(o.y),
                                          Float(rect.width), Float(rect.height), Float(radius))
        }
        if ok { baked = key; bakeCount += 1 } else { baked = nil }
    }

    /// Starts the clip. Pair with `pop`.
    public func push(_ canvas: Canvas, _ rect: Rect, radius: Double) {
        pushedRect = rect
        pushedRadius = radius
        pushedWithBackdrop = canvas.backdrop != nil
        if pushedWithBackdrop { canvas.pushClip(rect) } else { canvas.pushRoundedClip(rect, radius: radius) }
    }

    /// Ends the clip and rounds the corners.
    public func pop(_ canvas: Canvas) {
        canvas.popClip()
        guard pushedWithBackdrop, let backdrop = canvas.backdrop else { return }
        let r = pushedRect
        let wx = canvas.originX + r.x, wy = canvas.originY + r.y
        if let bitmap, let b = baked, b.generation == canvas.backdropGeneration, abs(b.x - wx) < 0.001, abs(b.y - wy) < 0.001, b.w == r.width, b.h == r.height,
           b.radius == pushedRadius, b.scale == canvas.scale, bitmap.isValid {
            canvas.draw(bitmap, at: r.origin)
        } else {
            lw_fill_corners_from_backdrop(canvas.graphics.handle, backdrop.handle, Float(wx), Float(wy), Float(wx), Float(wy),
                                          Float(r.width), Float(r.height), Float(pushedRadius))
        }
    }
}
