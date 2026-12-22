import LecternCore
import SwiftUI

struct ChatSolveCaseEditBody: View {
    let diff: ChatSolveCaseChangeDiff

    var body: some View {
        let old = diff.oldContent
        let new = diff.newContent
        let settings = old.map { settingChanges(from: $0, to: new) } ?? []

        section("Question", before: old.map(question), after: question(new), weight: .semibold, color: Theme.ink)
        ChatChangeDivider()
        section("Answer", before: old.map(answer), after: answer(new), color: Theme.quiet)
        if let old, explanation(old) != explanation(new) {
            ChatChangeDivider()
            section("Explanation", before: explanation(old), after: explanation(new), color: Theme.quiet)
        }
        if !settings.isEmpty {
            ChatChangeDivider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(Array(settings.enumerated()), id: \.offset) { _, change in
                    GridRow(alignment: .top) {
                        Text(change.label)
                            .font(Theme.small)
                            .foregroundStyle(Theme.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(idealWidth: 105, maxWidth: 115, alignment: .leading)
                        ChatWordDiff(before: change.before, after: change.after)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .chatChangeSection()
        }
    }

    private func section(
        _ title: String, before: String?, after: String, weight: Font.Weight = .regular, color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).eyebrow()
            ChatWordDiff(before: before ?? after, after: after, weight: weight, color: color)
        }
        .chatChangeSection()
    }

    private func question(_ content: SolveCaseContent) -> String {
        var lines = [content.prompt]
        for field in content.fields {
            if field.hasDistinctPrompt(in: content) { lines.append(field.prompt) }
            if let choice = field.choice {
                lines.append(contentsOf: choice.options.map { "• " + $0.label })
                if choice.noneReason != nil { lines.append("• None of these") }
            }
            if let order = field.order {
                lines.append(contentsOf: order.items.sorted().map { "• " + $0 })
            }
            if let grid = field.grid {
                lines.append(grid.columns.joined(separator: " | "))
                lines.append(grid.rowLabels?.joined(separator: " · ") ?? Format.count(grid.rows.count, "row"))
                if !grid.options.isEmpty { lines.append(grid.options.sorted().joined(separator: " / ")) }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func answer(_ content: SolveCaseContent) -> String {
        var lines: [String] = []
        for field in content.fields {
            if content.fields.count > 1 { lines.append(field.prompt) }
            if let input = field.input {
                lines.append(SolveChecker.displayedAnswers(for: input).joined(separator: " / "))
            } else if let choice = field.choice {
                lines.append(choice.correct.isEmpty ? "None of these" : choice.correct.joined(separator: ", "))
            } else if let order = field.order {
                lines.append(contentsOf: order.sequences.map { $0.joined(separator: " → ") })
            } else if let grid = field.grid {
                for (index, row) in grid.rows.enumerated() {
                    let values = row.map { SolveChecker.displayedAnswers(for: $0).joined(separator: " / ") }
                    let label = grid.rowLabels.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                    lines.append(([label].compactMap { $0 } + values).joined(separator: " | "))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func explanation(_ content: SolveCaseContent) -> String {
        var lines = [content.explanation]
        for field in content.fields {
            guard let choice = field.choice else { continue }
            lines.append(contentsOf: choice.options.map { "\($0.label) — \($0.reason)" })
            if let reason = choice.noneReason { lines.append("None of these — \(reason)") }
        }
        return lines.joined(separator: "\n")
    }

    private func settingChanges(from old: SolveCaseContent, to new: SolveCaseContent) -> [SettingChange] {
        let showsFieldName = max(old.fields.count, new.fields.count) > 1
        var changes: [SettingChange] = []
        func add(_ label: String, _ before: String, _ after: String, part: String?) {
            guard before != after else { return }
            let title = part.map { "\($0) · \(label)" } ?? label
            changes.append(SettingChange(label: title, before: before, after: after))
        }
        func compare(_ before: SolveInput, _ after: SolveInput, part: String?) {
            add("Input", before.kind.chatSolveName, after.kind.chatSolveName, part: part)
            add("Accepts", before.chatFormatList, after.chatFormatList, part: part)
            if before.kind == .number || after.kind == .number {
                add("Tolerance", before.chatTolerance, after.chatTolerance, part: part)
            }
            add("Unit", before.unit ?? "none", after.unit ?? "none", part: part)
            add("Decimal places", before.decimalPlaces.map(String.init) ?? "any",
                after.decimalPlaces.map(String.init) ?? "any", part: part)
            add("Language", languageName(before.language), languageName(after.language), part: part)
            add("Case", before.ignoreCase == false ? "matches case" : "ignores case",
                after.ignoreCase == false ? "matches case" : "ignores case", part: part)
            let oldArticles = before.articles?.joined(separator: ", ")
            let newArticles = after.articles?.joined(separator: ", ")
            add("Ignored articles", oldArticles ?? "none", newArticles ?? "none", part: part)
            add("Typos", before.allowTypo == true ? "one allowed" : "none allowed",
                after.allowTypo == true ? "one allowed" : "none allowed", part: part)
            add("Tone marks", toneMarks(before), toneMarks(after), part: part)
        }

        for index in 0..<max(old.fields.count, new.fields.count) {
            let before = old.fields.indices.contains(index) ? old.fields[index] : nil
            let after = new.fields.indices.contains(index) ? new.fields[index] : nil
            let prompt = after?.prompt ?? before?.prompt ?? ""
            let part = showsFieldName ? (prompt.isEmpty ? "Part \(index + 1)" : prompt) : nil
            if let oldInput = before?.input, let newInput = after?.input {
                compare(oldInput, newInput, part: part)
            } else {
                add("Control", before?.chatSolveType ?? "none", after?.chatSolveType ?? "none", part: part)
            }
            if let oldChoice = before?.choice, let newChoice = after?.choice {
                add("Selection", oldChoice.multiple ? "multiple answers" : "one answer",
                    newChoice.multiple ? "multiple answers" : "one answer", part: part)
                add("Options", orderName(oldChoice.shuffle), orderName(newChoice.shuffle), part: part)
            }
            if let oldGrid = before?.grid, let newGrid = after?.grid {
                add("Options", orderName(oldGrid.shuffle), orderName(newGrid.shuffle), part: part)
                add("Row order", oldGrid.rowOrderMatters ? "fixed order" : "any order",
                    newGrid.rowOrderMatters ? "fixed order" : "any order", part: part)
                for (index, pair) in zip(oldGrid.rows, newGrid.rows).enumerated() {
                    let row = newGrid.rowLabels.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                        ?? "Row \(index + 1)"
                    for (column, inputs) in zip(pair.0, pair.1).enumerated() {
                        let name = newGrid.columns.indices.contains(column) ? newGrid.columns[column] : "Column \(column + 1)"
                        let cell = [part, row, name].compactMap { $0 }.joined(separator: " · ")
                        compare(inputs.0, inputs.1, part: cell)
                    }
                }
            }
        }
        return changes
    }

    private func languageName(_ language: String?) -> String {
        guard let language else { return "default" }
        return Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
    }

    private func toneMarks(_ input: SolveInput) -> String {
        if input.tonesMatter == false { return "optional" }
        if input.tonesMatter == true || input.termGradingHint.contains("Pinyin tones required") { return "required" }
        return "default"
    }

    private func orderName(_ shuffled: Bool) -> String { shuffled ? "shuffled" : "fixed order" }

    private struct SettingChange {
        let label: String
        let before: String
        let after: String
    }
}

struct ChatSolveReplacementBody: View {
    let diff: ChatEditDiff
    let replacement: SolveDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Now · flip card").eyebrow()
            Text(diff.oldFront)
                .font(Theme.body)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .chatChangeSection()
        .background(Theme.inset)
        ChatChangeDivider()
        let content = replacement.sample.checkedContent ?? replacement.sample
        let types = Set(content.fields.map(\.chatSolveType))
        let type = types.count > 1 ? "Mixed exercise" : types.first ?? "Solve card"
        let cloze = promptCloze(content)
        VStack(alignment: .leading, spacing: 11) {
            Text("Becomes · \(type)").eyebrow()
            if let cloze, let input = content.fields.first?.input {
                clozeAnswer(cloze, input: input)
            } else {
                prompt(content.prompt)
                ForEach(content.fields.indices, id: \.self) { index in
                    key(for: content.fields[index], in: content)
                }
            }
            Text("Study starts fresh. Old reviews stay in its history.")
                .font(Theme.small)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .chatChangeSection()
    }

    private func promptCloze(_ content: SolveCaseContent) -> SolveTermCloze? {
        guard content.fields.count == 1, content.fields.first?.input?.kind == .term else { return nil }
        return SolveTermCloze(content.prompt)
    }

    @ViewBuilder private func prompt(_ source: String) -> some View {
        if source.contains("$") || source.contains("\n") || source.contains("*") || source.contains("`") {
            ChatMarkdownView(text: source, textSize: 13.5) { _ in }
        } else {
            Text(source)
                .font(Theme.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func clozeAnswer(_ cloze: SolveTermCloze, input: SolveInput) -> some View {
        var answer = AttributedString(SolveChecker.displayedAnswers(for: input).first ?? "")
        answer.foregroundColor = Theme.solveGreenInk
        answer.backgroundColor = Theme.goodWash
        return Text(AttributedString(cloze.before) + answer + AttributedString(cloze.after))
            .font(Theme.body.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func key(for field: SolveField, in content: SolveCaseContent) -> some View {
        let cloze = field.input?.kind == .term ? SolveTermCloze(field.prompt) : nil
        return VStack(alignment: .leading, spacing: 6) {
            if cloze == nil, field.hasDistinctPrompt(in: content) {
                RenderedCardText(text: field.prompt, size: 13.5, emphasized: true,
                                 style: .label(Theme.ink), inlineEmphasis: true)
            }
            if let input = field.input {
                if let cloze {
                    clozeAnswer(cloze, input: input)
                } else {
                    answerInput(input, showsFormat: true)
                }
            } else if let choice = field.choice {
                ForEach(Array(choice.options.enumerated()), id: \.offset) { _, option in
                    choiceRow(option.label, selected: choice.correct.contains(option.label), multiple: choice.multiple)
                }
                if choice.noneReason != nil {
                    choiceRow("None of these", selected: choice.correct.isEmpty, multiple: choice.multiple)
                }
            } else if let order = field.order {
                ForEach(Array((order.sequences.first ?? []).enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1)")
                            .font(Theme.small.monospacedDigit())
                            .foregroundStyle(Theme.quiet)
                        RenderedCardText(text: item, size: 13.5, emphasized: false,
                                         style: .label(Theme.ink), inlineEmphasis: true)
                    }
                    .previewField(selected: true)
                }
            } else if let grid = field.grid {
                ViewThatFits(in: .horizontal) {
                    gridKey(grid)
                    ScrollView(.horizontal) {
                        gridKey(grid).fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
    }

    private func answerInput(_ input: SolveInput, showsFormat: Bool) -> some View {
        let answer = SolveChecker.displayedAnswers(for: input).joined(separator: " / ")
        let formats = input.acceptedFormats.map(\.chatName).joined(separator: ", ")
        let tolerance = input.tolerance.flatMap { $0 > 0 ? input.chatTolerance : nil } ?? ""
        let hint = [formats, tolerance, input.unit ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                answerValue(answer)
                if showsFormat && !hint.isEmpty {
                    Spacer(minLength: 4)
                    formatHint(hint).fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                answerValue(answer)
                if showsFormat && !hint.isEmpty { formatHint(hint) }
            }
        }
        .previewField()
    }

    private func answerValue(_ answer: String) -> some View {
        Text(answer)
            .font(Theme.body.weight(.medium).monospacedDigit())
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func formatHint(_ hint: String) -> some View {
        Text(hint).font(Theme.caption).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
    }

    private func choiceRow(_ title: String, selected: Bool, multiple: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: selected ? (multiple ? "checkmark.square.fill" : "checkmark.circle.fill")
                    : (multiple ? "square" : "circle"))
                .foregroundStyle(selected ? Theme.solveGreenInk : Theme.faint)
                .accessibilityHidden(true)
            RenderedCardText(text: title, size: 13.5, emphasized: false,
                             style: .label(Theme.ink), inlineEmphasis: true)
        }
        .previewField(selected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func gridKey(_ grid: SolveGrid) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                if grid.rowLabels != nil { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                ForEach(grid.columns.indices, id: \.self) { column in
                    SolveLabelEmphasis.nativeText(grid.columns[column])
                        .font(Theme.caption.weight(.semibold))
                        .foregroundStyle(Theme.quiet)
                }
            }
            ForEach(grid.rows.indices, id: \.self) { row in
                GridRow(alignment: .top) {
                    if let labels = grid.rowLabels, labels.indices.contains(row) {
                        SolveLabelEmphasis.nativeText(labels[row]).font(Theme.small)
                    }
                    ForEach(grid.rows[row].indices, id: \.self) { column in
                        answerInput(grid.rows[row][column], showsFormat: false)
                            .frame(minWidth: 54)
                            .accessibilityLabel(grid.columns.indices.contains(column) ? grid.columns[column] : "Answer")
                    }
                }
            }
        }
    }
}

private extension View {
    func previewField(selected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m)
        return font(Theme.body)
            .foregroundStyle(selected ? Theme.solveGreenInk : Theme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.goodWash : Theme.surface, in: shape)
            .overlay(shape.strokeBorder(selected ? Theme.solveGreen : Theme.borderStrong).allowsHitTesting(false))
    }
}

private extension SolveField {
    var chatSolveType: String {
        if let input { return input.kind.chatSolveName }
        if choice != nil { return "Choice" }
        if order != nil { return "Order" }
        if grid != nil { return "Grid" }
        return "Answer"
    }

    func hasDistinctPrompt(in content: SolveCaseContent) -> Bool {
        let label = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !label.isEmpty else { return false }
        return content.fields.count > 1 ||
            (label != content.prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                && !["answer", "answer:", "your answer", "your answer:"].contains(label))
    }
}

private extension SolveInput.Kind {
    var chatSolveName: String {
        switch self {
        case .number: "Number"
        case .date: "Date"
        case .term: "Term"
        case .option: "Option"
        }
    }
}

private extension SolveInput {
    var chatFormatList: String {
        acceptedFormats.isEmpty ? "any" : acceptedFormats.map(\.chatName).joined(separator: ", ")
    }

    var chatTolerance: String {
        guard let tolerance, tolerance > 0 else { return "exact" }
        return "± \(String(tolerance))"
    }
}

private extension SolveInputFormat {
    var chatName: String {
        switch self {
        case .decimalPoint: "decimal"
        case .decimalComma: "decimal comma"
        case .fraction: "fraction"
        case .percent: "percent"
        case .isoDate: "year-month-day"
        case .dayMonthYear: "day-month-year"
        case .monthDayYear: "month-day-year"
        }
    }
}
