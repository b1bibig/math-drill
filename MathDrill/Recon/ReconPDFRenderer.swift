import UIKit
import WebKit

/// Paper and margins in PDF points: A4 with 18 mm / 16 mm margins (matches tools/problem-recon/template.html).
final class ReconPrintPageRenderer: UIPrintPageRenderer {
    static let paper = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
    static let printable = paper.insetBy(dx: 51, dy: 45)

    override init() {
        super.init()
        footerHeight = 22
    }

    override var paperRect: CGRect { Self.paper }
    override var printableRect: CGRect { Self.printable }

    override func drawFooterForPage(at pageIndex: Int, in footerRect: CGRect) {
        let text = "- \(pageIndex + 1) -" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9),
            .foregroundColor: UIColor.darkGray
        ]
        let size = text.size(withAttributes: attributes)
        let origin = CGPoint(x: footerRect.midX - size.width / 2, y: footerRect.maxY - size.height)
        text.draw(at: origin, withAttributes: attributes)
    }
}

/// Typesets recon pages into an A4 PDF: an off-screen WKWebView renders recon.html, then its
/// `viewPrintFormatter()` paginates (honouring `break-before: page` per recon page) into `UIGraphicsPDFRenderer`.
@MainActor
final class ReconPDFRenderer: NSObject, WKNavigationDelegate {
    enum RenderError: LocalizedError {
        case noWindow
        case loadFailed(String)
        case timedOut
        case empty

        var errorDescription: String? {
            switch self {
            case .noWindow: return "PDF를 만들 화면을 찾지 못했습니다."
            case .loadFailed(let message): return "조판 템플릿을 불러오지 못했습니다: \(message)"
            case .timedOut: return "조판 렌더링이 시간 안에 끝나지 않았습니다."
            case .empty: return "PDF에 쪽이 없습니다."
            }
        }
    }

    static let loadTimeout: TimeInterval = 10

    private var webView: WKWebView?
    private var loadContinuation: CheckedContinuation<Void, Error>?

    /// `pages` are already passed through `ReconHTML.renderable`. Returns the PDF data and its page count.
    func render(pages: [String]) async throws -> (data: Data, pageCount: Int) {
        guard let window = Self.keyWindow() else { throw RenderError.noWindow }
        let printable = ReconPrintPageRenderer.printable
        let webView = ReconWebPage.makeWebView(frame: CGRect(x: 0, y: 0, width: printable.width, height: printable.height),
                                               handler: nil)
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.alpha = 0.01
        // The print formatter needs a live, laid-out web view: keep it in the window (behind everything) while printing.
        window.insertSubview(webView, at: 0)
        self.webView = webView
        defer {
            webView.removeFromSuperview()
            webView.navigationDelegate = nil
            self.webView = nil
        }

        try await load(webView)
        let info = try await ReconWebPage.render(webView, pages: pages, mode: "print")
        guard info.pages > 0 else { throw RenderError.empty }

        let renderer = ReconPrintPageRenderer()
        renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
        let pageCount = renderer.numberOfPages
        guard pageCount > 0 else { throw RenderError.empty }
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: pageCount))

        let pdf = UIGraphicsPDFRenderer(bounds: ReconPrintPageRenderer.paper).pdfData { context in
            for index in 0..<pageCount {
                context.beginPage()
                renderer.drawPage(at: index, in: context.pdfContextBounds)
            }
        }
        return (pdf, pageCount)
    }

    private func load(_ webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loadContinuation = continuation
            ReconWebPage.load(webView)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.loadTimeout * 1_000_000_000))
                self?.finishLoad(.failure(RenderError.timedOut))
            }
        }
    }

    private func finishLoad(_ result: Result<Void, Error>) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        continuation.resume(with: result)
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(ReconWebPage.policy(for: navigationAction))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoad(.failure(RenderError.loadFailed(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoad(.failure(RenderError.loadFailed(error.localizedDescription)))
    }
}
