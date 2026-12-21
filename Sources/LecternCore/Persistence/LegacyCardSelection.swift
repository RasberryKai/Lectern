import Foundation

/// Decode-only bridge for portable backups and the three pre-removal SQLite layouts.
/// Application models never store a selection or emit membership data.
struct LegacyCardSelection: Decodable {
    enum Choice: Codable { case all, other, generation(UUID), approved }
    struct Preferences: Decodable { let reviewCardScope: Choice? }
    struct Assignment: Decodable {
        let id: UUID
        let inheritedGenerationJobID: UUID?
    }
    static let deferMigration = CodingUserInfoKey(rawValue: "lectern.assembleLegacyLecture")!
    let viewPreferences: Preferences
    var cards: [Assignment]?
    let keepsApprovedCardsInSets: Bool?

    var inherited: [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for card in cards ?? [] { result[card.id] = card.inheritedGenerationJobID }
        return result
    }

    static func decodeBody(_ bytes: Data, version: Int = 1) throws -> Lecture {
        guard version == 1 else { throw LibraryError.unsupportedSchema(version) }
        let decoder = JSONDecoder()
        decoder.userInfo[deferMigration] = true
        return try decoder.decode(Lecture.self, from: bytes)
    }

    func apply(to lecture: inout Lecture, expected: [UUID: UUID]? = nil) throws {
        let selection = viewPreferences.reviewCardScope ?? .all
        if case .all = selection, expected == nil { return }
        let invalid = LibraryError.invalid("Cannot determine the saved card selection for lecture \(lecture.id). No cards were removed.")
        var byID: [UUID: Card] = [:]
        for card in lecture.cards {
            guard byID.updateValue(card, forKey: card.id) == nil else { throw invalid }
        }
        var membership = inherited
        for card in lecture.cards {
            var current = card
            var visited = Set<UUID>()
            // Same resolution as v3: a missing parent or a cycle means the card belongs to no set.
            while visited.insert(current.id).inserted {
                if let id = membership[current.id] { membership[card.id] = id; break }
                switch current.origin {
                case .generated(let id): membership[card.id] = id
                case .manual: break
                case .splitFrom(let parent):
                    if let ancestor = byID[parent] {
                        current = ancestor
                        continue
                    }
                }
                break
            }
        }
        if let expected, expected != membership { throw invalid }
        if case .all = selection { return }
        // Historical portable lectures assigned approved cards to the latest active run.
        if keepsApprovedCardsInSets != true {
            let active = Set(lecture.cards.filter { !$0.isSuperseded }.compactMap { membership[$0.id] })
            var seen = Set<UUID>()
            let order = (lecture.jobs.map(\.id) + lecture.cards.compactMap { membership[$0.id] })
                .filter { active.contains($0) && seen.insert($0).inserted }
            if let latest = order.last {
                for card in lecture.cards where !card.isSuperseded && card.verdict == .good {
                    membership[card.id] = latest
                }
            }
        }
        let keep: UUID?
        switch selection {
        case .generation(let id): keep = id
        case .other: keep = nil
        case .approved, .all: return
        }
        // v3 showed every card when the saved set no longer existed. Never delete cards for a set without any.
        guard lecture.cards.contains(where: { !$0.isSuperseded && membership[$0.id] == keep }) else { return }
        let removed = Set(lecture.cards.filter { membership[$0.id] != keep }.map(\.id))
        guard !removed.isEmpty else { return }
        lecture.cards.removeAll { removed.contains($0.id) }
        for i in lecture.cards.indices { lecture.cards[i].supersededBy?.removeAll(where: removed.contains) }
        if let selected = lecture.viewPreferences.selectedCardID, removed.contains(selected) {
            lecture.viewPreferences.selectedCardID = nil
        }

        func prune(_ points: inout [LearningPoint]) {
            for i in points.indices {
                points[i].cardIDs?.removeAll(where: removed.contains)
                if let id = points[i].draft?.replacesCardID, removed.contains(id) { points[i].draft = nil }
            }
        }
        func clean(_ messages: inout [ChatMessage]) {
            for i in messages.indices {
                messages[i].pendingEdits.removeAll { removed.contains($0.cardID) }
                messages[i].deletionRequests?.removeAll { removed.contains($0.id) }
                messages[i].createdCardIDs?.removeAll(where: removed.contains)
                if let suggestion = messages[i].suggestion,
                   let id = suggestion.cardID ?? suggestion.createdCardID, removed.contains(id) {
                    messages[i].suggestion = nil
                }
            }
        }
        prune(&lecture.learningPoints)
        clean(&lecture.currentChat.messages)
        for i in lecture.archivedChats.indices { clean(&lecture.archivedChats[i].messages) }
        for i in lecture.threads.indices {
            prune(&lecture.threads[i].learningPoints)
            clean(&lecture.threads[i].messages)
        }
    }
}

extension LibrarySQLite {
    func legacySelection(key: [Value], normalized: Bool) throws -> LegacyCardSelection {
        let query = normalized
            ? "SELECT payload FROM lecture_preferences WHERE module_id=? AND lecture_id=?"
            : "SELECT payload FROM lectures WHERE module_id=? AND id=?"
        guard let bytes = try rows(query, key, map: { try $0.data(0) }).first else { throw Self.inconsistent }
        let decoder = JSONDecoder()
        var result: LegacyCardSelection
        if normalized {
            result = LegacyCardSelection(viewPreferences: try decoder.decode(LegacyCardSelection.Preferences.self, from: bytes),
                                         cards: nil, keepsApprovedCardsInSets: true)
        } else {
            result = try decoder.decode(LegacyCardSelection.self, from: bytes)
        }
        result.cards = try rows("SELECT payload FROM cards WHERE module_id=? AND lecture_id=?", key) {
            try decoder.decode(LegacyCardSelection.Assignment.self, from: $0.data(0))
        }
        return result
    }

    func legacyMembership(_ key: [Value]) throws -> [UUID: UUID] {
        let rows = try rows("SELECT card_id,generation FROM card_membership WHERE module_id=? AND lecture_id=?", key) {
            (try $0.id(0), try $0.id(1))
        }
        var result: [UUID: UUID] = [:]
        for (card, id) in rows {
            guard result.updateValue(id, forKey: card) == nil else { throw Self.inconsistent }
        }
        return result
    }
}
