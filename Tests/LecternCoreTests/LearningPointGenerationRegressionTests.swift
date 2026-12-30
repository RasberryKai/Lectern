import Foundation
import CoreGraphics
import Testing
@testable import LecternCore

private func encodeGeneration<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

private actor PausedGenerationProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private var requestWaiter: CheckedContinuation<AIRequest, Never>?
    private var responseWaiter: CheckedContinuation<AIResponse, Never>?
    private var requested: AIRequest?
    private var pendingResponse: AIResponse?

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        requested = request
        requestWaiter?.resume(returning: request)
        requestWaiter = nil
        return await withCheckedContinuation { continuation in
            if let pendingResponse {
                self.pendingResponse = nil
                continuation.resume(returning: pendingResponse)
            } else {
                responseWaiter = continuation
            }
        }
    }

    func nextRequest() async -> AIRequest {
        if let requested { return requested }
        return await withCheckedContinuation { requestWaiter = $0 }
    }

    func respond(_ response: AIResponse) {
        if let responseWaiter {
            self.responseWaiter = nil
            responseWaiter.resume(returning: response)
        } else {
            pendingResponse = response
        }
    }
}

@Suite struct LearningPointGenerationRegressionTests {
    private func fixture(pageCount: Int = 1, cards: [Card] = [], learningPoints: [LearningPoint] = []) async throws -> (LibraryStore, Module, Lecture, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-generation-regression-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        for _ in 0..<pageCount { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        let store = LibraryStore(rootURL: root.appendingPathComponent("library"))
        let module = try await store.createModule(name: "Generation regression")
        var lecture = Lecture(moduleID: module.id, name: "Generation regression", pageCount: pageCount, cards: cards)
        lecture.learningPoints = learningPoints
        lecture = try await store.createLecture(lecture, sourceURL: source)
        return (store, module, lecture, root)
    }

    @Test func legacyPointLabelsDoNotLinkOrConsumeHiddenPoints() async throws {
        var point = LearningPoint(text: "Variance is a mean squared deviation.", pages: [1])
        point.draft = LearningPointDraft(front: "What is variance?", back: "The mean squared deviation.")
        let (store, module, lecture, root) = try await fixture(learningPoints: [point])
        defer { try? FileManager.default.removeItem(at: root) }
        let response = AIResponse(content: try encodeGeneration(GeneratedCards(cards: [
            WireCard(front: "What is variance?", back: "The mean squared deviation.", sourceSlides: [1], point: point.id.uuidString),
            WireCard(front: "Variance?", back: "Another copy.", sourceSlides: [1], point: point.id.uuidString)
        ])))
        let runner = JobRunner(store: store, providers: [FakeAIProvider(responses: [response])])

        _ = try await runner.generate(moduleID: module.id, lectureID: lecture.id, includeReplacementDrafts: true)
        await runner.waitUntilIdle()

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.count == 1) // A repeated legacy label still denotes one provider result.
        #expect(saved.cards.allSatisfy { $0.learningPointID == nil })
        #expect(saved.learningPoints == [point])
    }

    @Test func duplicateGeneratedCardsRemainDeduplicatedWithoutLegacyFallback() async throws {
        var point = LearningPoint(text: "A tested concept.", pages: [1])
        point.draft = LearningPointDraft(front: "What is variance?", back: "Mean squared deviation.")
        let (store, module, lecture, root) = try await fixture(learningPoints: [point])
        defer { try? FileManager.default.removeItem(at: root) }
        let response = AIResponse(content: try encodeGeneration(GeneratedCards(cards: [
            WireCard(front: "What is variance?", back: "Mean squared deviation.", sourceSlides: [1]),
            WireCard(front: "  WHAT   IS variance?  ", back: "mean squared deviation.", sourceSlides: [1]),
            WireCard(front: "A distinct slide question?", back: "Its answer.", sourceSlides: [1]),
            WireCard(front: "a DISTINCT slide question?", back: "  its answer. ", sourceSlides: [1])
        ])))
        let runner = JobRunner(store: store, providers: [FakeAIProvider(responses: [response])])

        _ = try await runner.generate(moduleID: module.id, lectureID: lecture.id, includeReplacementDrafts: true)
        await runner.waitUntilIdle()

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.count == 2)
        #expect(saved.cards.allSatisfy { $0.learningPointID == nil })
        #expect(saved.learningPoints == [point])
    }

    @Test func splitDescendantsStayInTheirSetWithoutGuidingGeneration() async throws {
        var point = LearningPoint(text: "A concept from chat.", pages: [1], reviewed: true)
        point.draft = LearningPointDraft(front: "Original?", back: "Original answer.")
        var parent = Card(sourcePages: [1], front: "Current parent?", back: "Current parent answer.",
                          origin: .generated(jobID: UUID()), allowedSourcePages: [1])
        parent.learningPointID = point.id
        point.cardIDs = [parent.id]
        var proposal = Proposal(jobID: UUID(), baseRevisionID: parent.currentRevisionID!, rationale: "Split concept",
                                allowedSourcePages: [1])
        proposal.cards = [CardDraft(front: "Descendant A?", back: "Answer A.", sourcePages: [1]),
                          CardDraft(front: "Descendant B?", back: "Answer B.", sourcePages: [1])]
        parent.proposal = proposal
        var lecture = Lecture(moduleID: UUID(), name: "Split", pageCount: 1, cards: [parent])
        lecture.learningPoints = [point]

        try LectureReducer.reduce(&lecture, action: .acceptProposal(cardID: parent.id, approve: false))

        let children = lecture.cards.filter { !$0.isSuperseded }
        #expect(children.count == 2)
        #expect(children.allSatisfy { $0.learningPointID == point.id })
        #expect(children.allSatisfy { $0.origin == .splitFrom(cardID: parent.id) })
        #expect(lecture.learningPoints[0].cardIDs == children.map(\.id))
        let (store, module, storedLecture, root) = try await fixture(cards: lecture.cards, learningPoints: lecture.learningPoints)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = AIResponse(content: try encodeGeneration(GeneratedCards(cards: [
            WireCard(front: "Independent question?", back: "Independent answer.", sourceSlides: [1])
        ])))
        let provider = FakeAIProvider(responses: [output])
        let runner = JobRunner(store: store, providers: [provider])

        let newID = try await runner.generate(moduleID: module.id, lectureID: storedLecture.id, includeReplacementDrafts: true)
        await runner.waitUntilIdle()

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: storedLecture.id)
        #expect(Array(saved.cards.prefix(lecture.cards.count)).map(\.id) == lecture.cards.map(\.id))
        #expect(saved.learningPoints[0].cardIDs == children.map(\.id))
        let newCard = try #require(saved.cards.last)
        #expect(newCard.learningPointID == nil)
        #expect(newCard.origin == .generated(jobID: newID))
        let request = try #require(await provider.requests.first)
        for card in lecture.cards {
            #expect(!request.prompt.contains(card.front))
            #expect(!request.prompt.contains(card.back))
        }
    }

    @Test func generationWithNoCardsKeepsPendingEditSuggestions() throws {
        let card = Card(sourcePages: [1], front: "Old?", back: "Old answer.")
        let job = Job(kind: .generate, pages: [1])
        var lecture = Lecture(moduleID: UUID(), name: "Suggestion", pageCount: 1, cards: [card], jobs: [job])
        var message = ChatMessage(role: .assistant, text: "A suggestion")
        message.suggestion = CardSuggestion(reason: "Clarified", cardID: card.id,
            baseRevisionID: card.currentRevisionID, front: "New?", back: "New answer.", sourcePages: [1])
        lecture.currentChat.messages = [message]

        try LectureReducer.reduce(&lecture, action: .landGeneration(jobID: job.id, cards: [], skipped: [], usage: nil))

        #expect(lecture.cards == [card])
        #expect(lecture.currentChat.messages[0].suggestion?.state == .pending)
        try LectureReducer.reduce(&lecture, action: .resolveCardSuggestion(chatID: lecture.currentChat.id,
            messageID: message.id, apply: true))
        #expect(lecture.cards.first?.front == "New?")
    }

    @Test func inFlightGenerationDoesNotConsumeAChangedDraft() async throws {
        var point = LearningPoint(text: "A changing concept.", pages: [1])
        point.draft = LearningPointDraft(front: "Old draft?", back: "Old answer.")
        let (store, module, lecture, root) = try await fixture(learningPoints: [point])
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = PausedGenerationProvider()
        let runner = JobRunner(store: store, providers: [provider])

        _ = try await runner.generate(moduleID: module.id, lectureID: lecture.id, includeReplacementDrafts: true)
        let request = await provider.nextRequest()
        #expect(!request.prompt.contains("Old draft?"))
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { current in
            current.learningPoints[0].draft = LearningPointDraft(front: "New draft?", back: "New answer.")
        }
        await provider.respond(AIResponse(content: try encodeGeneration(GeneratedCards(cards: [
            WireCard(front: "Old draft?", back: "Old answer.", sourceSlides: [1], point: point.id.uuidString)
        ]))))
        await runner.waitUntilIdle()

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.count == 1)
        #expect(saved.cards.first?.learningPointID == nil)
        #expect(saved.learningPoints[0].draft?.front == "New draft?")
        #expect(saved.learningPoints[0].isPendingDraft)
        #expect(saved.learningPoints[0].cardIDs == nil)
    }

    @Test(arguments: [false, true])
    func standardGenerationOmitsCurrentCardsAndPreservesPageSelection(regenerateAll: Bool) async throws {
        let oldCard = Card(sourcePages: [1], front: "CURRENT_FRONT", back: "CURRENT_BACK")
        let (store, module, lecture, root) = try await fixture(pageCount: 2, cards: [oldCard])
        defer { try? FileManager.default.removeItem(at: root) }
        let otherCard = Card(sourcePages: [], front: "OTHER_FRONT", back: "OTHER_BACK")
        let other = Lecture(moduleID: module.id, name: "Other lecture", pageCount: 0, cards: [otherCard])
        _ = try await store.createLecture(other)
        let before = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let provider = FakeAIProvider(responses: [AIResponse(content: #"{"cards":[],"skipped":[]}"#)])
        let runner = JobRunner(store: store, providers: [provider])

        _ = try await runner.generate(moduleID: module.id, lectureID: lecture.id, regenerateAll: regenerateAll)
        await runner.waitUntilIdle()

        let request = try #require(await provider.requests.first)
        #expect(!request.prompt.contains(oldCard.front))
        #expect(!request.prompt.contains(oldCard.back))
        #expect(!request.prompt.contains(otherCard.front))
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.jobs.last?.pages == (regenerateAll ? [1, 2] : [2]))
        #expect(saved.jobs.last?.state == .succeeded)
        #expect(saved.cards == before.cards)
    }

    @Test func retryRejectsOlderGenerationSnapshotsBeforeCallingProvider() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: [AIResponse(content: "invalid")])
        let runner = JobRunner(store: store, providers: [provider])
        let jobID = try await runner.generate(moduleID: module.id, lectureID: lecture.id)
        await runner.waitUntilIdle()
        let request = try #require(await provider.requests.first)
        let url = request.workingDirectory.appendingPathComponent("snapshot.json")
        var snapshot = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        snapshot.removeValue(forKey: "pendingGenerationDrafts")
        try JSONSerialization.data(withJSONObject: snapshot).write(to: url)

        await #expect(throws: AIError.self) {
            try await runner.retry(moduleID: module.id, lectureID: lecture.id, jobID: jobID)
        }
        #expect(await provider.requests.count == 1)
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.jobs.last?.state == .failed)
    }
}
