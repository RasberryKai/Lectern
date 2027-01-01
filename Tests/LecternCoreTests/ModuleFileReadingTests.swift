import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct ModuleFileReadingTests {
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
            .init(content: #"{"reply":"Then LIFO stays in.","text":"LIFO can come up"}"#)
        ])
        let runner = JobRunner(store: f.store, providers: [provider])
        let work = try await runner.readModuleFiles([.upload(url, slot: nil)], moduleID: f.module.id, backend: .claudeCLI,
                                                    model: "opus") { _, _ in }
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
            #expect(await provider.requests.count == (action == "Skip" ? 2 : 3))
        }
    }

    @Test func batchPublishesOneReceiptAndUndoesAllNotes() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let one = try pdf(f.root, name: "Summary", count: 1)
        let two = try pdf(f.root, name: "Mind map", count: 2)
        let reading = AIResponse(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Background"}]}"#)
        let provider = FakeAIProvider(responses: [reading, .init(content: #"{"notes":["No calculators"],"guidance":"Exam tip"}"#),
                                                  reading, .init(content: #"{"notes":["Closed book"],"guidance":"Exam tip"}"#)])
        let runner = JobRunner(store: f.store, providers: [provider])
        let saved = try await runner.readModuleFiles([.upload(one, slot: nil), .upload(two, slot: nil)], moduleID: f.module.id,
                                                     backend: .claudeCLI, model: "opus") { _, _ in }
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
        let saved = try await runner.readModuleFiles([.upload(url, slot: nil)], moduleID: id,
                                                     backend: .claudeCLI, model: "test") { _, _ in }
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
            .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[2]}]}"#),
            .init(content: #"{"topics":[],"parts":[]}"#),
            .init(content: #"{"notes":[],"guidance":"Study price."}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let result = try await runner.readModuleFiles([.upload(url, slot: nil)], moduleID: module.id,
                                                     backend: .claudeCLI, model: "opus") { state, current in
            #expect(!state.hasMap)
            #expect(state.pages == 3)
            #expect(state.comparison == nil)
            #expect((state.lectureID != nil) == (state.classification != nil))
            #expect(current.files.isEmpty)
            #expect(current.map == nil)
        }
        #expect(result.map?.topics.first?.title == "Revenue")
        #expect(result.conversation.fileReceipts?["1"]?.items.first?.lecture == true)
        #expect(try await store.loadModule(moduleID: module.id).lectureIDs.count == 1)
    }
}
