import WebKit

/// A real web view that shows one small page (made by hand, no network), with a page script if there is one, and keeps what
/// the script sends to the app.
@MainActor
final class TestPage: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let view: WKWebView
    private(set) var messages: [[String: Any]] = []
    private var finished: CheckedContinuation<Bool, Never>?

    init(script: String? = nil) {
        let configuration = WKWebViewConfiguration()
        if let script {
            configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 600), configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: "lyra")
    }

    /// Whether the page came up (a Mac without a web view fails here, not in what the test is about).
    func load(_ html: String, at address: String) async -> Bool {
        view.navigationDelegate = self
        view.loadHTMLString(html, baseURL: URL(string: address))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.finish(false)
        }
        return await withCheckedContinuation { finished = $0 }
    }

    func evaluate(_ script: String) async throws -> Any? { try await view.evaluateJavaScript(script) }

    /// The next message from the page, or nil after a few seconds without one.
    func message(after count: Int) async -> [String: Any]? {
        for _ in 0..<60 where messages.count <= count { try? await Task.sleep(for: .milliseconds(50)) }
        return messages.count > count ? messages[count] : nil
    }

    private func finish(_ isLoaded: Bool) {
        finished?.resume(returning: isLoaded)
        finished = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { messages.append(body) }
    }
}
