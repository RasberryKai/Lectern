import Foundation

/// Persist exact source anchors only. Never execute or store model-proposed commands.
public struct ExerciseLayout: Codable, Equatable, Sendable {
    let partStarts: [String]
    let mathSpans: [String]
    var figures: [FigureBox]?

    init(partStarts: [String], mathSpans: [String]) {
        self.partStarts = partStarts
        self.mathSpans = mathSpans
    }

    enum CodingKeys: CodingKey { case partStarts, mathSpans, figures }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.figures) {
            let boxes = try? values.decode([FigureBox].self, forKey: .figures)
            if let boxes, boxes.count <= 27 { figures = boxes.isEmpty ? nil : boxes }
            else { figures = [] } // malformed metadata requests a source fallback only
        }
        partStarts = try values.decode([String].self, forKey: .partStarts)
        // Old layouts store strings. Decode hints independently so a bad expression can't
        // discard a valid set of part boundaries. Only locally reproducible TeX is usable.
        struct Hint: Decodable {
            let source: String?
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let legacy = try? value.decode(String.self) { source = legacy; return }
                struct Pair: Decodable { let source: String; let latex: String }
                guard let pair = try? value.decode(Pair.self), pair.source.count <= 512, pair.latex.count <= 1024,
                      let local = PracticeEquation.typeset(pair.source),
                      local.filter({ !$0.isWhitespace }) == pair.latex.filter({ !$0.isWhitespace })
                else { source = nil; return }
                source = pair.source
            }
        }
        mathSpans = (try? values.decode([Hint].self, forKey: .mathSpans))?.compactMap(\.source) ?? []
    }

    struct Projection {
        let stem: String
        let prompts: [String]
    }

    private static var marker: Regex<Substring> { #/(?:\([A-Za-z]\)|[A-Za-z][.)])(?=\s)/# }
    private static var reference: Regex<Substring> { #/(?i)\b(?:to|from|in|see|using|compare|with|part|parts|and|or|as|of|like|than|between|through|under|above|below)\s+$/# }

    func project(_ question: PracticeFile.Question) -> Projection? {
        let text = question.text
        guard partStarts.count <= 26, partStarts.count != 1 else { return nil }
        let protected = FlashcardMathAnalyzer.analyze(text)
        func available(_ range: Range<String.Index>) -> Bool {
            let ns = NSRange(range, in: text)
            return !protected.contains { $0.rangeUTF16.overlaps(ns.location..<NSMaxRange(ns)) }
        }
        // A sentence ending in a variable ("Find x.") isn't a label in an (a)…(b) list.
        let candidates = text.matches(of: Self.marker).filter {
            (text[..<$0.range.lowerBound].last?.isWhitespace ?? true) && available($0.range)
        }
        let style = partStarts.first ?? (candidates.contains { $0.output == "(a)" } ? "(a)" : "a.")
        let markers = candidates.filter {
            if style.hasPrefix("(") { return $0.output.hasPrefix("(") }
            return !$0.output.hasPrefix("(") && $0.output.last == style.dropFirst().first
        }
        let choice = ["choice", "multiple select", "mcq"].contains(where: question.type.lowercased().contains)
        if partStarts.isEmpty, !choice, markers.count >= 2,
           markers.prefix(2).map({ $0.output.first(where: \.isLetter)?.lowercased() }) == ["a", "b"],
           !text[..<markers[0].range.lowerBound].suffix(48).contains(Self.reference) { return nil }
        var labels = [Range<String.Index>]()
        if !partStarts.isEmpty {
            guard !choice else { return nil }
            for marker in markers {
                let before = text[..<marker.range.lowerBound]
                let isReference = before.suffix(48).contains(Self.reference)
                let expected = partStarts.dropFirst(labels.count).first
                let selected = expected.map { anchor in
                    anchor.count > marker.output.count + 1 && anchor.count <= 256 &&
                    text[marker.range.lowerBound...].hasPrefix(anchor) &&
                    text.ranges(of: anchor).count == 1
                } ?? false
                if !selected {
                    guard isReference else { return nil }
                    continue
                }
                guard !isReference, labels.count < 26,
                      marker.output.first(where: \.isLetter)?.lowercased() == String("abcdefghijklmnopqrstuvwxyz".dropFirst(labels.count).prefix(1))
                else { return nil }
                labels.append(marker.range)
            }
            guard labels.count == partStarts.count, let first = labels.first,
                  text[..<first.lowerBound].firstMatch(of: /(?i)\b(choose one|select one|select all|which of|pick one)\b/) == nil
            else { return nil }
        }

        // Ignore invalid hints independently of structure. Skip partial tokens. Only the local arithmetic grammar
        // can emit new TeX. Leave unsupported expressions and existing delimiters untouched.
        var math = [(Range<String.Index>, String)]()
        var seen = Set<String>()
        for span in mathSpans.prefix(128) {
            guard !span.isEmpty, span.count <= 512, seen.insert(span).inserted else { continue }
            guard let display = PracticeEquation.typeset(span) else { continue }
            for range in text.ranges(of: span).prefix(128) {
                guard math.count < 128, available(range), !labels.contains(where: { $0.overlaps(range) }),
                      !math.contains(where: { $0.0.overlaps(range) }) else { continue }
                let left = text[..<range.lowerBound].last
                let right = text[range.upperBound...].first
                guard left.map({ $0.isWhitespace || "([,:;".contains($0) }) ?? true,
                      right.map({ $0.isWhitespace || ")],:;.?!".contains($0) }) ?? true else { continue }
                math.append((range, display))
            }
        }
        math.sort { $0.0.lowerBound < $1.0.lowerBound }
        func slice(_ range: Range<String.Index>) -> String {
            var result = ""
            var cursor = range.lowerBound
            for (span, display) in math where range.contains(span.lowerBound) {
                result += text[cursor..<span.lowerBound] + display
                cursor = span.upperBound
            }
            result += text[cursor..<range.upperBound]
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = labels.first else {
            return Projection(stem: "", prompts: [ExerciseStatement.equation(slice(text.startIndex..<text.endIndex))])
        }
        let prompts = zip(labels, labels.dropFirst().map(\.lowerBound) + [text.endIndex]).map {
            slice($0.upperBound..<$1)
        }
        guard !prompts.contains("") else { return nil }
        return Projection(stem: ExerciseStatement.scriptedSymbols(slice(text.startIndex..<first.lowerBound)),
                          prompts: prompts.map(ExerciseStatement.equation))
    }
}
