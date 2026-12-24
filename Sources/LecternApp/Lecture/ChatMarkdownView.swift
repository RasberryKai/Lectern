import AppKit
#if SWIFT_PACKAGE
import LecternCore
#endif
import SwiftUI
import WebKit

// NewCM ships its SVG chunks under js/svg/dynamic. MathJax appends /svg/dynamic.
enum BundledMathJax {
    // Only on a failed batch, recover each intact TeX span independently.
    // Use the configured TeX finder so escaped currency and display math stay intact.
    static let recovery = """
    async function recoverMath(roots) {
        const mj = window.MathJax;
        const tex = mj.startup.input[0];
        mj.typesetClear(roots);
        for (const root of roots) {
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            const nodes = [];
            while (walker.nextNode()) {
                const node = walker.currentNode;
                if (!node.parentElement.closest('code,pre,mjx-container,script,style,textarea')) nodes.push(node);
            }
            for (const node of nodes) {
                const text = node.data, parts = tex.findMath([text]);
                if (!parts.length) continue;
                const fragment = document.createDocumentFragment();
                let start = 0;
                for (const part of parts) {
                    fragment.append(text.slice(start,part.start.n));
                    const original = text.slice(part.start.n,part.end.n);
                    start = part.end.n;
                    if (!part.open || !part.close) { fragment.append(original); continue; }
                    try {
                        const svg = await mj._.mathjax.mathjax.handleRetriesFor(
                            () => mj.tex2svg(part.math,{display:part.display}));
                        fragment.append(svg);
                    } catch { fragment.append(original); }
                }
                fragment.append(text.slice(start));
                if (node.isConnected) node.replaceWith(fragment);
            }
        }
    }
    """

    static let svg = "{fontPath:'[mathjax]/fonts/%%FONT%%-font/js',fontCache:'local'}"
}

enum ChatCitation: Equatable {
    case slide(Int)
    case card(Int)
    case source(String)

    init?(kind: String, number: Int) {
        guard number > 0 else { return nil }
        switch kind {
        case "S": self = .slide(number)
        case "C": self = .card(number)
        default: return nil
        }
    }
}

/// Block Markdown is rendered locally; HTML and image syntax are deliberately literal.
struct ChatMarkdownView: View {
    let text: String
    var streaming = false
    var textSize = 13.5
    var isCardTable = false
    var sourceReferences: Set<String> = []
    var onRevealCompleted: (() -> Void)? = nil
    let onCitation: (ChatCitation) -> Void
    @State private var height: CGFloat = 28

    var body: some View {
        ChatMarkdownWeb(markdown: text, streaming: streaming,
                        sourceReferences: sourceReferences, textSize: textSize, isCardTable: isCardTable, height: $height,
                        onRevealCompleted: onRevealCompleted, onCitation: onCitation)
            .frame(height: max(28, height))
            .accessibilityLabel(text)
    }
}

private struct ChatMarkdownWeb: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let markdown: String
    let streaming: Bool
    var sourceReferences: Set<String> = []
    let textSize: Double
    let isCardTable: Bool
    @Binding var height: CGFloat
    let onRevealCompleted: (() -> Void)?
    let onCitation: (ChatCitation) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "chat")
        let view = ScrollForwardingWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        let style = RenderStyle(scheme: scheme, textSize: textSize, isCardTable: isCardTable, reduceMotion: reduceMotion)
        let render = RenderContent(markdown: markdown, sourceReferences: sourceReferences, streaming: streaming)
        let coordinator = context.coordinator
        if coordinator.style == style {
            coordinator.update(render, in: view)
            return
        }
        coordinator.style = style
        coordinator.loaded = false
        coordinator.render = render
        #if SWIFT_PACKAGE
        let bundle = Bundle.appResources
        #else
        let bundle = Bundle.main
        #endif
        let html = ChatMarkdown.html(markdown, sourceReferences: sourceReferences)
        let navigation = view.loadHTMLString(document(html: html), baseURL: bundle.resourceURL?.appendingPathComponent("MathJax", isDirectory: true))
        coordinator.loading(navigation, content: render)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "chat")
    }
    nonisolated struct RenderStyle: Equatable {
        let scheme: ColorScheme
        let textSize: Double
        let isCardTable: Bool
        let reduceMotion: Bool
    }
    nonisolated struct RenderContent: Equatable {
        let markdown: String
        let sourceReferences: Set<String>
        let streaming: Bool

        var html: String { ChatMarkdown.html(markdown, sourceReferences: sourceReferences) }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: ChatMarkdownWeb
        var style: RenderStyle?
        var render: RenderContent?
        var loaded = false
        private var documentRender: RenderContent?
        private var navigation: WKNavigation?

        init(_ parent: ChatMarkdownWeb) { self.parent = parent }

        func loading(_ navigation: WKNavigation?, content: RenderContent) {
            self.navigation = navigation
            documentRender = content
        }

        func update(_ next: RenderContent, in view: WKWebView) {
            render = next
            guard loaded, documentRender != next else { return }
            documentRender = next
            view.callAsyncJavaScript("updateAnswer(html, streaming)", arguments: ["html": next.html, "streaming": next.streaming],
                                     in: nil, in: .page, completionHandler: nil)
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            loaded = true
            if let render { update(render, in: view) }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if let height = body["height"] as? Double, height.isFinite {
                let measured = max(28, CGFloat(height))
                if abs(parent.height - measured) > 0.5 { parent.height = measured }
            }
            if body["type"] as? String == "revealCompleted", !parent.streaming {
                parent.onRevealCompleted?()
            } else if body["type"] as? String == "source", let ref = body["ref"] as? String,
               ChatCitationMarkup.sourceReference(in: ref) != nil {
                parent.onCitation(.source(ref))
            } else if let kind = body["type"] as? String, let number = body["number"] as? Int,
               let citation = ChatCitation(kind: kind, number: number) {
                parent.onCitation(citation)
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if navigationAction.navigationType == .linkActivated {
                if ["https", "http", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
                return .cancel
            }
            return url.isFileURL || url.scheme == "about" ? .allow : .cancel
        }
    }
    private func document(html: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'self' file:; style-src 'unsafe-inline'; img-src 'none'; font-src data:; connect-src 'none'; object-src 'none'">
        <style>
        :root{color-scheme:\(scheme == .dark ? "dark" : "light")}
        html,body{margin:0;padding:0;overflow:hidden}
        body{margin:0;background:transparent;color:CanvasText;font:\(textSize)px/1.55 -apple-system;overflow-wrap:anywhere}
        #content{display:flow-root;width:100%;min-width:0}
        p{margin:0 0 10px}h4{font-size:14px;margin:15px 0 6px}ul,ol{padding-left:23px;margin:6px 0 12px}li>ul,li>ol{margin:2px 0}
        blockquote{margin:10px 0;padding:5px 12px;border-left:3px solid #8ba0b3;color:\(scheme == .dark ? "#c0bbb0" : "#666258")}
        code{font:12px ui-monospace,monospace;background:\(scheme == .dark ? "#34312b" : "#eeece6");padding:2px 4px;border-radius:4px}pre{white-space:pre-wrap;overflow-wrap:anywhere;padding:10px;background:\(scheme == .dark ? "#292722" : "#f0eee8");border-radius:7px}pre code{padding:0;background:none}
        .table{border:1px solid \(scheme == .dark ? "#49443a" : "#dedacf");border-radius:8px;margin:10px 0}table{border-collapse:collapse;width:100%;table-layout:fixed;font-size:\(isCardTable ? min(textSize, 17) : 12.5)px;overflow-wrap:anywhere;word-break:normal}th{background:\(scheme == .dark ? "#33342f" : "#e9ede7");font-weight:600}td,th{padding:7px 9px;text-align:left;border-bottom:1px solid \(scheme == .dark ? "#423e36" : "#e5e1d7")}
        a{color:\(scheme == .dark ? "#9dc3eb" : "#2f5d8c")}button.cite{font:11px -apple-system;cursor:pointer;color:\(scheme == .dark ? "#bbd4eb" : "#2f5d8c");background:\(scheme == .dark ? "#293847" : "#e7eef5");border:0;border-radius:4px;padding:2px 5px;vertical-align:baseline;margin:0 2px}
        .reveal{animation:answer-in .3s ease-out backwards}
        .answer-caret{display:inline-block;width:7px;height:14px;margin-left:3px;border-radius:2px;background:\(scheme == .dark ? "#9dc3eb" : "#2f5d8c");vertical-align:-2px;animation:caret 1s ease-in-out infinite}
        @keyframes answer-in{from{opacity:0;transform:translateY(3px)}to{opacity:1;transform:none}}
        @keyframes caret{0%,100%{opacity:.25}50%{opacity:1}}
        \(reduceMotion ? ".reveal,.answer-caret{animation:none}" : "")
        mjx-container{max-width:100%}mjx-container[display=true] svg{max-width:100%;height:auto}#status{color:#9b722f;font-size:11px}
        </style><script>
        function post(o){window.webkit.messageHandlers.chat.postMessage(o)}
        window.MathJax={loader:{paths:{tex:'[mathjax]/input/tex/extensions',fonts:'[mathjax]/fonts','@mathjax':'[mathjax]/fonts'}},tex:{inlineMath:{'[+]':[['$','$']]},processEscapes:true,processEnvironments:false},svg:\(BundledMathJax.svg),startup:{typeset:false}};
        </script><script src="./tex-svg.js"></script></head><body><div id="content"><main>\(html)</main><div id="status"></div></div><script>
        const content=document.getElementById('content'), main=content.querySelector('main');
        const caret=document.createElement('span');
        caret.className='answer-caret';caret.setAttribute('aria-hidden','true');
        let nodes=[...main.children], keys=nodes.map(node=>node.outerHTML), revision=0;
        let math=window.MathJax.startup?.promise ?? Promise.resolve();
        function resize(){post({height:Math.ceil(content.getBoundingClientRect().height)+1})}
        new ResizeObserver(resize).observe(content);requestAnimationFrame(resize);
        main.addEventListener('click',event=>{
            const e=event.target.closest('.cite');
            if(e) e.dataset.ref?post({type:'source',ref:e.dataset.ref}):post({type:e.dataset.type,number:Number(e.dataset.n)});
        });
        function reveal(elements,start,streaming){
            caret.remove();
            elements.slice(start).forEach((node,index)=>{
                node.classList.add('reveal');node.style.animationDelay=Math.min(index,4)*120+'ms';
            });
            if(streaming && elements.length){
                const last=elements.at(-1);
                (last.matches('p,h4')?last:main).append(caret);
            }
        }
        \(BundledMathJax.recovery)
        function typeset(added,removed=[]){
            math=math.then(async()=>{
                if(!window.MathJax.typeset)return;
                if(removed.length) window.MathJax.typesetClear(removed);
                // The bundled MathJax's render promise can stay pending after it
                // paints. Retry missing TeX resources without waiting on that queue.
                const retry=window.MathJax._.mathjax.mathjax.handleRetriesFor;
                await retry(()=>{
                    const live=added.filter(node=>node.isConnected);
                    if(live.length)window.MathJax.typeset(live);
                });
            }).then(resize).catch(async()=>{
                document.getElementById('status').textContent='Some math could not be rendered; source is shown.';
                try { await recoverMath(added.filter(n=>n.isConnected)); } finally { resize(); }
            });
        }
        function updateAnswer(html,streaming){
            const currentRevision=++revision, previousCount=nodes.length;
            const template=document.createElement('template');template.innerHTML=html;
            const incoming=[...template.content.children], nextKeys=incoming.map(node=>node.outerHTML);
            let start=0;
            while(start<keys.length && start<nextKeys.length && keys[start]===nextKeys[start])start++;
            const removed=nodes.slice(start), added=incoming.slice(start);
            caret.remove();removed.forEach(node=>node.remove());main.append(...added);
            nodes=[...nodes.slice(0,start),...added];keys=nextKeys;
            // Completion shows only previously unseen blocks with the reveal animation.
            reveal(nodes,streaming?start:Math.max(start,previousCount),streaming);
            typeset(added,removed);
            if(!streaming)finishReveal(currentRevision);
        }
        function finishReveal(currentRevision){
            const animations=main.getAnimations({subtree:true});
            Promise.allSettled(animations.map(animation=>animation.finished)).then(()=>{
                if(currentRevision===revision)post({type:'revealCompleted'});
            });
        }
        reveal(nodes,\(streaming ? 0 : Int(Int32.max)),\(streaming));
        if(!\(streaming))finishReveal(revision);
        typeset(nodes);
        </script></body></html>
        """
    }
}

/// Content rendered at full height delegates scrolling to its enclosing scroll view.
final class ScrollForwardingWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        if NSApp.currentEvent?.type == .scrollWheel { return self }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? NSScrollView {
                scroll.scrollWheel(with: event)
                return
            }
            ancestor = view.superview
        }
        nextResponder?.scrollWheel(with: event)
    }
}

nonisolated enum ChatMarkdown {
    /// Only reveal at a complete blank line outside fences and display math.
    /// The saved answer always uses the entire canonical provider response.
    static func completedPrefix(_ text: String) -> String {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        lines.removeLast() // The last line has no terminator yet.
        var fenced = false
        var mathEnd: String?
        var end = text.startIndex
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let close = mathEnd {
                if trimmed.contains(close) { mathEnd = nil }
            } else if trimmed.hasPrefix("```") {
                fenced.toggle()
            } else if !fenced {
                if trimmed.hasPrefix("$$"), !trimmed.dropFirst(2).contains("$$") { mathEnd = "$$" }
                else if trimmed.hasPrefix(#"\["#), !trimmed.dropFirst(2).contains(#"\]"#) { mathEnd = #"\]"# }
                else if trimmed.isEmpty { end = line.endIndex }
            }
        }
        return String(text[..<end])
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    static func replacing(_ source: String, _ pattern: String, _ replacement: (NSTextCheckingResult, NSString) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return source }
        let string = source as NSString
        var output = source
        for match in regex.matches(in: source, range: NSRange(location: 0, length: string.length)).reversed() {
            guard let range = Range(match.range, in: output) else { continue }
            output.replaceSubrange(range, with: replacement(match, string))
        }
        return output
    }
    static func inline(_ source: String, sourceReferences: Set<String> = []) -> String {
        var tokens: [String] = []
        func token(_ value: String) -> String { tokens.append(value); return "\u{E000}\(tokens.count - 1)\u{E001}" }
        var result = replacing(source, ChatCitationMarkup.literalPattern) { m, s in
            let raw = s.substring(with: m.range)
            if raw.hasPrefix("`") { return token("<code>\(escape(String(raw.dropFirst().dropLast())))</code>") }
            return token(escape(raw))
        }
        result = escape(result)
        result = replacing(result, #"\[([^\]]+)\]\((https?://[^\s)]+|mailto:[^\s)]+)\)"#) { m,s in token("<a href=\"\(s.substring(with:m.range(at:2)))\">\(s.substring(with:m.range(at:1)))</a>") }
        result = replacing(result, ChatCitationMarkup.citationPattern) { m,s in
            guard let buttons = citationButtons(s.substring(with: m.range(at: 1)), sourceReferences: sourceReferences) else { return s.substring(with: m.range) }
            return token(buttons)
        }
        result = replacing(result, #"\*\*(.+?)\*\*|__(.+?)__"#) { m,s in "<strong>\(s.substring(with:m.range(at:m.range(at:1).location == NSNotFound ? 2 : 1)))</strong>" }
        result = replacing(result, #"(?<!\*)\*([^*]+)\*(?!\*)|(?<!_)_([^_]+)_(?!_)"#) { m,s in "<em>\(s.substring(with:m.range(at:m.range(at:1).location == NSNotFound ? 2 : 1)))</em>" }
        for (index, value) in tokens.enumerated().reversed() { result = result.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: value) }
        return result
    }

    private static func citationButtons(_ source: String, sourceReferences: Set<String>) -> String? {
        if let ref = ChatCitationMarkup.sourceReference(in: source) {
            guard sourceReferences.contains(ref) else { return nil }
            return "<button class=\"cite\" data-ref=\"\(escape(ref))\">\(escape(ref))</button>"
        }
        return ChatCitationMarkup.targets(in: source)?.map { kind, number in
            "<button class=\"cite\" data-type=\"\(kind)\" data-n=\"\(number)\">\(kind)\(number)</button>"
        }.joined()
    }

    /// Cheap gate for plain cards; the same parser makes the final decision.
    static func containsTable(_ source: String) -> Bool {
        guard source.contains("|"), source.contains("---"), source.contains("\n") else { return false }
        return blocks(source).contains { $0.hasPrefix("<div class=\"table\"><table>") }
    }

    static func html(_ source: String, sourceReferences: Set<String> = []) -> String {
        blocks(source, sourceReferences: sourceReferences).joined(separator: "\n")
    }

    static func blocks(_ source: String, sourceReferences: Set<String> = []) -> [String] {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var index = 0, blocks: [String] = []
        func cells(_ line: String) -> [String] {
            var literals: [String] = []
            let protected = replacing(line, ChatCitationMarkup.literalPattern) { match, text in
                literals.append(text.substring(with: match.range))
                return "\u{E000}\(literals.count - 1)\u{E001}"
            }
            var parts = [""]
            var escaped = false
            for character in protected.trimmingCharacters(in: .whitespaces) {
                if character == "|", !escaped { parts.append("") }
                else {
                    if character == "|", escaped { parts[parts.count - 1].removeLast() }
                    parts[parts.count - 1].append(character)
                }
                escaped = character == "\\" && !escaped
            }
            if parts.first?.isEmpty == true { parts.removeFirst() }; if parts.last?.isEmpty == true { parts.removeLast() }
            return parts.map { part in
                var cell = part.trimmingCharacters(in: .whitespaces)
                for (index, literal) in literals.enumerated().reversed() {
                    cell = cell.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: literal)
                }
                return cell
            }
        }
        while index < lines.count {
            let line = lines[index], trimmed = line.trimmingCharacters(in:.whitespaces)
            if trimmed.isEmpty { index += 1; continue }
            if trimmed.hasPrefix("```") {
                index += 1; var code: [String] = []
                while index < lines.count && !lines[index].trimmingCharacters(in:.whitespaces).hasPrefix("```") { code.append(lines[index]); index += 1 }
                blocks.append("<pre><code>\(escape(code.joined(separator:"\n")))</code></pre>"); index += 1; continue
            }
            let displayEnd = trimmed.hasPrefix("$$") ? "$$" : (trimmed.hasPrefix(#"\["#) ? #"\]"# : nil)
            if let displayEnd, !trimmed.dropFirst(2).contains(displayEnd),
               let closing = lines.indices.dropFirst(index + 1).first(where: { lines[$0].contains(displayEnd) }) {
                let formula = lines[index...closing].joined(separator: "\n")
                blocks.append("<p>\(escape(formula))</p>"); index = closing + 1; continue
            }
            if index + 1 < lines.count, line.contains("|"), !cells(line).isEmpty, cells(lines[index + 1]).allSatisfy({ $0.range(of:#"^:?-{3,}:?$"#,options:.regularExpression) != nil }), !cells(lines[index + 1]).isEmpty {
                let headers = cells(line)
                let head = headers.map { "<th>\(inline($0, sourceReferences: sourceReferences))</th>" }.joined(); index += 2
                var rows: [String] = []
                while index < lines.count && lines[index].contains("|") && !lines[index].isEmpty {
                    var row = cells(lines[index])
                    // A citation after the final pipe still belongs to the last column.
                    // Keep every row aligned to its headers without dropping that citation.
                    if row.count > headers.count {
                        row = Array(row.prefix(headers.count - 1)) + [row.dropFirst(headers.count - 1).joined(separator: " ")]
                    }
                    row += Array(repeating: "", count: max(0, headers.count - row.count))
                    rows.append("<tr>" + row.map { "<td>\(inline($0, sourceReferences: sourceReferences))</td>" }.joined() + "</tr>")
                    index += 1
                }
                blocks.append("<div class=\"table\"><table><thead><tr>\(head)</tr></thead><tbody>\(rows.joined())</tbody></table></div>"); continue
            }
            if trimmed.hasPrefix(">") {
                var quotes: [String] = []
                while index < lines.count && lines[index].trimmingCharacters(in:.whitespaces).hasPrefix(">") { quotes.append(String(lines[index].trimmingCharacters(in:.whitespaces).dropFirst())); index += 1 }
                blocks.append("<blockquote>\(html(quotes.joined(separator:"\n"), sourceReferences: sourceReferences))</blockquote>"); continue
            }
            if trimmed.range(of:#"^#{1,6}\s"#,options:.regularExpression) != nil {
                blocks.append("<h4>\(inline(trimmed.replacingOccurrences(of:#"^#{1,6}\s+"#,with:"",options:.regularExpression), sourceReferences: sourceReferences))</h4>"); index += 1; continue
            }
            if trimmed.range(of:#"^(?:[-+*]|\d+[.)])\s+"#,options:.regularExpression) != nil {
                let ordered = trimmed.first?.isNumber == true, tag = ordered ? "ol" : "ul"
                var items: [String] = []
                while index < lines.count {
                    let item = lines[index].trimmingCharacters(in:.whitespaces)
                    guard item.range(of:#"^(?:[-+*]|\d+[.)])\s+"#,options:.regularExpression) != nil else { break }
                    let content = item.replacingOccurrences(of:#"^(?:[-+*]|\d+[.)])\s+"#,with:"",options:.regularExpression)
                    index += 1; var nested: [String] = []
                    while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                          lines[index].hasPrefix("  ") || lines[index].hasPrefix("\t") {
                        nested.append(String(lines[index].dropFirst(2))); index += 1
                    }
                    items.append("<li>\(inline(content, sourceReferences: sourceReferences))\(html(nested.joined(separator:"\n"), sourceReferences: sourceReferences))</li>")
                }
                blocks.append("<\(tag)>\(items.joined())</\(tag)>"); continue
            }
            var paragraph = [line]; index += 1
            while index < lines.count && !lines[index].trimmingCharacters(in:.whitespaces).isEmpty && lines[index].range(of:#"^\s*(?:#|>|```|[-+*] |\d+[.)] )"#,options:.regularExpression) == nil {
                if index + 1 < lines.count && lines[index].contains("|") && lines[index + 1].contains("---") { break }
                paragraph.append(lines[index]); index += 1
            }
            blocks.append("<p>\(inline(paragraph.joined(separator:"\n"), sourceReferences: sourceReferences))</p>")
        }
        return blocks
    }
}
