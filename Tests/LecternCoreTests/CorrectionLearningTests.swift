import Foundation
import Testing
@testable import LecternCore

@Suite struct CorrectionLearningTests {
    private func insight(_ scope: String, _ wish: String = "Keep answers short.") -> AIResponse {
        AIResponse(content: #"{"summary":"","scope":"\#(scope)","wish":"\#(wish)","earlierID":null}"#)
    }

    @Test func secondDistinctCardCreatesOneReceiptAndUndoSurvivesReopen() async throws {
        let fixture = LectureChatV2Tests()
        let (store, module, lecture, root) = try await fixture.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: try lecture.cards.flatMap {
            [try fixture.response([$0], count: 1), insight("single")]
        })
        let runner = JobRunner(store: store, providers: [provider])
        for i in 0..<3 {
            _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Shorten answer \(i + 1)",
                                      contextRefs: [.card(lecture.cards[i].id)])
            await runner.waitUntilIdle()
            let saved = try await store.loadModule(moduleID: module.id)
            let chat = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
            #expect(chat.cards[i].back == "Revised")
            if i == 1 {
                let receipt = try #require(chat.currentChat.messages.last?.noteReceipt)
                #expect(saved.activeNotes == receipt.notes)
                #expect(saved.activeNotes.first?.evidence == ["Card 1: “Shorten answer 1”", "Card 2: “Shorten answer 2”"])
                try await store.undoNotes(moduleID: module.id, receipt: receipt)
            } else {
                #expect(saved.activeNotes.isEmpty)
                #expect(chat.currentChat.messages.last?.noteReceipt == nil)
            }
        }
        let reopened = try await LibraryStore(rootURL: root).loadModule(moduleID: module.id)
        #expect(reopened.activeNotes.isEmpty)
        #expect(reopened.knowledge.notes.count == 1)
        #expect(await provider.requests.map(\.kind) == [.chat, .distil, .chat, .distil, .chat, .distil])
    }

    @Test(arguments: ["all", "fact", "none"])
    func oneAppliedCorrection(scope: String) async throws {
        let fixture = LectureChatV2Tests()
        let (store, module, lecture, root) = try await fixture.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: [try fixture.response(lecture.cards, count: 1), insight(scope)])
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Always use short answers",
                                  contextRefs: [.card(lecture.cards[0].id)])
        await runner.waitUntilIdle()
        let saved = try await store.loadModule(moduleID: module.id)
        #expect(saved.activeNotes.count == (scope == "all" ? 1 : 0))
        #expect((saved.knowledge.corrections ?? []).count == saved.activeNotes.count)
    }

    @Test @MainActor func proposalWaitsForApproval() async throws {
        let fixture = LectureChatV2Tests()
        let (store, module, lecture, root) = try await fixture.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: [try fixture.response(lecture.cards, count: 4), insight("all")])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: "Always use short answers", contextRefs: lecture.cards.map { .card($0.id) })
        await runner.waitUntilIdle()
        try await session.refresh()
        #expect(await provider.requests.count == 1)
        #expect(try await store.loadModule(moduleID: module.id).activeNotes.isEmpty)
        let answer = try #require(session.lecture.currentChat.messages.last)
        try await session.resolveChatEdits(messageID: answer.id, apply: true)
        await runner.waitUntilIdle()
        #expect(try await store.loadModule(moduleID: module.id).activeNotes.count == 1)
    }
}
