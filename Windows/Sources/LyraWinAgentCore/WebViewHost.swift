import CLyraWinWebView
import Foundation
import LyraCore

/// Swift face of the C++ WebView2 host (`lyra_webview.h`): one hidden window + WebView2 per deck.
/// Main thread only; every callback is delivered on the main thread.
public final class WebViewHost: @unchecked Sendable {
    /// The environment and controller exist (0), or creation failed (HRESULT).
    public var onReady: ((Int32) -> Void)?
    /// Navigation allow-list: `(url, isPopup) -> allowed`.
    public var navigationPolicy: ((String, Bool) -> Bool)?
    /// Pop-up allow-list: `(url) -> allowed` (the host adds the visible-window and count rules).
    public var newWindowPolicy: ((String) -> Bool)?
    /// `(navigationID, requestToken, redirected)`.
    public var onNavigationStarted: ((UInt64, UInt64, Bool) -> Void)?
    /// `(navigationID, success, webErrorStatus, url)`.
    public var onNavigationCompleted: ((UInt64, Bool, Int32, String) -> Void)?
    /// `0` browser exited, `1` renderer exited or unresponsive.
    public var onProcessFailed: ((Int32) -> Void)?

    private var handle: OpaquePointer?

    public init() {}

    /// Creates the window and starts the WebView2 environment. Call after the callbacks are set.
    public func start(userDataFolder: String, browserArguments: String) {
        var callbacks = LyraWVCallbacks()
        callbacks.context = Unmanaged.passUnretained(self).toOpaque()
        callbacks.on_ready = { context, hresult in
            WebViewHost.from(context)?.onReady?(hresult)
        }
        callbacks.on_navigation_policy = { context, url, isPopup in
            guard let host = WebViewHost.from(context) else { return 0 }
            let text = url.map { String(cString: $0) } ?? ""
            return (host.navigationPolicy?(text, isPopup != 0) ?? true) ? 1 : 0
        }
        callbacks.on_new_window_policy = { context, url in
            guard let host = WebViewHost.from(context) else { return 0 }
            let text = url.map { String(cString: $0) } ?? ""
            return (host.newWindowPolicy?(text) ?? false) ? 1 : 0
        }
        callbacks.on_navigation_started = { context, navigationID, token, redirected in
            WebViewHost.from(context)?.onNavigationStarted?(navigationID, token, redirected != 0)
        }
        callbacks.on_navigation_completed = { context, navigationID, success, status, url in
            let text = url.map { String(cString: $0) } ?? ""
            WebViewHost.from(context)?.onNavigationCompleted?(navigationID, success != 0, status, text)
        }
        callbacks.on_process_failed = { context, kind in
            WebViewHost.from(context)?.onProcessFailed?(kind)
        }
        handle = lyra_wv_create(userDataFolder, browserArguments, &callbacks)
    }

    private static func from(_ context: UnsafeMutableRawPointer?) -> WebViewHost? {
        guard let context else { return nil }
        return Unmanaged<WebViewHost>.fromOpaque(context).takeUnretainedValue()
    }

    /// Closes the WebView and its windows.
    public func destroy() {
        guard let handle else { return }
        self.handle = nil
        lyra_wv_destroy(handle)
    }

    // MARK: Navigation and scripts

    /// Starts a main-frame navigation. `token` (non-zero) comes back in `onNavigationStarted`.
    public func navigate(_ url: String, token: UInt64) {
        guard let handle else { return }
        lyra_wv_navigate(handle, url, token)
    }

    /// The main frame's current URL (nil before the first navigation).
    public var currentURL: URL? {
        guard let handle else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = lyra_wv_get_source(handle, &buffer, Int32(buffer.count))
        guard length > 0 else { return nil }
        return URL(string: String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    private final class CookieBox {
        let completion: ([SerializableCookie]) -> Void
        init(_ completion: @escaping ([SerializableCookie]) -> Void) { self.completion = completion }
    }

    private final class ScriptBox {
        let completion: (Any?) -> Void
        init(_ completion: @escaping (Any?) -> Void) { self.completion = completion }
    }

    /// Runs `script` in the page's main world. `completion` (main thread) gets the decoded result, or nil when
    /// the script failed or returned undefined / null. See `ScriptResult` for the JSON forms.
    public func evaluate(_ script: String, completion: ((Any?) -> Void)? = nil) {
        guard let handle else { completion?(nil); return }
        guard let completion else {
            lyra_wv_execute_script(handle, script, nil, nil)
            return
        }
        let box = Unmanaged.passRetained(ScriptBox(completion))
        lyra_wv_execute_script(handle, script, { context, _, json in
            guard let context else { return }
            let box = Unmanaged<ScriptBox>.fromOpaque(context).takeRetainedValue()
            box.completion(ScriptResult.decode(json.map { String(cString: $0) }))
        }, box.toOpaque())
    }

    /// Replaces the document-start scripts (every frame, main world).
    public func setDocumentScripts(_ scripts: [String]) {
        guard let handle else { return }
        var pointers: [UnsafePointer<CChar>?] = scripts.map { UnsafePointer(_strdup($0)) }
        defer { for pointer in pointers { free(UnsafeMutableRawPointer(mutating: pointer)) } }
        pointers.withUnsafeMutableBufferPointer { buffer in
            lyra_wv_set_document_scripts(handle, buffer.baseAddress, Int32(scripts.count))
        }
    }

    public func addCookies(_ cookies: [SerializableCookie]) {
        guard let handle, !cookies.isEmpty else { return }
        var native: [LyraWVCookie] = []
        var owned: [UnsafeMutablePointer<CChar>] = []
        func copy(_ text: String) -> UnsafePointer<CChar> {
            let pointer = _strdup(text)!
            owned.append(pointer)
            return UnsafePointer(pointer)
        }
        for cookie in cookies {
            native.append(LyraWVCookie(
                name: copy(cookie.name),
                value: copy(cookie.value),
                domain: copy(cookie.domain),
                path: copy(cookie.path),
                secure: cookie.isSecure ? 1 : 0,
                http_only: cookie.isHTTPOnly ? 1 : 0,
                expires_unix: CookieConversion.expiresUnixSeconds(cookie.expiresDate)
            ))
        }
        native.withUnsafeBufferPointer { lyra_wv_add_cookies(handle, $0.baseAddress, Int32(cookies.count)) }
        for pointer in owned { free(pointer) }
    }

    /// Every cookie in this profile (all sites), delivered once on the main thread. Values are secrets: scope them
    /// (`SessionSync.filterCookies`) before they go anywhere, and never log them.
    public func allCookies(_ completion: @escaping ([SerializableCookie]) -> Void) {
        guard let handle else { completion([]); return }
        let box = Unmanaged.passRetained(CookieBox(completion))
        lyra_wv_get_cookies(handle, { context, cookies, count in
            guard let context else { return }
            let box = Unmanaged<CookieBox>.fromOpaque(context).takeRetainedValue()
            var result: [SerializableCookie] = []
            if let cookies, count > 0 {
                for index in 0..<Int(count) {
                    let c = cookies[index]
                    guard let name = c.name, let value = c.value, let domain = c.domain else { continue }
                    result.append(SerializableCookie(
                        name: String(cString: name), value: String(cString: value), domain: String(cString: domain),
                        path: c.path.map { String(cString: $0) } ?? "/",
                        expiresDate: c.expires_unix >= 0 ? Date(timeIntervalSince1970: c.expires_unix) : nil,
                        isSecure: c.secure != 0, isHTTPOnly: c.http_only != 0))
                }
            }
            box.completion(result)
        }, box.toOpaque())
    }

    // MARK: In-page audio capture

    /// Creates the WebView2 shared buffer the page writes the deck's audio into and hands it to `audio`.
    func enableDeckAudioTap(_ audio: OpaquePointer) {
        guard let handle else { return }
        lyra_wv_enable_deck_audio_tap(handle, audio)
    }

    /// Lets go of the shared buffer (the drain thread stops reading it first).
    func disableDeckAudioTap() {
        // The host detaches on destroy; nothing else to do while it lives.
    }

    /// Maps `https://<hostName>/` to a local folder (tests serve a generated page this way).
    func setVirtualHost(_ hostName: String, folder: String) {
        guard let handle else { return }
        lyra_wv_set_virtual_host(handle, hostName, folder)
    }

    // MARK: Window

    public func setTitle(_ title: String) {
        guard let handle else { return }
        lyra_wv_set_title(handle, title)
    }

    public func setPopupTitle(_ title: String) {
        guard let handle else { return }
        lyra_wv_set_popup_title(handle, title)
    }

    /// Centres the window at `width` x `height` and brings it to the front.
    public func show(width: Int, height: Int, topmost: Bool) {
        guard let handle else { return }
        lyra_wv_show(handle, Int32(width), Int32(height), topmost ? 1 : 0)
    }

    /// Hides the window without telling Chromium it is hidden (playback keeps running at full rate).
    public func hide() {
        guard let handle else { return }
        lyra_wv_hide(handle)
    }

    public var isVisible: Bool {
        guard let handle else { return false }
        return lyra_wv_is_visible(handle) != 0
    }

    public var popupCount: Int {
        guard let handle else { return 0 }
        return Int(lyra_wv_popup_count(handle))
    }

    public func closePopups() {
        guard let handle else { return }
        lyra_wv_close_popups(handle)
    }
}
