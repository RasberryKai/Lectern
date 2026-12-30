import Foundation

/// Transient activity for the module overview only. Never forward raw provider
/// arguments, uploaded data or proposal payloads to the UI or progress log.
public enum ModuleAskActivity: Equatable, Sendable {
    case overview(imported: Int, planned: Int)
    case searching(ideas: [String])
    case reading(lectures: [Int], slides: Bool, cards: Bool)
    case topicMap
    case writing
    case noting
}

extension MapLookup {
    /// Called at dispatch, after the provider has decoded the complete tool input.
    package func activity(for tool: String, arguments: [String: Any]) -> ModuleAskActivity? {
        guard let overview else { return nil }
        let prefix = "mcp__lectern__"
        let name = tool.hasPrefix(prefix) ? String(tool.dropFirst(prefix.count)) : tool
        switch name {
        case "list_lectures", "get_module_settings":
            return .overview(imported: overview.states.count, planned: overview.module.plannedLectureCount)
        case "list_themes", "list_topics", "list_skills":
            return .topicMap
        case ChatSourceToolContract.searchName:
            guard let groups = try? ChatSourceToolContract.searchGroups(from: arguments) else { return nil }
            let ideas = groups.prefix(40).map {
                $0.idea.prefix(160).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            return .searching(ideas: ideas)
        case ChatSourceToolContract.lectureName:
            guard let raw = arguments["lectureID"] as? String, let id = UUID(uuidString: raw),
                  let lecture = overview.lectures.first(where: { $0.id == id }),
                  let content = arguments["content"] as? String,
                  ["slides", "cards", "both"].contains(content) else { return nil }
            return .reading(lectures: [lecture.number], slides: content != "cards", cards: content != "slides")
        case ChatSourceToolContract.readName:
            guard let refs = try? ChatSourceToolContract.sourceRefs(from: arguments) else { return nil }
            var slides = false, cards = false
            var lectures = [Int]()
            for ref in refs {
                // SourceSearchService may include a module tag before "L3 S4".
                let parts = ref.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "[]")))
                    .split(whereSeparator: \.isWhitespace).suffix(2)
                guard parts.count == 2, let slot = parts.first, slot.first == "L",
                      let number = Int(slot.dropFirst()), overview.lectures.contains(where: { $0.number == number }),
                      let item = parts.last, let index = Int(item.dropFirst()), index > 0 else { continue }
                switch item.first {
                case "S": slides = true
                case "C": cards = true
                default: continue
                }
                lectures.append(number)
            }
            return lectures.isEmpty ? nil : .reading(lectures: lectures, slides: slides, cards: cards)
        default:
            return nil
        }
    }
}
