import LecternCore
import SwiftUI
import WebKit
import Testing
@testable import LecternApp

@MainActor
struct PracticeEquationTests {
    @Test func equations() {
        let render = PracticeEquation.display
        #expect(render("k(v) = v(v − 2)(v + 5)") == #"\(k(v) = v(v - 2)(v + 5)\)"#)
        #expect(render("ψ(t) = αt⁻¹² + βt³") == #"\(\psi (t) = \alpha t^{-12} + \beta t^{3}\)"#)
        #expect(render("(4u − 3)/(u² + 7)") == #"\(\frac{4u - 3}{u^{2} + 7}\)"#)
        #expect(render("z = (s − 2)²") == #"\(z = (s - 2)^{2}\)"#)
        let prefix = "Worksheet 9\nReference 2025-12-01, $10\n"
        #expect(render(prefix + "y = x⁻²") == prefix + #"\(y = x^{-2}\)"#)
    }

    @Test func sharedPresentation() async throws {
        let corpus = [
            ("A · z = e^t + e^(−3t)", #"A · \(z = e^{t} + e^{-3t}\)"#),
            ("w = ln u − 7u, for u > 0", #"\(w = \ln u - 7u\), for \(u > 0\)"#),
            ("Hint: sin(t) + cos(t).", #"Hint: \(\sin (t) + \cos (t)\)."#),
            ("Use (a + 1)/(b² − 2)", #"Use \(\frac{a + 1}{b^{2} - 2}\)"#),
            ("· βt⁻²", #"· \(\beta t^{-2}\)"#),
            (#"\(p\), where 0 < u ≤ 2"#, #"\(p\), where \(0 < u \le 2\)"#),
            ("Part C · f(x) = exp(x^(2 + k))", #"Part C · \(f(x) = \exp (x^{2 + k})\)"#)
        ]
        for (raw, expected) in corpus {
            #expect(PracticeText(raw).preview == expected)
            #expect(PracticeText(raw).text == raw)
            #expect(PracticeText(raw, enabled: false).preview == nil)
            #expect(PracticeEquation.display(expected) == expected)
        }

        _ = NSApplication.shared
        let host = NSHostingView(rootView: PracticeText(corpus.map(\.0).joined(separator: "\n")).frame(width: 360))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        func preview(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.compactMap { preview($0) }.first
        }
        let web = try #require(preview(host))
        let coordinator = try #require(web.navigationDelegate as? MathPreviewWebView.Coordinator)
        let html = try #require(coordinator.documentHTML)
        let resources = try #require(Bundle.appResources.resourceURL).appendingPathComponent("MathJax")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: resources, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("practice.html")
        try html.write(to: file, atomically: true, encoding: .utf8)
        web.loadFileURL(file, allowingReadAccessTo: root)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            if !web.isLoading,
               (try? await web.evaluateJavaScript("!!document.querySelector('mjx-container > svg')") as? Bool) == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let result = try await web.evaluateJavaScript("""
            ['mjx-container:has(> svg)','[data-mml-node="msup"]','[data-mml-node="mfrac"]',
             '[data-mml-node="merror"]'].map(s => document.querySelectorAll(s).length)
            """)
        #expect(result as? [Int] == [9, 5, 1, 0])
    }

    @Test func unchanged() {
        for source in ["x = e^(−3t", "x = e^2t", "ln total", "€10.00", "A/B", "See page 2: 03/04/2026",
                       #"a = \(x^2\)"#, #"$f(t) = t²$"#, "\\[\nk(x) = x²\n\\]",
                       "https://example.org/?a=x²", "f(x) = $3", "Price = €2.20", "A = 12/03/2021",
                       "k(x) = 2025-02-20", "For x = x² read on.", "A = total + cost", "x = u/2v",
                       "y = x/y/z", "x = (a+b)/(c+d", "f(x) = x⁻", "x = x +", "k(v) = x^{2}",
                       "x = 2/3t", "f(x) = 1/0", "x = a^b^c", "Page 1/2", "Q = https://example.org"] {
            #expect(PracticeEquation.display(source) == source)
        }
    }
}
