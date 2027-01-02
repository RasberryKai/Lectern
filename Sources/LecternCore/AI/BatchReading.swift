import Foundation

extension TopicMap {
    package var hasPendingImportConflict: Bool {
        guard let id = pendingQuestion?.id else { return false }
        return fileReceipts?.values.contains { receipt in
            !receipt.undone && receipt.conflicts?.contains { $0.prompt.id == id } == true
        } == true
    }
}

extension LibraryStore {
    /// Metadata-only checkpoints must not invalidate an Ask AI turn or a map
    /// reading that is already in flight.
    @discardableResult
    func editBatch(_ id: UUID, _ edit: @Sendable (inout ImportBatch) throws -> Void) throws -> ModuleWorkspace {
        try changeWorkspace(id, newRevision: false) { workspace, _ in
            guard var batch = workspace.batch else { throw LectureError.staleSnapshot }
            try edit(&batch)
            batch.advanceProgress()
            workspace.batch = batch
        }
    }

    func saveFindings(_ finding: Findings, for item: ImportBatch.Item, moduleID: UUID) throws {
        try changeWorkspace(moduleID, newRevision: false) { workspace, db in
            try Task.checkCancellation()
            guard var batch = workspace.batch, batch.active?.id == item.id, batch.pause == nil,
                  let i = batch.items.firstIndex(where: { $0.id == item.id }),
                  batch.items[i].stage == .guidance else { throw LectureError.staleSnapshot }
            var module = try db.module(moduleID)
            guard module.lectureIDs.contains(item.id) || workspace.files.contains(where: { $0.id == item.id })
            else { throw LibraryError.invalid("The saved file has been removed.") }
            if let conflict = finding.conflict, module.activeNotes.contains(where: { $0.id == conflict.noteID }) {
                batch.items[i].conflict = .init(prompt: try conflict.prompt(), noteID: conflict.noteID)
            }
            let edits = finding.notes.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if let change = try module.knowledge.change(edits.map { .init(text: $0) }, source: item.name, evidence: [item.name]) {
                let ids = Set(change.notes.map(\.id))
                for i in module.knowledge.notes.indices where ids.contains(module.knowledge.notes[i].id) {
                    module.knowledge.notes[i].change = batch.id
                }
                batch.items[i].notes = module.activeNotes.filter { ids.contains($0.id) }
                try db.saveKnowledge(module)
            }
            batch.items[i].guidance = finding.guidance
            batch.items[i].stage = .done
            batch.advanceProgress()
            workspace.batch = batch
        }
    }

    /// The receipt is the last checkpoint. A committed turn and an unfinished
    /// batch can never coexist, even if the process stops during publication.
    func completeBatch(_ id: UUID, expected: Int) throws {
        try changeWorkspace(id, expected: expected) { workspace, db in
            try Task.checkCancellation()
            guard var batch = workspace.batch, batch.inProgress, batch.pause == nil, batch.pending.isEmpty
            else { throw LectureError.staleSnapshot }
            var chat = workspace.conversation
            guard chat.questionPrompt == nil else {
                workspace.batch?.pause = .question
                return
            }
            var receipt = FileReceipt(id: batch.id)
            let module = try db.module(id)
            let notes = batch.completed.flatMap(\.notes)
            receipt.items = batch.completed.map { item in
                let file = workspace.files.first { $0.id == item.id }
                return .init(id: item.id, name: item.name, lecture: item.isLecture == true,
                             classification: item.label(file), guidance: item.guidance, slot: item.slot)
            }
            receipt.removed = batch.removed
            receipt.leftOut = batch.leftOut
            receipt.failed = batch.items.filter { $0.failure != nil }.map(\.name)
            if let map = workspace.map, let before = batch.originalTopics {
                let added = map.topics.filter { !before.contains($0.id) && !$0.hidden }
                var lines = [String]()
                if !added.isEmpty {
                    var titles = added.prefix(added.count > 4 ? 3 : 4).map(\.title)
                    if added.count > 4 { titles.append("\(added.count - 3) more") }
                    let list = titles.count > 1 ? titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1] : titles[0]
                    lines.append("\(added.count) new: " + list + ".")
                }
                for file in workspace.files where file.kind == .exam && batch.completed.contains(where: { $0.id == file.id }) {
                    let matched = Set(map.evidence.filter { $0.fileID == file.id }.compactMap(\.partID))
                    let count = map.topics.count { !$0.hidden && $0.visibleSkills.contains { matched.contains($0.id) } }
                    if count > 0 { lines.append("\(count) came up in \(file.name).") }
                }
                receipt.topics = lines.isEmpty ? "No new ones." : lines.joined(separator: " ")
            }
            if !notes.isEmpty {
                receipt.notes = .init(id: batch.id, notes: notes, source: receipt.title, previous: [])
            }
            let conflicts = batch.completed.compactMap(\.conflict).filter { conflict in
                module.activeNotes.contains { $0.id == conflict.noteID }
            }
            receipt.conflicts = conflicts
            let ask = conflicts.first?.prompt
            receipt.questionID = ask?.id
            receipt.conflictingNote = conflicts.first?.noteID
            let message = receipt.failed?.isEmpty == false ? "No file could be read. Try again in the list." : "Import removed"
            let title = receipt.items.isEmpty ? message : receipt.title
            chat.appendTurn(title, reply: ask?.question ?? title, prompt: ask)
            chat.fileReceipts = (chat.fileReceipts ?? [:]).merging([String(chat.messages.count - 1): receipt]) { _, new in new }
            workspace.conversation = chat
            batch.phase = .finished
            batch.advanceProgress()
            workspace.batch = batch
        }
    }
}

private extension ImportBatch.Item {
    func label(_ file: PracticeFile?) -> String {
        switch file?.kind {
        case .exam: "Old exam with \(file?.questions.count ?? 0) questions"
        case .exercises: "Exercises · \(file?.questions.count ?? 0) tasks"
        case .other: "Background · \(pages) pages"
        case nil: "Lecture · \(pages) pages"
        }
    }
}

extension JobRunner {
    /// One independently restartable step. Reconcile the saved identity before
    /// requesting any index, including after a crash at the PDF save boundary.
    func stepImport(_ batch: ImportBatch, backend: AIBackend, model: String,
                    progress: @Sendable (Int, Int) async -> Void) async throws {
        let id = batch.moduleID
        let workspace = try await store.workspace(id)
        guard let current = workspace.batch, current.id == batch.id, current.phase == batch.phase,
              current.active?.id == batch.active?.id, current.pause == nil else { throw LectureError.staleSnapshot }
        try Task.checkCancellation()
        if let item = current.active {
            let file = workspace.files.first { $0.id == item.id }
            let module = try await store.loadModule(moduleID: id)
            let lecture = module.lectureIDs.contains(item.id)
            var needsReview = file?.interrupted == true
            switch item.stage {
            case .index:
                if !lecture && file == nil {
                    guard item.destination != .lecture else { throw LibraryError.invalid("The lecture was removed.") }
                    let data = try await store.stagedData(item, moduleID: id)
                    let index = try await practiceIndex(data, backend: backend, model: model, kind: nil, moduleID: id,
                                                        includeLectures: item.destination == .automatic, onStart: {})
                    try Task.checkCancellation()
                    if index.isLecture {
                        try await store.saveStagedLecture(item, moduleID: id)
                    } else {
                        needsReview = index.kind == .exercises
                        let saved = PracticeFile(id: item.id, name: item.name, kind: index.kind,
                            questions: index.kind == .other ? [] : index.questions, pageCount: item.pages,
                            digest: item.digest, notes: index.kind == .other ? index.notes : nil,
                            layouts: index.layouts, review: needsReview ? .init() : nil)
                        guard saved.validIndex else { throw AIError.invalidResponse("The reading had an invalid page reference.") }
                        let previous = current.items.prefix { $0.id != item.id }.last { $0.isLecture == false }
                        try await store.saveStagedPractice(saved, moduleID: id, after: previous?.id)
                    }
                }
            case .review:
                guard let file else { throw LibraryError.invalid("The exercise sheet was removed.") }
                if file.interrupted {
                    _ = try await reviewExercises(file, moduleID: id, backend: backend, model: model, freshImport: true)
                }
                needsReview = false
            case .guidance:
                let data = try await store.stagedData(item, moduleID: id)
                let found = try await findings(item.label(file), data: data, moduleID: id, backend: backend, model: model)
                try await store.saveFindings(found, for: item, moduleID: id)
                return
            case .done: return
            }
            let next: ImportBatch.Item.Stage = needsReview ? .review : .guidance
            try await store.editBatch(id) { value in
                try Task.checkCancellation()
                guard value.active?.id == item.id, let i = value.items.firstIndex(where: { $0.id == item.id })
                else { throw LectureError.staleSnapshot }
                value.items[i].stage = next
            }
            return
        }
        switch current.phase {
        case .files:
            try await store.editBatch(id) { value in
                guard value.pending.isEmpty else { return }
                value.phase = value.noteCount == 0 ? .topics : .notes
                if value.originalTopics == nil { value.originalTopics = Set(workspace.map?.topics.map(\.id) ?? []) }
            }
        case .notes:
            try await writeKnowledgeText(moduleID: id, backend: backend, model: model)
            try await store.editBatch(id) { value in
                if value.phase == .notes { value.phase = .topics }
            }
        case .topics:
            var final = workspace
            if !current.completed.isEmpty, !workspace.canRestoreMap,
               workspace.map != nil || current.completed.contains(where: { $0.isLecture == true }) {
                final = try await generateMap(id, backend: backend, model: model, automatic: workspace.map != nil,
                                              importing: current.id) { _, done, total in
                    await progress(done + 1, total)
                }
            }
            try await store.completeBatch(id, expected: final.revision)
        case .finished: break
        }
    }
}
