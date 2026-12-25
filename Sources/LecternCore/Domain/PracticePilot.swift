import Foundation

/// Local answer sheet. Never included in a workspace, prompt or export.
public struct PracticePilot: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let question: Int
        let page: Int
        let questionDigest: String
        let skillID: UUID
        var linkedSkills: [UUID]?
        var skills: [UUID] { linkedSkills ?? [skillID] }
        var solutionPage: Int?
        var solution: String
        var verified: Bool
        var numbers: [Number]
        var yesNo: [Decision]?
    }

    struct Decision: Codable, Sendable {
        let label: String
        let answer: Bool
    }

    struct Number: Codable, Sendable {
        let label: String
        let answer: String
    }

    public let topicID, fileID: UUID
    let digest: String
    var entries: [Entry]

    package var linkedSkills: [UUID] { entries.flatMap(\.skills) }

    public static func template(topicID: UUID, file: PracticeFile, workspace: ModuleWorkspace) -> Self? {
        guard file.kind == .exercises, file.validIndex, !file.digest.isEmpty,
              workspace.files.contains(file), let map = workspace.map,
              let topic = map.topics.first(where: { $0.id == topicID && !$0.hidden }) else { return nil }
        // Preserve worksheet ownership and old key IDs. Keep all visible links for assessment.
        let skills = topic.parts.filter { !$0.hidden }.map(\.id)
        let links = Dictionary(grouping: map.evidence.filter { $0.fileID == file.id }, by: \.question)
        var entries = [Entry]()
        for (index, question) in file.questions.enumerated() {
            let ids = Set((links[index + 1] ?? []).compactMap(\.partID))
            guard let skill = skills.first(where: ids.contains) else { continue }

            entries.append(Entry(question: index + 1, page: question.page,
                                 questionDigest: PromptBuilder.hash(question.text), skillID: skill,
                                 linkedSkills: skills.filter(ids.contains), solution: "", verified: false, numbers: []))
        }
        guard !entries.isEmpty else { return nil }
        return Self(topicID: topicID, fileID: file.id, digest: file.digest, entries: entries)
    }

    func taskID(_ entry: Entry) -> UUID {
        // Stable across sessions and key edits, distinct after source or index replacement.
        let identity = "\(fileID)/\(digest)/\(entry.question)/\(entry.page)/\(entry.questionDigest)"
        let hash = PromptBuilder.hash(identity)
        let uuid = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
            String(hash.dropFirst(range.lowerBound).prefix(range.count))
        }.joined(separator: "-")
        return UUID(uuidString: uuid)!
    }

    // Keep the winning topic's exact sheet and key together, even on overlapping links.
    package func applying(_ supplied: [Self], in workspace: ModuleWorkspace) -> Self {
        supplied.first { $0.topicID == topicID && $0.fileID == fileID && (try? $0.material(in: workspace)) != nil } ?? self
    }

    public func material(in workspace: ModuleWorkspace) throws -> [PracticeTask] {
        let invalid = LibraryError.invalid("This pilot does not match the linked exercise questions. Save a fresh template and verify the key.")
        guard let file = workspace.files.first(where: { $0.id == fileID && $0.digest == digest }),
              let current = Self.template(topicID: topicID, file: file, workspace: workspace),
              let topic = workspace.map?.topics.first(where: { $0.id == topicID }),
              entries.count == current.entries.count else { throw invalid }
        return try zip(entries, current.entries).map { entry, original in
            guard entry.question == original.question, entry.page == original.page,
                  entry.questionDigest == original.questionDigest, entry.skillID == original.skillID,
                  entry.solutionPage.map({ (1...file.pageCount).contains($0) }) ?? true else { throw invalid }
            let question = file.questions[entry.question - 1]
            let reference = entry.solution.trimmingCharacters(in: .whitespacesAndNewlines)
            var solution = "No verified key. Review the original and your work before choosing a verdict."
            var field = PracticeTask.Field.written
            if entry.verified {
                guard !reference.isEmpty || entry.solutionPage != nil else { throw invalid }
                solution = reference.isEmpty ? "Compare your work with the solution page." : reference
                if let decisions = entry.yesNo, !decisions.isEmpty {
                    let labels = decisions.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) }
                    guard entry.numbers.isEmpty, decisions.count <= 8, Set(labels).count == labels.count,
                          !labels.contains("") else { throw invalid }
                    field = .matching(rows: labels, columns: ["Yes", "No"], key: decisions.map { $0.answer ? 0 : 1 })
                } else if !entry.numbers.isEmpty {
                    let fields = entry.numbers.map { number in
                        SolveField(prompt: number.label, input: .init(kind: .number, answers: [number.answer],
                                   formats: [.decimalPoint, .decimalComma, .fraction]))
                    }
                    let content = SolveCaseContent(prompt: question.text, fields: fields, explanation: solution)
                    guard content.checkedContent != nil else { throw invalid }
                    field = .solve(content)
                }
            }
            let id = taskID(entry)
            // A verified key describes the entire question. Never infer a key-to-part mapping.
            let raw = file.review?.raw.contains(entry.question - 1) == true
            let needsPage = file.review?.needsPage.contains(entry.question - 1)
            let layout = raw ? nil : file.layouts?[entry.question - 1]?.project(question)
            let legacy = !raw && layout == nil ? ExerciseStatement(question.text, type: question.type) : nil
            if !entry.verified, let prompts = layout?.prompts ?? legacy?.prompts, prompts.count > 1 {
                let stem = layout?.stem ?? legacy?.stem ?? ""
                let parts = prompts.map { prompt in
                    PracticeTask.Part(skillID: entry.skillID, name: prompt, prompt: prompt,
                                      hint: "", solution: solution, field: .written)
                }
                return PracticeTask(id: id, source: file.name, title: "Question \(entry.question)",
                                    facts: "Page \(entry.page)\n\n" + stem, parts: parts, requiresOriginal: needsPage)
                        .projecting(workspace.partEdits)
                        .withCriteria(topic: topic, links: original.skills)
            }
            let single = layout?.prompts.count == 1 ? layout?.prompts.first : nil
            let part = PracticeTask.Part(skillID: entry.skillID, name: "Answer", prompt: single ?? ExerciseStatement.equation(question.text),
                                         hint: "", solution: solution, field: field)
            return PracticeTask(id: id, source: file.name, title: "Question \(entry.question)",
                                facts: "Page \(entry.page)", parts: [part], requiresOriginal: needsPage)
                .withCriteria(topic: topic, links: original.skills)
        }
    }

    public func hasVerifiedSolution(at index: Int) -> Bool {
        entries.indices.contains(index) && entries[index].verified
    }

    package func reference(at index: Int) -> String? {
        guard hasVerifiedSolution(at: index) else { return nil }
        let solution = entries[index].solution.trimmingCharacters(in: .whitespacesAndNewlines)
        return solution.isEmpty ? nil : solution
    }

    package func linkedSkills(at index: Int) -> [UUID] {
        entries.indices.contains(index) ? entries[index].skills : []
    }

    public func pages(at index: Int) -> (question: Int, solution: Int?)? {
        guard entries.indices.contains(index) else { return nil }
        let entry = entries[index]
        return (entry.question, entry.verified ? entry.solutionPage : nil)
    }
}
