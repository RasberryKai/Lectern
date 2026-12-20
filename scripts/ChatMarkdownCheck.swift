// Isolated fixtures only; no saved chats, model requests or lecture library access.
import AppKit
import SwiftUI
import WebKit

@MainActor @Observable private final class CitationState {
    var clicks: [ChatCitation] = []
    var stream: String?
    var finished = false
    var completedReveals = 0
}

private struct FixtureView: View {
    let state: CitationState
    let text: String
    var isCardTable = false
    var body: some View {
        ChatMarkdownView(text: state.stream.map { state.finished ? $0 : ChatMarkdown.completedPrefix($0) } ?? text,
                         streaming: state.stream != nil && !state.finished, textSize: isCardTable ? 17 : 13.5,
                         isCardTable: isCardTable, sourceReferences: ["FA L6 S14"],
                         onRevealCompleted: { state.completedReveals += 1 }) { citation in
            state.clicks.append(citation)
        }
        .padding(16).frame(width: 660)
    }
}

@main struct ChatMarkdownCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        let state = CitationState()
        let markdown = """
        | Situation | Annual interest rate |
        | --- | --- |
        | Ordinary statutory interest under general civil law | **4%** |
        | Ordinary statutory interest where the transaction is commercial for both parties | **5%**, claimable from the due date under §353 HGB |
        | **Payment default**, with no consumer involved | **Basic rate + 9 percentage points** |
        | General default-interest rule | **Basic rate + 5 percentage points** | [S48]

        Compare [C12] with [S48]. Source: [FA L6 S14]. Unknown: [L5 C9].
        """
        // The probability table and range syntax reproduce the reported rendering failures.
        let mathMarkdown = #"""

        | Concept | What it tells you | How to calculate it |
        |---|---|---|
        | **Probability function** \(f(x)\) | Probability of exactly \(x\) | \(f(x)=P(X=x)\); all probabilities sum to 1. [S70] |
        | **Cumulative distribution function** \(F(x)\) | Probability of getting \(x\) **or less** | \(F(x)=P(X\le x)=\sum_{x_i\le x}f(x_i)\). [S73] |
        | **Mean / expected value** \(\mu\) | The probability-weighted average | \(\mu=E(X)=\sum_i x_i f(x_i)\). [S77] |
        | **Variance** \(\sigma^2\) | How spread out outcomes are around the mean | \(\operatorname{Var}(X)=\sum_i (x_i-\mu)^2f(x_i)\). [S79] |
        | **Standard deviation** \(\sigma\) | Spread in the **same units as X** | \(\sigma=\sqrt{\operatorname{Var}(X)}\). [S65] |

        **Useful shortcut:** \(\operatorname{Var}(X)=E(X^2)-[E(X)]^2\). [S79–S80]

        | Math with pipes | Other delimiters |
        | --- | --- |
        | \(P(X=x|Y=y)\) | $x_i + y_i$ |
        | \(\|x_i\|\) | $$\sum_i x_i$$ |
        | `x|y` | \[\sum_i x_i\] |

        Grouped citations: [S70, S73, S77–S79]; [C12–C13]; [S79-80]; [S79—S80]; [S70, 73–74]; [S70; C12].

        Literal code: `[S79–S80] \(x_i + y_i\)`
        """#
        let host = NSHostingView(rootView: FixtureView(state: state, text: markdown + "\n" + mathMarkdown))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(45))
            print("FAIL: Markdown check timed out")
            exit(1)
        }
        Task { @MainActor in
            var failures = 0
            func check(_ name: String, _ passed: Bool) {
                print("\(name): \(passed ? "PASS" : "FAIL")")
                if !passed { failures += 1 }
            }
            @MainActor func findWebView(_ view: NSView) -> WKWebView? {
                if let web = view as? WKWebView { return web }
                return view.subviews.compactMap { findWebView($0) }.first
            }
            func settle() async { try? await Task.sleep(for: .milliseconds(160)) }
            do {
                var web: WKWebView?
                for _ in 0..<50 {
                    await settle()
                    if let candidate = findWebView(host),
                       (try? await candidate.evaluateJavaScript("document.readyState === 'complete' && !!window.MathJax?.startup?.document")) as? Bool == true {
                        web = candidate; break
                    }
                }
                guard let web else { fatalError("Markdown WebKit view did not load") }
                let layout = try await web.evaluateJavaScript("""
                (()=>{const table=document.querySelector('table');return {
                    columns:[...table.rows].map(r=>r.cells.length),
                    citationInCell:!!table.rows[4].cells[1].querySelector('.cite'),
                    fillsWidth:Math.abs(table.rows[0].getBoundingClientRect().width-table.getBoundingClientRect().width)<2,
                    noHorizontalOverflow:document.body.scrollWidth<=document.body.clientWidth+1
                }})()
                """) as! [String: Any]
                check("Table rows keep their two header columns", layout["columns"] as? [Int] == [2, 2, 2, 2, 2])
                check("Trailing slide citation stays inside the value cell", layout["citationInCell"] as? Bool == true)
                check("Header fills the table width", layout["fillsWidth"] as? Bool == true)
                check("Table fits the chat width", layout["noHorizontalOverflow"] as? Bool == true)
                let escaped = ChatMarkdown.html("| A | B |\n| --- | --- |\n| x\\|y | [C12] |")
                check("Escaped pipes stay in their cell", escaped.contains("<td>x|y</td>") && escaped.components(separatedBy: "<td>").count == 3)
                let short = ChatMarkdown.html("| A | B |\n| --- | --- |\n| only one |")
                check("Short rows retain empty cells", short.contains("<td>only one</td><td></td>"))
                check("Invalid citation numbers are rejected", ChatCitation(kind: "S", number: 0) == nil && ChatCitation(kind: "X", number: 1) == nil)
                for _ in 0..<50 {
                    if (try await web.evaluateJavaScript("document.querySelectorAll('mjx-container').length")) as? Int == 18 { break }
                    await settle()
                }
                let math = try await web.evaluateJavaScript("""
                (()=>{
                    const tables=document.querySelectorAll('table');
                    return {
                        rowMath:[...tables[1].tBodies[0].rows].map(r=>r.querySelectorAll('mjx-container').length),
                        intactFormula:tables[1].rows[2].cells[2].querySelectorAll('em').length===0,
                        pipeColumns:[...tables[2].rows].map(r=>r.cells.length),
                        literalPipe:tables[2].rows[3].cells[0].querySelector('code')?.textContent==='x|y',
                        pipeMath:tables[2].querySelectorAll('mjx-container').length,
                        mathErrors:document.querySelectorAll('[data-mjx-error],merror').length,
                        buttons:[...document.querySelectorAll('.cite[data-type]')].map(e=>e.dataset.type+e.dataset.n),
                        literalCode:[...document.querySelectorAll('code')].some(e=>e.textContent.includes('[S79–S80]') && !e.querySelector('.cite,mjx-container'))
                    };
                })()
                """) as! [String: Any]
                check("Every formula in the reported table is typeset", math["rowMath"] as? [Int] == [3, 3, 2, 2, 2])
                check("TeX subscripts are not converted to Markdown emphasis", math["intactFormula"] as? Bool == true)
                check("Pipes inside math and code preserve table columns and content", math["pipeColumns"] as? [Int] == [2, 2, 2, 2] && math["literalPipe"] as? Bool == true)
                check("All math delimiters typeset inside table cells", math["pipeMath"] as? Int == 5)
                check("MathJax reports no formula errors", math["mathErrors"] as? Int == 0)
                check("Ranges and grouped citations expand to individual targets", math["buttons"] as? [String] == [
                    "S48", "C12", "S48", "S70", "S73", "S77", "S79", "S65", "S79", "S80",
                    "S70", "S73", "S77", "S78", "S79", "C12", "C13", "S79", "S80", "S79", "S80", "S70", "S73", "S74", "S70", "C12"
                ])
                check("Code keeps citation and math source literal", math["literalCode"] as? Bool == true)
                for invalid in ["[S0]", "[S80–S79]", "[S1–S101]", "[S1–C2]", "[S999999999999999999999]"] {
                    check("Invalid range stays literal: \(invalid)", ChatMarkdown.inline(invalid) == invalid)
                }
                let hoverIsInert = try await web.evaluateJavaScript("""
                (()=>{
                    const messages = [], originalPost = window.post;
                    window.post = message => { if (message.height === undefined) messages.push(message); originalPost(message); };
                    const citations = document.querySelectorAll('.cite');
                    for (const citation of citations) {
                        citation.dispatchEvent(new MouseEvent('mouseenter'));
                        citation.dispatchEvent(new MouseEvent('mouseleave'));
                    }
                    window.post = originalPost;
                    return messages.length === 0 && [...citations].every(citation => !citation.hasAttribute('title'));
                })()
                """) as? Bool == true
                check("Slide and card hover sends no events and has no tooltip", hoverIsInert)
                let sourceCitations = try await web.evaluateJavaScript("""
                [...document.querySelectorAll('.cite[data-ref]')].map(e=>e.dataset.ref)
                """) as? [String]
                check("Only verified source references are clickable", sourceCitations == ["FA L6 S14"] &&
                      ChatMarkdown.inline("[L5 C9]", sourceReferences: ["FA L6 S14"]) == "[L5 C9]")
                _ = try await web.evaluateJavaScript("""
                document.querySelector('[data-type="C"][data-n="12"]').click();
                document.querySelector('[data-type="S"][data-n="80"]').click();
                document.querySelector('[data-ref="FA L6 S14"]').click();
                """)
                await settle()
                check("Citation clicks dispatch their exact targets", state.clicks == [.card(12), .slide(80), .source("FA L6 S14")])
                if CommandLine.arguments.count > 1 {
                    let image = try await web.takeSnapshot(configuration: nil)
                    if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
                    }
                }
                let chunks = [
                    "First **fin", "ished** [S4]\n", "\n[Ex",
                    "ample](https://example.com)\n\n- Item 1\n", "- Item 2\n\n",
                    "```swift\nlet value = 2\n\n", "print(value)\n```\n\n",
                    "\\[\nx_i +", " y_i\n\n = 2\n", "\\]\n\nTail", " remains.",
                ]
                let expected = ["", "", "P", "P,P", "P,P,UL", "P,P,UL", "P,P,UL,PRE",
                                "P,P,UL,PRE", "P,P,UL,PRE", "P,P,UL,PRE,P", "P,P,UL,PRE,P"]
                var stream = ""
                var observed: [String] = []
                state.stream = ""
                await settle()
                for (index, chunk) in chunks.enumerated() {
                    stream += chunk
                    state.stream = stream
                    await settle()
                    let tags = try await web.evaluateJavaScript(
                        "[...document.querySelector('main').children].filter(e=>e!==caret).map(e=>e.tagName).join(',')"
                    ) as? String
                    observed.append(tags ?? "missing")
                    if index == 2 { _ = try await web.evaluateJavaScript("void(window.firstParagraph = main.firstElementChild)") }
                }
                check("Arbitrary chunks reveal only completed paragraphs, list, fence and display math", observed == expected)
                let stable = try await web.evaluateJavaScript("firstParagraph === main.firstElementChild && caret.isConnected") as? Bool
                check("Streaming keeps previously revealed DOM and shows the caret", stable == true)
                let streamedHeight = web.frame.height
                let priorReveals = state.completedReveals
                _ = try await web.evaluateJavaScript("void(window.prefixReveals = firstParagraph.getAnimations())")
                state.finished = true
                var retainedHeightAndView = streamedHeight > 28
                for _ in 0..<24 {
                    try await Task.sleep(for: .milliseconds(16))
                    retainedHeightAndView = retainedHeightAndView &&
                        findWebView(host) === web && web.frame.height >= streamedHeight - 1
                }
                check("Saving preserves the WebKit view and its measured height", retainedHeightAndView)
                await settle()
                let final = try await web.evaluateJavaScript("""
                ({
                    tail: main.lastElementChild.textContent,
                    caretGone: !caret.isConnected,
                    prefixPreserved: firstParagraph === main.firstElementChild &&
                        firstParagraph.getAnimations().every(animation=>prefixReveals.includes(animation)),
                    link: main.querySelector('a').href,
                    list: main.querySelectorAll('li').length,
                    code: main.querySelector('code').textContent,
                    math: main.querySelectorAll('mjx-container').length,
                    mathError: !!main.querySelector('[data-mjx-error]'),
                    formula: main.children[4].outerHTML,
                    status: document.getElementById('status').textContent
                })
                """) as? [String: Any]
                check("End of stream renders the final paragraph and removes the caret",
                      final?["tail"] as? String == "Tail remains." && final?["caretGone"] as? Bool == true)
                check("Saving retains the first paragraph without replaying its reveal", final?["prefixPreserved"] as? Bool == true)
                // This background test window can pause the WebKit animation clock.
                // If the final block is still animating, sources must still be gated.
                let revealPending = try await web.evaluateJavaScript("main.lastElementChild.getAnimations().length > 0") as? Bool == true
                check("Sources wait while the final block is animating", !revealPending || state.completedReveals == priorReveals)
                _ = try await web.evaluateJavaScript("main.getAnimations({subtree:true}).forEach(animation=>animation.finish())")
                await settle()
                check("The saved reveal signals completion for the sources panel", state.completedReveals == priorReveals + 1)
                check("Streamed links, lists and blank lines inside code persist",
                      final?["link"] as? String == "https://example.com/" && final?["list"] as? Int == 2 &&
                      final?["code"] as? String == "let value = 2\n\nprint(value)")
                check("The complete streamed display formula is typeset",
                      final?["math"] as? Int == 1 && final?["mathError"] as? Bool == false)
                if final?["math"] as? Int != 1 { print("Stream diagnostics:", final ?? [:]) }

                let kkt = #"""
                | Problem | Constraint | Term added to \(f\) |
                |---|---|---|
                | Maximum | \(g(x,y) \ge 0\) | \(+\lambda g(x,y)\) |
                | Maximum | \(g(x,y) \le 0\) | \(-\lambda g(x,y)\) |
                | Minimum | \(g(x,y) \le 0\) | \(+\lambda g(x,y)\) |
                | Minimum | \(g(x,y) \ge 0\) | \(-\lambda g(x,y)\) |

                Use \(\lambda\ge0\) throughout.
                """#
                let card = NSHostingView(rootView: FixtureView(state: CitationState(), text: kkt, isCardTable: true))
                window.contentView = card
                var tablePassed = false
                for _ in 0..<50 {
                    await settle()
                    guard let hosted = findWebView(card) else { continue }
                    tablePassed = (try? await hosted.evaluateJavaScript("""
                    (() => {
                        const t = document.querySelector('table');
                        return t?.rows.length === 5 && [...t.rows].every(r => r.cells.length === 3) &&
                            t.querySelectorAll('mjx-container').length === 9 &&
                            !t.querySelector('[data-mjx-error]') &&
                            getComputedStyle(t).fontSize === '17px';
                    })()
                    """)) as? Bool == true
                    if tablePassed { break }
                }
                check("KKT flashcard table has four data rows and rendered LaTeX at card size", tablePassed)

            } catch { print("FAIL: \(error)"); failures += 1 }
            window.close()
            exit(failures == 0 ? 0 : 1)
        }
        app.run()
    }
}
