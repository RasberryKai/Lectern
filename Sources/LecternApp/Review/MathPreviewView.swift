import AppKit
import LecternCore
import SwiftUI
import WebKit

/// Displays a card side as text, typesetting any TeX with the bundled MathJax runtime.
struct RenderedCardText: View {
    enum Style {
        case card
        case label(Color)
    }

    private let text: String
    private let size: CGFloat
    private let emphasized: Bool
    private let analysis: MathPreviewAnalysis
    private let style: Style
    private let inlineEmphasis: Bool
    private let rendersTable: Bool
    @Environment(\.self) private var environment
    @State private var contentHeight: CGFloat = 0

    var showsRenderedPreview: Bool { rendersTable || analysis.shouldShow }

    init(text: String, size: CGFloat, emphasized: Bool, showsListBullets: Bool = false, style: Style = .card,
         inlineEmphasis: Bool = false) {
        let displayText = showsListBullets ? Self.withListBullets(text) : text
        self.text = displayText
        self.size = size
        self.emphasized = emphasized
        self.style = style
        self.inlineEmphasis = inlineEmphasis
        let analysis = MathPreviewAnalysis(text: displayText)
        self.analysis = analysis
        if case .card = style {
            rendersTable = ChatMarkdown.containsTable(analysis.previewText)
        } else {
            rendersTable = false
        }
    }

    private var isLabel: Bool {
        if case .label = style { return true }
        return false
    }

    private var ink: Color {
        if case let .label(color) = style { return color }
        return Theme.ink
    }

    private static let listDash = try? NSRegularExpression(pattern: #"(?m)^[ \t]*(-)[ \t]+(?=\S)"#)

    private static func withListBullets(_ text: String) -> String {
        guard let matches = listDash?.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)),
              !matches.isEmpty else { return text }
        let math = FlashcardMathAnalyzer.analyze(text).filter { $0.kind != .currencyOrProse }
        let display = NSMutableString(string: text)
        for match in matches {
            let dash = match.range(at: 1)
            guard !math.contains(where: { $0.rangeUTF16.contains(dash.location) }) else { continue }
            display.replaceCharacters(in: dash, with: "•")
        }
        return display as String
    }

    var body: some View {
        Group {
            if rendersTable {
                ChatMarkdownView(text: analysis.previewText, textSize: size, isCardTable: true) { _ in }
            } else if analysis.shouldShow {
                VStack(alignment: .leading, spacing: 4) {
                    MathPreviewWebView(
                        previewText: analysis.previewText,
                        emphasisRuns: inlineEmphasis ? SolveLabelEmphasis.runs(analysis.previewText) : [],
                        appearance: .init(size: size, emphasized: emphasized, lineHeight: size + (isLabel ? 4 : 9)),
                        presentation: .init(ink: ink.resolve(in: environment)),
                        contentHeight: $contentHeight
                    )
                    .frame(height: max(contentHeight, ceil(size * 1.2)))
                    .allowsHitTesting(!isLabel)
                    .accessibilityLabel(text)

                    if let warning = analysis.warning {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                let source = text.isEmpty ? "\u{200B}" : text
                let label = (inlineEmphasis ? SolveLabelEmphasis.nativeText(source) : Text(verbatim: source))
                    .font(.system(size: size, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(ink)
                    .lineSpacing(isLabel ? 0 : 5)
                    .fixedSize(horizontal: false, vertical: true)
                if isLabel { label } else { label.textSelection(.enabled) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, isLabel ? 0 : 4)
    }
}

/// Text and math runs cut off after a number of lines. Colours and the line limit change without a reload,
/// so a row can open and close without flashing.
struct ClampedMathText: View {
    let runs: [SolveLabelEmphasis.Run]
    let size: CGFloat
    let lineHeight: CGFloat
    let ink: Color
    let highlight: Color
    let highlightWeight: Int
    let lineLimit: Int
    @Environment(\.self) private var environment
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        MathPreviewWebView(
            previewText: runs.map(\.text).joined(),
            emphasisRuns: runs,
            appearance: .init(size: size, emphasized: false, lineHeight: lineHeight),
            presentation: .init(ink: ink.resolve(in: environment), highlight: highlight.resolve(in: environment),
                                highlightWeight: highlightWeight, lineLimit: lineLimit),
            contentHeight: $contentHeight
        )
        .frame(height: max(contentHeight, lineHeight))
        .allowsHitTesting(false)
    }
}

private struct MathPreviewWebView: NSViewRepresentable {
    struct Appearance: Equatable {
        let size: CGFloat
        let emphasized: Bool
        let lineHeight: CGFloat
    }

    /// What can change in a loaded page.
    struct Presentation: Equatable {
        let ink: Color.Resolved
        var highlight: Color.Resolved?
        var highlightWeight = 600
        var lineLimit: Int?

        var cssVariables: [String: String] {
            ["--ink": Self.css(ink), "--highlight": Self.css(highlight ?? ink),
             "--highlight-weight": String(highlightWeight), "--lines": lineLimit.map(String.init) ?? "none"]
        }

        private static func css(_ color: Color.Resolved) -> String {
            "color(srgb \(color.red) \(color.green) \(color.blue) / \(color.opacity))"
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    let previewText: String
    let emphasisRuns: [SolveLabelEmphasis.Run]
    let appearance: Appearance
    let presentation: Presentation
    @Binding var contentHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(contentHeight: $contentHeight)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(context.coordinator, name: "contentHeight")

        let webView = ScrollForwardingWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = .clear
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.contentHeight = $contentHeight
        context.coordinator.load(previewText, emphasisRuns: emphasisRuns, appearance: appearance, presentation: presentation,
                                 colorScheme: colorScheme, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "contentHeight")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var contentHeight: Binding<CGFloat>
        private var loadedText: String?
        private var loadedRuns: [SolveLabelEmphasis.Run] = []
        private var loadedColorScheme: ColorScheme?
        private var loadedAppearance: Appearance?
        private var presentation: Presentation?
        private var shownPresentation: Presentation?
        private var navigation: WKNavigation?
        private var loaded = false

        init(contentHeight: Binding<CGFloat>) {
            self.contentHeight = contentHeight
        }

        func load(_ text: String, emphasisRuns: [SolveLabelEmphasis.Run], appearance: Appearance, presentation: Presentation,
                  colorScheme: ColorScheme, in webView: WKWebView) {
            self.presentation = presentation
            guard loadedText != text || loadedRuns != emphasisRuns || loadedColorScheme != colorScheme || loadedAppearance != appearance else {
                present(in: webView)
                return
            }
            loaded = false
            shownPresentation = presentation
            loadedText = text
            loadedRuns = emphasisRuns
            loadedColorScheme = colorScheme
            loadedAppearance = appearance

            let encodedSource = Data(text.utf8).base64EncodedString()
            let encodedRuns = (try? JSONEncoder().encode(emphasisRuns))?.base64EncodedString() ?? ""
            let html = Self.html(encodedSource: encodedSource, encodedRuns: encodedRuns, appearance: appearance,
                                 presentation: presentation, colorScheme: colorScheme)
#if SWIFT_PACKAGE
            let resourceBundle = Bundle.appResources
#else
            let resourceBundle = Bundle.main
#endif
            let mathJaxDirectory = resourceBundle.resourceURL?
                .appendingPathComponent("MathJax", isDirectory: true)
            navigation = webView.loadHTMLString(html, baseURL: mathJaxDirectory)
        }

        private func present(in webView: WKWebView) {
            guard loaded, let presentation, presentation != shownPresentation else { return }
            shownPresentation = presentation
            webView.callAsyncJavaScript(
                "for (const [name, value] of Object.entries(variables)) document.documentElement.style.setProperty(name, value);",
                arguments: ["variables": presentation.cssVariables], in: nil, in: .page, completionHandler: nil
            )
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            loaded = true
            present(in: webView)
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "contentHeight", let number = message.body as? NSNumber else { return }
            let height = CGFloat(truncating: number)
            if height.isFinite, height > 0, height != contentHeight.wrappedValue {
                contentHeight.wrappedValue = height
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            return url?.isFileURL == true || url?.scheme == "about" ? .allow : .cancel
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            showLoadFailure(in: webView)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            showLoadFailure(in: webView)
        }

        private func showLoadFailure(in webView: WKWebView) {
            webView.evaluateJavaScript(
                "window.showMathStatus && window.showMathStatus('The bundled math preview could not be loaded.')"
            )
        }

        private static func html(encodedSource: String, encodedRuns: String, appearance: Appearance,
                                 presentation: Presentation, colorScheme: ColorScheme) -> String {
            let variables = presentation.cssVariables.map { "\($0.key): \($0.value);" }.joined(separator: " ")
            return """
            <!doctype html>
            <html lang="en">
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'self' file:; style-src 'unsafe-inline'; img-src data:; font-src 'none'; connect-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'">
              <style>
                :root { color-scheme: \(colorScheme == .dark ? "dark" : "light"); \(variables) }
                html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; }
                body { color: var(--ink); font: \(appearance.emphasized ? 600 : 400) \(appearance.size)px/\(appearance.lineHeight)px -apple-system, BlinkMacSystemFont, sans-serif; }
                #card { display: flow-root; }
                #content { display: flow-root; white-space: pre-wrap; overflow-wrap: anywhere; }
                \(presentation.lineLimit == nil ? "" : "#content { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: var(--lines); overflow: hidden; }")
                .highlight { color: var(--highlight); font-weight: var(--highlight-weight); }
                mjx-container { max-width: 100%; }
                mjx-container svg { max-width: 100%; height: auto; }
                #status { display: none; margin-top: 5px; padding: 4px 7px; border-radius: 4px; background: #fff1d6; color: #714500; font: 12px/1.35 -apple-system, BlinkMacSystemFont, sans-serif; }
                \(colorScheme == .dark ? "#status { background: #493916; color: #ffe2a0; }" : "")
              </style>
              <script>
                window.__mathJaxErrors = [];
                window.showMathStatus = function(message) {
                  const status = document.getElementById('status');
                  status.textContent = message;
                  status.style.display = 'block';
                  window.reportPreviewHeight();
                };
                window.MathJax = {
                  loader: {
                    paths: {
                      tex: '[mathjax]/input/tex/extensions',
                      fonts: '[mathjax]/fonts',
                      '@mathjax': '[mathjax]/fonts'
                    },
                    failed(error) {
                      const detail = error && error.message ? error.message : 'A local math component is missing.';
                      window.showMathStatus('Math preview load error: ' + detail);
                    }
                  },
                  tex: {
                    inlineMath: {'[+]': [['$', '$']]},
                    processEscapes: true,
                    processEnvironments: false,
                    formatError(jax, error) {
                      window.__mathJaxErrors.push(String(error && error.message || 'TeX could not be parsed.'));
                      return jax.formatError(error);
                    }
                  },
                  svg: {
                    fontPath: '[mathjax]/fonts/%%FONT%%-font',
                    fontCache: 'local'
                  },
                  startup: { typeset: false }
                };
              </script>
            </head>
            <body>
              <div id="card">
                <div id="content"></div>
                <div id="status" role="status" aria-live="polite"></div>
              </div>
              <script>
                const card = document.getElementById('card');
                const content = document.getElementById('content');
                window.reportPreviewHeight = function() {
                  const height = Math.ceil(card.getBoundingClientRect().height);
                  window.webkit?.messageHandlers.contentHeight?.postMessage(height);
                };
                function decode(encoded) {
                  return new TextDecoder().decode(Uint8Array.from(atob(encoded), character => character.charCodeAt(0)));
                }
                const runs = JSON.parse(decode('\(encodedRuns)') || '[]');
                if (!runs.length) content.textContent = decode('\(encodedSource)');
                else for (const run of runs) {
                  if (!run.bold && !run.italic && !run.highlighted) content.append(document.createTextNode(run.text));
                  else {
                    const span = document.createElement('span');
                    if (run.highlighted) span.className = 'highlight';
                    if (run.bold) span.style.fontWeight = '700';
                    if (run.italic) span.style.fontStyle = 'italic';
                    span.textContent = run.text;
                    content.append(span);
                  }
                }
                new ResizeObserver(window.reportPreviewHeight).observe(card);
              </script>
              <script src="./tex-svg.js" onerror="window.showMathStatus('The bundled MathJax runtime could not be loaded.')"></script>
              <script>
                window.MathJax.startup.promise?.then(() => window.MathJax.typesetPromise([content]))
                  .then(() => {
                    if (window.__mathJaxErrors.length) {
                      const detail = Array.from(new Set(window.__mathJaxErrors)).join('; ');
                      window.showMathStatus('Math parse warning: ' + detail);
                    }
                    window.reportPreviewHeight();
                  })
                  .catch(error => {
                    const detail = error && error.message ? error.message : 'TeX could not be rendered.';
                    window.showMathStatus('Math preview error: ' + detail);
                  });
              </script>
            </body>
            </html>
            """
        }
    }
}

struct MathPreviewAnalysis {
    let previewText: String
    /// Character offsets of the math that gets typeset, delimiters included.
    let mathRanges: [Range<Int>]
    let shouldShow: Bool
    let warning: String?

    init(text: String) {
        let characters = Array(text)
        var recognizedDollarDelimiters = Set<Int>()
        var messages = Set<String>()
        var mathRanges: [Range<Int>] = []
        var foundAmbiguousDollarPair = false
        var index = 0

        while index < characters.count {
            if characters[index] == "\\", !Self.isEscaped(index, in: characters), index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "(" || next == "[" {
                    let closing: Character = next == "(" ? ")" : "]"
                    if let closeIndex = Self.findClosingBackslash(closing, from: index + 2, in: characters) {
                        mathRanges.append(index..<closeIndex + 2)
                        index = closeIndex + 2
                    } else {
                        messages.insert("A TeX math delimiter is missing its closing partner; the source is still shown as text.")
                        index += 2
                    }
                    continue
                }

                if next == ")" || next == "]" {
                    messages.insert("A TeX math closing delimiter has no matching opener; the source is still shown as text.")
                    index += 2
                    continue
                }
            }

            if characters[index] == "$", !Self.isEscaped(index, in: characters) {
                if index + 1 < characters.count, characters[index + 1] == "$" {
                    if let closeIndex = Self.findUnescapedDoubleDollar(from: index + 2, in: characters) {
                        if closeIndex == index + 2 {
                            messages.insert("An empty display-math pair was kept as text.")
                        } else {
                            mathRanges.append(index..<closeIndex + 2)
                            recognizedDollarDelimiters.formUnion([index, index + 1, closeIndex, closeIndex + 1])
                        }
                        index = closeIndex + 2
                    } else {
                        messages.insert("A $$ display delimiter is missing its closing partner; the source is still shown as text.")
                        index += 2
                    }
                    continue
                }

                if (index == 0 || characters[index - 1] != "$"),
                   index + 1 < characters.count,
                   characters[index + 1] != "$",
                   let closeIndex = Self.findUnescapedSingleDollar(from: index + 1, in: characters) {
                    let candidate = String(characters[(index + 1)..<closeIndex])
                    if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       Self.looksLikeInlineMath(candidate) {
                        mathRanges.append(index..<closeIndex + 1)
                        recognizedDollarDelimiters.formUnion([index, closeIndex])
                    } else {
                        foundAmbiguousDollarPair = true
                    }
                    index = closeIndex + 1
                    continue
                }
            }

            index += 1
        }

        var previewCharacters = characters
        for position in characters.indices where characters[position] == "$" {
            guard !recognizedDollarDelimiters.contains(position), !Self.isEscaped(position, in: characters) else { continue }
            previewCharacters.insert("\\", at: position + (previewCharacters.count - characters.count))
        }

        if foundAmbiguousDollarPair {
            messages.insert("A dollar-delimited span looked like text or currency, so the preview kept it literal.")
        }

        previewText = String(previewCharacters)
        self.mathRanges = mathRanges
        shouldShow = !mathRanges.isEmpty || !messages.isEmpty
        warning = messages.sorted().joined(separator: " ").nilIfEmpty
    }

    private static func findClosingBackslash(_ close: Character, from start: Int, in characters: [Character]) -> Int? {
        guard start < characters.count else { return nil }
        for index in start..<(characters.count - 1) {
            if characters[index] == "\\", characters[index + 1] == close, !isEscaped(index, in: characters) {
                return index
            }
        }
        return nil
    }

    private static func findUnescapedDoubleDollar(from start: Int, in characters: [Character]) -> Int? {
        guard start < characters.count else { return nil }
        var index = start
        while index + 1 < characters.count {
            if characters[index] == "$", characters[index + 1] == "$", !isEscaped(index, in: characters) {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func findUnescapedSingleDollar(from start: Int, in characters: [Character]) -> Int? {
        guard start < characters.count else { return nil }
        var index = start
        while index < characters.count {
            if characters[index] == "$", !isEscaped(index, in: characters),
               (index == 0 || characters[index - 1] != "$"),
               (index + 1 == characters.count || characters[index + 1] != "$") {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func isEscaped(_ index: Int, in characters: [Character]) -> Bool {
        guard index > 0 else { return false }
        var cursor = index - 1
        var backslashCount = 0
        while cursor >= 0, characters[cursor] == "\\" {
            backslashCount += 1
            cursor -= 1
        }
        return backslashCount.isMultiple(of: 2) == false
    }

    private static func looksLikeInlineMath(_ source: String) -> Bool {
        if source.contains("\\") { return true }
        if source.contains(where: { "=+−-*/^_<>≤≥×÷≈∼∝±".contains($0) }) { return true }

        let bareVariable = source.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]{}")))
        let scalars = bareVariable.unicodeScalars
        return scalars.count == 1 && scalars.allSatisfy(CharacterSet.letters.contains)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
