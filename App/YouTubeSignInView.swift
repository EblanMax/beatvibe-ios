import SwiftUI
import WebKit

struct SignInPage: Identifiable {
    let id = UUID()
    let url: URL
}

struct YouTubeSignInSheet: View {
    let url: URL
    var onDone: () -> Void

    var body: some View {
        NavigationView {
            YouTubeSignInWebView(url: url)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Вход в YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Готово") { onDone() }
                    }
                }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
    }
}

/// Sign-in browser that shares the player's process pool and default cookie store.
struct YouTubeSignInWebView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: YouTubeWeb.makeConfiguration())
        YouTubeWeb.applyCommonSettings(to: web)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.isScrollEnabled = true
        web.backgroundColor = .systemBackground
        web.isOpaque = true
        web.load(URLRequest(url: url))
        context.coordinator.webView = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Keep Google popups in this same sheet (shared cookies).
            if let url = navigationAction.request.url, YouTubeWeb.isHTTPURL(url), url.absoluteString != "about:blank" {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url, YouTubeWeb.isHTTPURL(url), url.absoluteString != "about:blank" {
                webView.load(URLRequest(url: url))
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
