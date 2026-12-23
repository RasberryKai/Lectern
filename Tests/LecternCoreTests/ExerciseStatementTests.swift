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
