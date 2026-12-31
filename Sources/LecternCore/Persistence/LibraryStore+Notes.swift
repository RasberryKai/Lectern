import Foundation

extension LibraryStore {
    func updateKnowledge<T>(_ moduleID: UUID, _ body: (inout Module) throws -> T) throws -> T {
        try locked {
            var module = try moduleUnlocked(moduleID)
            try requireEditable(module)
            let result = try body(&module)
            if let sqlite { try sqlite.saveKnowledge(module) } else { try saveModule(module) }
            return result
        }
    }

    @discardableResult public func changeNotes(moduleID: UUID, edits: [ModuleNoteEdit], source: String,
                                               evidence: [String], expected: [ModuleNote]? = nil, manual: Bool = false) throws -> ModuleNoteReceipt? {
        try updateKnowledge(moduleID) {
            if let expected {
                let ids = Set(edits.compactMap(\.id))
                guard $0.activeNotes.filter({ ids.contains($0.id) }) == expected.filter({ ids.contains($0.id) })
                else { throw LectureError.staleSnapshot }
            }
            return try $0.knowledge.change(edits, source: source, evidence: evidence, manual: manual)
        }
    }

    public func undoNotes(moduleID: UUID, receipt: ModuleNoteReceipt) throws {
        try updateKnowledge(moduleID) { try $0.knowledge.undo(receipt) }
    }

    public func moveInstructions(moduleID: UUID, original: String, notes: [String]) throws {
        try updateKnowledge(moduleID) { module in
            guard module.needsInstructionMove, module.instructions == original else { throw LectureError.staleSnapshot }
            // The model chooses boundaries only. Verify all words and punctuation, including duplicates.
            func words(_ s: String) -> [Substring] { s.split(whereSeparator: \.isWhitespace) }
            guard !notes.isEmpty, notes.flatMap(words) == words(original), notes.allSatisfy({ !words($0).isEmpty })
            else { throw AIError.invalidResponse("The split changed the wording. Try again or move as one note.") }
            let moved = notes.map { ModuleNote(text: $0, source: "Module instructions", evidence: []) }
            module.knowledge.notes.insert(contentsOf: moved, at: 0)
            module.knowledge.moved = true
        }
    }
}

extension JobRunner {
    public func splitInstructions(module: Module, backend: AIBackend, model: String) async throws {
        struct Split: Decodable { let notes: [String] }
        let prompt = try await module.studyContext(rules: store.loadRules()) + """
        Split the following original module instructions into separate notes, one wish each.
        Preserve the exact wording, order, punctuation, and repetitions. Split only at whitespace.
        Do not summarize or add anything. Original: \(try PromptBuilder.json(module.instructions))
        """
        let split = try await moduleRequest(Split.self, backend: backend, model: model, prompt: prompt,
            schema: #"{"type":"object","additionalProperties":false,"required":["notes"],"properties":{"notes":{"type":"array","items":{"type":"string"}}}}"#)
        try Task.checkCancellation()
        try await store.moveInstructions(moduleID: module.id, original: module.instructions, notes: split.notes)
    }
}

extension LibraryStore {
    /// Eligible only while the notes sidebar is on screen. Comparing and
    /// claiming the date under the same lock also handles multiple windows.
    package func claimExamHint(moduleID: UUID, now: Date = Date(), timeZone: TimeZone = .current) throws -> Bool {
        try locked {
            var module = try moduleUnlocked(moduleID)
            guard !module.isArchived, !module.needsInstructionMove,
                  let date = module.examDate, module.knowledge.examHintDate != date,
                  (1...21).contains(date.daysRemaining(from: now, timeZone: timeZone)) else { return false }
            module.knowledge.examHintDate = date
            if let sqlite { try sqlite.saveKnowledge(module) } else { try saveModule(module) }
            return true
        }
    }
}
