import SwiftUI
import WebKit

struct KaTeXView: UIViewRepresentable {
    let text: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(height: $height)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "height")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView

        if let directory = Bundle.main.url(forResource: "KaTeX", withExtension: nil) {
            let template = directory.appendingPathComponent("template.html")
            webView.loadFileURL(template, allowingReadAccessTo: directory)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.render(text)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        // The content controller retains its handler; remove it to break the cycle.
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "height")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        weak var webView: WKWebView?
        private var isLoaded = false
        private var pending: String?
        private var rendered: String?

        init(height: Binding<CGFloat>) {
            self.height = height
        }

        func render(_ text: String) {
            guard text != rendered else { return }
            pending = text
            flush()
        }

        private func flush() {
            guard isLoaded, let webView, let text = pending,
                  let data = try? JSONEncoder().encode([text]),
                  let json = String(data: data, encoding: .utf8) else { return }
            pending = nil
            rendered = text
            webView.evaluateJavaScript("renderContent(\(json)[0])", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            flush()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? NSNumber else { return }
            let newHeight = CGFloat(value.doubleValue)
            if abs(newHeight - height.wrappedValue) > 0.5 {
                height.wrappedValue = newHeight
            }
        }
    }
}
