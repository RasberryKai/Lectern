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
        let evidence = Dictionary(grouping: map.evidence, by: \.fileID)
        for file in workspace.files where file.kind == .exercises && file.validIndex && !file.digest.isEmpty {
            let linked = Set((evidence[file.id] ?? []).compactMap(\.partID))
            for topic in topics where topic.visibleSkills.contains(where: { linked.contains($0.id) }) {
                guard let sheet = PracticePilot.template(topicID: topic.id, file: file, workspace: workspace) else { continue }
                sheetsByTopic[topic.id, default: []].append(sheet)
                for entry in sheet.entries { bySkill[entry.skillID, default: []].insert(sheet.taskID(entry)) }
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
