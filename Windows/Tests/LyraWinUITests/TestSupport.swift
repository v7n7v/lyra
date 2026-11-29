import XCTest
@testable import LyraWinUI

/// One WARP (software) device shared by the tests so they run without a GPU and without re-creating devices.
enum TestEnv {
    nonisolated(unsafe) static let graphics: Graphics = {
        guard let g = Graphics(forceWARP: true) else { fatalError("WARP device unavailable") }
        return g
    }()

    @MainActor static func headlessWindow(_ w: Double, _ h: Double, scale: Double = 1) -> Window {
        Window(headlessGraphics: graphics, size: Size(w, h), scale: scale)
    }
}

struct Pixel {
    var b: UInt8, g: UInt8, r: UInt8, a: UInt8
    var luma: Int { (Int(r) * 3 + Int(g) * 6 + Int(b)) / 10 }
    var maxChannel: Int { max(Int(r), Int(g), Int(b)) }
}

struct PixelBuffer {
    let width: Int
    let height: Int
    let data: [UInt8]
    func at(_ x: Int, _ y: Int) -> Pixel {
        let i = (y * width + x) * 4
        return Pixel(b: data[i], g: data[i + 1], r: data[i + 2], a: data[i + 3])
    }
}

@MainActor
extension Window {
    /// Renders the tree offscreen and reads the pixels back (premultiplied BGRA).
    func pixels() -> PixelBuffer? {
        guard let bmp = renderToBitmap(), let d = bmp.readPixels() else { return nil }
        let s = bmp.pixelSize
        return PixelBuffer(width: s.width, height: s.height, data: d)
    }
}
