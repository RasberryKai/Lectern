import LecternCore
import SwiftUI

struct PracticeFields: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item
    @FocusState private var focused: Bool
    @Environment(\.self) private var environment

    @ViewBuilder var body: some View {
        if item.part.locallyKeyed { PracticeKeyedFields(session: session, item: item) }
        else { existingFields }
    }

    @ViewBuilder private var existingFields: some View {
        switch item.part.field {
        case .written:
            let answer = text(0)
            let math = MathPreviewAnalysis(text: PracticeEquation.display(answer.wrappedValue)).mathText != nil
            if session.previouslyConfirmed || session.feedback != nil || session.checking {
                submitted(answer.wrappedValue, math: math)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    TextEditor(text: answer).scrollContentBackground(.hidden)
                        .font(Theme.heading(16, weight: .regular)).lineSpacing(6)
                        .focused($focused).frame(minHeight: 110)
                        .overlay(alignment: .topLeading) {
                            if answer.wrappedValue.isEmpty {
                                let formula = PracticeEquation.display(item.part.prompt).contains("\\(")
                                Text(formula ? "Your steps and result" : "Your answer")
                                    .font(Theme.heading(16, weight: .regular)).foregroundStyle(Theme.quiet)
                                    .padding(.leading, 5).allowsHitTesting(false)
                            }
                        }.padding(.horizontal, 11).padding(.vertical, 14).accessibilityLabel("Your answer")
                    if math {
                        PracticeText(answer.wrappedValue).font(Theme.heading(24, weight: .regular))
                            .padding(.horizontal, 16).padding(.vertical, 18)
                            .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
                            .background(Theme.inset).overlay(alignment: .top) { Divider() }
                            .accessibilityLabel("How Lectern reads it")
                    }
                }.frame(minHeight: 250, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.m))
                    .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(focused ? Theme.ink : Theme.borderStrong))
            }
        case .formula(let fields):
            ForEach(fields.indices, id: \.self) { index in
                HStack(spacing: 12) {
                    PracticeText(fields[index].label, alignment: .trailing)
                        .font(Theme.serif(21)).italic()
                        .frame(minWidth: 84, idealWidth: 108, maxWidth: 108, alignment: .trailing)
                    VStack(spacing: 8) {
                        input(index, fields[index].label).frame(width: 240)
                        Rectangle().frame(height: 1.5)
                        PracticeText(fields[index].denominator, alignment: .center).font(Theme.serif(21)).italic()
                    }.frame(width: 252)
                }
            }
        case .solve(let content):
            if content.fields.count == 1, let choice = content.fields.first?.choice,
               !choice.multiple, choice.noneReason == nil, choice.options.count <= 5 {
                HStack(spacing: 10) {
                    ForEach(choice.options.indices, id: \.self) { i in
                        option(choice.options[i].label)
                    }
                }
            } else if content.fields.count == 1, let grid = content.fields.first?.grid, grid.options.isEmpty,
                      grid.columns.count <= 4, grid.rows.allSatisfy({ $0.count == grid.columns.count }) {
                table(grid, content: content)
            } else if content.fields.allSatisfy({ $0.input != nil }) {
                ForEach(content.fields.indices, id: \.self) { index in
                    let field = content.fields[index]
                    if field.input?.kind == .number {
                        HStack(spacing: 12) {
                            input(index, field.prompt).frame(width: 150)
                            PracticeText(field.prompt).font(Theme.heading(16, weight: .regular))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 7) {
                            PracticeText(field.prompt)
                            input(index, field.prompt).frame(maxWidth: 320)
                        }
                    }
                }
            } else if content.variance == nil, content.checkedContent != nil {
                SolveExerciseView(content: content, practiceAnswers: $session.answers)
            } else {
                Text("Check to review the solution and choose your verdict.").foregroundStyle(Theme.quiet)
            }
        case .matching(let rows, let columns, let key):
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Color.clear.frame(width: 80, height: 1)
                    ForEach(columns.indices, id: \.self) { PracticeText(columns[$0], ink: Theme.quiet, alignment: .center).font(Theme.body).foregroundStyle(Theme.quiet) }
                }
                ForEach(rows.indices, id: \.self) { i in
                    GridRow {
                        PracticeText(rows[i], emphasized: true).font(Theme.topicSection).gridColumnAlignment(.leading)
                        ForEach(columns.indices, id: \.self) { j in
                            let on = text(i).wrappedValue == String(j)
                            let checked = session.feedback?.marks.indices.contains(i) == true
                            let correct = key.indices.contains(i) && key[i] == j
                            Button { text(i).wrappedValue = String(j) } label: {
                                Text(on ? "●" : "").frame(maxWidth: 136).frame(height: 40)
                                    .foregroundStyle(checked ? (correct ? Theme.good : Theme.bad) : Theme.canvas)
                                    .background(on ? (checked ? (correct ? Theme.goodWash : Theme.surface) : Theme.ink) : Theme.surface,
                                                in: RoundedRectangle(cornerRadius: Radius.m))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Radius.m)
                                            .strokeBorder(checked && correct ? Theme.solveGreen : checked && on ? Theme.bad :
                                                            on ? Theme.ink : Theme.borderStrong, lineWidth: checked && on ? 2 : 1)
                                    }
                            }.buttonStyle(.plain).accessibilityLabel("\(rows[i]), \(columns[j])")
                                .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func submitted(_ value: String, math: Bool) -> some View {
        let quote = session.review?.assessment?.mistake ?? ""
        if !quote.isEmpty, let range = value.range(of: quote) {
            if math, let marked = markedFormula(value, quote: quote) {
                PracticeText(marked).font(Theme.heading(24, weight: .regular))
                    .accessibilityLabel("\(value). First mistake, \(quote)")
            } else {
                Text(highlight(value, quote: String(value[range]))).font(Theme.heading(16, weight: .regular)).lineSpacing(6)
                    .accessibilityLabel("\(value). First mistake, \(quote)")
            }
        } else {
            PracticeText(value).font(Theme.heading(math ? 24 : 16, weight: .regular)).lineSpacing(6)
        }
    }

    private func highlight(_ value: String, quote: String) -> AttributedString {
        var answer = AttributedString(value)
        if let bad = answer.range(of: quote) {
            answer[bad].foregroundColor = Theme.bad
            answer[bad].underlineStyle = .single
        }
        return answer
    }

    private func markedFormula(_ value: String, quote: String) -> String? {
        let ink = Theme.bad.resolve(in: environment)
        let color = String(format: "#%02X%02X%02X", Int(ink.red * 255), Int(ink.green * 255), Int(ink.blue * 255))
        let shown = PracticeEquation.display(value)
        let fragment = PracticeEquation.display(quote)
        guard shown.hasPrefix("\\("), shown.hasSuffix("\\)"), !shown.contains("\n"),
              !quote.contains(where: { "\\{}$".contains($0) }) else { return nil }
        let needle = fragment.hasPrefix("\\(") && fragment.hasSuffix("\\)") ? String(fragment.dropFirst(2).dropLast(2)) : quote
        guard let range = shown.range(of: needle), !needle.isEmpty,
              !shown[..<range.lowerBound].hasSuffix("\\") else { return nil }
        return shown.replacingCharacters(in: range, with: "{\\color{" + color + "}" + needle + "}")
    }

    private func option(_ label: String) -> some View {
        let selected: Bool = if case .choice(let selection, _) = session.answers.first { selection.contains(label) } else { false }
        let mark = session.feedback?.marks.first
        let stroke = selected ? mark.map { $0 ? Theme.good : Theme.bad } ?? Theme.ink : Theme.borderStrong
        return Button {
            guard session.isCurrent(item), session.feedback == nil, !session.checking else { return }
            session.answers = [.choice([label], none: false)]
        } label: {
            PracticeText(label).font(Theme.heading(16, weight: .medium)).frame(maxWidth: .infinity).frame(height: 46)
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(stroke, lineWidth: selected ? 2 : 1))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func cell(_ i: Int, _ j: Int) -> Binding<String> {
        Binding {
            guard case .grid(let values) = session.answers.first, values.indices.contains(i),
                  values[i].indices.contains(j) else { return "" }
            return values[i][j]
        } set: { value in
            guard session.isCurrent(item), session.feedback == nil, !session.checking,
                  case .grid(var rows) = session.answers.first, rows.indices.contains(i), rows[i].indices.contains(j) else { return }
            rows[i][j] = value
            session.answers = [.grid(rows)]
        }
    }

    private func table(_ grid: SolveGrid, content: SolveCaseContent) -> some View {
        let marks = session.feedback?.suggestion == nil ? [] : SolveChecker.check(content, answers: session.answers).fields.first?.cells ?? []
        return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text(content.fields.first?.prompt ?? "").foregroundStyle(Theme.quiet).frame(width: 120, alignment: .leading)
                ForEach(grid.columns.indices, id: \.self) { j in
                    Text(grid.columns[j]).fontWeight(.semibold).padding(.trailing, 14).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            ForEach(grid.rows.indices, id: \.self) { i in
                let label = grid.rowLabels.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? "Row \(i + 1)"
                GridRow {
                    Text(label).frame(width: 120, alignment: .leading)
                    ForEach(grid.columns.indices, id: \.self) { j in
                        let wrong = marks.indices.contains(i) && marks[i].indices.contains(j) && marks[i][j].status == .incorrect
                        TextField("", text: cell(i, j)).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                            .font(Theme.heading(17, weight: .regular).monospacedDigit())
                            .lecternField(size: .lg, height: 44, accentFocus: true).accessibilityLabel("\(label), \(grid.columns[j])")
                            .overlay {
                                if wrong { RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.bad, lineWidth: 2) }
                            }
                    }
                }
            }
        }.font(Theme.heading(15, weight: .regular))
    }

    private func input(_ index: Int, _ label: String) -> some View {
        TextField("", text: text(index)).textFieldStyle(.plain).font(Theme.heading(17, weight: .regular).monospacedDigit())
            .lecternField(size: .lg, height: 44, accentFocus: true)
            .accessibilityLabel(label)
            .overlay {
                if let marks = session.feedback?.marks, marks.indices.contains(index) {
                    RoundedRectangle(cornerRadius: Radius.m)
                        .strokeBorder(marks[index] ? Theme.good : Theme.bad, lineWidth: 2)
                }
            }
    }

    private func text(_ index: Int) -> Binding<String> {
        Binding {
            guard session.answers.indices.contains(index), case .text(let value) = session.answers[index] else { return "" }
            return value
        } set: { value in
            guard session.isCurrent(item), !session.checking, session.feedback == nil, session.answers.indices.contains(index) else { return }
            session.answers[index] = .text(value)
        }
    }
}
