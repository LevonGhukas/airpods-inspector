import Foundation
import WebKit

/// Turns the HTML report into PDF with WebKit, so the PDF matches the HTML exactly.
/// The result is one continuous page (WKWebView's `pdf(configuration:)` does not paginate).
@MainActor
enum PDFRenderer {
    static func render(html: String) async throws -> Data {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 1400))
        let loader = NavigationWaiter()
        webView.navigationDelegate = loader
        try await loader.load(html, in: webView)
        return try await webView.pdf(configuration: WKPDFConfiguration())
    }
}

/// Bridges WKNavigationDelegate callbacks to async/await.
@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(_ html: String, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
