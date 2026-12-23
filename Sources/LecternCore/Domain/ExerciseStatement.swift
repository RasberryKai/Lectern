import Foundation

/// Display projection only. Keep indexed text and citation offsets intact.
struct ExerciseStatement {
    let stem: String
    let prompts: [String]

    init?(_ text: String, type: String) {
        guard !["choice", "multiple select", "mcq"].contains(where: type.lowercased().contains),
              let pattern = try? NSRegularExpression(pattern: #"(?<!\S)\(([a-zA-Z])\)(?=\s)"#) else { return nil }
        let math = FlashcardMathAnalyzer.analyze(text)
        let source = text as NSString
        let markers = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).filter { marker in
            !math.contains { $0.rangeUTF16.contains(marker.range.location) }
        }
        guard markers.count >= 2, let first = markers.first else { return nil }
        let prefix = source.substring(to: first.range.location)
        let stem = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty, stem.hasSuffix(":") || prefix.trimmingCharacters(in: .whitespaces).hasSuffix("\n"),
              stem.range(of: #"(?i)\b(choose|select|which of|pick one)\b"#, options: .regularExpression) == nil else { return nil }
        var parts = [String]()
        for (i, marker) in markers.enumerated() {
            guard source.substring(with: marker.range(at: 1)).lowercased() == String("abcdefghijklmnopqrstuvwxyz".dropFirst(i).prefix(1))
            else { return nil }
            let start = NSMaxRange(marker.range)
            let end = i + 1 < markers.count ? markers[i + 1].range.location : source.length
            let body = source.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            parts.append(Self.equation(body))
        }
        self.stem = Self.scriptedSymbols(stem)
        prompts = parts
    }

    // Only whole, simple assignments. No free-form TeX commands or prose substitution.
    static func equation(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let factor = #"(?:ln\s+[a-zA-Z]|[a-zA-Z](?:\^(?:[a-zA-Z]|[0-9]+|\([+-]?[0-9]*[a-zA-Z]{1,2}\)))?)"#
        let pattern = #"^[a-zA-Z](?:\([a-zA-Z]\))?\s*=\s*"# + factor + #"(?:\s+"# + factor + #"){0,3}$"#
        guard value.contains("^") || value.contains("ln "),
              value.range(of: pattern, options: .regularExpression) != nil else { return text }
        let tex = value.replacingOccurrences(of: #"\^\(([^)]+)\)"#, with: "^{$1}", options: .regularExpression)
            .replacingOccurrences(of: #"\^([a-zA-Z]|[0-9]+)"#, with: "^{$1}", options: .regularExpression)
            .replacingOccurrences(of: "ln ", with: #"\ln "#)
        return #"\("# + tex + #"\)"#
    }

    private static func scriptedSymbols(_ text: String) -> String {
        guard !text.contains("\\"), !text.contains("$") else { return text }
        let subs = Array("ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ₀₁₂₃₄₅₆₇₈₉")
        let supers = Array("ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻ⁰¹²³⁴⁵⁶⁷⁸⁹")
        let sub = Dictionary(uniqueKeysWithValues: zip(subs, "aehijklmnoprstuvx0123456789"))
        let sup = Dictionary(uniqueKeysWithValues: zip(supers, "abcdefghijklmnoprstuvwxyz0123456789"))
        let symbols = ["ε": "varepsilon", "η": "eta", "σ": "sigma", "α": "alpha", "β": "beta"]
        return text.replacing(/([εησαβ])([ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ₀-₉])([ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖʳˢᵗᵘᵛʷˣʸᶻ⁰¹²³⁴⁵⁶⁷⁸⁹])/) { match in
            guard let symbol = symbols[String(match.1)], let x = sub[Character(String(match.2))],
                  let y = sup[Character(String(match.3))] else { return String(match.0) }
            return "\\(\\" + symbol + "_{\(x)}^{\(y)}\\)"
        }
    }
}
