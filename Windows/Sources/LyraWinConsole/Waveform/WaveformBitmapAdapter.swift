import Foundation
import LyraCore
import LyraWinUI

// The seam between LyraCore's portable waveform rasterizer and the GPU. `WaveformTileRasterizer` (and the mini / overview
// reads) return a `WaveformBitmap`: premultiplied RGBA8, row-major, top row first (the CGImage on the Mac is just a wrap
// of the same bytes). On Windows the bytes go straight into a Direct2D bitmap: made on any queue, uploaded once on the
// main thread (`GPUBitmap(graphics:pixels:…)` swizzles RGBA to the GPU's BGRA while copying), then only blitted.

extension GPUBitmap {
    /// A GPU bitmap holding a rasterized waveform image. `scale` is the device pixels per DIP the image was made for (the
    /// bitmap's size in DIPs is `width / scale`). Nil for an empty image or a lost device. Main thread only.
    public convenience init?(graphics: Graphics, waveform image: WaveformBitmap, scale: Double = 1) {
        guard image.width > 0, image.height > 0, image.pixels.count >= image.width * image.height * 4 else { return nil }
        self.init(graphics: graphics, pixels: image.pixels, width: image.width, height: image.height, scale: scale, rgba: true)
    }
}
