import LecternCore
import SwiftUI

struct PracticeFields: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item

    @ViewBuilder var body: some View {
        switch item.part.field {
        case .written:
            let answer = text(0)
            Group {
                if session.feedback != nil || session.checking {
                    ScrollView {
                        PracticeText(answer.wrappedValue).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 5)
                    }
                } else {
                    TextEditor(text: answer).scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if answer.wrappedValue.isEmpty {
                                Text(item.part.rubrics == nil ? "Your answer" : "Show your steps and any intermediate results.").foregroundStyle(Theme.faint).padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }.padding(.vertical, 12).font(Theme.selectionLabel).lineSpacing(6)
                .lecternField(height: 190).accessibilityLabel("Your answer")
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
            if content.fields.allSatisfy({ $0.input != nil }) {
                ForEach(content.fields.indices, id: \.self) { index in
                    let field = content.fields[index]
                    if field.input?.kind == .number {
                        HStack(spacing: 14) {
                            PracticeText(field.prompt, emphasized: true).fontWeight(.semibold).frame(minWidth: 44, alignment: .leading)
                            input(index, field.prompt).frame(width: 140)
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

    private func input(_ index: Int, _ label: String) -> some View {
        TextField("", text: text(index)).textFieldStyle(.plain).font(Theme.topicRow)
            .lecternField(size: .lg, height: 44, accentFocus: true)
            .accessibilityLabel(label)
            .overlay {
                if let marks = session.feedback?.marks, marks.indices.contains(index) {
                    RoundedRectangle(cornerRadius: Radius.m)
                        .strokeBorder(marks[index] ? Theme.solveGreen : Theme.bad, lineWidth: 2)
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
