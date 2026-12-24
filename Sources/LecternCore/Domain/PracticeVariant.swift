import Foundation

/// Kept apart from imported material. Its UUID and solution never change after delivery.
package struct PracticeVariant: Codable, Equatable, Identifiable, Sendable {
    package struct Reference: Codable, Equatable, Sendable {
        package let fileID, taskID: UUID
        package let number, page: Int
    }
    package let id: UUID
    package let topicID, skillID: UUID
    let title, preferences: String
    let inventory: [UUID]
    package let references: [Reference]
    let question, solution, coverage: String

    package var matchedKey: Bool? = nil

    package var task: PracticeTask {
        .init(id: id, source: "AI-generated exercise", title: title, facts: "Based on your linked exercises",
              parts: [.init(skillID: skillID, name: "Practice", prompt: question, hint: "", solution: solution, field: .written)])
    }
}

package struct VariantScope: Sendable {
    let moduleID, topicID, skillID: UUID
    let title, preferences: String
    let references: [PracticeVariant.Reference]
    let prior: [PracticeVariant]
    package let pending: PracticeVariant?
    let revision: Int

    static func preferenceID(_ module: Module) -> String {
        PromptBuilder.hash(module.instructions + "\n" + String(describing: module.examDate))
    }

    package init?(module: Module, workspace: ModuleWorkspace, catalog: PracticeCatalog, topicID: UUID, skillID: UUID) {
        guard module.archivedAt == nil,
              let topic = catalog.topics.first(where: { $0.id == topicID }),
              let skill = topic.visibleSkills.first(where: { $0.id == skillID }) else { return nil }
        let completed = Set((workspace.practice?.attempts ?? []).map(\.taskID))
        var refs = [PracticeVariant.Reference]()
        for sheet in catalog.sheets(for: .topic(topicID)) {
            for entry in sheet.entries where entry.skillID == skillID {
                let task = sheet.taskID(entry)
                guard completed.contains(task) else { return nil }
                refs.append(.init(fileID: sheet.fileID, taskID: task, number: entry.question, page: entry.page))
            }
        }
        guard !refs.isEmpty else { return nil }
        let history = (workspace.variants ?? []).filter { $0.skillID == skillID }
        let fingerprint = Self.preferenceID(module)
        let existing = history.last {
            !completed.contains($0.id) && $0.preferences == fingerprint && $0.topicID == topicID &&
            $0.title == skill.title && $0.inventory == refs.map(\.taskID)
        }
        // Bound generation even if a provider keeps suggesting nominally different families.
        guard existing != nil || history.filter({ $0.inventory == refs.map(\.taskID) }).count < 3 else { return nil }
        moduleID = module.id
        self.topicID = topicID
        self.skillID = skillID
        title = skill.title
        preferences = fingerprint
        references = refs
        prior = history
        pending = existing
        revision = workspace.revision
    }
}

extension LibraryStore {
    func saveVariant(_ candidate: PracticeVariant, scope: VariantScope) throws -> ModuleWorkspace {
        try changeWorkspace(scope.moduleID, expected: scope.revision) { workspace, _ in
            try Task.checkCancellation()
            let module = try moduleUnlocked(scope.moduleID)
            guard let current = VariantScope(module: module, workspace: workspace, catalog: PracticeCatalog(workspace),
                                             topicID: scope.topicID, skillID: scope.skillID),
                  current.pending == nil, current.preferences == scope.preferences,
                  current.references == scope.references else { throw LectureError.staleSnapshot }
            workspace.variants = (workspace.variants ?? []) + [candidate]
        }
    }
}
