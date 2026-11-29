import XCTest
import LyraWinUI
@testable import LyraWinConsole

/// The toolkit's TextField as the API key field uses it: a password field masks what it holds, and tells the host when
/// it loses focus.
@MainActor
final class PasswordFieldTests: XCTestCase {
    private func pixels(of field: TextField) -> [UInt8]? {
        let window = OverlayEnv.window(260, 60)
        window.rootView.addSubview(field)
        field.frame = Rect(10, 10, 240, 32)
        return window.renderToBitmap()?.readPixels()
    }

    func testAPasswordFieldDrawsBulletsNotTheText() async {
        let a = TextField(placeholder: "key", text: "alpha-secret"); a.isPassword = true
        let b = TextField(placeholder: "key", text: "zulu--secret"); b.isPassword = true     // same length, other characters
        let plain = TextField(placeholder: "key", text: "alpha-secret")
        guard let pa = pixels(of: a), let pb = pixels(of: b), let pp = pixels(of: plain) else { return XCTFail("render failed") }
        XCTAssertEqual(pa, pb, "two passwords of one length look the same: only bullets are drawn")
        XCTAssertNotEqual(pa, pp, "the same text without the password flag is drawn as text")
    }

    func testPasswordFlagRoundTripsAndTextStaysReadableToTheHost() async {
        let field = TextField()
        XCTAssertFalse(field.isPassword)
        field.isPassword = true
        field.text = "dummy"
        XCTAssertTrue(field.isPassword)
        XCTAssertEqual(field.text, "dummy", "the host reads the real text to store it")
    }

    func testBlurCallbackFiresWhenFocusIsLost() async {
        let window = OverlayEnv.window(260, 60)
        let field = TextField()
        window.rootView.addSubview(field)
        nonisolated(unsafe) var blurred = 0
        field.onBlur = { blurred += 1 }
        window.makeFirstResponder(field)
        XCTAssertEqual(blurred, 0)
        window.makeFirstResponder(nil)
        XCTAssertEqual(blurred, 1)
    }
}
