import LecternCore
import SwiftUI

extension PracticeSession {
    func pick(_ label: String?, in item: Item) {
        guard isCurrent(item), item.part.locallyKeyed, !previouslyConfirmed, !saving, !checking, feedback == nil,
              case .solve(let content) = item.part.field, let choice = content.fields.first?.choice,
              case .choice(var selected, let none) = answers.first else { return }
        if let label, choice.options.contains(where: { $0.label == label }) {
            if choice.multiple {
                if !selected.insert(label).inserted { selected.remove(label) }
            } else { selected = [label] }
            answers = [.choice(selected, none: false)]
        } else if label == nil, choice.noneReason != nil {
            answers = [.choice([], none: !none)]
        }
    }

    func enter(_ value: String, at index: Int, in item: Item) {
        guard isCurrent(item), !previouslyConfirmed, !saving, !checking, feedback == nil,
              answers.indices.contains(index), case .text = answers[index] else { return }
        answers[index] = .text(value)
    }
}

struct PracticeKeyedFields: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item
    @FocusState private var numberFocus: Int?
    @FocusState private var choiceFocus: Int?

    private var locked: Bool { session.feedback != nil || session.previouslyConfirmed || session.checking || session.saving }

    private func value(_ i: Int) -> String {
        guard session.answers.indices.contains(i), case .text(let text) = session.answers[i] else { return "" }
        return text
    }

    private func mark(_ i: Int) -> Bool? {
        guard let marks = session.feedback?.marks, marks.indices.contains(i) else { return nil }
        return marks[i]
    }

    var body: some View {
        Group {
            switch item.part.field {
            case .solve(let content):
                if let choice = content.fields.first?.choice { options(choice) }
                else { numbers(content.fields) }
            case .matching(let rows, let columns, _): statements(rows, columns)
            default: EmptyView()
            }
        }
        .font(Theme.heading(16, weight: .regular))
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: locked, initial: true) { _, locked in
            guard !locked else { return }
            if case .solve(let content) = item.part.field, content.fields.first?.input != nil { numberFocus = 0 }
            else { choiceFocus = 0 }
        }
        .onChange(of: numberFocus) { _, index in
            if session.isCurrent(item) { session.focusedNumber = index }
        }
    }

    private func options(_ choice: SolveChoice) -> some View {
        let count = choice.options.count + (choice.noneReason == nil ? 0 : 1)
        return VStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                let option = choice.options.indices.contains(i) ? choice.options[i] : nil
                let label = option?.label ?? "None of these"
                let state = optionState(i, option: option)
                let reason = state == .wrong || state == .missed ? (option?.reason ?? choice.noneReason) : nil
                let spoken = reason.map { label + ". " + $0 } ?? label
                AnswerButton(state: state, label: spoken, locked: locked, action: { session.pick(option?.label, in: item) }) {
                    HStack(spacing: 12) {
                        AnswerIndicator(multiple: choice.multiple, state: state)
                        VStack(alignment: .leading, spacing: 1) {
                            PracticeText(label).lineSpacing(4).frame(minHeight: 16 * 1.4)
                            if let reason {
                                PracticeText(reason, ink: Theme.quiet, feedback: true)
                                    .font(Theme.heading(14, weight: .regular)).foregroundStyle(Theme.quiet)
                                    .lineSpacing(3).frame(minHeight: 14 * 1.4)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if state == .wrong || state == .missed {
                            Text(state.label).font(Theme.heading(13, weight: .semibold)).foregroundStyle(state.ink)
                        }
                    }
                    // SwiftUI draws the 1pt border inside the CSS content insets (14 × 9).
                    .multilineTextAlignment(.leading).padding(.horizontal, 15).padding(.vertical, 10).frame(minHeight: 46)
                }
                .focused($choiceFocus, equals: i)
            }
        }.onMoveCommand { direction in move(direction, count: count, columns: 1) }
    }

    private func optionState(_ index: Int, option: SolveOption?) -> AnswerState {
        if let options = session.feedback?.options, options.indices.contains(index) {
            let verdict = options[index]
            if verdict.selected { return verdict.correct ? .right : .wrong }
            return verdict.correct ? .missed : .idle
        }
        guard case .choice(let selected, let none) = session.answers.first else { return .idle }
        return (option.map { selected.contains($0.label) } ?? none) ? .selected : .idle
    }

    private func statements(_ rows: [String], _ columns: [String]) -> some View {
        VStack(spacing: 12) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 12) {
                    PracticeText(rows[i]).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        ForEach(columns.indices, id: \.self) { j in
                            let state: AnswerState = value(i) == String(j) ? mark(i).map { $0 ? .right : .wrong } ?? .selected : .idle
                            AnswerButton(state: state, label: rows[i] + ", " + columns[j], locked: locked,
                                         action: { session.enter(String(j), at: i, in: item) }) {
                                Text(columns[j]).font(Theme.heading(15, weight: .medium))
                                    .frame(maxWidth: .infinity).frame(height: 42)
                            }
                            .focused($choiceFocus, equals: i * 2 + j)
                        }
                    }.frame(width: 180)
                }.frame(minHeight: 44)
            }
        }.onMoveCommand { direction in move(direction, count: rows.count * 2, columns: 2) }
    }

    private func move(_ direction: MoveCommandDirection, count: Int, columns: Int) {
        guard !locked, let i = choiceFocus else { return }
        let next = switch direction {
        case .left: i - 1
        case .right: i + 1
        case .up: i - columns
        case .down: i + columns
        default: i
        }
        if (0..<count).contains(next) { choiceFocus = next }
    }

    private func numbers(_ fields: [SolveField]) -> some View {
        VStack(spacing: 12) {
            ForEach(fields.indices, id: \.self) { i in
                let label = fields[i].prompt
                HStack(spacing: 12) {
                    PracticeText(label).frame(maxWidth: .infinity, alignment: .leading)
                    let correction = mark(i) == false ? Self.display(fields[i].input?.answers.first ?? "") : ""
                    Text(verbatim: correction).font(Theme.heading(14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(Theme.good).frame(minWidth: 60, alignment: .trailing)
                        .accessibilityLabel(correction.isEmpty ? "" : "Correct value, " + correction)
                    AnswerNumberField(text: Binding(get: { value(i) }, set: { session.enter($0, at: i, in: item) }),
                                      label: label, mark: mark(i), locked: locked, focus: $numberFocus, index: i)
                }
            }
        }
    }

    static func display(_ raw: String) -> String {
        guard let number = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), !raw.contains("/") else { return raw }
        return number.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...38)))
    }
}
