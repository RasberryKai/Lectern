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

    @Test func unchanged() {
        for source in [#"a = \(x^2\)"#, #"$f(t) = t²$"#, "\\[\nk(x) = x²\n\\]",
                       "https://example.org/?a=x²", "f(x) = $3", "Price = €2.20", "A = 12/03/2021",
                       "k(x) = 2025-02-20", "For x = x² read on.", "A = total + cost", "x = u/2v",
                       "y = x/y/z", "x = (a+b)/(c+d", "f(x) = x⁻", "x = x +", "k(v) = x^{2}",
                       "x = 2/3t", "f(x) = 1/0", "x = a^b^c", "Page 1/2", "Q = https://example.org"] {
            #expect(PracticeEquation.display(source) == source)
        }
    }
}
