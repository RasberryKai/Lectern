import SwiftUI
import WebKit
import Testing
@testable import LecternApp

@MainActor struct OfflineMathTests {
    @Test(arguments: ["answer", "missing", "variants", "stream"])
    func workedAnswer(_ mode: String) async throws {
        _ = NSApplication.shared
        let answer = #"Let \(X_i=1\) if the \(i\)th visitor signs up, and \(X_i=0\) otherwise. Since 55% sign up, \(X_i\sim\mathrm{Bernoulli}(0.55)\). Its expected value is \(\mathbb E[X_i]=0.55\), and its variance is \(\operatorname{Var}(X_i)=0.55(1-0.55)=0.2475\)."#
        let variants = #"\(\mathbb{ERQNZ}\) \(\mathcal{F}\) \(\mathfrak{g}\) \(\mathsf{XYZ}\) \(\mathtt{ABC}\) \(\mathbf{v}\) \(\alpha+\beta\) \(\frac{a}{b}\) \(\cancel{x}\) \[\mathbb{E}[\mathfrak{X}]\]"#
        let text = mode == "variants" || mode == "stream" ? variants : answer
        let coordinator = MathPreviewWebView.Coordinator(contentHeight: .constant(0))
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: """
            window.debugLog = [];
            console.warn = (...args) => debugLog.push(args.join(' '));
            window.addEventListener('error', e => debugLog.push(e.target.src || e.message), true);
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 620, height: 500), configuration: config)
        web.navigationDelegate = coordinator
        coordinator.load(try #require(PracticeText(text).preview), emphasisRuns: [],
                         appearance: .init(size: 16, emphasized: false, ink: Color.black.resolve(in: .init()), lineHeight: 25),
                         colorScheme: .light, in: web,
                         topic: mode == "stream" ? TopicMathStream(text, writing: true, caret: true) : nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern QA " + UUID().uuidString)
        let bundled = try #require(Bundle.appResources.resourceURL).appendingPathComponent("MathJax")
        try FileManager.default.copyItem(at: bundled, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        if mode == "missing" {
            try FileManager.default.removeItem(at: root.appendingPathComponent("fonts/mathjax-newcm-font/js/svg/dynamic/double-struck.js"))
        }
        let file = root.appendingPathComponent("test.html")
        try coordinator.documentHTML?.write(to: file, atomically: true, encoding: .utf8)
        web.loadFileURL(file, allowingReadAccessTo: root)
        let expected = mode == "missing" ? 5 : mode == "answer" ? 6 : 10
        let query = "document.querySelectorAll('#content mjx-container:has(> svg)').length"
        for _ in 0..<120 {
            if !web.isLoading, (try? await web.evaluateJavaScript(query) as? Int) == expected { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let status = try await web.evaluateJavaScript("document.getElementById('status').textContent") as? String
        let errors = try await web.evaluateJavaScript("document.querySelectorAll('[data-mml-node=merror]').length")
        let paths = try await web.evaluateJavaScript("Array.from(document.scripts,s=>s.src).filter(Boolean)") as? [String]
        let body = try await web.evaluateJavaScript("document.querySelector('#content').innerText") as? String
        let count = try await web.evaluateJavaScript(query)
        #expect(count as? Int == expected)
        #expect(errors as? Int == 0)
        #expect(paths?.allSatisfy { $0.hasPrefix("file:") } == true)
        #expect(paths?.contains { $0.hasSuffix("/js/svg/dynamic/double-struck.js") } == true)
        if mode == "missing" {
            #expect(status?.contains("double-struck") == true)
            #expect(body?.contains(#"\(\mathbb E[X_i]=0.55\)"#) == true)
        } else {
            #expect(status == "")
            #expect(body?.contains(#"\("#) == false)
            let log = try await web.evaluateJavaScript("debugLog") as? [String]
            #expect(log == [])
        }
    }
}
