#if os(Windows)
import XCTest
import CLyraWinAudio

final class WinAudioLayerTests: XCTestCase {
    func testDeviceCountIsCallable() {
        _ = lyra_device_count()
    }
}
#endif
