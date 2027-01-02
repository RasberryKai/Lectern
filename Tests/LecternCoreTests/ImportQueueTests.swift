import Foundation
import PDFKit
import Testing
@testable import LecternCore

private actor ImportProbe: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private(set) var events: [String] = []
    private(set) var order: [String] = []
    private(set) var peak = 0
    var concurrent = 0
    var failure: AIError?
    var failAt = "guidance"
    var blocked: String?
    var note: String?
    var conflict: UUID?

    func configure(blocked: String? = nil, failure: AIError? = nil, failAt: String = "guidance",
                   note: String? = nil, conflict: UUID? = nil) {
        self.blocked = blocked
        self.failure = failure
        self.failAt = failAt
        self.note = note
        self.conflict = conflict
    }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let schema = request.outputSchemaOverride ?? ""
        let stage = ["guidance", "skills", "support", "noteIDs", "matches", "kind", "themes"].first {
            schema.contains("\"\($0)\"")
        } ?? "other"
        events.append(stage)
        concurrent += 1
        peak = max(peak, concurrent)
        defer { concurrent -= 1 }
        if stage == "guidance", let data = request.pdf { order.append(PromptBuilder.hash(data)) }
        while blocked == stage { try await Task.sleep(for: .milliseconds(5)) }
        if failAt == stage, let failure { self.failure = nil; throw failure }
        switch stage {
        case "guidance":
            let notes = note.map { "[\"\($0)\"]" } ?? "[]"
            let question = conflict.map {
                #"{"noteID":"\#($0)","question":"Which rule?","options":[{"label":"A"},{"label":"B"}]}"#
            } ?? "null"
            return .init(content: #"{"notes":\#(notes),"guidance":"Practice.","conflict":\#(question)}"#)
        case "kind": return .init(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Revenue"}]}"#)
        case "skills":
            let number = events.count { $0 == "skills" }
            return .init(content: #"{"skills":[{"topic":"Revenue \#(number)","part":"Price","pages":[1]},{"topic":"Revenue \#(number)","part":"Timing","pages":[1]}]}"#)
        case "support": return .init(content: #"{"topics":[],"parts":[],"support":[],"themes":[]}"#)
        case "noteIDs": return .init(content: #"{"sentences":[{"paragraph":0,"before":"","highlight":"Closed book","after":"","noteIDs":[1]}]}"#)
        case "themes": return .init(content: #"{"themes":[]}"#)
        default: throw AIError.invalidResponse("Unexpected request \(stage)")
        }
    }
}

@MainActor
struct ImportQueueTests {
    private func uploads(_ numbers: [Int], in root: URL, to destination: ModuleUpload.Destination = .lecture) throws -> [ModuleUpload] {
        try numbers.map { number in
            let url = root.appendingPathComponent("Document \(number).pdf")
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 400 + number, height: 600), for: .mediaBox)
            pdf.insert(page, at: 0)
            try #require(pdf.write(to: url))
            return ModuleUpload(url, to: destination)
        }
    }

    private func queue(_ store: LibraryStore, _ provider: ImportProbe) -> ImportQueue {
        let queue = ImportQueue(store: store, runner: JobRunner(store: store, providers: [provider]))
        queue.model = "opus"
        queue.report = { Issue.record("\($0)") }
        queue.enableProcessing()
        return queue
    }

    private func until(_ check: () async throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<2000 {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(Bool(false), "Timed out waiting for the import", sourceLocation: sourceLocation)
    }

    @Test func thirtyFilesOneMapAndOneReceipt() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe()
        let files = try uploads(Array((1...30).reversed()), in: f.root)
        let q = queue(f.store, probe)
        var progress = [Double]()
        q.changed = { workspace, _ in progress.append(workspace.batch?.progress ?? 0) }
        try await q.enqueue(files, moduleID: id)
        #expect(try await f.store.loadModule(moduleID: id).lectureIDs.suffix(30) == files.reversed().map(\.id)[...])
        try await until { q.running == nil }
        let work = try await f.store.workspace(id)
        #expect(work.batch?.phase == .finished)
        #expect(work.map?.readings.count == 30)
        #expect(work.conversation.fileReceipts?["1"]?.items.count == 30)
        #expect(progress == progress.sorted())
        let calls = await probe.events
        #expect(calls.prefix(30).allSatisfy { $0 == "guidance" })
        #expect(calls.count { $0 == "skills" } == 30)
        #expect(calls.count { $0 == "support" } == 1)
        #expect(await probe.peak == 1)
        let reopened = queue(f.store, probe)
        await reopened.start([f.module])
        #expect(reopened.running == nil)
        #expect(await probe.events == calls)
        #expect(try await f.store.workspace(id).conversation.fileReceipts?.count == 1)
        let undo = try #require(work.conversation.fileReceipts?["1"])
        _ = try await f.store.undoReading(moduleID: id, receipt: undo)
        let restored = try await f.store.loadModule(moduleID: id)
        #expect(Set(restored.lectureSlots.keys) == [f.lecture.id])
        #expect(try await f.store.loadLecture(moduleID: id, lectureID: f.lecture.id).cards == f.lecture.cards)
    }

    @Test func secondModuleTakesPriorityOnlyAfterCurrentFile() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let probe = ImportProbe(), q = queue(f.store, probe)
        let files = try uploads([2, 10, 30], in: f.root, to: .other)
        let hashes = try files.map { PromptBuilder.hash(try Data(contentsOf: $0.url)) }
        await probe.configure(blocked: "kind")
        try await q.enqueue(Array(files.prefix(2)), moduleID: f.module.id)
        try await until { await probe.events == ["kind"] }
        try await q.enqueue([files[2]], moduleID: f.other.id)
        q.prioritize(f.other.id)
        #expect(q.running == f.module.id)
        await probe.configure()
        try await until { q.running == nil }
        #expect(await probe.order == [hashes[0], hashes[2], hashes[1]])
        #expect(await probe.peak == 1)
    }

    @Test func guidanceFailureRetriesOnlyThatCheckpoint() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        let items = try uploads([1, 2], in: f.root)
        await probe.configure(failure: .invalidResponse("bad file"))
        try await q.enqueue(items, moduleID: id)
        try await until { q.running == nil }
        let work = try await f.store.workspace(id)
        #expect(work.batch?.items.first?.failure == "bad file")
        #expect(work.batch?.items.first?.stage == .guidance)
        #expect(work.batch?.completed.count == 1)
        let before = await probe.events
        q.retry(id, itemID: items[0].id)
        try await until { q.batches[id]?.completed.first?.id == items[0].id && q.running == nil }
        #expect(await probe.events == before + ["guidance"])
        #expect(try await f.store.loadModule(moduleID: id).lectureIDs.count == 3)
    }

    @Test func pausedRestartWithNewNotesAndMovedOriginals() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe()
        let files = try uploads([1, 2, 3, 4, 5], in: f.root, to: .other)
        let q = queue(f.store, probe)
        await probe.configure(note: "Closed book")
        q.changed = { workspace, _ in
            if workspace.batch?.completed.count == 1 { await probe.configure(blocked: "guidance") }
        }
        try await q.enqueue(files, moduleID: id)
        try await until { await probe.order.count == 2 }
        q.pause(id)
        try await until { q.running == nil }
        for item in files { try FileManager.default.removeItem(at: item.url) }
        let store = LibraryStore(rootURL: f.store.rootURL)
        #expect(try await store.loadModule(moduleID: id).activeNotes.map(\.text) == ["Closed book"])
        let resumed = queue(store, probe)
        await resumed.start([f.module])
        #expect(resumed.running == nil)
        #expect(resumed.batches[id]?.pause == .manual)
        await probe.configure()
        resumed.resume(id)
        try await until { resumed.batches[id]?.phase == .finished && resumed.running == nil }
        let workspace = try await store.workspace(id)
        #expect(workspace.files.map(\.id) == files.map(\.id))
        #expect(workspace.conversation.fileReceipts?["1"]?.notes?.notes.count == 1)
        #expect(await probe.events.count { $0 == "kind" } == 5)
        #expect(await probe.events.count { $0 == "noteIDs" } == 1)
    }

    @Test func mapFailureKeepsOldMapAndJoinsBeforeRetry() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        let files = try uploads([1, 2, 3], in: f.root)
        try await q.enqueue([files[0]], moduleID: id)
        try await until { q.running == nil }
        let first = try await f.store.workspace(id)
        await probe.configure(failure: .invalidResponse("Bad map"), failAt: "support")
        try await q.enqueue([files[1]], moduleID: id)
        try await until { q.running == nil }
        #expect(q.batches[id]?.pause == .failed("Bad map"))
        #expect(try await f.store.workspace(id).map == first.map)
        await probe.configure(blocked: "support")
        q.resume(id)
        try await until { await probe.events.count { $0 == "support" } == 3 }
        let progress = try #require(q.batches[id]?.progress)
        try await q.enqueue([files[2]], moduleID: id)
        #expect(q.batches[id]!.progress >= progress)
        await probe.configure()
        try await until { q.running == nil }
        #expect(await probe.events.count { $0 == "guidance" } == 3)
        #expect(await probe.events.count { $0 == "skills" } == 3)
        let final = try await f.store.workspace(id)
        #expect(final.map?.readings.count == 3)
        #expect(final.conversation.fileReceipts?.count == 2)
        _ = try await f.store.deleteMap(id, revision: final.revision)
        let before = await probe.events
        try await q.enqueue(try uploads([4], in: f.root), moduleID: id)
        try await until { q.running == nil }
        #expect(await probe.events == before + ["guidance"])
        #expect(try await f.store.workspace(id).canRestoreMap)
    }
}

extension ImportQueueTests {
    @Test(arguments: [AIError.limit("Usage limit"), .configuration("Sign in"), .transport("Offline")])
    func transientProblemDoesNotFailAnItem(_ error: AIError) async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        await probe.configure(failure: error)
        try await q.enqueue(try uploads([1, 2], in: f.root, to: .other), moduleID: id)
        try await until { q.running == nil }
        let batch = try #require(q.batches[id])
        #expect(batch.pending.count == 2)
        #expect(batch.items.allSatisfy { $0.failure == nil })
        switch error {
        case .limit: #expect(batch.pause == .limit(nil))
        case .transport: #expect(batch.pause == .offline)
        default: #expect(batch.pause == .signedOut)
        }
        q.resume(id)
        try await until { q.batches[id]?.phase == .finished && q.running == nil }
        #expect(q.batches[id]?.completed.count == 2)
        #expect(await probe.events.count { $0 == "kind" } == 2)
    }

    @Test func providerDeadlineResumesTheUnfinishedStepWithoutUserInput() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        await probe.configure(failure: .limit("Usage limit. Retry after: 1."))
        try await q.enqueue(try uploads([4], in: f.root, to: .other), moduleID: id)
        try await until { q.running == nil }
        guard case .limit(.some) = q.batches[id]?.pause else {
            Issue.record("The provider deadline was not retained")
            return
        }
        try await until { q.batches[id]?.phase == .finished && q.running == nil }
        #expect(await probe.events == ["kind", "guidance", "guidance"])
        #expect(q.batches[id]?.completed.count == 1)
    }

    @Test func openQuestionDefersReceiptThenAsksEveryConflict() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        let note = try #require(try await f.store.changeNotes(moduleID: id, edits: [.init(text: "Keep it")],
                                                              source: "You", evidence: [])?.notes.first)
        let prompt = try ChatQuestion(arguments: ["question": "Existing question?", "options": [["label":"Yes"],["label":"No"]]])
        _ = try await f.store.saveModuleAnswer(id, revision: f.store.workspace(id).revision,
            question: "What?", answer: prompt.question, sources: .init(), prompt: prompt)
        await probe.configure(conflict: note.id)
        try await q.enqueue(try uploads([1, 2], in: f.root, to: .other), moduleID: id)
        try await until { q.running == nil }
        let held = try await f.store.workspace(id)
        #expect(held.batch?.pause == .question)
        #expect(held.batch?.completed.count == 2)
        #expect(held.conversation.pendingQuestion == prompt)
        #expect(!held.conversation.hasPendingImportConflict)
        #expect(held.conversation.fileReceipts == nil)
        _ = try await f.store.saveModuleAnswer(id, revision: held.revision, question: "Yes", answer: "Thanks.", sources: .init())
        try await until { q.batches[id]?.phase == .finished && q.running == nil }
        let runner = JobRunner(store: f.store, providers: [probe])
        var work = try await f.store.workspace(id)
        var seen = Set<UUID>()
        for _ in 0..<2 {
            let question = try #require(work.conversation.pendingQuestion)
            #expect(work.conversation.hasPendingImportConflict)
            seen.insert(question.id)
            let answer = question.answer(nil)
            work = try await f.store.submitMapAnswer(answer, in: id, revision: work.revision)
            _ = try await runner.askMap(answer.message, in: id, backend: .claudeCLI, model: "opus", revision: work.revision,
                                        topicID: nil, overviewSources: .init(), answer: answer)
            work = try await f.store.workspace(id)
        }
        #expect(seen.count == 2)
        #expect(work.conversation.fileReceipts?.count == 1)
        #expect(work.conversation.pendingQuestion == nil)
        #expect(try await f.store.loadModule(moduleID: id).activeNotes == [note])
    }

    @Test func restartAtMapPublicationOnlyCommitsReceipt() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe()
        let runner = JobRunner(store: f.store, providers: [probe])
        var batch = try await f.store.admit(uploads([1], in: f.root), moduleID: id)
        for _ in 0..<3 {
            try await runner.stepImport(batch, backend: .claudeCLI, model: "opus") { _, _ in }
            batch = try #require(try await f.store.workspace(id).batch)
        }
        #expect(batch.phase == .topics)
        let saved = try await runner.generateMap(id, backend: .claudeCLI, model: "opus", importing: batch.id) { _, _, _ in }
        #expect(saved.map?.readings.count == 1)
        #expect(saved.conversation.fileReceipts == nil)
        let events = await probe.events
        let store = LibraryStore(rootURL: f.store.rootURL)
        let q = queue(store, probe)
        await q.start([f.module])
        try await until { q.running == nil }
        #expect(await probe.events == events)
        #expect(try await store.workspace(id).conversation.fileReceipts?["1"]?.id == batch.id)
    }
}

extension ImportQueueTests {
    @Test func archivedBatchDefersUntilEditableAndDuplicateOnlyDoesNoWork() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let probe = ImportProbe(), id = f.module.id
        let files = try uploads([1, 2], in: f.root)
        try await f.store.admit(files, moduleID: id)
        try await f.store.setModuleArchived(moduleID: id, archived: true)
        let q = queue(f.store, probe)
        await q.start([try await f.store.loadModule(moduleID: id)])
        #expect(q.running == nil && q.batches[id]?.pause == .archived)
        #expect(await probe.events.isEmpty)
        try await f.store.setModuleArchived(moduleID: id, archived: false)
        q.setArchived(false, moduleID: id)
        try await until { q.batches[id]?.phase == .finished && q.running == nil }
        let events = await probe.events
        try await q.enqueue(files, moduleID: id)
        #expect(q.batches[id]?.leftOut.count == 2)
        #expect(q.running == nil)
        #expect(await probe.events == events)
        #expect(try await f.store.workspace(id).conversation.fileReceipts?.count == 1)
    }

    @Test func removingTheOnlyFailedLectureAllowsANewUpload() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        let item = try #require(try uploads([7], in: f.root).first)
        await probe.configure(failure: .invalidResponse("bad file"))
        try await q.enqueue([item], moduleID: id)
        try await until { q.running == nil }
        #expect(await probe.events == ["guidance"])
        #expect(q.batches[id]?.completed.isEmpty == true)
        try await f.store.removeLecture(moduleID: id, lectureID: item.id)
        let fresh = ModuleUpload(item.url, to: .lecture)
        try await q.enqueue([fresh], moduleID: id)
        try await until { q.running == nil }
        #expect(q.batches[id]?.completed.map(\.id) == [fresh.id])
        #expect(q.batches[id]?.rows.count == 1)
    }

    @Test func permanentFileProblemDoesNotStopOrContaminateTheNextImport() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id, probe = ImportProbe(), q = queue(f.store, probe)
        let items = try uploads([1, 2, 3], in: f.root, to: .other)
        await probe.configure(failure: .limit("The PDF is too large for a CLI job."))
        try await q.enqueue(Array(items.prefix(2)), moduleID: id)
        try await until { q.running == nil }
        #expect(q.batches[id]?.completed.count == 1)
        try await q.enqueue([items[2]], moduleID: id)
        try await until { q.running == nil }
        let second = try #require(q.batches[id])
        #expect(second.items.map(\.id) == [items[2].id])
        #expect(second.rows.last?.failure != nil)
        #expect(try await f.store.workspace(id).conversation.fileReceipts?["3"]?.failed == [])
        q.retry(id, itemID: items[0].id)
        try await until { q.batches[id]?.completed.first?.id == items[0].id && q.running == nil }
        #expect(try await f.store.workspace(id).files.count == 3)
        #expect(await probe.events.count { $0 == "kind" } == 3)
    }
}
