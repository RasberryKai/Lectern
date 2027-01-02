import Foundation
import LecternCore

/// Reconcile actual IDs, not semantic guesses. A split can change a topic title but never a task.
/// On an initially empty map the lowest numbered member survives an accepted merge.
struct Lineage: Codable {
    struct MergePlan: Decodable {
        let parts: [[Int]]
        let topics: [[Int]]
    }
    let candidates: [String: [UUID]]
    let redirects: [String: UUID]
    let review: String
    let visible: Int

    init(run: Generation, root: URL, calls: [Call]) throws {
        let before = try load(TopicMap.self, root.appending(path: "before-review.json"))
        let old = before.topics.flatMap(\.parts)
        let final = run.map.topics.flatMap(\.parts)
        let remaining = Dictionary(grouping: final, by: \.id)
        let proposed = calls.last.flatMap { call in
            call.response.flatMap { try? JSONDecoder().decode(MergePlan.self, from: Data($0.content.utf8)) }
        }
        let changed = before.topics.count != run.map.topics.count || old.count != final.count
        if changed {
            review = "merged"
        } else if let proposed {
            review = proposed.parts.isEmpty && proposed.topics.isEmpty ? "unchanged" : "merge declined"
        } else {
            review = old.count < 2 ? "not needed" : "unavailable"
        }
        visible = run.map.topics.filter { !$0.hidden }.flatMap(\.visibleSkills).count

        var destinations: [String: UUID] = [:]
        for (i, part) in old.enumerated() {
            var id = part.id
            if remaining[id] == nil {
                let groups = proposed?.parts.filter { $0.contains(i + 1) } ?? []
                guard groups.count == 1, let winner = groups.first?.min(), old.indices.contains(winner - 1) else {
                    throw LibraryError.invalid("Unexplained removal of skill \(part.id)")
                }
                id = old[winner - 1].id
                destinations[part.id.uuidString] = id
            }
            guard let matches = remaining[id], matches.count == 1, let survivor = matches.first,
                  Set(part.sources).isSubset(of: Set(survivor.sources)) else {
                throw LibraryError.invalid("Grouping lost evidence for \(part.id)")
            }
        }
        redirects = destinations

        var links: [String: [UUID]] = [:]
        for (lectureID, slot) in run.slots {
            guard let readings = run.readings[slot] else { throw LibraryError.invalid("Missing reading") }
            for (index, reading) in readings.enumerated() {
                let id = "\(slot)-\(index + 1)"
                let matches = old.filter { part in
                    part.title == reading.task && Set(reading.pages).isSubset(of:
                        Set(part.sources.filter { $0.lectureID == lectureID }.map(\.page)))
                }
                try require(!matches.isEmpty, "Unexplained candidate loss \(id)")
                // Keep all possible resolutions when identical titles and pages are ambiguous.
                links[id] = matches.map { destinations[$0.id.uuidString] ?? $0.id }
            }
        }
        candidates = links
    }
}
