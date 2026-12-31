import Foundation

/// A display-only sentence. The highlighted range is structural so repeated
/// phrases, punctuation and Unicode never need to be located by substring.
package struct KnowledgeSentence: Codable, Equatable, Sendable, Identifiable {
    package let paragraph: Int
    package let before: String
    package let highlight: String
    package let after: String
    package let noteIDs: [UUID]
    let versions: [UUID]
    package var id: UUID { noteIDs[0] }

    init(paragraph: Int, before: String = "", highlight: String, after: String = "", notes: [ModuleNote]) {
        self.paragraph = paragraph
        self.before = before
        self.highlight = highlight
        self.after = after
        noteIDs = notes.map(\.id)
        versions = notes.map(\.change)
    }

    func matches(_ current: [UUID: ModuleNote]) -> Bool {
        !noteIDs.isEmpty && !highlight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            noteIDs.count == versions.count &&
            zip(noteIDs, versions).allSatisfy { current[$0]?.change == $1 }
    }
}

/// Validate the cache on *read*, including when another process has written
/// the library. A stale clause never supplies clickable IDs or visible claims.
package struct KnowledgeText: Equatable, Sendable {
    package let sentences: [KnowledgeSentence]
    package let pending: Set<UUID>
    package let hasPreviousText: Bool
    let retained: [KnowledgeSentence]
    let replacements: [UUID: Int]

    init(notes: [ModuleNote], saved: [KnowledgeSentence]?) {
        let current = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        let occurrences = Dictionary(grouping: (saved ?? []).flatMap(\.noteIDs), by: { $0 })
        let cache = (saved ?? []).enumerated().filter { _, sentence in
            !sentence.noteIDs.isEmpty && sentence.noteIDs.allSatisfy { occurrences[$0]?.count == 1 }
        }
        let stable = cache.map(\.element).filter { $0.matches(current) }
        let missing = Set(current.keys).subtracting(stable.flatMap(\.noteIDs))
        var positions = [UUID: Int]()
        var display = [KnowledgeSentence]()
        for (index, sentence) in cache {
            if sentence.matches(current) {
                display.append(sentence)
            } else {
                for id in sentence.noteIDs {
                    guard let note = current[id] else { continue }
                    positions[id] = index
                    display.append(.init(paragraph: sentence.paragraph, highlight: note.text, notes: [note]))
                }
            }
        }
        for note in notes where missing.contains(note.id) && positions[note.id] == nil {
            display.append(.init(paragraph: display.last?.paragraph ?? 0, highlight: note.text, notes: [note]))
        }
        hasPreviousText = !cache.isEmpty
        sentences = display
        retained = stable
        pending = missing
        replacements = positions
    }
}

extension Module {
    package var knowledgeText: KnowledgeText { .init(notes: activeNotes, saved: knowledge.text) }
}

extension ModuleKnowledge {
    // Keep only displaced sentences for Undo. Never attach generated prose
    // to chat messages, AI tool scopes or external note receipts.
    struct Displaced: Codable, Equatable, Sendable {
        let index: Int
        let sentence: KnowledgeSentence
    }

    mutating func recordTextChange(_ receipt: ModuleNoteReceipt) {
        let ids = Set(receipt.notes.map(\.id))
        let displaced = (text ?? []).enumerated().compactMap { index, sentence in
            ids.isDisjoint(with: sentence.noteIDs) ? nil : Displaced(index: index, sentence: sentence)
        }
        if !displaced.isEmpty {
            if previousText == nil { previousText = [:] }
            previousText?[receipt.id] = displaced
        }
        // Prune fully removed sentences now, including the last one. Groups
        // with surviving members remain as invalidation markers until rewritten.
        let active = Set(notes.lazy.filter { !$0.removed }.map(\.id))
        text?.removeAll { active.isDisjoint(with: $0.noteIDs) }
    }

    mutating func restoreText(_ receipt: ModuleNoteReceipt) {
        let current = Dictionary(uniqueKeysWithValues: notes.filter { !$0.removed }.map { ($0.id, $0) })
        let displaced = previousText?.removeValue(forKey: receipt.id) ?? []
        let valid = displaced.filter { $0.sentence.matches(current) }
        let restoring = Set(valid.flatMap(\.sentence.noteIDs))
        text?.removeAll { sentence in
            !restoring.isDisjoint(with: sentence.noteIDs) || !sentence.noteIDs.contains { current[$0] != nil }
        }
        for item in valid {
            var restored = text ?? []
            restored.insert(item.sentence, at: min(item.index, restored.count))
            text = restored
        }
    }
}
