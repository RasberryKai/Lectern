import Foundation
import PDFKit

extension LibrarySQLite {
    static let workspaceSchema = """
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
        return try sqlite.rows("SELECT workspace FROM module_workspace WHERE module_id=? AND workspace IS NOT NULL",
                               [.text(id.uuidString)]) { try JSONDecoder().decode(ModuleWorkspace.self, from: $0.data(0)) }.first ?? ModuleWorkspace()
    }

    public func workspace(_ id: UUID) throws -> ModuleWorkspace {
        try locked { try workspaceUnlocked(id) }
    }

    @discardableResult
    func changeWorkspace(_ id: UUID, expected: Int? = nil,
                         _ change: (inout ModuleWorkspace, LibrarySQLite) throws -> Void) throws -> ModuleWorkspace {
        try locked {
            try requireEditable(moduleUnlocked(id))
            var value = try workspaceUnlocked(id)
            guard let sqlite, expected == nil || value.revision == expected else { throw LectureError.staleSnapshot }
            try change(&value, sqlite)
            value.revision += 1
            try sqlite.execute("UPDATE module_workspace SET workspace=? WHERE module_id=?",
                               [.blob(try JSONEncoder().encode(value)), .text(id.uuidString)])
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

    public func setPracticeKind(_ kind: PracticeFile.Kind?, moduleID: UUID, fileID: UUID) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID) { value, db in
            guard let index = value.files.firstIndex(where: { $0.id == fileID }) else { throw LectureError.staleSnapshot }
            if let kind {
                value.files[index].kind = kind
            } else {
                value.files.remove(at: index)
                try db.execute("DELETE FROM practice_pdfs WHERE module_id=? AND id=?",
                               [.text(moduleID.uuidString), .text(fileID.uuidString)])
            }
        }
    }

    func addPractice(_ batch: [(PracticeFile, Data)], moduleID: UUID) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID) { value, db in
            for (file, pdf) in batch {
                guard !value.files.contains(where: { $0.digest == file.digest }),
                      PromptBuilder.hash(pdf) == file.digest,
                      let document = PDFDocument(data: pdf), !document.isLocked, document.pageCount == file.pageCount,
                      file.pageCount > 0, file.questions.allSatisfy({ (1...file.pageCount).contains($0.page) && !$0.text.isEmpty })
                else { throw LibraryError.invalid("Duplicate or unreadable practice file, or invalid page reference in \(file.name).") }
                try db.execute("INSERT INTO practice_pdfs VALUES (?,?,?)",
                               [.text(moduleID.uuidString), .text(file.id.uuidString), .blob(pdf)])
                value.files.insert(file, at: 0)
            }
        }
    }
}
