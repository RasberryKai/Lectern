import Testing
@testable import LecternApp

@MainActor
struct SolveLabelEmphasisTests {
    @Test func stylesOnlyInlineEmphasis() {
        let runs = SolveLabelEmphasis.runs("Use **maximum** or _minimum_.")
        #expect(runs.map(\.text).joined() == "Use maximum or minimum.")
        #expect(runs.filter(\.bold).map(\.text) == ["maximum"])
        #expect(runs.filter(\.italic).map(\.text) == ["minimum"])
    }

    @Test func preservesTexAndCurrencyForTheMathRenderer() {
        let formula = #"\(x_1 + \frac{a}{b}\)"#
        let runs = SolveLabelEmphasis.runs("**\(formula)** costs " + #"\$5"# + ".")
        #expect(runs.filter(\.bold).map(\.text) == [formula])
        #expect(runs.map(\.text).joined() == formula + #" costs \$5."#)
    }

    @Test func leavesUnsupportedFormattingAndUnclosedMarkersLiteral() {
        #expect(SolveLabelEmphasis.runs("Not **closed").isEmpty)
        #expect(SolveLabelEmphasis.runs("[link](https://example.com) and **bold**").isEmpty)
        #expect(SolveLabelEmphasis.runs("`x_y` and **bold**").isEmpty)
        #expect(SolveLabelEmphasis.runs("x_y | z").isEmpty)
        #expect(SolveLabelEmphasis.runs(#"\(a_1 + b_2\)"#).isEmpty)
    }
}
