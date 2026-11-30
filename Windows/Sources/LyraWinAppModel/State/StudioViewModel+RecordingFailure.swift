import Foundation
import LyraWinAudio

extension StudioViewModel {
    /// Polled from `refreshTelemetry()`: when the mix recorder stopped on its
    /// own (disk full / write error), drop the REC state and tell the user,
    /// pointing at the partial file, which is closed and playable.
    func handleRecordingFailureIfNeeded() {
        guard let failure = engine.takeRecordingFailure() else { return }
        isRecording = false
        recordingDuration = 0
        if let url = failure.fileURL {
            lastRecordingURL = url
            statusMessage = "\(failure.message). Partial mix kept: \(url.lastPathComponent)"
        } else {
            statusMessage = failure.message
        }
    }
}
