import Foundation

extension TopicMap {
    public struct Group: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var name: String
        public var topicIDs: [UUID]
    }

    struct Placement: Codable, Sendable {
        let name: String
        let topics: [Int]
    }

    /// The threshold applies when creating themes. Visibility only filters established membership.
    public var themes: [Group] {
        let visible = Set(topics.filter { !$0.hidden }.map(\.id))
        guard let groups = contents.themes else { return [] }
        var remaining = visible
        var result: [Group] = []
        for var group in groups {
            group.topicIDs.removeAll { !visible.contains($0) }
            guard !group.topicIDs.isEmpty else { continue }
            for id in group.topicIDs where remaining.remove(id) == nil { return [] }
            result.append(group)
        }
        return remaining.isEmpty ? result : []
    }

    mutating func trimThemes() {
        guard var groups = contents.themes else { return }
        let ids = Set(topics.map(\.id))
        for i in groups.indices { groups[i].topicIDs.removeAll { !ids.contains($0) } }
        contents.themes = groups.filter { !$0.topicIDs.isEmpty }
    }

    public var needsThemeMigration: Bool { contents.themes == nil && !unplaced.isEmpty }

    var unplaced: Set<UUID> {
        let assigned = Set(contents.themes?.flatMap(\.topicIDs) ?? [])
        let visible = topics.filter { !$0.hidden }
        return assigned.isEmpty && visible.count < 20 ? [] : Set(visible.map(\.id)).subtracting(assigned)
    }

    /// Provider numbers address the input snapshot. Publish only a complete partition.
    mutating func place(_ placements: [Placement], numbered: [Int: UUID]) -> Bool {
        var pending = unplaced
        var groups = contents.themes ?? []
        var names = Set<String>()
        for placement in placements {
            let name = placement.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, names.insert(name.lowercased()).inserted, !placement.topics.isEmpty else { return false }
            var ids: [UUID] = []
            for number in placement.topics {
                guard let id = numbered[number], pending.remove(id) != nil else { return false }
                ids.append(id)
            }
            if let i = groups.firstIndex(where: { $0.name == name }) {
                groups[i].topicIDs += ids
            } else {
                guard !groups.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return false }
                groups.append(Group(name: name, topicIDs: ids))
            }
        }
        guard pending.isEmpty else { return false }
        contents.themes = groups
        return true
    }

    mutating func editTheme(_ edit: Edit) throws {
        let invalid = LibraryError.invalid("Choose a topic and theme from this map.")
        let name = edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard edit.part.isEmpty, edit.sources.isEmpty, !name.isEmpty, var groups = contents.themes else { throw invalid }
        if edit.action == .renameTheme {
            guard let i = groups.firstIndex(where: { $0.name == edit.topic }),
                  !groups.contains(where: { $0.id != groups[i].id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
            else { throw invalid }
            groups[i].name = name
        } else {
            guard let topic = topics.first(where: { $0.title == edit.topic }),
                  let i = groups.firstIndex(where: { $0.topicIDs.contains(topic.id) }),
                  let j = groups.firstIndex(where: { $0.name == name }), i != j else { throw invalid }
            groups[i].topicIDs.removeAll { $0 == topic.id }
            groups[j].topicIDs.append(topic.id)
        }
        contents.themes = groups
    }
}
