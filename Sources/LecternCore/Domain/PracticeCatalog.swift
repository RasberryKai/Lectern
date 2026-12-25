import Foundation

/// Completion follows submitted work, not mastery or the number of sessions.
/// Empty placeholders preserve the source indices of skipped multipart answers.
package struct PracticeCompletion: Sendable {
    package private(set) var finished = Set<UUID>()
    private var partial: [UUID: [Int: PracticeAttempt.Response]] = [:]

    package init(_ record: PracticeRecord?, visible: [UUID: [Int]] = [:]) {
        for attempt in record?.attempts ?? [] where !finished.contains(attempt.taskID) {
            let indices = attempt.sourceParts ?? Array(attempt.responses.indices)
            guard !indices.isEmpty, indices.count == attempt.responses.count else { continue }
            for (index, response) in zip(indices, attempt.responses) where response.hasWork {
                partial[attempt.taskID, default: [:]][index] = response
            }
            // An older A/C submission cannot settle a newly restored B.
            let required = visible[attempt.taskID] ?? indices
            if required.allSatisfy({ partial[attempt.taskID]?[$0] != nil }) {
                finished.insert(attempt.taskID)
                partial[attempt.taskID] = nil
            }
        }
    }

    package func previous(_ task: PracticeTask) -> [Int: PracticeAttempt.Response] {
        (partial[task.id] ?? [:]).filter { task.visibleParts.contains($0.key) }
    }
}

/// One eligibility path for topic counts, theme counts, session order and save validation.
/// Only edited worksheets need their current source indices projected.
public struct PracticeCatalog: Sendable {
    package private(set) var completion: PracticeCompletion
    private var visible: [UUID: [Int]] = [:]
    package let topics: [TopicMap.Topic]
    private let groups: [TopicMap.Group]
    private var sheetsByTopic = [UUID: [PracticePilot]]()
    var bySkill = [UUID: Set<UUID>]()

    package init(_ workspace: ModuleWorkspace) {
        completion = PracticeCompletion(workspace.practice)
        topics = (workspace.map?.topics ?? []).filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned }
        groups = workspace.map?.themes ?? []
        guard let map = workspace.map else { return }
        var observed = [UUID: Set<UUID>]()
        for attempt in workspace.practice?.attempts ?? [] {
            for (id, _) in attempt.independent { observed[attempt.taskID, default: []].insert(id) }
        }
        let evidence = Dictionary(grouping: map.evidence, by: \.fileID)
        for file in workspace.files where file.kind == .exercises && file.validIndex && !file.digest.isEmpty {
            let linked = Set((evidence[file.id] ?? []).compactMap(\.partID))
            for topic in topics where topic.visibleSkills.contains(where: { linked.contains($0.id) }) {
                guard var sheet = PracticePilot.template(topicID: topic.id, file: file, workspace: workspace) else { continue }
                // Only an actual, reviewed observation makes a legacy secondary
                // skill eligible for a later worksheet review.
                for i in sheet.entries.indices {
                    let entry = sheet.entries[i]
                    if let seen = observed[sheet.taskID(entry)] {
                        sheet.entries[i].linkedSkills = entry.skills + topic.visibleSkills.map(\.id).filter {
                            seen.contains($0) && !entry.skills.contains($0)
                        }
                    }
                }
                if let edits = workspace.partEdits,
                   sheet.entries.contains(where: { edits[sheet.taskID($0)] != nil }),
                   let material = try? sheet.material(in: workspace) {
                    for task in material where edits[task.id] != nil {
                        visible[task.id] = task.visibleParts
                    }
                }
                sheetsByTopic[topic.id, default: []].append(sheet)
                for entry in sheet.entries {
                    for skill in entry.skills { bySkill[skill, default: []].insert(sheet.taskID(entry)) }
                }
            }
        }
        if !visible.isEmpty { completion = completion(for: workspace.practice) }
    }

    func completion(for record: PracticeRecord?) -> PracticeCompletion {
        PracticeCompletion(record, visible: visible)
    }

    package func hasUnseenWorksheet(in scope: PracticeScope, record: PracticeRecord?, presented: Set<UUID> = []) -> Bool {
        let completed = completion(for: record).finished.union(presented)
        return sheets(for: scope).contains { sheet in
            sheet.entries.contains { !completed.contains(sheet.taskID($0)) }
        }
    }

    package struct Target: Sendable {
        package let topic, skill: UUID
        package let hasSlides: Bool
    }

    /// Shared by the map actions and the live queue. Map membership alone is not evidence.
    package func targets(in scope: PracticeScope, workspace: ModuleWorkspace, module: Module) -> [Target] {
        guard !module.isArchived else { return [] }
        return members(scope).flatMap { topic in
            topic.visibleSkills.compactMap { skill -> Target? in
                let slides = !workspace.citations(skill, module: module).isEmpty
                guard slides || hasWorksheet(skill.id) else { return nil }
                return Target(topic: topic.id, skill: skill.id, hasSlides: slides)
            }
        }
    }

    package func hasWorksheet(_ skill: UUID) -> Bool { bySkill[skill] != nil }

    package func members(_ scope: PracticeScope) -> [TopicMap.Topic] {
        switch scope {
        case .module: return topics
        case .topic(let id): return topics.filter { $0.id == id }
        case .theme(let id):
            guard let group = groups.first(where: { $0.id == id }) else { return [] }
            return topics.filter { group.topicIDs.contains($0.id) }
        }
    }

    package func sheets(for scope: PracticeScope) -> [PracticePilot] {
        members(scope).flatMap { sheetsByTopic[$0.id] ?? [] }
    }
}
