import Foundation

extension TopicMap {
    /// Temporary, one-based references into a single generation. No provider-authored
    /// IDs, topic or skill titles, pages or question links are ever written back.
    struct Support: Decodable, Sendable {
        let note: Int
        let parts: [Int]
    }

    struct Reconciliation: Decodable, Sendable {
        let topics: [[Int]]
        let parts: [[Int]]
        var themes: [Placement] = []
        var support: [Support] = []
    }

    // Only the optional provider step can fail open. Publishing and cancellation
    // retain the same checks as first-pass generation.
    mutating func reconcile(before: Contents, files: [PracticeFile], required: Bool = false,
                            propose: @Sendable (Review) async throws -> Reconciliation) async throws {
        guard let review = Review(self, before: before, files: files) else { return }
        try Task.checkCancellation()
        let plan: Reconciliation
        do {
            plan = try await propose(review)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if required { throw error }
            return
        }
        try Task.checkCancellation()
        // Validate the two proposals independently against the same snapshot. A failed
        // merge leaves every original number live. A failed grouping never undoes a merge.
        let numbered = Dictionary(uniqueKeysWithValues: topics.enumerated().map { ($0.offset + 1, $0.element.id) })
        let originalParts = topics.flatMap(\.parts)
        if let reviewed = review.applying(plan) { contents = reviewed }
        // Resolve only valid references to surviving lecture-backed skills. The provider
        // cannot supply file IDs, page numbers or edits through these associations.
        if !review.notes.isEmpty {
            var links: [UUID: [Supplement]] = [:]
            let eligible = Set(review.supportIndex.map(\.number))
            for link in plan.support where link.note > 0 && link.note <= review.notes.count {
                let note = review.notes[link.note - 1]
                for number in link.parts where eligible.contains(number) {
                    links[originalParts[number - 1].id, default: []].append(.init(fileID: note.fileID, page: note.page))
                }
            }
            for i in topics.indices {
                for j in topics[i].parts.indices {
                    let id = topics[i].parts[j].id
                    if let pages = links[id] { contents.topics[i].parts[j].attach(pages) }
                }
            }
        }
        if !unplaced.isEmpty { _ = place(plan.themes, numbered: numbered) }
    }

    struct Review: Encodable, Sendable {
        struct Item: Encodable {
            let number: Int
            let title: String
            let existing: Bool
            let sources: [Page]
            let practice: [Practice]
        }
        struct Practice: Encodable {
            let file: UUID
            let question: Int
            let kind: PracticeFile.Kind
            let task: PracticeFile.Question
        }
        struct Section: Encodable {
            let number: Int
            let title: String
            let existing: Bool
            let parts: [Item]
        }
        struct ThemeEntry: Encodable {
            let number: Int
            let title: String
            let theme: String?
        }
        struct Note: Encodable {
            let number: Int
            let fileID: UUID
            let page: Int
            let text: String
        }
        struct SupportedPart: Encodable {
            let number: Int
            let topic, part: String
        }
        static func notes(in files: [PracticeFile]) -> [Note] {
            var result: [Note] = []
            for file in files {
                for note in file.supplementalNotes where note.page > 0 && note.page <= file.pageCount {
                    result.append(Note(number: result.count + 1, fileID: file.id, page: note.page, text: note.text))
                }
            }
            return result
        }
        private enum CodingKeys: CodingKey { case sections, themeIndex, notes, supportIndex }
        let notes: [Note]
        let supportIndex: [SupportedPart]
        let themeIndex: [ThemeEntry]
        private let contents: Contents
        let sections: [Section]

        init?(_ map: TopicMap, before: Contents, files: [PracticeFile]) {
            let oldTopics = Set(before.topics.map(\.id))
            let oldParts = Set(before.topics.flatMap(\.parts).map(\.id))
            let parts = map.topics.flatMap(\.parts)
            guard Set(parts.map(\.id)).count == parts.count,
                  Set(map.topics.map(\.id)).count == map.topics.count else { return nil }
            var practice: [UUID: [Practice]] = [:]
            for link in map.evidence {
                guard let id = link.partID else { continue }
                guard let file = files.first(where: { $0.id == link.fileID }),
                      link.question > 0, link.question <= file.questions.count else { return nil }
                practice[id, default: []].append(.init(file: file.id, question: link.question,
                    kind: file.kind, task: file.questions[link.question - 1]))
            }
            notes = Self.notes(in: files)
            var eligible: [SupportedPart] = []
            var result: [Section] = []
            var offset = 0
            for (index, topic) in map.topics.enumerated() {
                defer { offset += topic.parts.count }
                if !notes.isEmpty && !topic.hidden {
                    for (j, part) in topic.parts.enumerated() where !part.hidden && !part.sources.isEmpty {
                        eligible.append(.init(number: offset + j + 1, topic: topic.title, part: part.title))
                    }
                }
                // Omit the whole section if regrouping could disturb student work.
                guard topic.canRegroup,
                      topic.parts.allSatisfy({ $0.canRegroup && $0.detail == nil && !$0.sources.isEmpty }) else { continue }
                let items = topic.parts.enumerated().map { position, part in
                    Item(number: offset + position + 1, title: part.title, existing: oldParts.contains(part.id),
                         sources: part.sources, practice: practice[part.id] ?? [])
                }
                result.append(Section(number: index + 1, title: topic.title, existing: oldTopics.contains(topic.id), parts: items))
            }
            let candidates = result.flatMap(\.parts)
            let needsPlacement = !map.unplaced.isEmpty
            supportIndex = eligible
            guard !eligible.isEmpty || needsPlacement || (candidates.count > 1 && candidates.contains(where: { !$0.existing })) else { return nil }
            let groups = map.contents.themes ?? []
            themeIndex = needsPlacement ? map.topics.enumerated().compactMap { i, topic in
                guard !topic.hidden else { return nil }
                return ThemeEntry(number: i + 1, title: topic.title,
                                  theme: groups.first { $0.topicIDs.contains(topic.id) }?.name)
            } : []
            contents = map.contents
            sections = result
        }

        // A group can absorb new items into one published identity. Never retire
        // a published ID. Otherwise the earliest item wins, independent of reply order.
        private func destinations(_ groups: [[Int]], allowed: Set<Int>, existing: Set<Int>) -> [Int: Int]? {
            var used = Set<Int>()
            var result: [Int: Int] = [:]
            for group in groups {
                let members = Set(group)
                let saved = members.intersection(existing)
                guard members.count >= 2, members.count == group.count, members.isSubset(of: allowed),
                      used.isDisjoint(with: members), saved.count <= 1,
                      let target = saved.first ?? members.min() else { return nil }
                used.formUnion(members)
                for member in members where member != target { result[member] = target }
            }
            return result
        }

        func applying(_ plan: Reconciliation) -> Contents? {
            let items = sections.flatMap(\.parts)
            guard let topics = destinations(plan.topics, allowed: Set(sections.map(\.number)),
                                           existing: Set(sections.filter(\.existing).map(\.number))),
                  let parts = destinations(plan.parts, allowed: Set(items.map(\.number)),
                                          existing: Set(items.filter(\.existing).map(\.number))) else { return nil }
            var result = contents
            var flat = contents.topics.flatMap(\.parts)
            var owners: [Int] = []
            for (i, topic) in contents.topics.enumerated() {
                owners += Array(repeating: topics[i + 1] ?? i + 1, count: topic.parts.count)
            }
            var redirects: [UUID: UUID] = [:]
            for source in parts.keys.sorted() {
                guard let target = parts[source], owners[source - 1] == owners[target - 1] else { return nil }
                let part = flat[source - 1]
                redirects[part.id] = flat[target - 1].id
                var seen = Set(flat[target - 1].sources)
                flat[target - 1].attach(part.supportingPages)
                flat[target - 1].sources += part.sources.filter { seen.insert($0).inserted }
            }
            for i in result.evidence.indices {
                if let id = result.evidence[i].partID, let target = redirects[id] { result.evidence[i].partID = target }
            }
            for i in result.topics.indices { result.topics[i].parts = [] }
            for (i, part) in flat.enumerated() where parts[i + 1] == nil {
                result.topics[owners[i] - 1].parts.append(part)
            }
            result.topics.removeAll { $0.parts.isEmpty }
            // Ask AI addresses parts by title within a topic. Don't introduce ambiguity.
            // Only reviewed sections can merge. Preserve student-managed sections verbatim,
            // including any larger than the automatic limit.
            let reviewed = Set(sections.map { contents.topics[$0.number - 1].id })
            for topic in result.topics where reviewed.contains(topic.id) {
                guard topic.parts.count <= TopicMap.automaticSkillLimit,
                      Set(topic.parts.map(\.title)).count == topic.parts.count else { return nil }
            }
            return result
        }
    }
}

// Reject extra operations even when a provider does not enforce the output schema.
extension TopicMap.Reconciliation {
    private struct Field: Decodable {
        let merges: [[Int]]?
        let placements: [TopicMap.Placement]?
        let support: [TopicMap.Support]?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            merges = try? value.decode([[Int]].self)
            placements = try? value.decode([TopicMap.Placement].self)
            support = try? value.decode([TopicMap.Support].self)
        }
    }

    init(from decoder: Decoder) throws {
        let reply = try [String: Field](from: decoder)
        guard Set(reply.keys).isSubset(of: ["topics", "parts", "themes", "support"]) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown review operation"))
        }
        let placements = reply["themes"]?.placements ?? []
        if let topics = reply["topics"]?.merges, let parts = reply["parts"]?.merges {
            self.init(topics: topics, parts: parts, themes: placements, support: reply["support"]?.support ?? [])
        } else {
            self.init(topics: [], parts: [], themes: placements, support: reply["support"]?.support ?? [])
        }
    }
}
