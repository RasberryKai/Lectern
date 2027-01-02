import Foundation

/// Kept apart from imported material. Its UUID and solution never change after delivery.
package struct PracticeVariant: Codable, Equatable, Identifiable, Sendable {
    package struct Reference: Codable, Equatable, Sendable {
        package let fileID, taskID: UUID
        package let number, page: Int
        package var lectureDigest: String? = nil
    }
    package let id: UUID
    package let topicID, skillID: UUID
    let title, preferences: String
    let inventory: [UUID]
    package let references: [Reference]
    let question, solution, coverage: String

    package var matchedKey: Bool? = nil
    var rubrics: [PracticeRubric]? = nil
    // Absent in pre-input libraries. Never reinterpret old prompts or choices as new fields.
    var input: PracticeTask.Field? = nil

    struct Part: Codable, Equatable, Sendable {
        let question, solution: String
        let key: VariantAnswer
        let rubrics: [PracticeRubric]
        var input: PracticeTask.Field? = nil
    }
    var context: String? = nil
    var parts: [Part]? = nil
    var criteria: [PracticeRubric]? { parts?.flatMap(\.rubrics) ?? rubrics }

    // A legacy single solution or shared criterion cannot safely grade several
    // answers. Only project explicitly paired, lettered solutions and unique steps.
    private var legacyParts: (String, [Part])? {
        guard let rubrics, let questions = ExerciseStatement(question, type: "written"),
              let answers = ExerciseStatement("Solutions:\n" + solution, type: "written"),
              answers.stem == "Solutions:", questions.prompts.count == answers.prompts.count,
              questions.prompts.count <= 26 else { return nil }
        var mapped = Array(repeating: [PracticeRubric](), count: questions.prompts.count)
        for row in rubrics {
            let matches = questions.prompts.indices.filter { questions.prompts[$0].contains(row.step) }
            guard matches.count == 1, let index = matches.first, !questions.stem.contains(row.step) else { return nil }
            mapped[index].append(PracticeRubric(task: id, part: index, skill: row.skillID, title: row.title,
                                               step: row.step, criterion: row.criterion, source: row.source))
        }
        guard mapped.allSatisfy({ !$0.isEmpty }) else { return nil }
        return (questions.stem, mapped.indices.map { index in
            Part(question: questions.prompts[index], solution: answers.prompts[index],
                 key: .init(kind: .written, value: ""), rubrics: mapped[index])
        })
    }

    package var task: PracticeTask {
        let split = parts.map { (context ?? "", $0) } ?? (input == nil ? legacyParts : nil)
        if let (stem, steps) = split, steps.count > 1 {
            return .init(id: id, source: "AI-generated exercise", title: title, facts: stem,
                         parts: steps.map { step in
                .init(skillID: step.rubrics.first?.skillID ?? skillID, name: "Practice", prompt: step.question,
                      hint: "", solution: step.solution, field: step.input ?? .written, rubrics: step.rubrics, generatedKey: step.key)
            })
        }
        let criteria = rubrics ?? [PracticeRubric(task: id, part: 0, skill: skillID, title: title,
                                                 step: question, criterion: title)]
        return .init(id: id, source: "AI-generated exercise", title: title, facts: references.first?.lectureDigest == nil ? "Based on your linked exercises" : "Based on cited lecture slides",
              parts: [.init(skillID: skillID, name: "Practice", prompt: question, hint: "", solution: solution, field: input ?? .written,
                            rubrics: criteria, generatedKey: input == nil ? nil : .init(kind: .written, value: ""))])
    }
}

extension PracticeTask.Part {
    package var locallyKeyed: Bool {
        guard generatedKey != nil else { return false }
        switch field {
        case .matching, .solve: return true
        default: return false
        }
    }
}

package struct VariantScope: Sendable {
    let moduleID, topicID, skillID: UUID
    let title, preferences: String
    let references: [PracticeVariant.Reference]
    let prior: [PracticeVariant]
    let candidates: [UUID: String]
    package let pending: PracticeVariant?
    let revision: Int
    let presented: Set<UUID>
    let preferSlides: Bool
    let lectureSlots: [UUID: Int]
    // Only the continuous queue has a live focus. Standalone actions keep their inventory limit.
    let topicFocus: Set<UUID>?
    package var target: UUID { skillID }
    package var skillName: String { title }

    package static func preferenceID(_ module: Module) -> String {
        PromptBuilder.hash(module.aiNotes + "\n" + String(describing: module.examDate))
    }

    package init?(module: Module, workspace: ModuleWorkspace, catalog: PracticeCatalog, topicID: UUID, skillID: UUID,
                  presented: Set<UUID> = [], topicFocus: Set<UUID>? = nil, preferSlides: Bool = false) {
        self.preferSlides = preferSlides
        self.topicFocus = topicFocus
        guard topicFocus?.contains(skillID) != false else { return nil }
        self.presented = presented
        guard module.archivedAt == nil,
              let topic = catalog.topics.first(where: { $0.id == topicID }),
              let skill = topic.visibleSkills.first(where: { $0.id == skillID }) else { return nil }
        let completed = catalog.completion.finished
        var refs = [PracticeVariant.Reference]()
        let pages = workspace.citations(skill, module: module)
        let useSlides = preferSlides && !pages.isEmpty
        for sheet in catalog.sheets(for: .topic(topicID)) where !useSlides {
            for entry in sheet.entries where entry.skills.contains(skillID) {
                let task = sheet.taskID(entry)
                guard completed.contains(task) || presented.contains(task) else { return nil }
                refs.append(.init(fileID: sheet.fileID, taskID: task, number: entry.question, page: entry.page))
            }
        }
        if refs.isEmpty {
            for page in pages {
                guard let digest = workspace.map?.readings[page.lectureID]?.digest else { continue }
                let hash = PromptBuilder.hash("lecture/\(page.lectureID)/\(digest)/\(page.page)")
                let key = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map {
                    String(hash.dropFirst($0.lowerBound).prefix($0.count))
                }.joined(separator: "-")
                guard let identity = UUID(uuidString: key) else { return nil }
                refs.append(.init(fileID: page.lectureID, taskID: identity, number: page.page,
                                  page: page.page, lectureDigest: digest))
            }
        }
        guard !refs.isEmpty else { return nil }
        // Source and target eligibility stay scoped. Supporting steps may belong to another topic.
        let names = Dictionary(catalog.topics.flatMap(\.visibleSkills).map { ($0.id, $0.title) },
                               uniquingKeysWith: { first, _ in first })
        candidates = names
        let history = (workspace.variants ?? []).filter { $0.topicID == topicID && $0.skillID == skillID }
        // A lecture moving to another slot can change its allowed exam format.
        let slots = module.lectureSlots.filter { pair in refs.contains { $0.lectureDigest != nil && $0.fileID == pair.key } }
        lectureSlots = slots
        let format = refs.compactMap { slots[$0.fileID].map(String.init) }.joined(separator: ",")
        let preferencesID = Self.preferenceID(module)
        let fingerprint = preferencesID + (format.isEmpty ? "" : "/slots/" + format)
        let existing = history.last {
            // Retain pre-slot exercises so a partially completed question can resume.
            !completed.contains($0.id) && !presented.contains($0.id) &&
            ($0.preferences == fingerprint || $0.preferences == preferencesID) && $0.topicID == topicID &&
            $0.title == skill.title && $0.inventory == refs.map(\.taskID) &&
            $0.criteria?.allSatisfy { names[$0.skillID] == $0.title } != false
        }
        let inventory = refs.map(\.taskID)
        guard topicFocus != nil || existing != nil || history.filter({ $0.inventory == inventory }).count < 3 else { return nil }
        moduleID = module.id
        self.topicID = topicID
        self.skillID = skillID
        title = skill.title
        preferences = existing?.preferences ?? fingerprint
        references = refs
        prior = history
        pending = existing
        revision = workspace.revision
    }
}

extension LibraryStore {
    /// Rebase only over the learner’s final verdict and newly completed topic explanations.
    package func deliverVariant(_ candidate: PracticeVariant, scope: VariantScope, baseline: ModuleWorkspace,
                                verdict: PracticeAttempt?) throws -> ModuleWorkspace {
        let latest = try workspace(scope.moduleID)
        var allowed = baseline
        // saveExplanation fills an empty detail without advancing the revision.
        // Copy just that addition when the topic inputs still match. Keep the
        // full workspace equality check below for edits, links and other writes.
        for topic in baseline.map?.topics ?? [] where topic.detail == nil &&
            latest.map?.topics.first(where: { $0.id == topic.id })?.detail != nil {
            allowed.takeExplanation(for: topic.id, from: latest)
        }
        if let verdict {
            // An unshown draft is valid across unrelated work only. A resumed exercise
            // has already been shown, so its original question must remain intact.
            if scope.pending == nil, PracticeRecord.results([verdict])[scope.target] != nil {
                throw LectureError.staleSnapshot
            }
            guard let saved = latest.practice?.attempts, saved.last == verdict,
                  Array(saved.dropLast()) == (baseline.practice?.attempts ?? []),
                  latest.practice?.tasks == (baseline.practice?.tasks ?? []) else { throw LectureError.staleSnapshot }
            allowed.practice = latest.practice
            allowed.revision += 1
        }
        let module = try loadModule(moduleID: scope.moduleID)
        guard latest == allowed, baseline.revision == scope.revision,
              let current = VariantScope(module: module, workspace: latest, catalog: PracticeCatalog(latest),
                                         topicID: scope.topicID, skillID: scope.skillID, presented: scope.presented, topicFocus: scope.topicFocus, preferSlides: scope.preferSlides),
              scope.preferences == current.preferences, current.references == scope.references,
              current.title == scope.title, current.candidates == scope.candidates, current.pending == scope.pending, current.prior == scope.prior,
              candidate.topicID == scope.topicID, candidate.skillID == scope.skillID,
              candidate.inventory == scope.references.map(\.taskID), candidate.preferences == current.preferences,
              !scope.presented.contains(candidate.id) else { throw LectureError.staleSnapshot }
        try Task.checkCancellation()
        _ = try citedText(current)
        if let pending = current.pending {
            guard candidate == pending else { throw LectureError.staleSnapshot }
            return latest
        }
        return try saveVariant(candidate, scope: current)
    }

    func saveVariant(_ candidate: PracticeVariant, scope: VariantScope) throws -> ModuleWorkspace {
        try changeWorkspace(scope.moduleID, expected: scope.revision) { workspace, _ in
            try Task.checkCancellation()
            let module = try moduleUnlocked(scope.moduleID)
            guard let current = VariantScope(module: module, workspace: workspace, catalog: PracticeCatalog(workspace),
                                             topicID: scope.topicID, skillID: scope.skillID, presented: scope.presented, topicFocus: scope.topicFocus, preferSlides: scope.preferSlides),
                  current.pending == nil, current.preferences == scope.preferences,
                  current.references == scope.references, current.candidates == scope.candidates,
                  candidate.criteria?.contains(where: { $0.skillID == scope.skillID }) == true,
                  candidate.criteria?.allSatisfy({ current.candidates[$0.skillID] == $0.title }) == true else { throw LectureError.staleSnapshot }
            workspace.variants = (workspace.variants ?? []) + [candidate]
        }
    }
}
