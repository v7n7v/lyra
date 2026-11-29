import Foundation
import LyraCore
#if os(Windows)
import WinSDK
#endif

// Windows only: a first-run problem that must not be a flash in the header strip. When the audio device cannot be
// opened or the WebView2 runtime is missing, the console shows a card that says what happened, what to do, and has
// the button that does it (Retry, a link that opens Microsoft's download page, Windows' Sound settings).

/// What the card is about.
public enum SystemNoticeKind: Equatable, Sendable {
    case noAudioOutput
    case webView2Missing
}

/// A button on the card.
public enum SystemNoticeAction: Equatable, Sendable {
    case retryAudio
    case openSoundSettings
    case downloadWebView2
    case dismiss

    public var title: String {
        switch self {
        case .retryAudio: return "Try again"
        case .openSoundSettings: return "Sound settings"
        case .downloadWebView2: return "Download from Microsoft"
        case .dismiss: return "Not now"
        }
    }
}

public struct SystemNotice: Equatable, Sendable {
    public var kind: SystemNoticeKind
    public var title: String
    public var detail: String
    /// First is the call to action, the last is how to dismiss it.
    public var actions: [SystemNoticeAction]
}

public enum SystemNoticeLinks {
    /// Microsoft's page for the WebView2 Evergreen runtime.
    public static let webView2Download = URL(string: "https://developer.microsoft.com/microsoft-edge/webview2/")!
    /// Windows' Sound settings.
    public static let soundSettings = "ms-settings:sound"
}

@MainActor
final class SystemNoticeState {
    var notices: [SystemNotice] = []
    var openURL: (URL) -> Void = UpdateChecker.shellOpen
    var openSettingsPage: (String) -> Void = SystemNoticeState.shellOpenSettings

    nonisolated static func shellOpenSettings(_ target: String) {
        #if os(Windows)
        let verb = Array("open".utf16) + [0]
        let file = Array(target.utf16) + [0]
        verb.withUnsafeBufferPointer { v in
            file.withUnsafeBufferPointer { f in
                _ = ShellExecuteW(nil, v.baseAddress, f.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
            }
        }
        #endif
    }
}

extension StudioViewModel {
    private var noticeState: SystemNoticeState { extensionState { SystemNoticeState() } }

    /// The card to show now (audio first), or nil.
    public var systemNotice: SystemNotice? { noticeState.notices.first }

    /// Tests replace the openers so nothing really launches.
    public func installNoticeOpeners(url: @escaping (URL) -> Void, settingsPage: @escaping (String) -> Void) {
        noticeState.openURL = url
        noticeState.openSettingsPage = settingsPage
    }

    func postSystemNotice(_ notice: SystemNotice) {
        let state = noticeState
        state.notices.removeAll { $0.kind == notice.kind }
        state.notices.append(notice)
        state.notices.sort { $0.kind == .noAudioOutput && $1.kind != .noAudioOutput }
        objectWillChange.send()
    }

    func clearSystemNotice(_ kind: SystemNoticeKind) {
        let state = noticeState
        guard state.notices.contains(where: { $0.kind == kind }) else { return }
        state.notices.removeAll { $0.kind == kind }
        objectWillChange.send()
    }

    /// The audio output could not be opened (no device, or it is in use): say so, with a way to try again.
    func reportAudioOutputUnavailable(_ reason: String) {
        statusMessage = "No sound output. \(reason)"
        postSystemNotice(SystemNotice(
            kind: .noAudioOutput,
            title: "Lyra can't find a sound output",
            detail: "Plug in speakers or headphones, or check that your sound device is enabled in Windows, then try again. "
                + "You can still browse your music and set up decks, but nothing will play until an output opens.",
            actions: [.retryAudio, .openSoundSettings, .dismiss]))
    }

    /// Starts the audio output again (the card's button, also after the user plugs a device in).
    public func retryAudioOutput() {
        do {
            if environment.simulatesNoAudioDevice { throw SimulatedAudioFailure() }
            try engine.start()
            clearSystemNotice(.noAudioOutput)
            statusMessage = "Sound output started"
            refreshAudioDevices()
        } catch {
            reportAudioOutputUnavailable(error.localizedDescription)
        }
    }

    /// Runs a card button.
    public func performSystemNotice(_ action: SystemNoticeAction, for kind: SystemNoticeKind) {
        let state = noticeState
        switch action {
        case .retryAudio: retryAudioOutput()
        case .openSoundSettings: state.openSettingsPage(SystemNoticeLinks.soundSettings)
        case .downloadWebView2: state.openURL(SystemNoticeLinks.webView2Download)
        case .dismiss: clearSystemNotice(kind)
        }
    }
}

/// `LYRA_SIMULATE_NO_AUDIO_DEVICE=1` (and the tests' `simulatesNoAudioDevice`): what the engine throws when there is no device.
struct SimulatedAudioFailure: LocalizedError {
    var errorDescription: String? { "No audio device was found." }
}
