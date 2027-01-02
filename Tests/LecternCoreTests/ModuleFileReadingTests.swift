import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct ModuleFileReadingTests {
    private func read(_ runner: JobRunner, _ uploads: [ModuleUpload], in id: UUID,
                      check: (ImportBatch.Item, ModuleWorkspace) -> Void = { _, _ in }) async throws -> ModuleWorkspace {
        let store = await runner.store
        var batch = try await store.admit(uploads, moduleID: id)
        for _ in 0..<(uploads.count * 3 + 4) {
            let workspace = try await store.workspace(id)
            if let item = batch.active { check(item, workspace) }
            if !batch.inProgress { return workspace }
            try await runner.stepImport(batch, backend: .claudeCLI, model: "opus") { _, _ in }
            batch = try #require(try await store.workspace(id).batch)
        }
        throw LibraryError.invalid("Import did not reach a final checkpoint.")
    }

    private func pdf(_ folder: URL, name: String, count: Int) throws -> URL {
        let url = folder.appendingPathComponent(name + ".pdf")
        let document = PDFDocument()
        for index in 0..<count { document.insert(PDFPage(), at: index) }
        try #require(document.write(to: url))
        return url
    }

    @Test(arguments: ["Skip", "Answer", "Undo"])
    func examDoesNotBecomeLectureAndNeverOverwritesStudent(_ action: String) async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let note = try #require(try await f.store.changeNotes(moduleID: f.module.id, edits: [.init(text: "Never LIFO")],
                                                            source: "You", evidence: [])?.notes.first)
        let url = try pdf(f.root, name: "exam", count: 2)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"kind":"Exam","questions":[{"page":1,"type":"Theory","text":"What is LIFO?"}],"notes":[]}"#),
            .init(content: #"{"notes":["Half multiple choice"],"guidance":"The exam includes theory.","conflict":{"noteID":"\#(note.id)","question":"Can LIFO come up?","options":[{"label":"No"},{"label":"Yes"}]}}"#),
            .init(content: #"{"sentences":[{"paragraph":0,"before":"","highlight":"Half multiple choice","after":"","noteIDs":[1]},{"paragraph":0,"before":"","highlight":"Never LIFO","after":"","noteIDs":[2]}]}"#),
            .init(content: #"{"reply":"Then LIFO stays in.","text":"LIFO can come up"}"#)
        ])
        let runner = JobRunner(store: f.store, providers: [provider])
        let work = try await read(runner, [.init(url, to: .other)], in: f.module.id) { _, _ in }
        #expect(work.files.map(\.kind) == [.exam])
        #expect(try await f.store.loadModule(moduleID: f.module.id).lectureIDs == [f.lecture.id])
        let receipt = try #require(work.conversation.fileReceipts?["1"])
        let question = try #require(work.conversation.pendingQuestion)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.contains(note))
        if action == "Undo" {
            let undone = try await f.store.undoReading(moduleID: f.module.id, receipt: receipt)
            #expect(undone.files.isEmpty && undone.conversation.pendingQuestion == nil)
            #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes == [note])
        } else {
            let answer = question.answer(action == "Skip" ? nil : "Yes")
            let next = try await f.store.submitMapAnswer(answer, in: f.module.id, revision: work.revision)
            _ = try await runner.askMap(answer.message, in: f.module.id, backend: .claudeCLI, model: "opus", revision: next.revision,
                                        topicID: nil, overviewSources: .init(), answer: answer)
            let stored = try await f.store.loadModule(moduleID: f.module.id)
            #expect(stored.activeNotes.last?.text == (action == "Skip" ? "Never LIFO" : "LIFO can come up"))
            #expect(await provider.requests.count == (action == "Skip" ? 3 : 4))
        }
    }

    @Test func batchPublishesOneReceiptAndUndoesAllNotes() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let one = try pdf(f.root, name: "Summary", count: 1)
        let two = try pdf(f.root, name: "Mind map", count: 2)
        let reading = AIResponse(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Background"}]}"#)
        let provider = FakeAIProvider(responses: [reading, .init(content: #"{"notes":["No calculators"],"guidance":"Exam tip"}"#),
                                                  reading, .init(content: #"{"notes":["Closed book"],"guidance":"Exam tip"}"#),
            .init(content: #"{"sentences":[{"paragraph":0,"before":"","highlight":"Closed book","after":"","noteIDs":[1]},{"paragraph":0,"before":"","highlight":"No calculators","after":"","noteIDs":[2]}]}"#)])
        let runner = JobRunner(store: f.store, providers: [provider])
        let saved = try await read(runner, [.init(one, to: .automatic), .init(two, to: .automatic)], in: f.module.id) { _, _ in }
        #expect(saved.conversation.messages.count == 2 && saved.map == nil)
        let receipt = try #require(saved.conversation.fileReceipts?["1"])
        #expect(receipt.items.count == 2 && receipt.notes?.notes.count == 2)
        let undone = try await f.store.undoReading(moduleID: f.module.id, receipt: receipt)
        #expect(undone.files.isEmpty)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.isEmpty)
    }

    @Test func addingAnotherLectureKeepsDeletedMapAvailableForUndo() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[1]}]}"#),
            .init(content: #"{"topics":[],"parts":[]}"#),
            .init(content: #"{"kind":"Lecture","questions":[],"notes":[]}"#),
            .init(content: #"{"notes":[],"guidance":"New lecture."}"#)
        ])
        let id = f.module.id
        let runner = JobRunner(store: f.store, providers: [provider])
        _ = try await f.store.importPDF(from: pdf(f.root, name: "First lecture", count: 1), moduleID: id)
        let first = try await runner.generateMap(id, backend: .claudeCLI, model: "test") { _, _, _ in }
        _ = try await f.store.deleteMap(id, revision: first.revision)
        let url = try pdf(f.root, name: "Later lecture", count: 2)
        let saved = try await read(runner, [.init(url, to: .automatic)], in: id) { _, _ in }
        #expect(saved.map == nil && saved.canRestoreMap && saved.cache.isEmpty)
        #expect(await provider.requests.count == 4)
        let undo = try await f.store.restoreMap(id, revision: saved.revision)
        #expect(undo.map?.topics == first.map?.topics && undo.cache == first.cache)
        #expect(undo.conversation.fileReceipts?["1"]?.items.first?.name == "Later lecture")
    }

    @Test func firstLectureStartsMapAndClassifiesBeforeItsReading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        let url = try pdf(root, name: "Revenue", count: 3)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"kind":"Lecture","questions":[],"notes":[]}"#),
            .init(content: #"{"notes":[],"guidance":"Study price."}"#),
            .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[2]}]}"#),
            .init(content: #"{"topics":[],"parts":[]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let result = try await read(runner, [.init(url, to: .automatic)], in: module.id) { state, current in
            #expect(state.pages == 3)
            #expect((state.isLecture == true) == (state.stage == .guidance))
            #expect(current.files.isEmpty)
            #expect(current.map == nil)
        }
        #expect(result.map?.topics.first?.title == "Revenue")
        #expect(result.conversation.fileReceipts?["1"]?.items.first?.lecture == true)
        #expect(try await store.loadModule(moduleID: module.id).lectureIDs.count == 1)
    }

    @Test func explicitLectureSkipsClassificationAndKeepsSlotAndID() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let upload = ModuleUpload(try pdf(f.root, name: "Old exam", count: 2), to: .lecture, slot: 5)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"notes":[],"guidance":"New lecture."}"#),
            .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[2]}]}"#),
            .init(content: #"{"topics":[],"parts":[]}"#)
        ])
        let runner = JobRunner(store: f.store, providers: [provider])
        let result = try await read(runner, [upload], in: f.module.id) { state, value in
            #expect(state.id == upload.id)
            #expect(value.files.isEmpty)
        }
        let module = try await f.store.loadModule(moduleID: f.module.id)
        #expect(module.lectureSlots[upload.id] == 5)
        #expect(result.map?.topics.first?.title == "Revenue")
        #expect(result.conversation.fileReceipts?["1"]?.items.first?.lecture == true)
        #expect(await provider.requests.count == 3)
        #expect(await provider.requests.first?.outputSchemaOverride?.contains("guidance") == true)
    }

    @Test func otherFilesExcludeLecturesAndRecoverFromAnInvalidLectureResponse() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let upload = ModuleUpload(try pdf(f.root, name: "Lecture slides", count: 2), to: .other)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"kind":"Lecture","questions":[],"notes":[]}"#),
            .init(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Revenue"}]}"#),
            .init(content: #"{"notes":[],"guidance":"Background."}"#)
        ])
        let runner = JobRunner(store: f.store, providers: [provider])
        let result = try await read(runner, [upload], in: f.module.id) { _, _ in }
        #expect(await provider.requests.first?.outputSchemaOverride?.contains("\"Lecture\"") == false)
        #expect(result.files.map(\.id) == [upload.id])
        #expect(result.files.map(\.kind) == [.other])
        #expect(try await f.store.loadModule(moduleID: f.module.id).lectureIDs == [f.lecture.id])
        #expect(result.conversation.fileReceipts?["1"]?.items.first?.lecture == false)
    }

    @Test func unreadableAndDuplicateFilesDoNotDisplaceSuccessfulImports() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let one = try pdf(f.root, name: "One", count: 1)
        let two = try pdf(f.root, name: "Two", count: 2)
        let copy = f.root.appendingPathComponent("Copy.pdf")
        try FileManager.default.copyItem(at: one, to: copy)
        let broken = f.root.appendingPathComponent("Broken.pdf")
        let reading = AIResponse(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Background"}]}"#)
        let finding = AIResponse(content: #"{"notes":[],"guidance":"Background."}"#)
        let provider = FakeAIProvider(responses: [reading, finding, reading, finding])
        let runner = JobRunner(store: f.store, providers: [provider])
        let inputs = [one, broken, copy, two].map { ModuleUpload($0, to: .other) }
        let saved = try await read(runner, inputs, in: f.module.id)
        #expect(saved.batch?.leftOut.map(\.name) == ["Broken.pdf", "One.pdf"])
        #expect(saved.files.map(\.name) == ["Copy", "Two"])
        #expect(saved.conversation.fileReceipts?["1"]?.items.map(\.id) == saved.files.map(\.id))
        #expect(await provider.requests.count == 4)
    }
}
