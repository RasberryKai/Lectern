import Foundation
import PDFKit

extension LibrarySQLite {
    static let workspaceSchema = """
        CREATE TABLE IF NOT EXISTS module_knowledge (
            module_id TEXT PRIMARY KEY REFERENCES modules(id) ON DELETE CASCADE,
            payload BLOB NOT NULL
        ) STRICT;
        CREATE TABLE IF NOT EXISTS module_workspace (
            module_id TEXT PRIMARY KEY REFERENCES modules(id) ON DELETE CASCADE,
            appearance BLOB NOT NULL,
            workspace BLOB
        ) STRICT;
        CREATE TABLE IF NOT EXISTS practice_pdfs (
            module_id TEXT NOT NULL REFERENCES module_workspace(module_id) ON DELETE CASCADE,
            id TEXT NOT NULL,
            pdf BLOB NOT NULL,
            PRIMARY KEY(module_id,id)
        ) STRICT;
        """

    func workspace(_ id: UUID) throws -> ModuleWorkspace {
        return try rows("SELECT workspace FROM module_workspace WHERE module_id=? AND workspace IS NOT NULL",
                               [.text(id.uuidString)]) { try JSONDecoder().decode(ModuleWorkspace.self, from: $0.data(0)) }.first ?? ModuleWorkspace()
    }

    func saveWorkspace(_ workspace: ModuleWorkspace, id: UUID) throws {
        try execute("UPDATE module_workspace SET workspace=? WHERE module_id=?",
                    [.blob(try JSONEncoder().encode(workspace)), .text(id.uuidString)])
    }

    func saveLook(_ look: ModuleLook, id: UUID) throws {
        try execute("""
            INSERT INTO module_workspace(module_id,appearance) VALUES (?,?)
            ON CONFLICT(module_id) DO UPDATE SET appearance=excluded.appearance
            """, [.text(id.uuidString), .blob(try JSONEncoder().encode(look))])
    }
}

extension LibraryStore {
    private func workspaceUnlocked(_ id: UUID) throws -> ModuleWorkspace {
        _ = try moduleUnlocked(id)
        guard let sqlite else { throw LibraryError.invalid("Upgrade this library to SQLite to use practice material and topic maps.") }
        return try sqlite.workspace(id)
    }

    public func workspace(_ id: UUID) throws -> ModuleWorkspace {
        try locked { try workspaceUnlocked(id) }
    }

    @discardableResult
    func changeWorkspace(_ id: UUID, expected: Int? = nil, newRevision: Bool = true,
                         _ change: (inout ModuleWorkspace, LibrarySQLite) throws -> Void) throws -> ModuleWorkspace {
        try locked {
            try requireEditable(moduleUnlocked(id))
            var value = try workspaceUnlocked(id)
            guard let sqlite, expected == nil || value.revision == expected else { throw LectureError.staleSnapshot }
            try change(&value, sqlite)
            if newRevision { value.revision += 1 }
            try sqlite.saveWorkspace(value, id: id)
            guard try workspaceUnlocked(id) == value else { throw LectureError.staleSnapshot }
            return value
        }
    }

    public func practicePDF(moduleID: UUID, file: PracticeFile) throws -> Data {
        try locked {
            guard let pdf = try sqlite?.rows("SELECT pdf FROM practice_pdfs WHERE module_id=? AND id=?",
                [.text(moduleID.uuidString), .text(file.id.uuidString)], map: { try $0.data(0) }).first,
                  PromptBuilder.hash(pdf) == file.digest else { throw LibraryError.invalid("Practice PDF missing or changed.") }
            return pdf
        }
    }

    public func setPracticeKind(_ kind: PracticeFile.Kind?, moduleID: UUID, fileID: UUID,
                                expected: Int? = nil, notes: [PracticeFile.Note]? = nil,
                                questions: [PracticeFile.Question]? = nil, layouts: [Int: ExerciseLayout]? = nil) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID, expected: expected) { value, db in
            try Task.checkCancellation()
            value.map?.discardRedo()
            guard let index = value.files.firstIndex(where: { $0.id == fileID }) else { throw LectureError.staleSnapshot }
            if let kind {
                var file = value.files[index]
                if kind == .other && file.kind != .other {
                    file.savedQuestions = file.questions
                    file.questions = []
                    file.notes = notes ?? file.notes
                } else if kind != .other && file.kind == .other {
                    guard let restored = questions ?? file.savedQuestions else {
                        throw LibraryError.invalid("Read the questions before changing this file.")
                    }
                    if questions != nil { file.layouts = layouts; file.review = nil }
                    file.questions = restored
                    file.savedQuestions = nil
                }
                // A second relabel before refresh must still rebuild the discarded links.
                if (file.kind == .other) != (kind == .other) { value.map?.material[fileID] = nil }
                file.kind = kind
                guard file.validIndex else { throw LibraryError.invalid("Missing or invalid page references in this reading.") }
                value.files[index] = file
            } else {
                value.files.remove(at: index)
                try db.execute("DELETE FROM practice_pdfs WHERE module_id=? AND id=?",
                               [.text(moduleID.uuidString), .text(fileID.uuidString)])
            }
            value.map?.removeStaleMaterial(value.files)
        }
    }

    /// Reorder metadata only. The PDF and all references retain their original ID.
    func movePractice(_ fileID: UUID, moduleID: UUID, to position: Int, expected: Int) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID, expected: expected) { value, _ in
            try Task.checkCancellation()
            guard let index = value.files.firstIndex(where: { $0.id == fileID }),
                  value.files.indices.contains(position) else { throw LectureError.staleSnapshot }
            let file = value.files.remove(at: index)
            value.files.insert(file, at: position)
        }
    }

    func addPractice(_ batch: [(PracticeFile, Data)], moduleID: UUID, after previousID: UUID? = nil) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID) { value, db in
            try Task.checkCancellation()
            value.map?.discardRedo()
            // New batches lead the list. Keep each incremental save beside its predecessor.
            var insertion = previousID.flatMap { id in value.files.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            for (file, pdf) in batch {
                guard !value.files.contains(where: { $0.digest == file.digest }),
                      PromptBuilder.hash(pdf) == file.digest,
                      let document = PDFDocument(data: pdf), !document.isLocked, document.pageCount == file.pageCount,
                      file.validIndex
                else { throw LibraryError.invalid("Duplicate or unreadable practice file, or invalid page reference in \(file.name).") }
                try db.execute("INSERT INTO practice_pdfs VALUES (?,?,?)",
                               [.text(moduleID.uuidString), .text(file.id.uuidString), .blob(pdf)])
                value.files.insert(file, at: insertion)
                insertion += 1
            }
        }
    }
}

extension LibraryStore {
    public func deleteMap(_ id: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { value, _ in
            guard let map = value.map else { throw LectureError.staleSnapshot }
            var saved = map
            saved.discardRedo()
            value.deleted = .init(map: saved, cache: value.cache, excluded: value.excluded)
            value.map = nil
            value.cache = [:]
        }
    }

    public func restoreMap(_ id: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { value, _ in
            guard let deleted = value.deleted, value.map == nil else { throw LectureError.staleSnapshot }
            value.installMap(deleted.map)
            value.map?.removeStaleMaterial(value.files)
            value.cache = deleted.cache
            value.excludedLectures = deleted.excluded
            value.deleted = nil
        }
    }

    /// Save a generation's ticks before reading, or remove sources locally without a provider.
    public func selectMapLectures(_ id: UUID, revision: Int, excluding ids: Set<UUID>) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { value, _ in
            let rows = try lectureListUnlocked(in: moduleUnlocked(id)).filter { !$0.isArchived && $0.pageCount > 0 }
            guard rows.contains(where: { !ids.contains($0.id) }) else {
                throw LibraryError.invalid("Choose at least one lecture.")
            }
            if let original = value.map {
                let removed = rows.filter { ids.contains($0.id) && !value.excluded.contains($0.id) }
                guard !removed.isEmpty, ids.isSuperset(of: value.excluded) else { throw LectureError.staleSnapshot }
                var map = original.leavingOut(ids)
                let label = removed.count == 1 ? removed[0].name : "\(removed.count) lectures"
                map.recordSelection(from: original, excluded: value.excluded, notice: label + " left out")
                value.map = map
            }
            value.excludedLectures = ids
        }
    }

    /// Undo reverts the latest change: the Ask AI change if there is one, else the upload.
    /// "Got it" only dismisses the upload notice, so an Ask AI change stays undoable.
    public func acknowledgeMap(_ id: UUID, revision: Int, undo: Bool) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            guard var map = workspace.map else { throw LectureError.staleSnapshot }
            if undo {
                guard let prior = map.previous else { throw LectureError.staleSnapshot }
                if !map.changes.isEmpty { map.redo = map.contents }
                let latest = map
                if let selection = map.previousSelection {
                    workspace.excludedLectures = selection.excluded
                    map.readings = selection.readings
                }
                map.contents = prior
                let restored = map
                map.removeStaleMaterial(workspace.files)
                for i in map.contents.topics.indices {
                    for j in map.contents.topics[i].parts.indices {
                        map.contents.topics[i].parts[j].sources.removeAll { map.readings[$0.lectureID] == nil }
                    }
                }
                map.prune()
                map.refreshDetails(from: restored)
                for i in map.topics.indices where map.topics[i].detail == nil {
                    let topic = map.topics[i]
                    if map.sameInputs(topic, as: latest) {
                        map.contents.topics[i].detail = latest.topics.first { $0.id == topic.id }?.detail
                    }
                }
            }
            let chatChange = !map.changes.isEmpty
            if !undo || !chatChange {
                map.notice = nil
                map.changedFileID = nil
            }
            if undo || !chatChange {
                if !chatChange {
                    map.changes = []
                    map.changedMessage = nil
                }
                map.previous = nil
                map.previousSelection = nil
            }
            workspace.map = map
        }
    }

    /// Reapply the exact change without another provider request. Publishing checks the
    /// revision and lecture digests again, including changes made outside this window.
    public func redoMapChange(_ id: UUID, revision: Int) throws -> ModuleWorkspace {
        let workspace = try workspace(id)
        guard workspace.revision == revision, var map = workspace.map, map.canRedo,
              let edited = map.redo else { throw LectureError.staleSnapshot }
        let current = map
        map.previous = map.contents
        map.contents = edited
        map.removeStaleMaterial(workspace.files)
        map.redo = nil
        for i in map.topics.indices {
            let topic = map.topics[i]
            if map.sameInputs(topic, as: current),
               let detail = current.topics.first(where: { $0.id == topic.id })?.detail {
                map.contents.topics[i].detail = detail
            }
        }
        return try publish(map, moduleID: id, revision: revision)
    }

    /// Starts an empty Ask AI chat. Its last change stays on the map and can no longer be undone.
    public func newMapChat(_ id: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            var map = workspace.conversation
            map.openChat(nil)
            workspace.conversation = map
        }
    }

    public func resumeMapChat(_ id: UUID, chatID: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            var map = workspace.conversation
            guard let chat = map.earlierChats.first(where: { $0.id == chatID }) else {
                throw LectureError.staleSnapshot
            }
            map.openChat(chat)
            workspace.conversation = map
        }
    }

    public func deleteMapChat(_ id: UUID, chatID: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            var map = workspace.conversation
            map.savedChats?.removeAll { $0.id == chatID }
            workspace.conversation = map
        }
    }

    /// Adds an explanation without a new revision, so it never invalidates a map change that is being prepared.
    func saveExplanation(_ detail: TopicMap.Explanation, topicID: UUID, readFrom source: TopicMap, moduleID: UUID) throws -> ModuleWorkspace {
        try Task.checkCancellation()
        return try changeWorkspace(moduleID, newRevision: false) { value, _ in
            guard var map = value.map, let i = map.topics.firstIndex(where: { $0.id == topicID }),
                  map.sameInputs(map.topics[i], as: source) else { throw LectureError.staleSnapshot }
            map.contents.topics[i].detail = map.topics[i].detail ?? detail
            value.map = map
        }
    }

    /// `base` is the map the change started from.
    func publish(_ map: TopicMap, moduleID: UUID, revision: Int, base: TopicMap.Contents? = nil,
                 excluding: Set<UUID>? = nil, importing: UUID? = nil, noteEdits: [ModuleNoteEdit] = [], expectedNotes: [ModuleNote] = [], noteEvidence: [String] = []) throws -> ModuleWorkspace {
        try Task.checkCancellation()
        return try changeWorkspace(moduleID, expected: revision) { value, _ in
            let module = try moduleUnlocked(moduleID)
            if let importing {
                guard value.batch?.id == importing, value.batch?.phase == .topics,
                      value.batch?.pause == nil, !value.canRestoreMap else { throw LectureError.staleSnapshot }
            }
            if let excluding { value.excludedLectures = excluding }
            let lectures = try lectureListUnlocked(in: module).filter {
                !$0.isArchived && $0.pageCount > 0 && !value.excluded.contains($0.id)
            }
            let pages = Dictionary(uniqueKeysWithValues: lectures.map { ($0.id, $0.pageCount) })
            guard Set(pages.keys) == Set(map.readings.keys),
                  map.topics.flatMap(\.parts).flatMap(\.sources).allSatisfy({ $0.page > 0 && $0.page <= pages[$0.lectureID, default: 0] })
            else { throw LectureError.staleSnapshot }
            for lecture in lectures {
                let url = sourceURL(moduleID: moduleID, lectureID: lecture.id)
                guard try LibraryLayout.assetHash(url) == map.readings[lecture.id]?.digest else { throw LectureError.staleSnapshot }
            }
            try Task.checkCancellation()
            var map = map
            if let receipt = try applyTurnNotesUnlocked(moduleID: moduleID, edits: noteEdits, expected: expectedNotes, evidence: noteEvidence) {
                map.noteReceipts = (map.noteReceipts ?? [:]).merging([String(map.messages.count - 1): receipt]) { _, new in new }
            }
            if base != nil, let latest = value.map { map.refreshDetails(from: latest) }
            value.deleted = nil
            value.installMap(map)
        }
    }
}
