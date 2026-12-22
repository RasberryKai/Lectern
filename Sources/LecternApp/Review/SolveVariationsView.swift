import LecternCore
import SwiftUI

// MARK: - Review sidebar

/// The Variations tab in Review: how full the pool is, one row per variation, Prepare and Remove.
struct ReviewVariationsPane: View {
    let model: LectureWindowModel
    let card: Card
    let solve: SolveCard
    @State private var showRequest = false

    var body: some View {
        let seen = model.app.studyCatalog.decks.first { $0.id == model.ref.moduleID }?.seenSolveCases[card.id] ?? []
        SidebarScrollContent {
            VStack(alignment: .leading, spacing: 12) {
                if model.answerHidden {
                    HiddenVariations()
                } else {
                    if card.verdict == .good {
                        SolveVariationsList(
                            solve: solve, seen: seen, testMode: model.testMode,
                            remove: model.readOnly ? nil : { (id: UUID) in Task { await model.retireSolveCase(id) } },
                            refill: VariationRefill(running: model.isRefillingSolveCases, error: model.solveRefillError,
                                                    action: model.readOnly ? nil : { model.refillSolveCases() })
                        )
                    } else {
                        NotGoodYetVariations()
                    }
                    Button("Request a change…") { showRequest = true }
                        .buttonStyle(QuietButtonStyle(size: .sm))
                        .disabled(model.readOnly || card.proposal?.state == .pending)
                }
            }
        }
        .sheet(isPresented: $showRequest) {
            SolveRevisionRequest(addsCard: false) { feedback in
                Task { await model.requestSolveRevision(feedback) }
            }
        }
    }
}

struct VariationRefill {
    let running: Bool
    let error: String?
    /// nil when the lecture is read-only.
    let action: (() -> Void)?
}

// MARK: - The list (Review and Study)

struct SolveVariationsList: View {
    let solve: SolveCard
    let seen: Set<UUID>
    var testMode = false
    var remove: ((UUID) -> Void)?
    /// nil in Study, which only shows the pool.
    var refill: VariationRefill?

    @State private var openID: UUID?
    @State private var confirmingID: UUID?
    @State private var shownKeys: Set<UUID> = []

    var body: some View {
        if solve.draft.reusesSample {
            VariationBlock {
                VariationSlot(marker: VariationSquare(state: .ready)) {
                    Text("This card has no variations. Study shuffles the starting order each time.")
                        .foregroundStyle(Theme.quiet)
                }
            }
        } else {
            let cases = solve.activeCases
            let ready = cases.count { !seen.contains($0.id) && $0.content.checkedContent != nil }
            let missing = max(0, SolveCard.poolTarget - ready)
            let running = refill?.running == true
            VStack(alignment: .leading, spacing: 12) {
                VariationPoolLine(ready: ready, seen: cases.count - ready, preparing: running)
                VariationBlock {
                    ForEach(Array(cases.enumerated()), id: \.element.id) { index, exercise in
                        if index > 0 { VariationDivider() }
                        row(exercise, number: index + 1)
                    }
                    if let refill, missing > 0, running || refill.error != nil || refill.action != nil {
                        if !cases.isEmpty { VariationDivider() }
                        slot(refill, missing: missing)
                    }
                }
            }
        }
    }

    private func row(_ exercise: SolveCase, number: Int) -> some View {
        let id = exercise.id
        return VariationRow(
            exercise: exercise, sample: solve.draft.sample, seen: seen.contains(id), isOpen: openID == id,
            showsKey: !testMode || shownKeys.contains(id), confirming: confirmingID == id,
            toggle: {
                openID = openID == id ? nil : id
                confirmingID = nil
            },
            showKey: { shownKeys.insert(id) },
            askRemove: remove == nil ? nil : { confirmingID = id },
            confirmRemove: {
                confirmingID = nil
                openID = nil
                remove?(id)
            },
            keep: { confirmingID = nil }
        )
    }

    @ViewBuilder private func slot(_ refill: VariationRefill, missing: Int) -> some View {
        if refill.running {
            VariationSlot(marker: VariationLoadingMark()) {
                Text("Preparing \(missing) more · each is checked by a second solve").foregroundStyle(Theme.quiet)
            }
        } else if let error = refill.error {
            VariationSlot(marker: Circle().fill(Theme.amber).frame(width: 6, height: 6)) {
                HStack(spacing: 8) {
                    Text("Couldn't prepare \(missing) more. \(error)").foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let action = refill.action {
                        Button("Retry", action: action).buttonStyle(SecondaryButtonStyle(size: .sm))
                    }
                }
            }
        } else if let action = refill.action {
            VariationSlot(marker: VariationSquare(state: .empty)) {
                HStack(spacing: 8) {
                    Text("Room for \(missing) more").foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Prepare \(missing) more", action: action).buttonStyle(SecondaryButtonStyle(size: .sm))
                }
            }
        }
    }
}

// MARK: - Row

private struct VariationRow: View {
    let exercise: SolveCase
    let sample: SolveCaseContent
    let seen: Bool
    let isOpen: Bool
    let showsKey: Bool
    let confirming: Bool
    let toggle: () -> Void
    let showKey: () -> Void
    let askRemove: (() -> Void)?
    let confirmRemove: () -> Void
    let keep: () -> Void
    @State private var hovering = false

    var body: some View {
        let content = exercise.content.checkedContent ?? exercise.content
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 10) {
                    VariationSquare(state: seen ? .seen : .ready).padding(.top, 5)
                    prompt(content).frame(maxWidth: .infinity, alignment: .leading)
                    Text(tag(content))
                        .font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1)
                        .padding(.top, 1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                        .padding(.top, 3)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(VariationRowButtonStyle(hovering: hovering))
            .onHover { hovering = $0 }
            .accessibilityLabel(Text(VariationText.preview(content.prompt)))
            .accessibilityValue(seen ? "Seen in Study" : "Not seen yet")
            .accessibilityHint(isOpen ? "Hides the key" : "Shows the key")
            .accessibilityAddTraits(isOpen ? .isSelected : [])

            if isOpen {
                VStack(alignment: .leading, spacing: 9) {
                    if showsKey {
                        ForEach(Array(content.fields.enumerated()), id: \.offset) { _, field in
                            key(field, labelled: content.fields.count > 1)
                        }
                        if !content.explanation.isEmpty {
                            ChatMarkdownView(text: content.explanation, textSize: 12) { _ in }
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("Answer it in your head first.").foregroundStyle(Theme.faint)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Show key", action: showKey).buttonStyle(SecondaryButtonStyle(size: .sm))
                        }
                    }
                    footer
                }
                .font(.system(size: 12.5))
                .padding(.leading, 30).padding(.trailing, 12).padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder private func prompt(_ content: SolveCaseContent) -> some View {
        let changes = VariationText.changes(content.prompt, against: sample.prompt)
        let dimmed = seen && !isOpen
        let lineLimit = isOpen ? 8 : 2
        if changes.contains(where: \.token.isMath) {
            ClampedMathText(runs: VariationText.mathRuns(changes), size: 12.5, lineHeight: 17,
                            ink: dimmed ? Theme.faint : Theme.quiet, highlight: dimmed ? Theme.faint : Theme.ink,
                            highlightWeight: dimmed ? 500 : 600, lineLimit: lineLimit)
        } else {
            Text(VariationText.highlighted(changes, seen: dimmed))
                .font(.system(size: 12.5))
                .lineSpacing(2)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tag(_ content: SolveCaseContent) -> String {
        if seen { return "Seen" }
        guard showsKey, content.fields.count == 1, let field = content.fields.first, field.input != nil else { return "" }
        // The narrow tag can't typeset a formula. The opened row shows it.
        let key = VariationText.key(field)
        return VariationText.containsMath(key) ? "" : key
    }

    private func key(_ field: SolveField, labelled: Bool) -> some View {
        let key = VariationText.key(field)
        return VStack(alignment: .leading, spacing: 4) {
            if labelled {
                RenderedCardText(text: field.prompt, size: 11.5, emphasized: true, style: .label(Theme.quiet), inlineEmphasis: true)
            }
            HStack(spacing: 8) {
                if VariationText.containsMath(key) {
                    RenderedCardText(text: key, size: 12.5, emphasized: false, style: .label(Theme.ink), inlineEmphasis: true)
                } else {
                    Text(key).monospacedDigit().foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let instructions = field.input?.instructions, !instructions.isEmpty {
                    Text(instructions).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.good))
        }
    }

    @ViewBuilder private var footer: some View {
        if confirming {
            HStack(spacing: 6) {
                Text("Remove this variation? Study keeps its history.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Remove", action: confirmRemove).buttonStyle(SecondaryButtonStyle(foreground: Theme.bad, size: .sm))
                Button("Keep", action: keep).buttonStyle(QuietButtonStyle(size: .sm))
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
        } else {
            HStack {
                Text(seen ? "Seen in Study" : "Not seen yet").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                Spacer()
                if let askRemove {
                    Button("Remove", action: askRemove).buttonStyle(QuietButtonStyle(color: Theme.bad, size: .sm))
                }
            }
            .frame(minHeight: 24)
        }
    }
}

// MARK: - States without a list

private struct HiddenVariations: View {
    private static let widths: [CGFloat] = [240, 200, 220]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: Radius.s).fill(Theme.border).frame(width: 84, height: 7)
                VariationSquares(ready: 3, preparing: false)
            }
            VariationBlock {
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 { VariationDivider() }
                    HStack(spacing: 10) {
                        VariationSquare(state: .ready)
                        RoundedRectangle(cornerRadius: Radius.s).fill(Theme.border)
                            .frame(width: Self.widths[index], height: 7)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 14)
                }
            }
        }
        .blur(radius: 5)
        .opacity(0.7)
        .accessibilityHidden(true)
        .overlay {
            HStack(spacing: 8) {
                Text("Show the answer to see variations")
                ShortcutKey(text: "Space")
            }
            .font(Theme.small.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
            .shadow(color: Theme.shadow.opacity(0.08), radius: 7, y: 3)
        }
    }
}

private struct NotGoodYetVariations: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("No variations yet").font(.system(size: 12.5, weight: .semibold))
                VariationSquares(ready: 0, preparing: false)
            }
            VariationBlock {
                VariationSlot(marker: VariationSquare(state: .empty)) {
                    HStack(spacing: 5) {
                        Text("Mark this card Good")
                        ShortcutKey(text: "1")
                        Text("to get variations.")
                    }
                    .foregroundStyle(Theme.faint)
                }
            }
        }
    }
}

// MARK: - Pieces

private struct VariationPoolLine: View {
    let ready: Int
    let seen: Int
    let preparing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(ready) of \(SolveCard.poolTarget) ready").font(.system(size: 12.5, weight: .semibold))
            VariationSquares(ready: ready, preparing: preparing)
            Spacer(minLength: 0)
            if seen > 0 { Text("\(seen) seen").font(.system(size: 12.5)).foregroundStyle(Theme.faint) }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

private struct VariationSquares: View {
    let ready: Int
    let preparing: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<SolveCard.poolTarget, id: \.self) { index in
                VariationSquare(state: index < ready ? .ready : preparing ? .preparing : .empty)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct VariationSquare: View {
    enum Kind { case ready, seen, empty, preparing }
    let state: Kind

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 1.5)
        Group {
            switch state {
            case .ready: shape.fill(Theme.ink)
            case .seen: shape.strokeBorder(Theme.faint, lineWidth: 1.5)
            case .empty: shape.strokeBorder(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
            case .preparing: shape.strokeBorder(Theme.ai, lineWidth: 1.5)
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

private struct VariationLoadingMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion { LogoMark().fill(Theme.ai) } else { DrawingLogoMark() }
        }
        .frame(width: 13, height: 13)
    }
}

/// White block with a hairline, the same shape as the chat's card-change blocks.
private struct VariationBlock<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .clipShape(RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.borderStrong).allowsHitTesting(false))
    }
}

private struct VariationDivider: View {
    var body: some View { Rectangle().fill(Theme.border).frame(height: 1) }
}

private struct VariationSlot<Marker: View, Content: View>: View {
    let marker: Marker
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            marker.frame(width: 13)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 9)
        .frame(minHeight: 44)
    }
}

// MARK: - Text

enum VariationText {
    /// A word, number, single other character or whole formula. Formulas hold their TeX without delimiters.
    struct Token: Equatable {
        var text: String
        var isMath = false
    }

    /// First paragraph of a prompt as one plain line: no math delimiters or bold markers.
    static func preview(_ prompt: String) -> String {
        tokens(prompt).map(\.text).joined()
    }

    static func containsMath(_ text: String) -> Bool { !MathPreviewAnalysis(text: text).mathRanges.isEmpty }

    /// The prompt preview, marking the words and formulas that differ from the sample.
    static func changes(_ prompt: String, against sample: String) -> [(token: Token, changed: Bool)] {
        let tokens = tokens(prompt)
        let changed = changedIndices(tokens, base: Self.tokens(sample))
        return tokens.enumerated().map { index, token in
            (token, changed.contains(index) && token.text.contains { $0.isLetter || $0.isNumber })
        }
    }

    /// The prompt preview with the words that differ from the sample in ink and semibold.
    static func highlighted(_ changes: [(token: Token, changed: Bool)], seen: Bool) -> AttributedString {
        var result = AttributedString()
        for (token, isChanged) in changes {
            var part = AttributedString(token.text)
            part.foregroundColor = seen ? Theme.faint : (isChanged ? Theme.ink : Theme.quiet)
            if isChanged { part.font = .system(size: 12.5, weight: seen ? .medium : .semibold) }
            result += part
        }
        return result
    }

    /// The same preview for the math renderer. Display formulas become inline ones to fit the row.
    static func mathRuns(_ changes: [(token: Token, changed: Bool)]) -> [SolveLabelEmphasis.Run] {
        var runs: [SolveLabelEmphasis.Run] = []
        for (token, changed) in changes {
            let text = token.isMath ? "\\(\(token.text)\\)" : token.text.replacingOccurrences(of: "$", with: "\\$")
            if let last = runs.last, last.highlighted == changed {
                runs[runs.count - 1] = .init(text: last.text + text, bold: false, italic: false, highlighted: changed)
            } else {
                runs.append(.init(text: text, bold: false, italic: false, highlighted: changed))
            }
        }
        return runs
    }

    /// The answer key of one field in words.
    static func key(_ field: SolveField) -> String {
        if let input = field.input {
            let answer = input.answers.first.map(number) ?? ""
            return [answer, input.unit].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if let choice = field.choice {
            return choice.correct.isEmpty ? "None of these" : choice.correct.joined(separator: ", ")
        }
        if let order = field.order { return (order.sequences.first ?? order.items).joined(separator: " → ") }
        if let grid = field.grid {
            return grid.rows.map { row in row.map { $0.answers.first ?? "" }.joined(separator: " · ") }.joined(separator: "; ")
        }
        return ""
    }

    /// Long computed decimals read as four places; anything else stays as written.
    private static func number(_ text: String) -> String {
        guard text.count > 8, let value = Double(text) else { return text }
        var shown = String(format: "%.4f", value)
        while shown.contains("."), shown.hasSuffix("0") { shown.removeLast() }
        if shown.hasSuffix(".") { shown.removeLast() }
        return shown
    }

    private static func tokens(_ prompt: String) -> [Token] {
        let paragraph = prompt.components(separatedBy: "\n\n").first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? prompt
        let source = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        let characters = Array(source)
        var tokens: [Token] = []
        func appendText(_ range: Range<Int>) {
            let text = String(characters[range]).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\\$", with: "$")
            for word in tokenize(text) {
                if word.allSatisfy(\.isWhitespace) {
                    if let last = tokens.last, last != Token(text: " ") { tokens.append(Token(text: " ")) }
                } else {
                    tokens.append(Token(text: word))
                }
            }
        }
        var position = 0
        for range in MathPreviewAnalysis(text: source).mathRanges {
            appendText(position..<range.lowerBound)
            let isSingleDollar = characters[range.lowerBound] == "$" && characters[range.lowerBound + 1] != "$"
            let width = isSingleDollar ? 1 : 2
            tokens.append(Token(text: String(characters[(range.lowerBound + width)..<(range.upperBound - width)]), isMath: true))
            position = range.upperBound
        }
        appendText(position..<characters.count)
        if tokens.last == Token(text: " ") { tokens.removeLast() }
        return tokens
    }

    /// Words, numbers (with their decimal marks) and single other characters, so joining them gives the text back.
    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        let characters = Array(text)
        for (index, c) in characters.enumerated() {
            let joinsNumber = (c == "." || c == ",") && current.last?.isNumber == true
                && index + 1 < characters.count && characters[index + 1].isNumber
            if isWord(c) || joinsNumber {
                current.append(c)
            } else {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(c))
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// Indices of `tokens` outside the longest common subsequence with `base`.
    private static func changedIndices(_ tokens: [Token], base: [Token]) -> Set<Int> {
        guard !tokens.isEmpty, !base.isEmpty, tokens.count * base.count <= 250_000 else { return [] }
        let n = tokens.count, m = base.count
        var lengths = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lengths[i][j] = tokens[i] == base[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var changed = Set<Int>()
        var i = 0, j = 0
        while i < n {
            if j < m, tokens[i] == base[j] { i += 1; j += 1 }
            else if j < m, lengths[i][j + 1] >= lengths[i + 1][j] { j += 1 }
            else { changed.insert(i); i += 1 }
        }
        return changed
    }
}
