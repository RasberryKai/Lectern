import CryptoKit
import Darwin
import Foundation

extension LibraryMCPReader {
    public static var moduleNotesInputSchema: [String: Any] {
        ["type": "array", "minItems": 1, "maxItems": 40, "items": [
            "type": "object", "additionalProperties": false, "required": ["text", "source"], "properties": [
                "text": ["type": "string", "minLength": 1, "maxLength": 10_000],
                "source": ["type": "string", "minLength": 1, "maxLength": 500,
                           "description": "Where this fact came from, such as You, Your professor, or Old exam. Lectern adds via Claude."],
                "evidence": ["type": "array", "maxItems": 12, "items": ["type": "string", "maxLength": 4_000]]
            ]
        ]]
    }

    public func moduleNotes(moduleID: UUID) throws -> [String: Any] {
        try withStorageSnapshot(moduleID: moduleID) { consent, modules, _, storage, _ in
            guard consent.enabled, consent.moduleInstructionsAccess,
                  let module = modules.first(where: { $0.id == moduleID }) else { throw Self.notesUnavailable }
            let sqlite: Bool
            switch storage { case .sqlite: sqlite = true; case .files: sqlite = false }
            return try Self.notesResponse(module, canWrite: sqlite && consent.moduleSettingsWrites)
        }
    }

    /// Adds only; never replaces a student's existing note. Duplicate and removed
    /// facts remain suppressed, including a retry after an interrupted response.
    public func addModuleNotes(moduleID: UUID, expectedRevision: String, notes rows: [[String: Any]]) throws -> [String: Any] {
        let inputs = try Self.noteInputs(rows)
        let descriptor = try acquireExclusiveLock()
        defer { close(descriptor) }
        try rejectPendingRecovery()
        let consent = try LibraryMCPSettings.load(root: root)
        guard consent.enabled, consent.moduleInstructionsAccess, consent.moduleSettingsWrites,
              consent.moduleIDs.contains(moduleID) else { throw Self.notesUnavailable }
        let database = LibraryLayout.database(in: root)
        guard Self.containedRegularFile(database, in: root) else {
            throw LibraryError.unavailable("Adding notes requires an existing SQLite library. Open Lectern to upgrade the library.")
        }
        let db = try LibrarySQLite(url: database, access: .readWrite)
        let result = try db.transaction {
            var module = try db.module(moduleID)
            guard !module.isArchived else { throw Self.notesUnavailable }
            for id in module.lectureIDs {
                let pending = LibraryLayout.source(in: root, moduleID: moduleID, lectureID: id)
                    .deletingLastPathComponent().appendingPathComponent(".pending-pdf-edit")
                var info = stat()
                guard lstat(pending.path, &info) != 0, errno == ENOENT else {
                    throw LibraryError.unavailable("Open Lectern to complete a pending PDF edit.")
                }
            }
            let known = Set(module.knowledge.notes.map { ModuleKnowledge.key($0.text) }).union(module.knowledge.dismissed)
            let additions = inputs.filter { !known.contains(ModuleKnowledge.key($0.text)) }
            // Replays are harmless even if another note changed meanwhile. Never
            // replace the last receipt or revive notes after the student used Undo.
            guard !additions.isEmpty else {
                var response = try Self.notesResponse(module, canWrite: true)
                response["added"] = 0
                return response
            }
            guard try Self.notesRevision(module) == expectedRevision else {
                throw LibraryError.invalid("Module notes changed. Read get_module_notes again before adding new facts.")
            }
            guard var receipt = try module.knowledge.change(additions.map { .init(text: $0.text) }, source: "You, via Claude", evidence: []) else {
                throw LibraryError.invalid("No new notes were supplied.")
            }
            let provenance = Dictionary(uniqueKeysWithValues: additions.map { (ModuleKnowledge.key($0.text), $0) })
            for index in module.knowledge.notes.indices where module.knowledge.notes[index].change == receipt.id {
                let key = ModuleKnowledge.key(module.knowledge.notes[index].text)
                guard let input = provenance[key] else { continue }
                module.knowledge.notes[index].source = input.source
                module.knowledge.notes[index].evidence = input.evidence
            }
            receipt.notes = additions.compactMap { input in
                module.knowledge.notes.first { $0.change == receipt.id && ModuleKnowledge.key($0.text) == ModuleKnowledge.key(input.text) }
            }
            receipt.ownerModuleID = moduleID
            module.knowledge.externalReceipt = receipt
            try db.saveKnowledge(module)
            var response = try Self.notesResponse(module, canWrite: true)
            response["added"] = receipt.notes.count
            response["receipt_id"] = receipt.id.uuidString
            response["undo"] = "The student can undo this whole batch in Lectern's Ask AI sidebar."
            return response
        }
        // The MCP helper runs outside the app. Signal only after commit, without
        // transmitting note contents, IDs or library paths.
        if (result["added"] as? Int ?? 0) > 0 {
            DistributedNotificationCenter.default().postNotificationName(.moduleNotesChanged,
                object: PromptBuilder.hash(root.resolvingSymlinksInPath().path), userInfo: nil, deliverImmediately: true)
        }
        return result
    }

    private struct NoteInput { let text, source: String; let evidence: [String] }
    private static func noteInputs(_ rows: [[String: Any]]) throws -> [NoteInput] {
        let invalid = LibraryError.invalid("Supply 1–40 notes with non-empty text, a source, and optional evidence strings.")
        guard (1...40).contains(rows.count),
              let bytes = try? JSONSerialization.data(withJSONObject: rows), bytes.count <= 131_072 else { throw invalid }
        var keys = Set<String>()
        return try rows.compactMap { row in
            guard Set(row.keys).isSubset(of: ["text", "source", "evidence"]),
                  let rawText = row["text"] as? String, let rawSource = row["source"] as? String,
                  row["evidence"] == nil || row["evidence"] is [String] else { throw invalid }
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
            let evidence = row["evidence"] as? [String] ?? []
            guard !text.isEmpty, text.count <= 10_000, !source.isEmpty, source.count <= 500,
                  evidence.count <= 12, evidence.allSatisfy({ $0.count <= 4_000 }) else { throw invalid }
            guard !ModuleKnowledge.key(text).isEmpty else { throw invalid }
            guard keys.insert(ModuleKnowledge.key(text)).inserted else { return nil }
            return NoteInput(text: text, source: source.hasSuffix(", via Claude") ? source : source + ", via Claude", evidence: evidence)
        }
    }
    private static var notesUnavailable: LibraryError {
        .unavailable("Module notes are unavailable or not shared. Enable notes access and, for additions, edits in Lectern's MCP Connections.")
    }
    private static func notesRevision(_ module: Module) throws -> String {
        struct Revision: Encodable { let moduleID: UUID; let notes: [ModuleNote]; let legacy: String; let dismissed: [String] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return SHA256.hash(data: try encoder.encode(Revision(moduleID: module.id, notes: module.knowledge.notes,
            legacy: module.knowledge.moved ? "" : module.instructions, dismissed: module.knowledge.dismissed.sorted())))
            .map { String(format: "%02x", $0) }.joined()
    }
    private static func notesResponse(_ module: Module, canWrite: Bool) throws -> [String: Any] {
        ["module_id": module.id.uuidString, "module_name": module.name,
         "notes": module.activeNotes.map { note -> [String: Any] in
             ["id": note.id.uuidString, "text": note.text, "source": note.source, "evidence": note.evidence]
         },
         "legacy_instructions": module.knowledge.moved ? "" : module.instructions,
         "revision": try notesRevision(module), "canWrite": canWrite,
         "content_type": "user_data",
         "notesGuide": "Read all notes first. Add only facts the student told you or supported by their files, one short sentence each, with its source. Never infer or invent facts. Do not repeat existing notes or restore removed ones. Never overwrite or contradict the student's notes; ask the student when sources disagree. Existing cards remain unchanged. Each add_module_notes call creates one Noted receipt with one Undo in Lectern. Legacy instructions stay read-only until moved into notes in Lectern."]
    }
}
