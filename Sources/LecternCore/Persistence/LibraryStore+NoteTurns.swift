import Foundation

extension LibraryStore {
    /// Called only inside the library lock and its SQLite transaction. A failed
    /// answer landing rolls back both the note batch and its durable receipt.
    func applyTurnNotesUnlocked(moduleID: UUID, edits: [ModuleNoteEdit], expected: [ModuleNote],
                                evidence: [String]) throws -> ModuleNoteReceipt? {
        guard !edits.isEmpty else { return nil }
        try Task.checkCancellation()
        var module = try moduleUnlocked(moduleID)
        try requireEditable(module)
        let ids = Set(edits.compactMap(\.id))
        guard module.activeNotes.filter({ ids.contains($0.id) }) == expected.filter({ ids.contains($0.id) })
        else { throw LectureError.staleSnapshot }
        let receipt = try module.knowledge.change(edits, source: "You", evidence: evidence)
        if let sqlite { try sqlite.saveKnowledge(module) } else { try saveModule(module) }
        return receipt
    }

    func noteLectureTransaction<Result: Sendable>(moduleID: UUID, lectureID: UUID,
        edits: [ModuleNoteEdit], expected: [ModuleNote], jobID: UUID,
        _ mutation: @Sendable (inout Lecture, ModuleNoteReceipt?) throws -> Result) throws -> (lecture: Lecture, result: Result) {
        try locked {
            try requireEditable(readModule(moduleID))
            let lecture = try readLecture(moduleID, lectureID)
            let question = lecture.chatPath(lecture.jobs.first(where: { $0.id == jobID && $0.state == .running && $0.kind == .chat })?.threadID)
                .flatMap { path in lecture[keyPath: path].messages.last(where: { $0.role == .user })?.text }
            let receipt = try applyTurnNotesUnlocked(moduleID: moduleID, edits: edits, expected: expected, evidence: question.map { [$0] } ?? [])
            return try transactionUnlocked(moduleID: moduleID, lectureID: lectureID) { lecture in
                try mutation(&lecture, receipt)
            }
        }
    }
}
