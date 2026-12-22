import SwiftUI
import WebKit

struct InterludeView: View {
    let onExit: () -> Void
    @State private var failed = false

    var body: some View {
        if failed {
            VStack(spacing: 16) {
                Text("Interlude couldn’t load.").font(Theme.body)
                Button("Back to Overview", action: onExit).buttonStyle(SecondaryButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvasGrid)
        } else {
            InterludeGame(onExit: onExit, onFailure: { failed = true })
        }
    }
}

private struct InterludeGame: NSViewRepresentable {
    let onExit: () -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> InterludeNavigation {
        InterludeNavigation(onExit: onExit, onFailure: onFailure)
    }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeGame()
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}

final class InterludeNavigation: NSObject, WKNavigationDelegate {
    private let onExit: () -> Void
    private let onFailure: () -> Void

    init(onExit: @escaping () -> Void, onFailure: @escaping () -> Void) {
        self.onExit = onExit
        self.onFailure = onFailure
    }

    func makeGame() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        // Load in memory with no file access, shared scripts or Lectern message handlers.
        if let url = Bundle.appResources.url(forResource: "Interlude", withExtension: "html"),
           let html = try? String(contentsOf: url, encoding: .utf8) {
            view.loadHTMLString(html, baseURL: nil)
        } else {
            Task { @MainActor in onFailure() }
        }
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        switch action.request.url?.absoluteString {
        case "about:blank": return .allow
        case "interlude:overview": onExit()
        default: break
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.window?.makeFirstResponder(webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onFailure()
    }
}
