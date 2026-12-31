import AppKit
import SwiftUI
import Testing
import WebKit
@testable import LecternApp
@testable import LecternCore

@MainActor
struct TopicExampleTests {
    private let prose = "Differentiate the composite function using the chain rule, then verify the result independently. "
    private let question = "Given z = x² + eʸ for x = t³ and y = 2t, find the rate of change with respect to time."
    private let answer = "Combine the contributions to obtain 6t⁵ + 2e^(2t). As a check, substituting first gives the same derivative."

    @Test func cachedExampleWrapsAllThreeFields() throws {
        let detail = TopicMap.Explanation(explanation: prose + prose, question: prose + question, answer: prose + answer)
        let data = try JSONEncoder().encode(detail)
        let saved = try JSONDecoder().decode(TopicExplanationResponse.self, from: data).mapped(to: [], requested: [])
        #expect(saved == detail)
        #expect(MathPreviewAnalysis(text: saved.answer).mathText == nil)
        #expect(MathPreviewAnalysis(text: "From $5 to $10, including tax.").mathText == nil)
        for scheme in [ColorScheme.light, .dark] {
            for width in [CGFloat(280), 720] {
                func render(_ detail: TopicMap.Explanation) throws -> CGImage {
                    let content = VStack(alignment: .leading, spacing: 14) {
                        ExplanationContent(detail: detail, writing: false)
                    }.frame(width: width).lineLimit(1).environment(\.colorScheme, scheme)
                    return try #require(ImageRenderer(content: content).cgImage)
                }
                let full = try render(saved)
                #expect(full.width == Int(width))
                for field in 0..<3 {
                    let shorter = TopicMap.Explanation(explanation: field == 0 ? "Idea" : saved.explanation,
                                                       question: field == 1 ? "Find" : saved.question,
                                                       answer: field == 2 ? "Check" : saved.answer)
                    #expect(try render(shorter).height < full.height)
                }
                // A changed final glyph must change the rendered pixels, even under a one-line ancestor.
                let changed = TopicMap.Explanation(explanation: saved.explanation, question: saved.question,
                                                   answer: String(saved.answer.dropLast()) + "!")
                let other = try render(changed)
                #expect((full.dataProvider?.data as Data?) != (other.dataProvider?.data as Data?))
            }
        }
    }

    @Test func practiceOnlyTypesetsDelimitedMath() {
        for source in ["From $5 to $10", "f(x) = 2 − 4x / (x² + 3)", #"Missing \(x"#, "a/b"] {
            #expect(PracticeText(source).preview == nil)
        }
        for source in [#"\(\sqrt{3}\)"#, "$x$", "$$y^2$$", #"\[f(x)=2-\frac{4x}{x^2+3}\]"#] {
            #expect(PracticeText(source).preview != nil)
            #expect(PracticeText(source, enabled: false).preview == nil)
        }
    }

    @Test func savedMathUsesLocalPreview() async throws {
        _ = NSApplication.shared
        // SwiftPM runs outside the app bundle. WebKit can deny the file subresource of
        // loadHTMLString there. Give the same document explicit access to a disposable
        // copy of just the bundled MathJax directory, never the library or checkout.
        let resources = try #require(Bundle.appResources.resourceURL).appendingPathComponent("MathJax")
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: resources, to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }
        #expect(TopicMapPrompt.explain.contains(#"\(...\)"#))
        #expect(TopicMapPrompt.explain.contains(#"\[...\]"#))
        #expect(MathPreviewAnalysis(text: "$x$ and $$y^2$$").mathText != nil)
        let detail = TopicMap.Explanation(explanation: #"Consider \(z=x^2+e^y\)."#,
            question: prose + #"Find \(dz/dt\) for \(x=t^3,\ y=2t\)."#,
            answer: prose + #"\[\frac{dz}{dt}=6t^5+2e^{2t}\]"# + "\n" + answer)
        func previews(_ view: NSView) -> [WKWebView] {
            if let web = view as? WKWebView { return [web] }
            return view.subviews.flatMap { previews($0) }
        }
        for (width, scheme) in [(CGFloat(280), ColorScheme.dark), (720, .light)] {
            let view = VStack(alignment: .leading, spacing: 14) {
                ExplanationContent(detail: detail, writing: false)
                PracticeText(#"\[f(x)=2-\frac{4x}{x^2+3}\]"#).font(Theme.selectionLabel)
            }.frame(width: width).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let webViews = previews(host)
            try #require(webViews.count == 4)
            for web in webViews {
                let coordinator = try #require(web.navigationDelegate as? MathPreviewWebView.Coordinator)
                let document = try #require(coordinator.documentHTML)
                let file = fixture.appendingPathComponent(UUID().uuidString + ".html")
                try document.write(to: file, atomically: true, encoding: .utf8)
                web.loadFileURL(file, allowingReadAccessTo: fixture)
            }
            var foundAnswer = false
            var foundPracticeFraction = false
            for web in webViews {
                let ready = """
                    document.readyState === 'complete' && !!window.MathJax?.startup?.document &&
                    !!document.querySelector('mjx-container > svg') &&
                    innerHeight >= document.getElementById('card').offsetHeight
                    """
                let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                while true {
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    if !web.isLoading, (try? await web.evaluateJavaScript(ready) as? Bool) == true { break }
                    guard ContinuousClock.now < deadline else {
                        let diagnostic = try await web.evaluateJavaScript("""
                            [document.readyState, document.baseURI, !!window.MathJax?.startup?.document,
                             document.getElementById('status')?.textContent, document.querySelectorAll('mjx-container').length,
                             innerWidth, innerHeight, document.getElementById('card')?.offsetHeight]
                            """)
                        Issue.record("MathJax preview did not settle: \(diagnostic)")
                        return
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let result = try await web.evaluateJavaScript("""
                    (() => {
                      const node = document.querySelector('#content');
                      // MathJax also inserts offscreen accessibility nodes. Measure visible SVGs
                      // and the surrounding text runs, including the final sentence.
                      const boxes = [...node.querySelectorAll('mjx-container > svg')].map(svg => svg.getBoundingClientRect());
                      for (const child of node.childNodes) {
                        if (child.nodeType !== Node.TEXT_NODE) continue;
                        const range = document.createRange();
                        range.selectNodeContents(child);
                        boxes.push(range.getBoundingClientRect());
                      }
                      return [!!node.querySelector('mjx-container > svg'), boxes.every(b => b.bottom <= innerHeight + 1),
                              boxes.every(b => b.right <= innerWidth + 1), !!node.querySelector('mjx-container[display=true]'),
                              node.textContent.endsWith('substituting first gives the same derivative.'),
                              !!node.querySelector('svg [data-mml-node="mfrac"]') && !node.textContent.includes('substituting first')];
                    })()
                    """)
                let checks = try #require(result as? [Bool])
                if checks.prefix(3).contains(false) {
                    let info = try await web.evaluateJavaScript("[innerWidth,innerHeight,...Array.from(document.querySelectorAll('mjx-container > svg'),svg=>svg.getBoundingClientRect().toJSON())]")
                    Issue.record("Failed geometry or math: \(checks) \(info)")
                }
                if checks[3] && checks[4] { foundAnswer = true }
                if checks[3] && checks[5] { foundPracticeFraction = true }
            }
            #expect(foundAnswer)
            #expect(foundPracticeFraction)
        }
    }
}

extension TopicExampleTests {
    @Test func streamBoundaries() {
        let inline = #"First \(x^{2}\) then "#
        for suffix in [#"\("#, #"\(\frac{1}"#, #"\[a_{"#, "$$t^", "$x_"] {
            let stream = TopicMathStream(inline + suffix, writing: true, caret: true)
            #expect(stream.pieces.filter(\.math).count == 1)
            #expect(stream.placeholder == "First … then ")
        }
        let code = "\u{60}" + #"\(doNotRender\)"# + "\u{60}"
        let stream = TopicMathStream(code + #" \\(escaped\\) $5 and $9, \(x^{2}\) \[\frac{1}{2}\] $t$ $$y$$"#,
                                     writing: true, caret: true)
        #expect(stream.pieces.filter(\.math).count == 4)
        #expect(stream.placeholder.hasPrefix(code))
        #expect(stream.placeholder.contains("$5 and $9"))
    }

    @Test func closedMathStaysInTheSameLiveDocument() async throws {
        _ = NSApplication.shared
        let resources = try #require(Bundle.appResources.resourceURL).appendingPathComponent("MathJax")
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: resources, to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }
        func field(_ text: String, writing: Bool = true) -> some View {
            ExplanationContent(detail: .init(explanation: text, question: "", answer: ""), writing: writing)
                .frame(width: 340)
        }
        let first = #"First \(x^2\)"#
        let host = NSHostingView(rootView: field(first))
        func layout() {
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
        }
        func find(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.compactMap(find).first
        }
        layout()
        let web = try #require(find(host))
        let coordinator = try #require(web.navigationDelegate as? MathPreviewWebView.Coordinator)
        let page = fixture.appendingPathComponent("live.html")
        try #require(coordinator.documentHTML).write(to: page, atomically: true, encoding: .utf8)
        web.loadFileURL(page, allowingReadAccessTo: fixture)
        func wait(_ condition: String) async throws {
            for _ in 0..<160 {
                layout()
                if !web.isLoading, (try? await web.evaluateJavaScript(condition) as? Bool) == true { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            let diagnostics = try await web.evaluateJavaScript("""
                [content.textContent,content.lastChild.style?.width ?? 'none',window.firstNode?.isConnected ?? false,content.querySelector('span')?.style.cssText ?? '',
                 content.querySelectorAll('mjx-container').length, window.__mathJaxErrors.join(),content.innerHTML.slice(-300)]
                """)
            Issue.record("Timed out waiting for \(condition): \(diagnostics)")
        }
        try await wait("!!document.querySelector('mjx-container > svg') && !content.querySelector('span').style.visibility && content.lastChild.style?.width === '7px'")
        _ = try await web.evaluateJavaScript("window.firstNode = document.querySelector('mjx-container'); true")
        let pending = first + #" and then \(\frac{1}"#
        for text in [first + " and", pending] {
            host.rootView = field(text)
            layout()
            #expect(find(host) === web)
        }
        try await wait("content.textContent.includes('and then') && !content.textContent.includes('frac') && firstNode.isConnected")
        let complete = pending + #"{3}\)"#
        host.rootView = field(complete)
        try await wait("firstNode.isConnected && !!document.querySelector('[data-mml-node=mfrac]') && content.lastChild.style?.width === '7px'")
        host.rootView = field(complete, writing: false)
        try await wait("firstNode.isConnected && content.lastChild.style?.width !== '7px' && innerHeight >= content.offsetHeight")
        #expect(find(host) === web)
    }
}
