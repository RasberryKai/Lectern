import LecternCore
import SwiftUI

extension PracticeAssessment.Rating {
    var title: String {
        switch self {
        case .correct: "Correct"
        case .partial: "Partly correct"
        case .incorrect: "Incorrect"
        case .unassessed: "Couldn’t assess"
        }
    }

    var color: Color {
        switch self {
        case .correct: Theme.good
        case .partial: Theme.amber
        case .incorrect: Theme.bad
        case .unassessed: Theme.quiet
        }
    }
}

extension PracticeSession {
    var result: PracticeAssessment.Rating? {
        guard feedback != nil, grading == nil, !checking else { return nil }
        if let rating = review?.assessment?.rating { return rating }
        switch feedback?.suggestion {
        case .gotIt: return .correct
        case .missed: return .incorrect
        case .partly: return .partial
        case nil: return .unassessed
        }
    }

    func picks(_ item: Item) -> [(UUID, PracticeVerdict)] {
        guard let result else { return [] }
        if let review {
            return review.rows.compactMap { row in row.verdict.map { (row.skillID, $0) } }
        }
        guard result != .unassessed, let grade = verdict ?? feedback?.suggestion, grade != .partly,
              topics.contains(where: { $0.visibleSkills.contains { $0.id == item.part.skillID } }) else { return [] }
        return [(item.part.skillID, grade)]
    }

    func role(_ skill: UUID, for item: Item) -> PracticeRole {
        review?.rows.first { $0.skillID == skill }?.role ??
            (skill == (variant?.skillID ?? item.part.skillID) ? .primary : .embedded)
    }

    func offersPartial(_ skill: UUID) -> Bool {
        review?.rows.contains { $0.skillID == skill && $0.proposal == .partly } == true
    }

    func choose(_ grade: PracticeVerdict, skill: UUID) {
        guard !saving else { return }
        if let index = review?.rows.firstIndex(where: { $0.skillID == skill }) {
            review?.rows[index].verdict = grade
        } else { verdict = grade }
    }
}

struct PracticeReview: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item
    let result: PracticeAssessment.Rating

    private var solution: String? {
        if case .answer(let value) = session.comparison.state(for: item) { return value }
        guard item.fileID == nil || item.supplied else { return nil }
        return item.part.solution.isEmpty ? nil : item.part.solution
    }

    private var explanation: String {
        if session.review?.failure == true { return "The AI didn’t respond. Your answer is still here." }
        if let assessment = session.review?.assessment { return assessment.feedback }
        switch result {
        case .correct: return "Your answer matches the key."
        case .partial: return "Some entries match the key. Check the highlighted entries."
        case .incorrect: return "Your answer differs from the key."
        case .unassessed: return "Compare your work with the solution or continue without a grade."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(result.color).frame(width: 8, height: 8)
                Text(result == .correct && session.isRetry(item) ? "Correct on the second try" : result.title)
                    .font(Theme.heading(18, weight: .semibold)).tracking(-0.18)
            }
            PracticeText(explanation, feedback: true).font(Theme.heading(16, weight: .regular)).lineSpacing(6)
        }.accessibilityElement(children: .combine)
        if let additions = session.review?.assessment?.additions, !additions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(additions.count == 1 ? "Suggested addition" : "Suggested additions")
                    .font(Theme.heading(14, weight: .semibold))
                ForEach(additions, id: \.self) { text in
                    PracticeText(text, ink: Theme.good, feedback: true)
                        .font(Theme.heading(16, weight: .regular)).lineSpacing(6)
                }
            }
            .foregroundStyle(Theme.good)
            .accessibilityElement(children: .combine)
        }
        if !item.part.locallyKeyed, let solution, session.review?.failure != true {
            if session.hasRevealed(item) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Worked answer").font(Theme.heading(16, weight: .semibold))
                    PracticeText(solution).font(Theme.heading(MathPreviewAnalysis(text: PracticeEquation.display(solution)).mathText == nil ? 16 : 20, weight: .regular))
                }
            } else {
                Button("Show worked answer") { session.reveal(item) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accentText).font(Theme.heading(15, weight: .medium))
            }
        }
    }
}

struct PracticeSkillLabel: View {
    let row: PracticeRun.Row
    let role: PracticeRole

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            PracticeText(row.name).font(Theme.heading(14, weight: .medium))
            Text("\(role == .primary ? "Primary" : "Embedded") · \(row.topic)")
                .font(Theme.small).foregroundStyle(Theme.quiet)
        }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PracticeSkillChoices: View {
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item

    var body: some View {
        let picks = session.picks(item)
        let run = PracticeRun(session: session, proposing: true)
        if session.review == nil && session.result == .partial {
            if let skill = session.topics.flatMap(\.visibleSkills).first(where: { $0.id == item.part.skillID }) {
                PracticeText(skill.title).font(Theme.heading(14, weight: .medium))
            }
        } else if session.result == .unassessed {
            VStack(spacing: 8) {
                ForEach(session.linked(item), id: \.self) { id in
                    if let skill = session.topics.flatMap(\.visibleSkills).first(where: { $0.id == id }) {
                        HStack(spacing: 6) {
                            PracticeText(skill.title).font(Theme.heading(14, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ForEach([PracticeVerdict.gotIt, .missed], id: \.self) { grade in
                                PracticeGradeButton(verdict: grade, selected: picks.contains { $0 == (id, grade) }, compact: true) {
                                    session.choose(grade, skill: id)
                                }.accessibilityHint(skill.title)
                            }
                        }
                    }
                }
            }
        } else if picks.isEmpty {
            Text("No skill could be rated for this part.")
                .font(Theme.heading(14, weight: .regular)).foregroundStyle(Theme.quiet)
        } else {
            VStack(spacing: 8) {
                ForEach(picks, id: \.0) { id, chosen in
                    if let row = run.rows.first(where: { $0.id == id }) {
                        HStack(spacing: 10) {
                            PracticeSkillLabel(row: row, role: session.role(id, for: item))
                            if let reason = session.review?.rows.first(where: { $0.skillID == id && $0.proposal == chosen })?.reason,
                               !reason.isEmpty {
                                PracticeText(reason, feedback: true).font(Theme.small)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if picks.count > 1 || session.offersPartial(id) {
                                let options: [PracticeVerdict] = session.offersPartial(id) ? [.gotIt, .partly, .missed] : [.gotIt, .missed]
                                HStack(spacing: 6) {
                                    ForEach(options, id: \.self) { grade in
                                        PracticeGradeButton(verdict: grade, selected: grade == chosen, compact: true) {
                                            session.choose(grade, skill: id)
                                        }.accessibilityHint(row.name)
                                    }
                                }.padding(.leading, 8)
                            }
                        }.frame(minHeight: 26)
                    }
                }
            }
        }
    }
}
