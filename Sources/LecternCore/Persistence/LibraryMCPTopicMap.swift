import Foundation

extension LibraryMCPReader {
    public enum MapTarget { case outline, theme(UUID), topic(UUID) }

    public func topicMap(moduleID: UUID, target: MapTarget, offset: Int) throws -> [String: Any] {
        guard (1...1_000_000).contains(offset) else { throw LibraryError.invalid("Invalid offset.") }
        return try withStorageSnapshot(moduleID: moduleID) { settings, modules, lectures, storage, pdf in
            guard settings.enabled else { throw LibraryError.unavailable("Enable MCP Connections in Lectern Settings.") }
            guard modules.contains(where: { $0.id == moduleID }) else {
                throw LibraryError.unavailable("This module is unavailable or has not been shared.")
            }
            let workspace: ModuleWorkspace
            switch storage {
            case .sqlite(let db): workspace = try db.workspace(moduleID)
            case .files: workspace = ModuleWorkspace()
            }
            guard let map = workspace.map else {
                return ["module_id": moduleID.uuidString, "has_map": false, "has_themes": false]
            }

            // Only project the visible, committed map. Workspace history, chat, explanations
            // and supplemental material can contain text outside the lecture sharing scope.
            let topics = map.topics.filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned }
            let themes = map.themes
            var result: [String: Any] = [
                "module_id": moduleID.uuidString, "has_map": true, "has_themes": !themes.isEmpty,
                "topic_count": topics.count, "theme_count": themes.count
            ]
            func page<T>(_ rows: [T], size: Int = 30) -> ArraySlice<T> {
                let slice = rows.dropFirst(offset - 1).prefix(size)
                if slice.endIndex < rows.count { result["next_offset"] = offset + slice.count }
                return slice
            }
            func label(_ text: String) -> String {
                guard text.utf8.count > 256 else { return text }
                return String(decoding: text.utf8.prefix(253), as: UTF8.self) + "…"
            }
            func summary(_ topic: TopicMap.Topic) -> [String: Any] {
                ["topic_id": topic.id.uuidString, "title": label(topic.title),
                 "pinned": topic.pinned, "skill_count": topic.visibleSkills.count]
            }
            switch target {
            case .outline:
                if themes.isEmpty {
                    result["topics"] = page(topics).map(summary)
                } else {
                    result["themes"] = page(themes).map {
                        ["theme_id": $0.id.uuidString, "name": label($0.name), "topic_count": $0.topicIDs.count] as [String: Any]
                    }
                }
            case .theme(let id):
                guard let theme = themes.first(where: { $0.id == id }) else {
                    throw LibraryError.unavailable("This theme is unavailable in the shared module.")
                }
                let members = Set(theme.topicIDs)
                result["theme_id"] = id.uuidString
                result["name"] = label(theme.name)
                result["topic_count"] = members.count
                result["topics"] = page(topics.filter { members.contains($0.id) }).map(summary)
            case .topic(let id):
                guard let topic = topics.first(where: { $0.id == id }) else {
                    throw LibraryError.unavailable("This topic is unavailable in the shared module.")
                }
                result.merge(summary(topic)) { _, new in new }
                result["theme_id"] = themes.first { $0.topicIDs.contains(id) }?.id.uuidString
                let exams = workspace.files.filter { $0.kind == .exam }
                var matches: [UUID: Set<String>] = [:]
                for link in map.evidence {
                    guard let skill = link.partID, let exam = exams.first(where: { $0.id == link.fileID }),
                          link.question > 0, link.question <= exam.questions.count else { continue }
                    matches[skill, default: []].insert("\(exam.id)/\(link.question)")
                }
                let active = lectures.filter { !$0.isArchived && $0.moduleID == moduleID && !workspace.excluded.contains($0.id) }
                var current: [UUID: Bool] = [:]
                func citation(_ source: TopicMap.Page) -> [String: Any]? {
                    let key = source.lectureID
                    guard let lecture = active.first(where: { $0.id == key }),
                          source.page > 0, source.page <= lecture.pageCount else { return nil }
                    if current[key] == nil {
                        guard let reading = map.readings[key], let url = try? pdf(moduleID, key) else { return nil }
                        current[key] = (try? LibraryLayout.assetHash(url)) == reading.digest
                    }
                    guard current[key] == true else { return nil }
                    return ["lecture_id": key.uuidString, "lecture_title": label(lecture.name), "page": source.page]
                }
                result["skills"] = page(topic.visibleSkills, size: 8).map { skill -> [String: Any] in
                    let citations = skill.sources.prefix(6).compactMap(citation)
                    return ["skill_id": skill.id.uuidString, "title": label(skill.title), "pinned": skill.pinned,
                            "citations": citations, "citations_incomplete": citations.count < skill.sources.count,
                            "exam_question_count": matches[skill.id]?.count ?? 0]
                }
            }
            return result
        }
    }
}
