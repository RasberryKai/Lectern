import Foundation
import LecternCore
import SwiftUI

/// Display-only inline formatting. Never pass the displayed text to the checker.
enum SolveLabelEmphasis {
    struct Run: Encodable, Equatable {
        let text: String
        let bold: Bool
        let italic: Bool
        /// Drawn in the renderer's highlight colour and weight.
        var highlighted = false
    }

    private static let escapedDollar = try? NSRegularExpression(pattern: #"\\\$"#)

    /// Empty means use the original text verbatim.
    static func runs(_ source: String) -> [Run] {
        guard source.contains("*") || source.contains("_") else { return [] }
        // Keep TeX opaque to Markdown, including backslashes and underscores.
        // Also preserve escaped dollars added by the math preview for currency.
        let math = FlashcardMathAnalyzer.analyze(source).map {
            NSRange(location: $0.rangeUTF16.lowerBound, length: $0.rangeUTF16.count)
        }
        let currency = escapedDollar?.matches(in: source, range: NSRange(source.startIndex..., in: source))
            .map(\.range) ?? []
        let ranges = (math + currency.filter { candidate in
            !math.contains { NSIntersectionRange($0, candidate).length > 0 }
        }).sorted { $0.location > $1.location }

        let protected = NSMutableString(string: source)
        var literals: [(token: String, value: String)] = []
        for (index, range) in ranges.enumerated() {
            var token = "\u{E000}\(index)\u{E001}"
            while source.contains(token) { token += "\u{E001}" }
            literals.append((token, protected.substring(with: range)))
            protected.replaceCharacters(in: range, with: token)
        }

        guard let parsed = try? AttributedString(
            markdown: protected as String,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return [] }
        let allowed: InlinePresentationIntent = [.stronglyEmphasized, .emphasized]
        var result: [Run] = []
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            // Don't silently strip unsupported inline syntax such as links or code.
            guard intent.subtracting(allowed).isEmpty, run.link == nil,
                  run.imageURL == nil else { return [] }
            var value = String(parsed[run.range].characters)
            for literal in literals { value = value.replacingOccurrences(of: literal.token, with: literal.value) }
            result.append(.init(text: value, bold: intent.contains(.stronglyEmphasized),
                                italic: intent.contains(.emphasized)))
        }
        return result.contains { $0.bold || $0.italic } ? result : []
    }

    static func nativeText(_ source: String) -> Text {
        let runs = runs(source)
        guard !runs.isEmpty else { return Text(verbatim: source) }
        var result = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            var style: InlinePresentationIntent = []
            if run.bold { style.insert(.stronglyEmphasized) }
            if run.italic { style.insert(.emphasized) }
            piece.inlinePresentationIntent = style
            result += piece
        }
        return Text(result)
    }
}
