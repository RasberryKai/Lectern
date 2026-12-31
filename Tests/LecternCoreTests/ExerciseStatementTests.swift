import Foundation
import Testing
@testable import LecternCore

struct ExerciseStatementTests {
    @Test func structureAndMath() throws {
        let source = "Calculate:\n(a) " + #"\(f(a) = x^{12}\)"# + "\n(b) z = x^12"
        let value = try #require(ExerciseStatement(source, type: "Calculation"))
        #expect(value.prompts == [#"\(f(a) = x^{12}\)"#, #"\(z = x^{12}\)"#])
        #expect(ExerciseStatement.equation("The text mentions t^q and ln t.") == "The text mentions t^q and ln t.")
        #expect(ExerciseStatement.equation(#"\(u = e^{vt}\)"#) == #"\(u = e^{vt}\)"#)
        for text in ["Compare (a) and (b) in the report.", "Choose one: (a) up (b) down",
                     "Find: (a) one (c) three", "Find: (a) one", "See § 4(a) and 4(b)."] {
            #expect(ExerciseStatement(text, type: "Exercise") == nil)
        }
        #expect(ExerciseStatement("Options: (a) one (b) two", type: "Multiple choice") == nil)
    }
}

extension ExerciseStatementTests {
    @Test func groundedBoundaries() throws {
        for separator in [" ", "\n"] {
            let raw = ["A box has 11 tokens.", "(a) Count the blue ones.", "(b) Find t² + 4 today.",
                       "(c) Repeat twice.", "(d) Compare with (a) and explain."].joined(separator: separator)
            let q = PracticeFile.Question(page: 2, text: raw, type: "Calculation")
            #expect(ExerciseStatement(raw, type: q.type) == nil)
            let anchors = ["(a) Count", "(b) Find", "(c) Repeat", "(d) Compare"]
            let result = try #require(ExerciseLayout(partStarts: anchors, mathSpans: ["t² + 4"]).project(q))
            #expect(result.stem == "A box has 11 tokens.")
            #expect(result.prompts == ["Count the blue ones.", #"Find \(t^{2} + 4\) today."#, "Repeat twice.", "Compare with (a) and explain."])
            for bad in [[], Array(anchors.prefix(2)), anchors + ["(a) and"], ["(a) Count", "(b) Alter"], anchors.reversed().map { $0 }] {
                #expect(ExerciseLayout(partStarts: bad, mathSpans: []).project(q) == nil)
            }
            #expect(ExerciseLayout(partStarts: anchors, mathSpans: ["t² + 7"]).project(q)?.prompts.count == 4)
            #expect(ExerciseLayout(partStarts: anchors, mathSpans: []).project(.init(page: 1, text: raw, type: "Multiple choice")) == nil)
        }
        let model = ExerciseLayout(partStarts: ["(a) Find", "(b) Use"], mathSpans: [])
        let variable = PracticeFile.Question(page: 1, text: "Start here. (a) Find x. (b) Use it.", type: "Task")
        #expect(model.project(variable)?.prompts == ["Find x.", "Use it."])
        let literal = #"Use \(f(x)=x^2\). Pay $8 on 12/04/2025."#
        #expect(ExerciseLayout(partStarts: [], mathSpans: []).project(.init(page: 1, text: literal, type: "Task"))?.prompts == [literal])
    }
}

extension ExerciseStatementTests {
    @Test func groundedInlineMathPairs() throws {
        let json = #"""
        {"partStarts":["(a) Set","(b) Compare","(c) See"],"mathSpans":[
          {"source":"R(−4,6)","latex":"\\(R(-4,6)\\)"},
          {"source":"±3","latex":"\\(\\pm 7\\)"},
          {"source":"g′ₓ(R)","latex":"\\(\\href{bad}{1}\\)"},
          {"source":"w = g(u,v)","latex":"\\(w=g(u,v)\\)"}, null]}
        """#
        let layout = try JSONDecoder().decode(ExerciseLayout.self, from: Data(json.utf8))
        #expect(layout.mathSpans == ["R(−4,6)", "w = g(u,v)"])
        let raw = "At R(−4,6):\n(a) Set w = g(u,v). (b) Compare g′ₓ(R) with ±3.\n(c) See (a) and comment."
        let source = PracticeFile.Question(page: 2, text: raw, type: "Calculation")
        let parts = try #require(layout.project(source))
        #expect(parts.stem == #"At \(R(-4, 6)\):"#)
        #expect(parts.prompts.map(PracticeEquation.display) == [
            #"Set \(w = g(u, v)\)."#, #"Compare \(g'_{x}(R)\) with \(\pm 3\)."#, "See (a) and comment."
        ])
        #expect(source.text == raw)
        #expect(try JSONDecoder().decode(ExerciseLayout.self, from: JSONEncoder().encode(layout)) == layout)
    }
}
