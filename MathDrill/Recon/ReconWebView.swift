import SwiftUI
import WebKit

/// Shared web setup for the preview and the PDF renderer: recon.html from the bundled KaTeX folder (read access to
/// that folder only), and no navigation away from it.
enum ReconWebPage {
    static var directoryURL: URL? { Bundle.main.url(forResource: "KaTeX", withExtension: nil) }

    static var pageURL: URL? { directoryURL?.appendingPathComponent("recon.html") }

    static func makeWebView(frame: CGRect, handler: WKScriptMessageHandler?) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        if let handler {
            contentController.add(handler, name: "figTap")
        }
        configuration.userContentController = contentController
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.dataDetectorTypes = []
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        return webView
    }

    static func load(_ webView: WKWebView) {
        guard let directoryURL, let pageURL else { return }
        webView.loadFileURL(pageURL, allowingReadAccessTo: directoryURL)
    }

    /// Only recon.html itself may load; every link, redirect or form submit is cancelled.
    static func policy(for action: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let url = action.request.url, let pageURL else { return .cancel }
        return url.standardizedFileURL == pageURL.standardizedFileURL ? .allow : .cancel
    }

    /// Runs `renderRecon` and waits for KaTeX, fonts, images and two animation frames (all inside recon.js).
    @MainActor
    static func render(_ webView: WKWebView, pages: [String], mode: String) async throws -> RenderInfo {
        let value = try await webView.callAsyncJavaScript("return await window.renderRecon(pages, mode);",
                                                          arguments: ["pages": pages, "mode": mode],
                                                          in: nil,
                                                          contentWorld: .page)
        return RenderInfo(value)
    }

    struct RenderInfo: Equatable {
        var pages = 0
        var unknownMarks = 0
        var figureSlots = 0
        var height: CGFloat = 0

        init(_ value: Any?) {
            guard let dictionary = value as? [String: Any] else { return }
            pages = (dictionary["pages"] as? NSNumber)?.intValue ?? 0
            unknownMarks = (dictionary["unknownMarks"] as? NSNumber)?.intValue ?? 0
            figureSlots = (dictionary["figureSlots"] as? NSNumber)?.intValue ?? 0
            height = CGFloat((dictionary["height"] as? NSNumber)?.doubleValue ?? 0)
        }
    }
}

/// Review preview of one recon page (sheet look, scaled to the pane). Tapping a `[그림 생략]` slot reports its index.
struct ReconWebView: UIViewRepresentable {
    /// Already passed through `ReconHTML.renderable`.
    let html: String
    var onFigureTap: (Int) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFigureTap: onFigureTap)
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = ReconWebPage.makeWebView(frame: .zero, handler: context.coordinator)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        ReconWebPage.load(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onFigureTap = onFigureTap
        context.coordinator.render(html)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "figTap")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onFigureTap: (Int) -> Void
        weak var webView: WKWebView?
        private var isLoaded = false
        private var pending: String?
        private var rendered: String?

        init(onFigureTap: @escaping (Int) -> Void) {
            self.onFigureTap = onFigureTap
        }

        func render(_ html: String) {
            guard html != rendered else { return }
            pending = html
            flush()
        }

        private func flush() {
            guard isLoaded, let webView, let html = pending else { return }
            pending = nil
            rendered = html
            Task {
                _ = try? await ReconWebPage.render(webView, pages: [html], mode: "preview")
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(ReconWebPage.policy(for: navigationAction))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            if pending == nil, let rendered {
                pending = rendered
            }
            flush()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isLoaded = false
            pending = rendered
            rendered = nil
            ReconWebPage.load(webView)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let slot = (body["slot"] as? NSNumber)?.intValue, slot >= 0 else { return }
            onFigureTap(slot)
        }
    }
}
