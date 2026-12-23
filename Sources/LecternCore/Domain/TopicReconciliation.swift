import Foundation

extension TopicMap {
    /// Temporary, one-based references into a single generation. No provider-authored
    /// IDs, titles, pages or question links are ever written back.
    struct Reconciliation: Decodable, Sendable {
        let topics: [[Int]]
        let parts: [[Int]]
    }

    // Only the optional provider step can fail open. Publishing and cancellation
    // retain the same checks as first-pass generation.
    mutating func reconcile(before: Contents, files: [PracticeFile],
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
            return
        }
        try Task.checkCancellation()
        if let reviewed = review.applying(plan) { contents = reviewed }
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
        private enum CodingKeys: CodingKey { case sections }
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
            var result: [Section] = []
            var offset = 0
            for (index, topic) in map.topics.enumerated() {
                defer { offset += topic.parts.count }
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
            guard candidates.count > 1, candidates.contains(where: { !$0.existing }) else { return nil }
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
            guard result.topics.allSatisfy({ $0.parts.count <= 8 && Set($0.parts.map(\.title)).count == $0.parts.count })
            else { return nil }
            return result
        }
    }
}

// Reject extra operations even when a provider does not enforce the output schema.
extension TopicMap.Reconciliation {
    init(from decoder: Decoder) throws {
        let reply = try [String: [[Int]]](from: decoder)
        guard reply.count == 2, let topics = reply["topics"], let parts = reply["parts"] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid merge plan"))
        }
        self.init(topics: topics, parts: parts)
    }
}
