import LecternCore
import Testing
@testable import LecternApp

@MainActor
struct VariationTextTests {
    private let prompt = #"Let \(g(r)=F\!\left(r,\frac{1}{1-r}\right)\), where \(F\) is **smooth** and $r\ne1$."#

    @Test func previewDropsDelimitersOfEveryKind() {
        #expect(VariationText.preview(#"Take \(a_1\), $b_2$, \[c_3\] and $$d_4$$."#) == "Take a_1, b_2, c_3 and d_4.")
        #expect(VariationText.preview("A **bold**\n word\n\nSecond paragraph") == "A bold word")
    }

    @Test func formulasReachTheMathRendererWhole() {
        let runs = VariationText.mathRuns(VariationText.changes(prompt, against: prompt))
        #expect(runs.map(\.text) == [#"Let \(g(r)=F\!\left(r,\frac{1}{1-r}\right)\), where \(F\) is smooth and \(r\ne1\)."#])
        #expect(runs.filter(\.highlighted).isEmpty)
    }

    @Test func displayMathBecomesInline() {
        let runs = VariationText.mathRuns(VariationText.changes(#"Solve \[x^2\] and $$y^2$$"#, against: ""))
        #expect(runs.map(\.text).joined() == #"Solve \(x^2\) and \(y^2\)"#)
    }

    @Test func onlyTheChangedFormulaIsHighlighted() {
        let runs = VariationText.mathRuns(VariationText.changes(#"Find \(x^2+3\) for \(x\)."#, against: #"Find \(x^2+1\) for \(x\)."#))
        #expect(runs.filter(\.highlighted).map(\.text) == [#"\(x^2+3\)"#])
    }

    @Test func changedWordsStayHighlightedWithoutMath() {
        let changes = VariationText.changes("Sell 12 units", against: "Sell 10 units")
        #expect(changes.filter(\.changed).map(\.token.text) == ["12"])
        #expect(changes.filter(\.token.isMath).isEmpty)
    }

    @Test func currencyStaysTextNextToMath() {
        let changes = VariationText.changes(#"It costs $5 when \(x=1\)."#, against: "")
        #expect(changes.filter(\.token.isMath).map(\.token.text) == ["x=1"])
        #expect(VariationText.mathRuns(changes).map(\.text).joined() == #"It costs \$5 when \(x=1\)."#)
        #expect(VariationText.preview("From $5 to $9") == "From $5 to $9")
    }

    @Test func unmatchedDelimiterStaysReadable() {
        #expect(VariationText.preview(#"Broken \(x + 1"#) == #"Broken \(x + 1"#)
        #expect(!VariationText.containsMath(#"Broken \(x + 1"#))
        #expect(VariationText.containsMath(#"\(F_1-F_2+F_3/(1-r)^2\)"#))
    }
}
