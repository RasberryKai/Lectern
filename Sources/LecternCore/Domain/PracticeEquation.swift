import Foundation

/// Display only. Consume complete arithmetic clauses only. Never substitute inside words or TeX.
package enum PracticeEquation {
    package static func display(_ text: String) -> String {
        guard text.contains(where: { "=<>≤≥≠^/+−-(".contains($0) || powers[$0] != nil || greek[$0] != nil })
                || ["ln ", "log ", "sin ", "cos ", "tan ", "exp "].contains(where: text.contains) else { return text }
        // A single currency prefix can otherwise hide every subsequent line as unmatched math.
        // Preserve UTF-16 offsets and keep display-math pairs intact.
        let scan = text.replacingOccurrences(of: #"(?m)(?<!\$)\$(?=\d[\d,.]*[ \t]*$)"#,
                                             with: " ", options: .regularExpression)
        let protected = FlashcardMathAnalyzer.analyze(scan)
        let result = NSMutableString(string: text)
        let lines = text.matches(of: /[^\r\n]+/)
        for line in lines.reversed() {
            guard line.output.utf16.count <= 512, !line.output.contains("://") else { continue }
            // Keep labels, connective prose and punctuation outside the math spans.
            let separators = line.output.matches(of: clauseBoundary)
            var end = line.range.upperBound
            let boundaries = [line.range.lowerBound..<line.range.lowerBound] + separators.map(\.range)
            for start in boundaries.reversed() {
                let clause = text[start.upperBound..<end]
                defer { end = start.lowerBound }
                guard let first = clause.firstIndex(where: { !$0.isWhitespace }),
                      let last = clause.lastIndex(where: { !$0.isWhitespace }) else { continue }
                let range = NSRange(first...last, in: text)
                guard !protected.contains(where: { $0.rangeUTF16.overlaps(range.location..<NSMaxRange(range)) }),
                      let tex = typeset(String(text[first...last])) else { continue }
                result.replaceCharacters(in: range, with: tex)
            }
        }
        return result as String
    }

    private static var clauseBoundary: Regex<Substring> { #/
        (?:^|[,:;]\s+|\s+)(?:for|where|if|when|with)\s+
        |[,:;]\s+
        |^(?:Part\s)?[A-Z]?\s?·\s
        |^(?:Find|Calculate|Evaluate|Solve|Simplify|Differentiate|Use|Given|Let)\s+
        |[.?]$
        /# }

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
        let arithmetic = line.contains("=") && line.contains(where: { "+*×−".contains($0) })
        guard arithmetic || line.contains(where: { symbol($0) != nil }),
              line.firstMatch(of: /\b\d{1,4}[-\/]\d{1,2}[-\/]\d{1,4}\b/) == nil else { return nil }
        var reader = Reader(input: Array(line))
        guard var value = reader.sum(depth: 0) else { return nil }
        var relations = 0
        while let op = reader.peek {
            guard let relation = ["=": "=", "<": "<", ">": ">", "≤": "\\le", "≥": "\\ge", "≠": "\\ne"][String(op)]
            else { return nil }
            reader.i += 1
            var token = relation
            if (op == "<" || op == ">"), reader.peek == "=" {
                reader.i += 1
                token = op == "<" ? "\\le" : "\\ge"
            }
            guard let next = reader.sum(depth: 0) else { return nil }
            value += " " + token + " " + next
            relations += 1
        }
        if relations == 0 {
            guard value.contains("^{") || value.contains("\\") || line.contains("+")
                    || line.contains("−") || line.contains(" - ") else { return nil }
            // Don't infer fractions from abbreviations like A/B.
            if line.contains("/"), !line.contains("("), !line.contains("^") { return nil }
        }
        return #"\("# + value + #"\)"#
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
                guard let denominator = factor(depth: depth), denominator != "0" else { return nil }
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
            guard depth < 16, let c = peek else { return nil }
            if c.isASCII && c.isLetter {
                let word = String(input[i...].prefix { $0.isASCII && $0.isLetter })
                if ["ln", "log", "sin", "cos", "tan", "exp"].contains(word) {
                    i += word.count
                    guard peek == "(" || peek?.isWhitespace == true,
                          let argument = factor(depth: depth + 1) else { return nil }
                    return "\\" + word + " " + argument
                }
            }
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
                spaces()
                if peek == "(" {
                    i += 1
                    guard let exponent = sum(depth: depth + 1), peek == ")" else { return nil }
                    i += 1
                    return value + "^{" + exponent + "}"
                }
                let negative = peek == "-" || peek == "−"
                if negative { i += 1 }
                if let n = digits() { value += "^{" + (negative ? "-" : "") + n + "}" }
                else if let c = peek, let name = symbol(c) {
                    i += 1
                    value += "^{" + (negative ? "-" : "") + name + "}"
                } else { return nil }
                if let next = peek, symbol(next) != nil { return nil }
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
