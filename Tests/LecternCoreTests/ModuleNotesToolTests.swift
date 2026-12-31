import Foundation
import Testing
@testable import LecternCore

struct ModuleNotesToolTests {
    @Test func stagesOneBatchWithoutChangingLibraryAndRejectsForeignIDs() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let receipt = try #require(try await f.store.changeNotes(moduleID: f.module.id,
            edits: [.init(text: "Keep cards concise")], source: "You", evidence: []))
        let module = try await f.store.loadModule(moduleID: f.module.id)
        try ModuleNotesTool.prepare(module, in: f.root)
        _ = try ModuleNotesTool.call(["edits": [["id": receipt.notes[0].id.uuidString, "text": "One sentence per card"]]], in: f.root)
        _ = try ModuleNotesTool.call(["edits": [["text": "The exam has six questions"]]], in: f.root)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes == module.activeNotes)
        let edits = try ModuleNotesTool.edits(in: f.root, moduleID: module.id)
        #expect(edits.count == 2)
        #expect(throws: AIError.self) {
            try ModuleNotesTool.call(["edits": [["id": UUID().uuidString, "text": "Foreign note"]]], in: f.root)
        }
        #expect(throws: AIError.self) { try ModuleNotesTool.call(["edits": [["text": NSNull()]]], in: f.root) }
        #expect(throws: LectureError.self) { try ModuleNotesTool.edits(in: f.root, moduleID: f.other.id) }
        ModuleNotesTool.discardEdits(in: f.root)
        #expect(try ModuleNotesTool.edits(in: f.root, moduleID: module.id).isEmpty)
    }

    @Test func failedLandingRollsBackNotesAndReceipts() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        await #expect(throws: LectureError.self) {
            let _: (lecture: Lecture, result: Void) = try await f.store.noteLectureTransaction(moduleID: f.module.id, lectureID: f.lecture.id,
                edits: [.init(text: "Do not save this")], expected: [], jobID: UUID()) { _, _ in
                throw LectureError.staleSnapshot
            }
        }
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.isEmpty)
        let saved = try await f.store.saveModuleAnswer(f.module.id, revision: 0, question: "Six exam questions",
            answer: "Noted", sources: .init(), noteEdits: [.init(text: "The exam has six questions")])
        #expect(saved.conversation.noteReceipts?["1"]?.notes.first?.text == "The exam has six questions")
        let receipt = try #require(saved.conversation.noteReceipts?["1"])
        try await f.store.undoNotes(moduleID: f.module.id, receipt: receipt)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.isEmpty)
        let archived = try await f.store.newMapChat(f.module.id, revision: saved.revision)
        #expect(archived.conversation.earlierChats.first?.noteReceipts?["1"] == receipt)
    }

    @Test func contextRetainsLegacyInstructionsAndAlwaysIncludesCardRules() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        var module = f.module
        module.instructions = "Legacy exam facts"
        let context = try ModuleNotesTool.context(module, rules: "Use plain language")
        #expect(context.contains("Legacy exam facts"))
        #expect(context.contains("Use plain language"))
        #expect(context.contains("new cards and edits"))
        #expect(ChatSourceToolContract.questionInstructions.contains("contradicts an existing module note"))
    }
    @Test func oneTurnCreditsOnlySourcesTheStudentActuallyNamed() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        try ModuleNotesTool.prepare(f.module, in: f.root)
        _ = try ModuleNotesTool.call(["edits": [
            ["text": "No LIFO", "attribution": "Lea"],
            ["text": "Short answers", "attribution": "Unknown"]
        ]], in: f.root)
        let staged = try ModuleNotesTool.edits(in: f.root, moduleID: f.module.id)
        let result = try await f.store.saveModuleAnswer(f.module.id, revision: 0,
            question: "Lea says no LIFO. I like short answers.", answer: "Noted", sources: .init(), noteEdits: staged)
        let receipt = try #require(result.conversation.noteReceipts?["1"])
        #expect(receipt.notes.map(\.source) == ["Lea", "You"])
        try await f.store.undoNotes(moduleID: f.module.id, receipt: receipt)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.isEmpty)
    }
}
