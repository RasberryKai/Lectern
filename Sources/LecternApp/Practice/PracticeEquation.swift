import Foundation
import LecternCore

/// Display only. Consume a whole equation line or leave the original line intact.
enum PracticeEquation {
    static func display(_ text: String) -> String {
        guard text.contains("=") || text.contains("/") else { return text }
        // A single currency prefix can otherwise hide every subsequent line as unmatched math.
        // Preserve UTF-16 offsets and keep display-math pairs intact.
        let scan = text.replacingOccurrences(of: #"(?m)(?<!\$)\$(?=\d[\d,.]*[ \t]*$)"#,
                                             with: " ", options: .regularExpression)
        let protected = FlashcardMathAnalyzer.analyze(scan)
        let result = NSMutableString(string: text)
        let lines = text.matches(of: /[^\r\n]+/)
        for line in lines.reversed() {
            let range = NSRange(line.range, in: text)
            guard range.length <= 512, !protected.contains(where: { $0.rangeUTF16.overlaps(range.location..<NSMaxRange(range)) }),
                  let tex = typeset(String(line.output)) else { continue }
            result.replaceCharacters(in: range, with: tex)
        }
        return result as String
    }

    private static let greek = Dictionary(uniqueKeysWithValues: zip(
        "αβγδεζηθικλμνξοπρστυφχψωΓΔΘΛΞΠΣΥΦΨΩ",
        "alpha beta gamma delta varepsilon zeta eta theta iota kappa lambda mu nu xi o pi rho sigma tau upsilon phi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega".split(separator: " ").map(String.init)
    ))
    private static let powers = Dictionary(uniqueKeysWithValues: zip("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789"))

    private static func symbol(_ c: Character) -> String? {
        if let name = greek[c] { return name == "o" ? name : "\\" + name + " " }
        return c.isASCII && c.isLetter ? String(c) : nil
    }

    private static func typeset(_ line: String) -> String? {
        let sides = line.split(separator: "=", omittingEmptySubsequences: false)
        if sides.count == 1 {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.first == "(", value.last == ")", value.contains(where: { symbol($0) != nil }),
                  value.range(of: #"\)\s*/\s*\("#, options: .regularExpression) != nil else { return nil }
            var reader = Reader(input: Array(value))
            guard let fraction = reader.product(depth: 0), reader.peek == nil, fraction.hasPrefix(#"\frac{"#) else { return nil }
            return #"\("# + fraction + #"\)"#
        }
        guard sides.count == 2 else { return nil }
        let lhs = Array(sides[0].filter { !$0.isWhitespace })
        guard let first = lhs.first, var left = symbol(first) else { return nil }
        if lhs.count == 4, lhs[1] == "(", lhs[3] == ")", let variable = symbol(lhs[2]) {
            left += "(" + variable + ")"
        } else if lhs.count != 1 { return nil }
        let right = sides[1].trimmingCharacters(in: .whitespaces)
        guard right.contains(where: { symbol($0) != nil }),
              lhs.count == 4 || right.contains(where: { "+−-*/·×^(".contains($0) || powers[$0] != nil || greek[$0] != nil })
        else { return nil }
        var reader = Reader(input: Array(right))
        guard let value = reader.sum(depth: 0), reader.peek == nil else { return nil }
        return #"\("# + left + " = " + value + #"\)"#
    }

    /// Small arithmetic grammar. No arbitrary commands, prose tokens or guessed slash precedence.
    private struct Reader {
        let input: [Character]
        var i = 0
        var peek: Character? { i < input.count ? input[i] : nil }

        mutating func spaces() {
            while peek?.isWhitespace == true { i += 1 }
        }

        mutating func sum(depth: Int) -> String? {
            guard depth < 16 else { return nil }
            spaces()
            var value = ""
            if let sign = peek, "+-−".contains(sign) {
                value = sign == "+" ? "+" : "-"
                i += 1
            }
            guard let first = product(depth: depth) else { return nil }
            value += first
            while let op = peek, "+-−".contains(op) {
                i += 1
                guard let next = product(depth: depth) else { return nil }
                value += (op == "+" ? " + " : " - ") + next
            }
            return value
        }

        mutating func product(depth: Int) -> String? {
            guard var value = factor(depth: depth) else { return nil }
            spaces()
            if peek == "/" {
                i += 1
                guard let denominator = factor(depth: depth) else { return nil }
                spaces()
                func ungroup(_ s: String) -> String {
                    s.first == "(" && s.last == ")" ? String(s.dropFirst().dropLast()) : s
                }
                return "\\frac{" + ungroup(value) + "}{" + ungroup(denominator) + "}"
            }
            while let c = peek, c == "(" || symbol(c) != nil || "*·×".contains(c) {
                let explicit = "*·×".contains(c)
                if explicit { i += 1 }
                guard let next = factor(depth: depth) else { return nil }
                value += (explicit ? (c == "×" ? "\\times " : "\\cdot ") : "") + next
                spaces()
            }
            return value
        }

        mutating func factor(depth: Int) -> String? {
            spaces()
            guard let c = peek else { return nil }
            var value: String
            if c == "(" {
                i += 1
                guard let inner = sum(depth: depth + 1), peek == ")" else { return nil }
                i += 1
                value = "(" + inner + ")"
            } else if let name = symbol(c) {
                value = name
                i += 1
                // Reject words. A Greek coefficient may be adjacent to a Latin variable.
                if c.isASCII, let next = peek, next.isASCII && next.isLetter { return nil }
            } else {
                guard let n = digits() else { return nil }
                value = n
                if peek == "." {
                    i += 1
                    guard let decimals = digits() else { return nil }
                    value += "." + decimals
                }
            }
            if let p = peek, powers[p] != nil || p == "⁻" || p == "⁺" {
                let sign = p == "⁻" ? "-" : p == "⁺" ? "+" : ""
                if !sign.isEmpty { i += 1 }
                var exponent = ""
                while let digit = peek, let n = powers[digit] { exponent.append(n); i += 1 }
                guard !exponent.isEmpty else { return nil }
                value += "^{" + sign + exponent + "}"
            } else if peek == "^" {
                i += 1
                let negative = peek == "-" || peek == "−"
                if negative { i += 1 }
                if let n = digits() { value += "^{" + (negative ? "-" : "") + n + "}" }
                else if let c = peek, let name = symbol(c) {
                    i += 1
                    value += "^{" + (negative ? "-" : "") + name + "}"
                } else { return nil }
            }
            return value
        }

        mutating func digits() -> String? {
            let start = i
            while let c = peek, c.isASCII && c.isNumber { i += 1 }
            return i == start ? nil : String(input[start..<i])
        }
    }
}
