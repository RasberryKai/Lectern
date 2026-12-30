import Foundation
import PDFKit

extension LibraryStore {
    /// Keep the original practice index and PDF while a lecture is active, so
    /// changing the type back does not discard reviewed exercise formatting.
    public func convertToLecture(moduleID: UUID, file: PracticeFile) throws -> Lecture {
        try locked {
            var module = try moduleUnlocked(moduleID)
            try requireEditable(module)
            guard let db = sqlite else { throw LibraryError.invalid("Upgrade this library before converting files.") }
            var workspace = try db.workspace(moduleID)
            guard let index = workspace.files.firstIndex(of: file),
                  let pdf = try db.rows("SELECT pdf FROM practice_pdfs WHERE module_id=? AND id=?",
                    [.text(moduleID.uuidString), .text(file.id.uuidString)], map: { try $0.data(0) }).first,
                  PromptBuilder.hash(pdf) == file.digest,
                  let document = PDFDocument(data: pdf), !document.isLocked, document.pageCount == file.pageCount
            else { throw LectureError.staleSnapshot }
            let conversion = workspace.fileConversions?[file.id]
            let lecture: Lecture
            if let conversion {
                var restored = try readLecture(moduleID, conversion.lectureID)
                guard restored.isArchived, restored.cards.isEmpty, !restored.jobs.contains(where: { $0.state == .running }),
                      try LibraryLayout.assetHash(sourceURL(moduleID: moduleID, lectureID: restored.id)) == "sha256:" + file.digest
                else { throw LibraryError.invalid("This lecture changed. Review it before changing its type again.") }
                let slot = try conversionSlot(module, preferred: conversion.originalSlot)
                restored.archivedAt = nil
                module.lectureSlots[restored.id] = slot
                module.plannedLectureCount = max(module.plannedLectureCount, slot)
                try saveLecture(restored)
                try saveModule(module)
                lecture = restored
            } else {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-convert-\(UUID().uuidString).pdf")
                try pdf.write(to: temporary, options: .atomic)
                defer { try? FileManager.default.removeItem(at: temporary) }
                lecture = try createLectureUnlocked(Lecture(id: file.id, moduleID: moduleID, name: file.name,
                    sourceFilename: file.name + ".pdf", pageCount: file.pageCount), sourceURL: temporary)
            }
            workspace.fileConversions = workspace.fileConversions ?? [:]
            workspace.fileConversions?[file.id] = .init(lectureID: lecture.id,
                originalFile: conversion?.originalFile ?? file, originalPosition: conversion?.originalPosition ?? index,
                originalSlot: try conversion?.originalSlot ?? readModule(moduleID).lectureSlots[lecture.id])
            workspace.files.remove(at: index)
            cleanConvertedSources(&workspace, lectures: [])
            try saveConversionWorkspace(workspace, moduleID: moduleID, db: db)
            return lecture
        }
    }

    /// Only cardless lectures may change type. Archive the complete lecture;
    /// annotations, conversations, assets and the original PDF remain recoverable.
    public func convertToOther(moduleID: UUID, lectureID: UUID, file: PracticeFile) throws -> ModuleWorkspace {
        try locked {
            var module = try moduleUnlocked(moduleID)
            try requireEditable(module)
            guard let db = sqlite else { throw LibraryError.invalid("Upgrade this library before converting files.") }
            var workspace = try db.workspace(moduleID)
            var lecture = try readLecture(moduleID, lectureID)
            try requireConvertible(lecture)
            guard module.lectureIDs.contains(lectureID), !lecture.isArchived, file.validIndex,
                  file.pageCount == lecture.pageCount,
                  !workspace.files.contains(where: { $0.id == file.id || $0.digest == file.digest })
            else { throw LectureError.staleSnapshot }
            let pdf = try Data(contentsOf: sourceURL(moduleID: moduleID, lectureID: lectureID))
            guard PromptBuilder.hash(pdf) == file.digest else { throw LectureError.staleSnapshot }
            let linked = workspace.fileConversions?.first(where: { $0.value.lectureID == lectureID })
            guard linked == nil || linked?.key == file.id else {
                throw LibraryError.invalid("Keep the original file identity when changing this lecture's type.")
            }
            let original = linked?.value
            let restored: PracticeFile
            if let original, original.originalFile.kind == file.kind { restored = original.originalFile }
            else { restored = file }
            let slot = module.lectureSlots.removeValue(forKey: lectureID)
            lecture.archivedAt = Date()
            try saveLecture(lecture)
            try saveModule(module)
            try db.execute("INSERT INTO practice_pdfs(module_id,id,pdf) VALUES (?,?,?) ON CONFLICT(module_id,id) DO UPDATE SET pdf=excluded.pdf",
                [.text(moduleID.uuidString), .text(file.id.uuidString), .blob(pdf)])
            workspace.fileConversions = workspace.fileConversions ?? [:]
            workspace.fileConversions?[file.id] = .init(lectureID: lectureID,
                originalFile: original?.originalFile ?? restored, originalPosition: original?.originalPosition ?? 0,
                originalSlot: original?.originalSlot ?? slot)
            workspace.files.insert(restored, at: min(original?.originalPosition ?? 0, workspace.files.count))
            cleanConvertedSources(&workspace, lectures: [lectureID])
            return try saveConversionWorkspace(workspace, moduleID: moduleID, db: db)
        }
    }

    public func undoUploadedFiles(moduleID: UUID, files: [UUID], lectures: [UUID]) throws -> ModuleWorkspace {
        try undoUploadedFiles(moduleID: moduleID, files: files, lectures: lectures, finalize: { _, _ in })
    }

    func undoUploadedFiles(moduleID: UUID, files: [UUID], lectures: [UUID],
                           finalize: (inout ModuleWorkspace, inout Module) throws -> Void) throws -> ModuleWorkspace {
        try locked {
            var module = try moduleUnlocked(moduleID)
            try requireEditable(module)
            guard let db = sqlite else { throw LibraryError.invalid("Upgrade this library before undoing uploads.") }
            var workspace = try db.workspace(moduleID)
            let fileIDs = Set(files)
            let conversions = workspace.fileConversions ?? [:]
            let lectureIDs = Set(lectures).union(fileIDs.compactMap { conversions[$0]?.lectureID })
            let convertedFileIDs = Set(conversions.filter { lectureIDs.contains($0.value.lectureID) }.map(\.key))
            let removing = fileIDs.union(convertedFileIDs)
            // Validate the whole batch before any mutation. Archive rather than
            // delete so later annotations or chats remain available in Archive.
            var archived = [Lecture]()
            for id in lectureIDs {
                guard module.lectureIDs.contains(id) else { throw LectureError.staleSnapshot }
                var lecture = try readLecture(moduleID, id)
                try requireConvertible(lecture)
                lecture.archivedAt = lecture.archivedAt ?? Date()
                archived.append(lecture)
            }
            guard fileIDs.allSatisfy({ id in workspace.files.contains(where: { $0.id == id }) || conversions[id] != nil || workspace.undoneUploadFiles?[id] != nil })
            else { throw LectureError.staleSnapshot }
            workspace.undoneUploadFiles = workspace.undoneUploadFiles ?? [:]
            for file in workspace.files where removing.contains(file.id) { workspace.undoneUploadFiles?[file.id] = file }
            workspace.files.removeAll { removing.contains($0.id) }
            for lecture in archived {
                module.lectureSlots[lecture.id] = nil
                try saveLecture(lecture)
            }
            cleanConvertedSources(&workspace, lectures: lectureIDs)
            try finalize(&workspace, &module)
            try saveModule(module)
            try db.saveKnowledge(module)
            return try saveConversionWorkspace(workspace, moduleID: moduleID, db: db)
        }
    }

    private func requireConvertible(_ lecture: Lecture) throws {
        guard lecture.cards.isEmpty else { throw LibraryError.invalid("This lecture has cards. Remove its cards before changing its type or undoing its upload.") }
        guard !lecture.jobs.contains(where: { $0.state == .running }) else {
            throw LibraryError.invalid("Wait for the lecture's work to finish before changing its type or undoing its upload.")
        }
    }
    private func conversionSlot(_ module: Module, preferred: Int?) throws -> Int {
        if let preferred, !module.lectureSlots.values.contains(preferred) { return preferred }
        guard let slot = (1...Module.maximumPlannedLectureCount).first(where: { !module.lectureSlots.values.contains($0) })
        else { throw LibraryError.invalid("Choose an empty lecture slot before changing this file to Lecture.") }
        return slot
    }
    @discardableResult private func saveConversionWorkspace(_ workspace: ModuleWorkspace, moduleID: UUID, db: LibrarySQLite) throws -> ModuleWorkspace {
        var workspace = workspace
        workspace.revision += 1
        try db.execute("UPDATE module_workspace SET workspace=? WHERE module_id=?",
            [.blob(try JSONEncoder().encode(workspace)), .text(moduleID.uuidString)])
        return workspace
    }
    private func cleanConvertedSources(_ workspace: inout ModuleWorkspace, lectures: Set<UUID>) {
        workspace.excludedLectures?.subtract(lectures)
        func clean(_ original: TopicMap) -> TopicMap {
            var map = original
            for id in lectures {
                if let digest = map.readings[id]?.digest { workspace.cache[digest] = nil }
                map = map.withoutDeletedLecture(id)
            }
            map.removeStaleMaterial(workspace.files)
            map.material = map.material.filter { id, _ in workspace.files.contains(where: { $0.id == id }) }
            // Snapshots may refer to files that just left this type. Keep transcript,
            // but retire source-edit Undo/Redo instead of reviving stale evidence.
            map.previous = nil; map.redo = nil; map.previousSelection = nil
            map.changes = []; map.changedMessage = nil
            return map
        }
        if let map = workspace.map { workspace.map = clean(map) }
        if let deleted = workspace.deleted {
            workspace.deleted = .init(map: clean(deleted.map), cache: deleted.cache, excluded: deleted.excluded.subtracting(lectures))
        }
    }
}
