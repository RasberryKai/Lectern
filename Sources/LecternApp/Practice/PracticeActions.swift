import LecternCore
import SwiftUI

struct PracticePartsStrip: View {
    let session: PracticeSession
    let item: PracticeSession.Item
    let select: (Int) -> Void

    private func rating(_ index: Int) -> PracticeAssessment.Rating? {
        if index == item.index, let result = session.result { return result }
        if let result = session.assessment(for: item.task.id, part: index) { return result.rating }
        guard let response = item.responses[index], response.hasWork else { return nil }
        guard response.unassessed != true, response.observations?.contains(where: { $0.verdict != nil }) != false else { return nil }
        switch response.verdict {
        case .gotIt: return .correct
        case .missed: return .incorrect
        case .partly: return .partial
        }
    }

    private func badge(_ index: Int) -> some View {
        let letter = PracticeRun.part(item.task, index)
        let value = rating(index)
        let verdict: PracticeVerdict? = switch value {
        case .correct: .gotIt
        case .incorrect: .missed
        case .partial: .partly
        default: nil
        }
        let checking = session.isCheckingPart(index)
        let label = "Part " + letter + (checking ? ", Checking your answer" : value.map { ", " + $0.title } ?? "")
        let confirmed = item.responses[index] != nil
        return Button {
            select(index)
        } label: {
            PracticePartBadge(letter: letter, verdict: verdict, current: index == item.index, description: label)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(confirmed ? "Confirmed" : "Unconfirmed")
            .accessibilityAddTraits(index == item.index ? .isSelected : [])
            .help("Part \(letter)" + (confirmed ? " · Confirmed" : ""))
    }

    var body: some View {
        let indices = item.task.visibleParts
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(indices, id: \.self) { index in badge(index).id(index) }
                }
            }.scrollIndicators(.hidden).frame(width: min(314, CGFloat(indices.count * 32 - 6)), height: 26)
                .onChange(of: item.index, initial: true) { proxy.scrollTo(item.index) }
        }
    }
}

extension PracticeSession {
    enum PrimaryAction: Equatable {
        case accept(UUID, PracticeVerdict)
        case proceed, withoutGrade
    }

    // Resolve the active visit, including checks that finished on another tab.
    func primaryAction(for item: Item) -> PrimaryAction? {
        guard isCurrent(item), !saving, !checking, grading == nil else { return nil }
        if previouslyConfirmed { return .proceed }
        guard let result else { return nil }
        let choices = picks(item)
        if result == .unassessed { return choices.isEmpty ? .withoutGrade : .proceed }
        // A mixed deterministic result needs an explicit learner choice.
        if review == nil && result == .partial { return nil }
        if choices.count == 1, let choice = choices.first { return .accept(choice.0, choice.1) }
        return .proceed
    }

    func perform(_ action: PrimaryAction, for item: Item, save: (PracticeAttempt) async throws -> Void) async {
        guard primaryAction(for: item) == action else { return }
        switch action {
        case .withoutGrade:
            await continueWithoutGrade(save: save)
            return
        case .accept(let skill, let grade):
            choose(grade, skill: skill)
        case .proceed:
            if !previouslyConfirmed, review == nil { verdict = .partly }
        }
        await advance(save: save)
    }
}

struct PracticeActions: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item
    let check: (Bool) -> Void
    let skip: () -> Void
    let primary: () -> Void
    let advance: () -> Void

    private func grade(_ verdict: PracticeVerdict, skill: UUID) {
        guard session.isCurrent(item), !session.saving else { return }
        session.choose(verdict, skill: skill)
        advance()
    }

    @ViewBuilder private func pair(_ skill: UUID, _ selected: PracticeVerdict?) -> some View {
        ForEach([PracticeVerdict.gotIt, .missed], id: \.self) { value in
            PracticeGradeButton(verdict: value, selected: value == selected) { grade(value, skill: skill) }
                .keyboardShortcut(value == .gotIt ? "1" : "2", modifiers: [])
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if session.saving {
                CheckingBar()
                Text("Saving your practice…").foregroundStyle(Theme.quiet)
                Spacer()
            } else if session.previouslyConfirmed {
                Text("Previously confirmed").foregroundStyle(Theme.quiet)
                Spacer(minLength: 0)
                Button("Continue", action: primary).buttonStyle(PrimaryButtonStyle(size: .lg))
            } else if let result = session.result {
                let picks = session.picks(item)
                if result == .unassessed {
                    let linked = session.linked(item)
                    if linked.count == 1, let id = linked.first { pair(id, nil) }
                    Spacer(minLength: 0)
                    if session.review?.failure == true || session.review?.cancelled == true {
                        PracticeTool(title: "Check again", key: "R") { check(true) }.keyboardShortcut("r", modifiers: [])
                    }
                    if picks.isEmpty {
                        PracticeTool(title: "Continue without a grade", key: "↩", action: primary)
                    } else {
                        Button("Continue", action: primary).buttonStyle(PrimaryButtonStyle(size: .lg))
                    }
                } else {
                    if session.review == nil && result == .partial { pair(item.part.skillID, nil) }
                    else if picks.count == 1, let pick = picks.first, !session.offersPartial(pick.0) {
                        pair(pick.0, pick.1)
                    }
                    else {
                        Button(action: primary) {
                            HStack { Text("Continue"); ShortcutKey(text: "↩", primary: true) }
                        }.buttonStyle(PrimaryButtonStyle(size: .lg))
                    }
                    Spacer(minLength: 0)
                    if result != .correct {
                        PracticeTool(title: "Try again", key: "R") { session.tryAgain() }.keyboardShortcut("r", modifiers: [])
                    }
                }
            } else {
                if session.checking || session.grading != nil {
                    CheckingBar()
                    Text(session.comparison.state(for: item) == .loading ? "Preparing the model solution…" : "Checking your answer…")
                        .foregroundStyle(Theme.quiet).padding(.leading, 6)
                } else {
                    Button { check(false) } label: {
                        HStack { Text("Check"); ShortcutKey(text: "⌘↩", primary: true) }
                    }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.return, modifiers: .command)
                        .disabled(!session.hasAnswer)
                }
                Spacer()
            }
            if session.result == nil || item.task.visibleParts.count > 1 {
                PracticeTool(title: "Skip question", action: skip)
                    .help("Move to the next exercise and keep confirmed parts.")
            }
        }.frame(minHeight: 38).disabled(session.saving).lineLimit(1)
    }
}
