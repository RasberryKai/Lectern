import CoreGraphics
import Foundation
import Testing
@testable import LecternCore

@Suite struct ChatSolveReplacementTests {

    @Test(arguments: [true, false])
    @MainActor func legacyReplacementCannotChangeAFlashcard(sourced: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-chat-replacement-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("Source.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let pdfContext = try #require(CGContext(pdf as CFURL, mediaBox: &box, nil))
        pdfContext.beginPDFPage(nil); pdfContext.endPDFPage(); pdfContext.closePDF()

        let library = root.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: library)
        let module = try await store.createModule(name: "Accounting")
        let initialCard = Card(sourcePages: sourced ? [1] : [], front: "What are the uses of four common margins?",
                               back: "Each margin answers a different analytical question.", verdict: .good)
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Margins", pageCount: 1,
            cards: [initialCard]), sourceURL: pdf)
        let persisted = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let original = try #require(persisted.cards.first)
        let sample = SolveCaseContent(prompt: "Which margin measures operating profit after depreciation?",
            fields: [SolveField(prompt: "Select the margin", choice: SolveChoice(options: [
                SolveOption(label: "EBIT", reason: "Includes depreciation"),
                SolveOption(label: "EBITDA", reason: "Excludes depreciation")
            ], correct: ["EBIT"], multiple: false, shuffle: true))], explanation: "Use EBIT margin.")
        let draft = SolveDraft(skill: "Select the appropriate margin", reason: "Practice applying the metrics",
                               variation: "Vary the analyst's goal", sample: sample)
        let edit = ChatCardEdit(cardID: original.id, baseRevisionID: try #require(original.currentRevisionID),
                               front: "Preview", back: "Preview answer", solve: draft)
        let provider = ScriptedProvider { request in
            #expect(request.outputSchema?.contains("solveDraft") == false)
            #expect(!request.prompt.contains("explicitly asks to turn an existing flip card into a solve card"))
            let reply = ChatReply(message: "Here's a practice question for [C1].", edits: [edit])
            return AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        }
        let runner = JobRunner(store: store, providers: [provider])
        let jobID = try await runner.chat(moduleID: module.id, lectureID: lecture.id,
            question: "Turn this into a solve card.", contextRefs: [.card(original.id)])
        await runner.waitUntilIdle()
        let pendingLecture = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let message = try #require(pendingLecture.currentChat.messages.last)
        #expect(message.pendingEdits.isEmpty)
        #expect(pendingLecture.cards == [original])
        #expect(pendingLecture.jobs.first { $0.id == jobID }?.state == .failed)
    }
}
