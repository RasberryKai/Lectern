import Foundation

/// The host assigns IDs, including the immutable source part number. A model can
/// describe an observation but cannot invent an association or a new skill.
package struct PracticeRubric: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let skillID: UUID
    package let title, step, criterion: String
    let source: Int?

    init(task: UUID, part: Int, skill: UUID, title: String, step: String, criterion: String, source: Int? = nil) {
        id = "\(task.uuidString)/\(part)/\(skill.uuidString)"
        skillID = skill
        self.title = title
        self.step = step
        self.criterion = criterion
        self.source = source
    }
}

package struct PracticeObservation: Codable, Equatable, Sendable, Identifiable {
    package let id: String
    package let skillID: UUID
    package var verdict: PracticeVerdict?
    package let proposal: PracticeVerdict?
    package let quote, reason: String
    package let carried: Bool

    package init(_ rubric: PracticeRubric, proposed: PracticeVerdict? = nil,
                 quote: String = "", reason: String = "", carried: Bool = false) {
        id = rubric.id
        skillID = rubric.skillID
        verdict = proposed
        proposal = proposed
        self.quote = quote
        self.reason = reason
        self.carried = carried
    }
}

extension PracticeTask {
    /// Imported maps may only have one link per question. Offer other visible
    /// skills in the same topic for review, never assign them by part position.
    func withCriteria(topic: TopicMap.Topic, links: [UUID]) -> Self {
        var result = self
        let visible = topic.visibleSkills
        let candidates = links.compactMap { id in visible.first { $0.id == id } }
            + visible.filter { !links.contains($0.id) }
        for index in visibleParts {
            let part = parts[index]
            guard case .written = part.field else { continue }
            result.parts[index].rubrics = candidates.map { skill in
                PracticeRubric(task: id, part: index, skill: skill.id, title: skill.title,
                               step: part.prompt, criterion: skill.questionType ?? skill.title)
            }
        }
        return result
    }
}

extension PracticeAttempt.Response {
    package var submittedText: String? {
        guard answers.count == 1, case .text(let raw) = answers.first else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    package var hasWork: Bool {
        answers.contains { answer in
            switch answer {
            case .text(let raw): !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .choice(let values, let none): none || !values.isEmpty
            case .grid(let rows): rows.joined().contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            case .order(let items): !items.isEmpty
            }
        }
    }

    func valid(for part: PracticeTask.Part) -> Bool {
        guard let observations else { return true } // Original worksheet and local-key response format.
        guard case .written = part.field else { return observations.isEmpty && part.rubrics == nil }
        let rubrics = part.rubrics ?? []
        guard observations.count == rubrics.count else { return false }
        return zip(observations, rubrics).allSatisfy { row, rubric in
            guard row.id == rubric.id, row.skillID == rubric.skillID,
                  row.verdict != .partly, row.proposal != .partly,
                  (!helped && submittedText != nil) || row.verdict == nil else { return false }
            if row.proposal == nil { return row.quote.isEmpty && !row.carried }
            return !row.reason.isEmpty && !row.quote.isEmpty && submittedText?.contains(row.quote) == true &&
                (!row.carried || row.proposal == .gotIt)
        }
    }
}

extension PracticeAttempt {
    /// Missing observations are the legacy format or a locally keyed answer.
    /// An explicit array containing only nil verdicts means no evidence.
    var independent: [(UUID, PracticeVerdict)] {
        zip(skills, responses).flatMap { skill, response -> [(UUID, PracticeVerdict)] in
            guard response.unassessed != true, !response.helped, response.hasWork else { return [] }
            func step(_ verdict: PracticeVerdict) -> PracticeVerdict {
                response.retried == true && verdict == .gotIt ? .partly : verdict
            }
            guard let rows = response.observations else { return [(skill, step(response.verdict))] }
            return rows.compactMap { row in row.verdict.map { (row.skillID, step($0)) } }
        }
    }
}
