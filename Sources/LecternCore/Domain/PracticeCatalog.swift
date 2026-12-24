import Foundation

/// One eligibility path for topic counts, theme counts, session order and save validation.
/// No projection parsing or AI work is required to build the index.
public struct PracticeCatalog: Sendable {
    package let topics: [TopicMap.Topic]
    private let groups: [TopicMap.Group]
    private var sheetsByTopic = [UUID: [PracticePilot]]()
    var bySkill = [UUID: Set<UUID>]()

    package init(_ workspace: ModuleWorkspace) {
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
                sheetsByTopic[topic.id, default: []].append(sheet)
                for entry in sheet.entries {
                    for skill in entry.skills { bySkill[skill, default: []].insert(sheet.taskID(entry)) }
                }
            }
        }
    }

    package func hasUnseenWorksheet(in scope: PracticeScope, record: PracticeRecord?) -> Bool {
        let completed = Set((record?.attempts ?? []).map(\.taskID))
        return sheets(for: scope).contains { sheet in
            sheet.entries.contains { !completed.contains(sheet.taskID($0)) }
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
