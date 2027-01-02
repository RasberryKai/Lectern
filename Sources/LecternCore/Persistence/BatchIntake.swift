import Foundation
import PDFKit

extension LibraryStore {
    /// Queue metadata, lecture records and unclassified PDFs share one transaction.
    /// No bookmark or reference to the original URL is needed after it commits.
    @discardableResult
    package func admit(_ uploads: [ModuleUpload], moduleID: UUID) throws -> ImportBatch {
        let saved = try changeWorkspace(moduleID, newRevision: false) { workspace, db in
            let module = try db.module(moduleID)
            var batch = workspace.batch ?? ImportBatch(moduleID: moduleID)
            var known = [String: String]()
            for file in workspace.files { known[file.digest] = file.name }
            for item in batch.rows where item.stage != .done { known[item.digest] = item.name }

            // Only hash existing lecture PDFs once, and only for a matching file size.
            var candidates = Dictionary(grouping: module.lectureSlots.keys) { id in
                try? sourceURL(moduleID: moduleID, lectureID: id).resourceValues(forKeys: [.fileSizeKey]).fileSize
            }
            var accepted = [ImportBatch.Item]()
            var omitted = [ImportBatch.Omission]()
            let occupied = Set(module.lectureSlots.values)
            var lectureCount = module.lectureIDs.count
            var next = max(1, uploads.first(where: { $0.destination == .lecture && $0.slot != nil })?.slot ?? 1)
            for upload in PDFMerge.naturalOrder(uploads, by: \.url) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let url = upload.url
                    func omit(_ reason: String) {
                        omitted.append(.init(name: url.lastPathComponent, reason: reason, destination: upload.destination))
                    }
                    guard url.pathExtension.lowercased() == "pdf" else { return omit("Not a PDF") }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard let data = try? Data(contentsOf: url), let pdf = PDFDocument(data: data)
                    else { return omit("Can’t be opened") }
                    guard !pdf.isLocked else { return omit("Needs a password") }
                    guard pdf.pageCount > 0, (0..<pdf.pageCount).allSatisfy({ pdf.page(at: $0) != nil })
                    else { return omit("Can’t be opened") }
                    let digest = PromptBuilder.hash(data)
                    for id in candidates.removeValue(forKey: data.count) ?? [] {
                        let hash = try LibraryLayout.assetHash(sourceURL(moduleID: moduleID, lectureID: id))
                        let name = try db.lecture(moduleID: moduleID, id: id).name
                        known[String(hash.dropFirst("sha256:".count))] = lectureLabel(name, slot: module.lectureSlots[id])
                    }
                    if let name = known[digest] { return omit("Already here as " + name) }

                    var slot: Int?
                    if upload.destination == .lecture {
                        while occupied.contains(next) { next += 1 }
                        guard next <= Module.maximumPlannedLectureCount,
                              lectureCount < Module.maximumPlannedLectureCount
                        else { return omit("This module has reached its lecture limit") }
                        slot = next
                        next += 1
                        lectureCount += 1
                    }
                    var item = ImportBatch.Item(id: upload.id, name: upload.name, digest: digest,
                                                pages: pdf.pageCount, destination: upload.destination, slot: slot)
                    item.filename = url.lastPathComponent
                    if upload.destination == .lecture {
                        try publishLecture(item, data: data, moduleID: moduleID)
                        item.isLecture = true
                    } else {
                        // This becomes the permanent practice PDF if classified as other material.
                        try db.execute("INSERT INTO practice_pdfs(module_id,id,pdf) VALUES (?,?,?)",
                                       [.text(moduleID.uuidString), .text(upload.id.uuidString), .blob(data)])
                    }
                    known[digest] = lectureLabel(item.name, slot: slot)
                    accepted.append(item)
                }
            }
            batch.join(accepted, leftOut: omitted)
            workspace.batch = batch
        }
        guard let batch = saved.batch else { throw LectureError.staleSnapshot }
        return batch
    }

    private func lectureLabel(_ name: String, slot: Int?) -> String {
        slot.map { String(format: "%02d ", $0) + name } ?? name
    }

    private func publishLecture(_ item: ImportBatch.Item, data: Data, moduleID: UUID) throws {
        let filename = item.filename ?? item.name + ".pdf"
        var lecture = Lecture(id: item.id, moduleID: moduleID, name: item.name, sourceFilename: filename, pageCount: item.pages)
        lecture.pdfParts = [.init(filename: filename, pageCount: item.pages)]
        _ = try createLectureUnlocked(lecture, sourceData: data, slot: item.slot)
    }

    func stagedData(_ item: ImportBatch.Item, moduleID: UUID) throws -> Data {
        try locked {
            guard let db = sqlite else { throw LectureError.staleSnapshot }
            try requireEditable(db.module(moduleID))
            return try stagedDataUnlocked(item, moduleID: moduleID, db: db)
        }
    }

    private func stagedDataUnlocked(_ item: ImportBatch.Item, moduleID: UUID, db: LibrarySQLite) throws -> Data {
        let data: Data
        if try db.module(moduleID).lectureSlots[item.id] != nil {
            data = try Data(contentsOf: sourceURL(moduleID: moduleID, lectureID: item.id))
        } else {
            guard let pdf = try db.rows("SELECT pdf FROM practice_pdfs WHERE module_id=? AND id=?",
                                        [.text(moduleID.uuidString), .text(item.id.uuidString)],
                                        map: { try $0.data(0) }).first
            else { throw LibraryError.invalid("The saved PDF is missing.") }
            data = pdf
        }
        guard PromptBuilder.hash(data) == item.digest else { throw LibraryError.invalid("The saved PDF has changed.") }
        return data
    }

    /// Publishing an automatic upload replaces its staging blob with the canonical
    /// lecture source. A retry resolves the same record even before the next checkpoint.
    func saveStagedLecture(_ item: ImportBatch.Item, moduleID: UUID) throws {
        try changeWorkspace(moduleID, newRevision: false) { workspace, db in
            try Task.checkCancellation()
            guard let index = workspace.batch?.items.firstIndex(where: { $0.id == item.id && $0.digest == item.digest }),
                  item.destination != .other, !workspace.files.contains(where: { $0.id == item.id })
            else { throw LectureError.staleSnapshot }
            let data = try stagedDataUnlocked(item, moduleID: moduleID, db: db)
            if try !db.hasLecture(moduleID: moduleID, id: item.id) {
                guard item.destination == .automatic else { throw LectureError.staleSnapshot }
                try publishLecture(item, data: data, moduleID: moduleID)
                try db.execute("DELETE FROM practice_pdfs WHERE module_id=? AND id=?",
                               [.text(moduleID.uuidString), .text(item.id.uuidString)])
            }
            workspace.batch?.items[index].slot = try db.module(moduleID).lectureSlots[item.id]
            workspace.batch?.items[index].isLecture = true
        }
    }

    func saveStagedPractice(_ file: PracticeFile, moduleID: UUID, after previousID: UUID?) throws {
        try changeWorkspace(moduleID, newRevision: false) { workspace, db in
            try Task.checkCancellation()
            guard let index = workspace.batch?.items.firstIndex(where: { $0.id == file.id }),
                  let item = workspace.batch?.items[index], item.digest == file.digest, item.pages == file.pageCount,
                  item.destination != .lecture, item.isLecture != true, file.validIndex
            else { throw LectureError.staleSnapshot }
            if let existing = workspace.files.first(where: { $0.id == file.id }) {
                guard existing.digest == file.digest else { throw LectureError.staleSnapshot }
                return
            }
            guard !workspace.files.contains(where: { $0.digest == file.digest }) else {
                throw LibraryError.invalid("This file is already in the module.")
            }
            _ = try stagedDataUnlocked(item, moduleID: moduleID, db: db)
            workspace.map?.discardRedo()
            let position = previousID.flatMap { id in workspace.files.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            workspace.files.insert(file, at: position)
            workspace.batch?.items[index].isLecture = false
            workspace.revision += 1
        }
    }

    /// Recheck student work under the lock, not when the UI first rendered the button.
    /// Protected lectures leave the queue but their library records and slots stay intact.
    package func removePending(_ ids: Set<UUID>, moduleID: UUID) throws {
        try removeLectures(moduleID: moduleID) { module in
            guard let db = sqlite else { throw LectureError.staleSnapshot }
            var workspace = try db.workspace(moduleID)
            guard var batch = workspace.batch else { return [] }
            let pending = batch.items.filter { ids.contains($0.id) && $0.stage != .done }
            guard !pending.isEmpty else { return [] }
            var lectures = [UUID]()
            var files = Set<UUID>()
            for item in pending {
                guard workspace.fileConversions?[item.id] == nil else { continue }
                if module.lectureIDs.contains(item.id) {
                    let lecture = try readLecture(moduleID, item.id)
                    let url = sourceURL(moduleID: moduleID, lectureID: item.id)
                    guard lecture.canDiscardImport, (try? LibraryLayout.assetHash(url)) == "sha256:" + item.digest else { continue }
                    // Admission transferred this slot's manual status to the lecture.
                    if let slot = module.lectureSlots[item.id] { module.slotStatusOverrides[slot] = lecture.progressOverride }
                    lectures.append(item.id)
                } else {
                    files.insert(item.id)
                    try db.execute("DELETE FROM practice_pdfs WHERE module_id=? AND id=?",
                                   [.text(moduleID.uuidString), .text(item.id.uuidString)])
                }
            }
            if workspace.files.contains(where: { files.contains($0.id) }) {
                workspace.files.removeAll { files.contains($0.id) }
                workspace.map?.removeStaleMaterial(workspace.files)
                workspace.revision += 1
            }
            batch.items.removeAll { ids.contains($0.id) && $0.stage != .done }
            batch.removed += lectures.count + files.count
            if batch.pending.isEmpty { batch.pause = nil }
            batch.advanceProgress()
            workspace.batch = batch
            try db.saveWorkspace(workspace, id: moduleID)
            return lectures
        }
    }
}

private extension Lecture {
    var canDiscardImport: Bool {
        // Fresh lectures start with every slide selected. Any change to that
        // selection, or a note on any slide, is student work.
        !isArchived && cards.isEmpty && skippedSlides.isEmpty && jobs.isEmpty && learningPoints.isEmpty &&
        slides.allSatisfy { $0.isSelected && $0.note.isEmpty } && currentChat.messages.isEmpty &&
        currentChat.draft.isEmpty && currentChat.draftAttachments.isEmpty && archivedChats.isEmpty
    }
}
