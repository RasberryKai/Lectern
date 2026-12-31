import Foundation

/// Display only. Consume complete arithmetic clauses only. Never substitute inside words or TeX.
package enum PracticeEquation {
    package static func display(_ text: String) -> String {
        presentation(text, feedback: false)
    }

    package static func presentation(_ text: String, feedback: Bool) -> String {
        guard text.contains(where: { "=<>≤≥≠^/+−-(±√′'_".contains($0) || powers[$0] != nil || subs[$0] != nil || greek[$0] != nil })
                || functions.contains(where: { text.contains($0 + " ") }) else { return text }
        let protected = protectedSpans(text)
        var result = ""
        var cursor = text.startIndex
        for span in protected {
            guard let range = Range(NSRange(span.rangeUTF16), in: text) else { continue }
            result += plain(text[cursor..<range.lowerBound], feedback: feedback) + text[range]
            cursor = range.upperBound
        }
        return result + plain(text[cursor...], feedback: feedback)
    }

    private static func protectedSpans(_ text: String) -> [MathSourceSpan] {
        // Mask price prefixes without changing UTF-16 offsets or hiding later formulas.
        let scan = text.replacingOccurrences(of: #"(?<!\$)\$(?=\d[\d,.]*(?:[ \t\r\n]|$))"#,
                                             with: " ", options: .regularExpression)
        return FlashcardMathAnalyzer.analyze(scan)
    }

    private static let functions = ["ln", "log", "sin", "cos", "tan", "exp", "sqrt"]
    private static let subs = Dictionary(uniqueKeysWithValues: zip("ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ₀₁₂₃₄₅₆₇₈₉", "aehijklmnoprstuvx0123456789"))

    // A prose boundary can end a formula only outside grouping. In particular,
    // never salvage a plausible substring of a broken equation or a URL.
    private static func plain(_ source: Substring, feedback: Bool) -> String {
        var result = ""
        var start = source.startIndex
        var depth = 0
        func flush(_ end: String.Index) {
            let chunk = source[start..<end]
            guard chunk.utf16.count <= 512, let first = chunk.firstIndex(where: { !$0.isWhitespace }),
                  let last = chunk.lastIndex(where: { !$0.isWhitespace }),
                  let tex = typeset(String(chunk[first...last]), feedback: feedback) else { result += chunk; return }
            result += chunk[..<first] + tex + chunk[chunk.index(after: last)...]
        }
        for token in source.matches(of: #/
            (?m) ^(?:Part\h)?[A-Z]?\h?·\h
            | (?:https?://|www\.)\S+ | \x60[^\x60\n]*\x60 | [A-Za-z]{2,} | \R
            | [(),:;?!] | \.(?!\d)
            /#) {
            let word = token.output
            if word == "(" { depth += 1; continue }
            if word == ")" { depth = max(0, depth - 1); continue }
            if word.first?.isNewline == true { depth = 0 }
            guard depth == 0, !functions.contains(String(word)) else { continue }
            // Keep a possible coefficient/product such as 3ab together for the grammar below.
            if feedback, word.count == 2, word.allSatisfy({ $0.isASCII && $0.isLowercase }),
               source[..<token.range.lowerBound].last?.isNumber == true { continue }
            flush(token.range.lowerBound)
            result += word
            start = token.range.upperBound
        }
        flush(source.endIndex)
        return result
    }

    // An unmatched price prefix is not evidence of damaged math. Do remove valid
    // delimited expressions before checking the remaining literal notation.
    package static func needsSource(_ text: String) -> Bool {
        let shown = display(text)
        if shown.contains("�") || shown.contains("□") { return true }
        let remainder = NSMutableString(string: shown)
        for span in protectedSpans(shown).reversed() {
            if span.kind == .unmatchedDelimiter { return true }
            if span.kind != .currencyOrProse && span.kind != .unmatchedDollar {
                remainder.replaceCharacters(in: NSRange(span.rangeUTF16), with: " ")
            }
        }
        return (remainder as String).contains(/√|[⁻⁺′]|\^|\\(?:frac|sqrt|ln)\b/)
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

    static func typeset(_ line: String, feedback: Bool = false) -> String? {
        let arithmetic = line.contains("=") && line.contains(where: { "+*×−".contains($0) })
        guard arithmetic || line.contains("±") || line.contains("√") || line.contains(where: { symbol($0) != nil }),
              line.firstMatch(of: /\b\d{1,4}[-\/]\d{1,2}[-\/]\d{1,4}\b/) == nil else { return nil }
        // Only infer adjacent factors when both letters also occur independently in this equation.
        // Leave units, prose, source material and learner evidence untouched.
        var factors = Set<Character>()
        if feedback && line.contains("=") {
            for word in line.split(whereSeparator: { !$0.isLetter }) where word.count == 1 {
                if let letter = word.first { factors.insert(letter) }
            }
        }
        var reader = Reader(input: Array(line), factors: factors)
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
                    || line.contains("−") || line.contains(" - ") || value.contains("_{")
                    || value.contains("'") || line.contains(/^[a-zA-Z]\(/) else { return nil }
            // Don't infer fractions from abbreviations like A/B.
            if line.contains("/"), !line.contains("("), !line.contains("^") { return nil }
        }
        return #"\("# + value + #"\)"#
    }

    /// Small arithmetic grammar. No arbitrary commands, prose tokens or guessed slash precedence.
    private struct Reader {
        let input: [Character]
        let factors: Set<Character>
        var i = 0
        var exponentDepth = 0
        var peek: Character? { i < input.count ? input[i] : nil }

        mutating func spaces() {
            while peek?.isWhitespace == true { i += 1 }
        }

        mutating func sum(depth: Int) -> String? {
            guard depth < 16 else { return nil }
            spaces()
            var value = ""
            if let sign = peek, "+-−±".contains(sign) {
                value = sign == "±" ? "\\pm " : sign == "+" ? "+" : "-"
                i += 1
            }
            guard let first = product(depth: depth) else { return nil }
            value += first
            while let op = peek, "+-−±".contains(op) {
                i += 1
                guard let next = product(depth: depth) else { return nil }
                value += (op == "±" ? " \\pm " : op == "+" ? " + " : " - ") + next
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
            while let c = peek, c == "(" || c == "√" || symbol(c) != nil || "*·×".contains(c) {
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
                if functions.contains(word) && word != "sqrt" {
                    i += word.count
                    guard peek == "(" || peek?.isWhitespace == true,
                          let argument = factor(depth: depth + 1) else { return nil }
                    return "\\" + word + " " + argument
                }
            }
            var value: String
            if c == "√" || input[i...].starts(with: "sqrt") {
                i += c == "√" ? 1 : 4
                spaces()
                guard peek == "(" else { return nil }
                i += 1
                guard let radicand = sum(depth: depth + 1), peek == ")" else { return nil }
                i += 1
                value = "\\sqrt{" + radicand + "}"
            } else if c == "(" {
                i += 1
                guard var inner = sum(depth: depth + 1) else { return nil }
                while peek == "," {
                    i += 1
                    guard let next = sum(depth: depth + 1) else { return nil }
                    inner += ", " + next
                }
                guard peek == ")" else { return nil }
                i += 1
                value = "(" + inner + ")"
            } else if let name = symbol(c) {
                value = name
                i += 1
                // Reject words. A Greek coefficient may be adjacent to a Latin variable.
                if c.isASCII, let next = peek, next.isASCII && next.isLetter {
                    guard exponentDepth > 0 || (factors.contains(c) && factors.contains(next)),
                          c.isLowercase, next.isLowercase,
                          input[i...].prefix(while: { $0.isASCII && $0.isLetter }).count == 1 else { return nil }
                }
                while peek == "′" || peek == "'" {
                    value += "'"
                    i += 1
                    if let following = peek, following.isASCII && following.isLetter { return nil }
                }
                if let key = peek, subs[key] != nil {
                    var index = ""
                    while let key = peek, let letter = subs[key] { index.append(letter); i += 1 }
                    value += "_{" + index + "}"
                } else if peek == "_" {
                    i += 1
                    guard let key = peek, key.isASCII, key.isLetter || key.isNumber else { return nil }
                    value += "_{" + String(key) + "}"
                    i += 1
                    if let next = peek, next.isNumber || next.isLetter { return nil }
                }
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
                    exponentDepth += 1
                    defer { exponentDepth -= 1 }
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
