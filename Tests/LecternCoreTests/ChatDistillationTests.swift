import Foundation
import CoreGraphics
import Testing
@testable import LecternCore

/// Answers each request with a closure, so a fixture can quote the real message IDs it was sent.
actor ScriptedProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private let script: @Sendable (AIRequest) async throws -> AIResponse
    private(set) var requests: [AIRequest] = []
    init(_ script: @escaping @Sendable (AIRequest) async throws -> AIResponse) { self.script = script }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        requests.append(request)
        return try await script(request)
    }
}

private func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

@Suite struct ChatDistillationTests {
    private func fixture(pages: Int = 2, cards: [Card] = []) async throws -> (LibraryStore, Module, Lecture, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-distil-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        for _ in 0..<pages { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        let store = LibraryStore(rootURL: root.appendingPathComponent("library"))
        let module = try await store.createModule(name: "Distil")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Distil", pageCount: pages, cards: cards), sourceURL: source)
        return (store, module, lecture, root)
    }

    @Test(arguments: [false, true])
    func ordinaryExchangesNeverExtractPointsOrSuggestCards(review: Bool) async throws {
        let card = Card(sourcePages: [1], front: "Saved?", back: "Saved.", verdict: .good)
        let (store, module, lecture, root) = try await fixture(cards: [card])
        defer { try? FileManager.default.removeItem(at: root) }
        let persisted = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let provider = ScriptedProvider { request in
            #expect(request.kind == .chat)
            return chatAnswerStatic()
        }
        let runner = JobRunner(store: store, providers: [provider])
        for question in ["What is variance?", "So it is an average squared deviation?", "That makes sense"] {
            _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: question,
                contextRefs: review ? [.card(card.id)] : [.slide(1)], allowsCardCreation: review)
            await runner.waitUntilIdle()
        }
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.learningPoints.isEmpty)
        #expect(saved.cards == persisted.cards)
        #expect(saved.currentChat.messages.count == 6)
        #expect(saved.currentChat.messages.allSatisfy { !$0.clicked && $0.suggestion == nil })
        #expect(await provider.requests.map(\.kind) == [.chat, .chat, .chat])
    }

    @Test func legacyClickedSuggestionAndPointDataSurviveCodableRoundTrip() throws {
        var lecture = Lecture(moduleID: UUID(), name: "Old library", pageCount: 1)
        var message = ChatMessage(role: .assistant, text: "An old answer")
        message.clicked = true
        message.suggestion = CardSuggestion(reason: "Legacy reason", cardID: nil, baseRevisionID: nil,
            front: "Legacy front", back: "Legacy back", sourcePages: [1])
        lecture.currentChat.messages = [message]
        lecture.currentChat.pointCursor = 1
        lecture.currentChat.processedClickedAnswerIDs = [message.id]
        lecture.learningPoints = [LearningPoint(text: "Old learning point", pages: [1])]
        let reopened = try JSONDecoder().decode(Lecture.self, from: JSONEncoder().encode(lecture))
        #expect(reopened == lecture)
        #expect(reopened.currentChat.messages.first?.clicked == true)
        #expect(reopened.currentChat.messages.first?.suggestion == message.suggestion)
        #expect(reopened.learningPoints == lecture.learningPoints)
    }

    @Test(arguments: [false, true])
    func legacyDraftReducerRemainsRecoverableButNewPromptsIgnoreDrafts(preservesCardApproval: Bool) throws {
        let existing = Card(sourcePages: [1], front: "Old?", back: "Old.", verdict: .good, origin: .generated(jobID: UUID()), allowedSourcePages: [1])
        var lecture = Lecture(moduleID: UUID(), name: "L", pageCount: 2, cards: [existing])
        var add = LearningPoint(text: "New insight", pages: [1]); add.draft = LearningPointDraft(front: "New?", back: "New.")
        var improve = LearningPoint(text: "Better", pages: [1]); improve.draft = LearningPointDraft(front: "Better?", back: "Better.", replacesCardID: existing.id)
        var waiting = LearningPoint(text: "Waiting", pages: [2]); waiting.draft = LearningPointDraft(front: "Waiting?", back: "Waiting.")
        lecture.learningPoints = [add, improve, waiting]

        try LectureReducer.reduce(&lecture, action: .acceptLearningPointDraft(pointID: add.id, front: "New?", back: "New."))
        try LectureReducer.reduce(&lecture, action: .acceptLearningPointDraft(pointID: improve.id, front: "Better?", back: "Better.",
                                                                            preservesCardApproval: preservesCardApproval))
        #expect(lecture.cards.count == 2)
        let added = try #require(lecture.cards.last)
        #expect(added.learningPointID == add.id); #expect(lecture.learningPoints[0].cardIDs == [added.id]); #expect(!lecture.learningPoints[0].isPendingDraft)
        #expect(lecture.cards[0].front == "Better?"); #expect(lecture.cards[0].history.count == 2)
        #expect(lecture.cards[0].verdict == (preservesCardApproval ? .good : .unreviewed))

        // Saved cards stay available in their sets. Only the waiting draft is sent.
        let drafts = PromptBuilder.chatCardDrafts(lecture: lecture, pages: [1, 2], includeReplacementDrafts: true)
        #expect(drafts.isEmpty)
        #expect(PromptBuilder.chatCardDrafts(lecture: lecture, pages: [1, 2], includeReplacementDrafts: false).isEmpty)
        let prompt = try PromptBuilder.build(kind: .generate, rules: "", module: Module(name: "M"), lecture: lecture, pages: [1, 2], existingFronts: [], includeReplacementDrafts: true)
        #expect(!prompt.contains("CHAT CARD DRAFTS")); #expect(!prompt.contains(waiting.id.uuidString))
        #expect(!prompt.contains("New insight"))
        #expect(!prompt.contains("Better?"))
        #expect(!prompt.contains("New?"))

        try LectureReducer.reduce(&lecture, action: .skipLearningPoint(pointID: waiting.id))
        #expect(!lecture.learningPoints[2].included)
        #expect(PromptBuilder.chatCardDrafts(lecture: lecture, pages: [2], includeReplacementDrafts: true).isEmpty)
    }

    @Test func generationDoesNotCreateFallbackCardsFromHiddenLegacyDrafts() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var point = LearningPoint(text: "Hidden legacy insight", pages: [1])
        point.draft = LearningPointDraft(front: "Hidden draft?", back: "Hidden answer.")
        let legacyPoint = point
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { $0.learningPoints = [legacyPoint] }
        let provider = ScriptedProvider { request in
            #expect(!request.prompt.contains("Hidden legacy insight"))
            #expect(!request.prompt.contains("Hidden draft?"))
            return AIResponse(content: try encode(GeneratedCards(cards: [
                WireCard(front: "A slide question?", back: "A slide answer.", sourceSlides: [1])
            ])))
        }
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.generate(moduleID: module.id, lectureID: lecture.id, includeReplacementDrafts: true)
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.map(\.front) == ["A slide question?"])
        #expect(saved.cards.allSatisfy { $0.learningPointID == nil })
        #expect(saved.learningPoints == [legacyPoint])
    }
}

private func chatAnswerStatic() -> AIResponse {
    var answer = AIResponse(content: #"{"message":"Variance is the average squared deviation [S1]","edits":[]}"#); answer.read = [.slide(1)]; return answer
}
