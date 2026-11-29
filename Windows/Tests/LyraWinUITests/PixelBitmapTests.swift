import XCTest
@testable import LyraWinUI

final class PixelBitmapTests: XCTestCase {
    /// Premultiplied RGBA in, premultiplied BGRA out of the GPU: red stays red, a half-transparent green stays half.
    func testRGBAUploadSwizzlesToTheGPUsBGRA() {
        let g = TestEnv.graphics
        var px = [UInt8](repeating: 0, count: 4 * 2 * 4)            // 4 wide, 2 high
        func set(_ x: Int, _ y: Int, _ r: UInt8, _ gg: UInt8, _ b: UInt8, _ a: UInt8) {
            let i = (y * 4 + x) * 4
            px[i] = r; px[i + 1] = gg; px[i + 2] = b; px[i + 3] = a
        }
        set(0, 0, 255, 0, 0, 255)
        set(1, 0, 0, 255, 0, 255)
        set(2, 0, 0, 0, 255, 255)
        set(3, 0, 0, 128, 0, 128)
        set(0, 1, 10, 20, 30, 255)
        guard let bmp = GPUBitmap(graphics: g, pixels: px, width: 4, height: 2, scale: 1) else { return XCTFail("upload failed") }
        XCTAssertEqual(bmp.pixelSize.width, 4)
        XCTAssertEqual(bmp.pixelSize.height, 2)
        XCTAssertEqual(bmp.size, Size(4, 2))
        let out = PixelBuffer(width: 4, height: 2, data: bmp.readPixels()!)
        XCTAssertEqual(out.at(0, 0).r, 255); XCTAssertEqual(out.at(0, 0).b, 0)
        XCTAssertEqual(out.at(1, 0).g, 255)
        XCTAssertEqual(out.at(2, 0).b, 255); XCTAssertEqual(out.at(2, 0).r, 0)
        XCTAssertEqual(out.at(3, 0).a, 128); XCTAssertEqual(out.at(3, 0).g, 128)
        XCTAssertEqual(out.at(0, 1).r, 10); XCTAssertEqual(out.at(0, 1).g, 20); XCTAssertEqual(out.at(0, 1).b, 30)
    }

    func testUploadedBitmapDrawsLikeAnyOther() {
        let g = TestEnv.graphics
        let px = [UInt8](repeating: 255, count: 8 * 8 * 4)
        let src = GPUBitmap(graphics: g, pixels: px, width: 8, height: 8, scale: 1)!
        let dst = GPUBitmap(graphics: g, size: Size(16, 8), scale: 1)!
        dst.render(clear: Color(0, 0, 0)) { c in c.draw(src, at: Point(8, 0)) }
        let out = PixelBuffer(width: 16, height: 8, data: dst.readPixels()!)
        XCTAssertEqual(out.at(2, 4).luma, 0)
        XCTAssertEqual(out.at(12, 4).luma, 255)
    }

    func testScaleSetsTheSizeInDIPsAndBadInputIsRefused() {
        let g = TestEnv.graphics
        let px = [UInt8](repeating: 0, count: 100 * 40 * 4)
        let bmp = GPUBitmap(graphics: g, pixels: px, width: 100, height: 40, scale: 2)
        XCTAssertEqual(bmp?.size, Size(50, 20))
        XCTAssertNil(GPUBitmap(graphics: g, pixels: [], width: 0, height: 0))
        XCTAssertNil(GPUBitmap(graphics: g, pixels: [0, 0, 0, 0], width: 2, height: 2))      // too few bytes
    }

    func testUploadedBitmapDiesWithTheDeviceAndRecovers() {
        let g = TestEnv.graphics
        let px = [UInt8](repeating: 255, count: 4 * 4 * 4)
        let bmp = GPUBitmap(graphics: g, pixels: px, width: 4, height: 4)!
        XCTAssertTrue(bmp.isValid)
        g.simulateDeviceLoss()
        XCTAssertFalse(bmp.isValid)
        XCTAssertTrue(GPUBitmap(graphics: g, pixels: px, width: 4, height: 4)!.isValid)
    }

    func testFileDialogAnswerParsing() {
        XCTAssertEqual(FileDialog.parse(nil), [])
        XCTAssertEqual(FileDialog.parse(""), [])
        XCTAssertEqual(FileDialog.parse("C:\\Music\\a.mp3\nC:\\Music\\b.wav\n"), ["C:\\Music\\a.mp3", "C:\\Music\\b.wav"])
        XCTAssertEqual(FileDialog.parse("D:\\Set\r\n\r\nD:\\Other"), ["D:\\Set", "D:\\Other"])
    }

    @MainActor func testHeadlessWindowNeverOpensTheDialog() {
        let w = TestEnv.headlessWindow(100, 100)
        XCTAssertEqual(FileDialog.open(from: w, folders: true), [])
    }
}
