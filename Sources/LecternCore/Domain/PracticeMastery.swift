import Foundation

extension PracticeLevel {
    package init(score: Int) {
        self = score < 35 ? .notYet : score < 75 ? .shaky : .solid
    }
}

/// A compact, confirmed projection. Deliberately cannot encode answers, solutions or chat.
struct PracticeEvidence: Encodable, Sendable {
    struct Step: Encodable, Sendable {
        let skill: UUID
        let verdict: PracticeVerdict
        let observation: String
        let role: PracticeRole
        let retry: Bool
        let assisted: Bool
        let transfer: Bool
        let part: Int
    }

    let attemptID: String
    let exercise: UUID
    let time: Date
    let steps: [Step]

    init(_ attempt: PracticeAttempt, skills: Set<UUID>) {
        attemptID = attempt.attemptID
        exercise = attempt.taskID
        time = attempt.finished
        var rows = [Step]()
        for (i, response) in attempt.responses.enumerated() where response.hasWork && response.unassessed != true {
            func add(_ id: UUID, _ grade: PracticeVerdict, _ row: PracticeObservation?) {
                guard skills.contains(id), attempt.skills.indices.contains(i) else { return }
                let observation = row?.observation ?? ""
                let repeatsAnswer = response.submittedText.map { observation.contains($0) } ?? false
                rows.append(Step(skill: id, verdict: grade,
                                 observation: observation.isEmpty || repeatsAnswer ? "Confirmed \(grade.rawValue)." : observation,
                                 role: row?.role ?? (id == attempt.skills[i] ? .primary : .embedded),
                                 retry: response.retried == true, assisted: response.helped,
                                 transfer: row?.transfer == true, part: (attempt.sourceParts?[i] ?? i) + 1))
            }
            if let observations = response.observations {
                for row in observations {
                    if let grade = row.verdict { add(row.skillID, grade, row) }
                }
            } else if !response.helped, attempt.skills.indices.contains(i) { add(attempt.skills[i], response.verdict, nil) }
        }
        steps = rows
    }
}

extension PracticeRecord {
    /// Select twice per skill, then group. Keep all relevant judgments from each selected attempt.
    func recentEvidence(for skills: Set<UUID>, target: UUID? = nil, limit: Int = 5) -> [PracticeEvidence] {
        var counts = [UUID: Int]()
        var primary = [PracticeEvidence](), others = [PracticeEvidence]()
        var seen = Set<String>()
        for attempt in attempts.reversed().sorted(by: { $0.finished > $1.finished }) {
            let item = PracticeEvidence(attempt, skills: skills)
            let ids = Set(item.steps.filter { !$0.assisted }.map(\.skill)).filter { counts[$0, default: 0] < 2 }
            guard !ids.isEmpty, seen.insert(item.attemptID).inserted else { continue }
            for id in ids { counts[id, default: 0] += 1 }
            if let target, ids.contains(target) { primary.append(item) }
            else if others.count < limit { others.append(item) }
            if others.count >= limit && (target.map { counts[$0] == 2 } ?? true) { break }
        }
        return Array((primary + others).prefix(limit))
    }
}
