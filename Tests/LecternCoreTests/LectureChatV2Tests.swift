import Foundation
import CoreGraphics
import Testing
@testable import LecternCore

private actor V2Gate: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    var started = false
    var released = false
    var startedJobIDs: [UUID] = []
    let reply: AIResponse
    init(_ reply: AIResponse) { self.reply = reply }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.kind == .distil { return AIResponse(content: "{\"learningPoints\":[],\"summary\":\"\"}") }
        started = true
        startedJobIDs.append(request.jobID)
        onEvent(.text("Partial explanation"))
        do {
            while !released { try await Task.sleep(for: .milliseconds(5)) }
        } catch is CancellationError {
            // A transport may still have buffered events or a final response when Stop wins.
            onEvent(.text("Late text"))
        }
        return reply
    }
    func release() { released = true }
}
private struct PartialThenOfflineProvider: AIProvider {
    let backend = AIBackend.claudeCLI

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        onEvent(.text("Useful partial answer"))
        throw AIError.transport("Fixture went offline")
    }
}

@Suite struct LectureChatV2Tests {
    @Test func partialAnswerSurvivesTransportFailureAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-partial-\(UUID())")
        let store = LibraryStore(rootURL: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let module = try await store.createModule(name: "Fixture")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Fixture"))
        let runner = JobRunner(store: store, providers: [PartialThenOfflineProvider()])
        let jobID = try await runner.chat(moduleID: module.id, lectureID: lecture.id,
                                          question: "Keep the partial answer", contextRefs: [])
        await runner.waitUntilIdle()
        let reopened = try await LibraryStore(rootURL: root).loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(reopened.jobs.first { $0.id == jobID }?.state == .failed)
        let messages = reopened.currentChat.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.last?.text == "Useful partial answer")
        #expect(messages.last?.editJobID == jobID)
    }

    @Test(arguments: 0..<8)
    func allChatContextsOnlySummarizeLongHistory(scenario: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-point-scope-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        let store = LibraryStore(rootURL: root.appendingPathComponent("library"))
        let module = try await store.createModule(name: "Scope")
        let card = Card(sourcePages: [1], front: "Question", back: "Answer")
        var lecture = Lecture(moduleID: module.id, name: "Scope", pageCount: 1, cards: [card])
        let needsSummary = scenario == 7
        if needsSummary {
            lecture.currentChat.messages = (0..<24).map {
                ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, text: "Earlier message \($0)")
            }
        }
        lecture = try await store.createLecture(lecture, sourceURL: source)
        let refs: [ContextRef]
        switch scenario {
        case 0: refs = [.slide(1)]
        case 1: refs = [.allSlides]
        case 2: refs = [.card(card.id)]
        case 3: refs = [.allCards]
        case 4, 7: refs = [.card(card.id), .slide(1)]
        case 5: refs = [.slide(1)] // Review with only a pinned slide.
        default: refs = [] // Review with screen following disabled.
        }
        let allowsCardCreation = scenario == 5 || scenario == 6
        let runsDistillation = needsSummary
        var answer = AIResponse(content: #"{"message":"Explanation [S1]","edits":[]}"#)
        answer.read = [.slide(1)]
        // Every context shares the same summary-only pass when older messages exist.
        let reply = answer
        let provider = ScriptedProvider { request in
            if request.kind == .chat { return reply }
            return AIResponse(content: #"{"summary":"Older discussion"}"#)
        }
        let runner = JobRunner(store: store, providers: [provider])
        let jobID = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Explain this",
            contextRefs: refs, allowsCardCreation: allowsCardCreation)
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.jobs.first(where: { $0.id == jobID })?.state == .succeeded)
        #expect(saved.learningPoints.isEmpty)
        #expect(saved.currentChat.messages.allSatisfy { $0.suggestion == nil })
        let requests = await provider.requests
        #expect(requests.map(\.kind) == (runsDistillation ? [.chat, .distil] : [.chat]))
        #expect(saved.jobs.allSatisfy { $0.state == .succeeded })
        if needsSummary {
            #expect(saved.currentChat.summary == "Older discussion")
            #expect(saved.currentChat.summarizedMessageCount == 6)
            #expect(requests.last?.prompt.contains("Summarize older messages only") == true)
        }
    }

    @Test func learningPointsSavedBeforeTheDrawerDecodeAsReviewed() throws {
        let fresh = LearningPoint(text: "New", pages: [1])
        #expect(!fresh.reviewed)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as! [String: Any]
        #expect(try JSONDecoder().decode(LearningPoint.self, from: JSONSerialization.data(withJSONObject: object)).reviewed == false)
        object.removeValue(forKey: "reviewed")
        #expect(try JSONDecoder().decode(LearningPoint.self, from: JSONSerialization.data(withJSONObject: object)).reviewed)
    }
    func fixture() async throws -> (LibraryStore, Module, Lecture, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-v2-\(UUID())")
        let store = LibraryStore(rootURL: root); let module = try await store.createModule(name: "V2")
        let cards = (1...4).map { Card(front: "Question \($0)", back: "Answer \($0)") }
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Test", cards: cards))
        return (store, module, try await store.loadLecture(moduleID: module.id, lectureID: lecture.id), root)
    }
    func response(_ cards: [Card], count: Int) throws -> AIResponse {
        let edits = cards.prefix(count).map { ChatCardEdit(cardID: $0.id, baseRevisionID: $0.currentRevisionID!, front: $0.front, back: "Revised") }
        return AIResponse(content: String(decoding: try JSONEncoder().encode(ChatReply(message: "Edited.", edits: edits)), as: UTF8.self))
    }
    @Test func migratesChronologicallyWithStableIdentityAndSlideStamps() throws {
        let old = ChatMessage(role: .assistant, text: "Earlier", at: Date(timeIntervalSince1970: 1))
        let newer = ChatMessage(role: .user, text: "Later", at: Date(timeIntervalSince1970: 2))
        let lecture = Lecture(moduleID: UUID(), name: "Old", pageCount: 2, threads: [SlideThread(anchorPage: 2, messages: [newer]), SlideThread(anchorPage: 1, messages: [old])])
        let data = try JSONEncoder().encode(lecture)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]; object.removeValue(forKey: "currentChat"); object.removeValue(forKey: "learningPoints"); object.removeValue(forKey: "archivedChats")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let first = try JSONDecoder().decode(Lecture.self, from: legacy); let second = try JSONDecoder().decode(Lecture.self, from: legacy)
        #expect(first.currentChat.id == second.currentChat.id)
        #expect(first.currentChat.messages.map(\.text) == ["Earlier", "Later"])
        #expect(first.currentChat.messages[0].context == [.slide(1)])
    }
    @Test @MainActor func savesDraftAndArchivesResumesWithoutLosingLearningPoints() async throws {
        let (store, module, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { $0.learningPoints = [LearningPoint(text: "Keep this", pages: [])] }
        let runner = JobRunner(store: store, providers: []); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        try await session.setChatDraft("Unsent"); let original = session.lecture.currentChat.id
        try await session.newChat(); #expect(session.lecture.archivedChats.first?.draft == "Unsent")
        try await session.openChat(id: original); #expect(session.lecture.currentChat.draft == "Unsent"); #expect(session.lecture.learningPoints.count == 1)
    }
    @Test @MainActor func newChatSavesDirtyOutgoingDraftAndRetriesTheSameTransition() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = JobRunner(store: store, providers: [])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let leavingID = lecture.currentChat.id
        let nextID = UUID()
        let attachment = try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
            data: Data("A saved attachment".utf8), filename: "Notes.txt", mediaType: "text/plain")
        try await store.setModuleArchived(moduleID: module.id, archived: true)
        await #expect(throws: LibraryError.self) {
            try await session.commitNewChat(leavingChatID: leavingID, nextChatID: nextID, draft: "Dirty draft", attachments: [attachment])
        }
        #expect(session.lecture.currentChat.id == leavingID)
        #expect(session.lecture.archivedChats.isEmpty)
        try await store.setModuleArchived(moduleID: module.id, archived: false)
        try await session.commitNewChat(leavingChatID: leavingID, nextChatID: nextID, draft: "Dirty draft", attachments: [attachment])
        try await session.setChatDraft("Already typing", attachments: [], chatID: nextID)
        try await session.commitNewChat(leavingChatID: leavingID, nextChatID: nextID, draft: "Dirty draft", attachments: [attachment])
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.currentChat.id == nextID)
        #expect(saved.currentChat.draft == "Already typing")
        #expect(saved.archivedChats.map(\.id) == [leavingID])
        #expect(saved.archivedChats.first?.draft == "Dirty draft")
        #expect(saved.archivedChats.first?.draftAttachments == [attachment])
    }

    @Test @MainActor func sendRefusesASubmittedChatIDAfterItChanges() async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        try await session.newChat()
        await #expect(throws: AIError.self) {
            try await session.chat(question: "In the old chat", contextRefs: [], expectedChatID: lecture.currentChat.id)
        }
        #expect(await provider.startedJobIDs.isEmpty)
        #expect(session.lecture.currentChat.messages.isEmpty)
        #expect(session.lecture.archivedChats.isEmpty)
    }
    @Test(arguments: [false, true]) @MainActor
    func chatSubmissionConsumesOnlyTheCapturedDraft(newerDraftSaved: Bool) async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let first = try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
            data: Data("First attachment".utf8), filename: "First.txt", mediaType: "text/plain")
        let next = try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
            data: Data("Next attachment".utf8), filename: "Next.txt", mediaType: "text/plain")
        try await session.setChatDraft("Last autosave", attachments: [first])
        let chat = session.lecture.currentChat
        let submission = ChatDraftSubmission(persisted: chat, editorText: "Question", editorAttachments: [first],
                                             remainingText: "", remainingAttachments: [])
        if newerDraftSaved { try await session.setChatDraft("Next question", attachments: [next]) }
        let messageID = UUID()
        if newerDraftSaved {
            let restored = try await session.restoreUnsentQuestion("Question", attachments: [first], chatID: chat.id,
                                                                   messageID: messageID, submission: submission)
            #expect(!restored)
        }
        _ = try await session.chat(question: "Question", contextRefs: [], attachments: [first], messageID: messageID,
                                   expectedChatID: chat.id, draftSubmission: submission)
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id).currentChat
        #expect(saved.draft == (newerDraftSaved ? "Next question" : ""))
        #expect(saved.draftAttachments == (newerDraftSaved ? [next] : []))
        #expect(saved.messages.first?.text == "Question")
        #expect(saved.messages.first?.attachments == [first])
        await provider.release()
        await runner.waitUntilIdle()
    }
    @Test @MainActor func optimisticMessageIdentitySurvivesCommitAndRepeatedSubmission() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let gate = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [gate])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let messageID = UUID()
        let jobID = try await session.chat(question: "Explain", contextRefs: [.card(lecture.cards[0].id)], messageID: messageID)
        #expect(session.lecture.currentChat.messages.map(\.id) == [messageID])
        #expect(session.lecture.currentChat.messages.first?.editJobID == jobID)
        // A send whose commit succeeded but refresh failed must reuse its existing job.
        let repeatedID = try await session.chat(question: "Explain", contextRefs: [.card(lecture.cards[0].id)], messageID: messageID)
        #expect(repeatedID == jobID)
        #expect(session.lecture.currentChat.messages.filter { $0.role == .user }.count == 1)
        #expect(session.lecture.jobs.filter { $0.kind == .chat }.count == 1)
        await gate.release(); await runner.waitUntilIdle(); try await session.refresh()
        let completedID = try await session.chat(question: "Explain", contextRefs: [], messageID: messageID)
        #expect(completedID == jobID)
        #expect(session.lecture.currentChat.messages.filter { $0.role == .user }.map(\.id) == [messageID])
        #expect(session.lecture.jobs.filter { $0.kind == .chat }.count == 1)
    }
    @Test @MainActor func failedPreparationCanReuseOptimisticMessageIdentity() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let gate = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [gate])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let messageID = UUID()
        await #expect(throws: AIError.self) {
            try await session.chat(question: "Explain", contextRefs: [.slide(999)], messageID: messageID)
        }
        #expect(session.lecture.currentChat.messages.isEmpty)
        #expect(session.lecture.jobs.isEmpty)
        _ = try await session.chat(question: "Explain", contextRefs: [], messageID: messageID)
        #expect(session.lecture.currentChat.messages.map(\.id) == [messageID])
        await gate.release(); await runner.waitUntilIdle()
    }
    @Test @MainActor func reviewFollowUpAddsAnUnreviewedCardAndLinksItWithoutRepeatingOnRetry() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) {
            $0.currentChat.messages = [ChatMessage(role: .assistant, text: "The deck is missing a card about the median.")]
        }
        let reply = ChatReply(message: "Here is a card about the median.", newCards: [
            .init(front: " What is the median? ", back: "The middle value of the ordered data.", sourceSlides: [])
        ])
        let response = AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        let provider = FakeAIProvider(responses: [response, AIResponse(content: #"{"learningPoints":[],"summary":""}"#)])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)

        _ = try await session.chat(question: "yeah add one", contextRefs: [], allowsCardCreation: true)
        await runner.waitUntilIdle()
        try await session.refresh()

        let card = try #require(session.lecture.cards.last)
        let answer = try #require(session.lecture.currentChat.messages.last)
        #expect(session.lecture.cards.dropLast().elementsEqual(lecture.cards))
        #expect(card.front == "What is the median?")
        #expect(card.back == "The middle value of the ordered data.")
        #expect(card.verdict == .unreviewed)
        #expect(card.history.first?.author == .ai)
        #expect(answer.createdCardIDs == [card.id])
        #expect(session.lecture.issues(for: card).isEmpty)
        let requests = await provider.requests
        let request = try #require(requests.first)
        #expect(request.prompt.contains("missing a card about the median"))
        #expect(request.prompt.contains("# Lectern card rules v3"))
        #expect(request.systemPrompt.contains("yeah add one"))
        let schema = try #require(request.outputSchema)
        let object = try #require(JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
        #expect((object["required"] as? [String])?.contains("newCards") == true)
        #expect((object["properties"] as? [String: Any])?["newCards"] != nil)

        await #expect(throws: AIError.self) { try await session.retryChat(messageID: answer.id) }
        try await session.refresh()
        #expect(session.lecture.cards.count == lecture.cards.count + 1)
        #expect(session.lecture.currentChat.messages.last == answer)
    }

    @Test @MainActor func addsTwoCardsAndUndoesOnlyTheReceipt() async throws {
        let (store, _, fixtureLecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let lecture = fixtureLecture
        let reply = ChatReply(message: "Two cards", newCards: [
            .init(front: "First new card", back: "First answer", sourceSlides: []),
            .init(front: "Second new card", back: "Second answer", sourceSlides: [])
        ])
        let provider = V2Gate(AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)))
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let jobID = try await session.chat(question: "Add two cards", contextRefs: [.allCards],
                                           allowsCardCreation: true)
        await provider.release()
        await runner.waitUntilIdle()
        try await session.refresh()

        let saved = session.lecture
        let newIDs = try #require(saved.currentChat.messages.last?.createdCardIDs)
        #expect(newIDs.count == 2)
        #expect(saved.cards.map(\.id) == lecture.cards.map(\.id) + newIDs)
        #expect(saved.cards.suffix(2).allSatisfy { $0.creationRunID == jobID && $0.verdict == .unreviewed })
        let receipt = try #require(saved.currentChat.messages.last)
        try await session.dispatch(.undoCreation(messageID: receipt.id))
        #expect(session.lecture.cards.filter { !$0.isSuperseded } == lecture.cards)
    }

    @Test(arguments: [false, true])
    @MainActor func rejectsOutOfScopeOrInvalidCardCreationWithoutSavingAnyCards(allowsCreation: Bool) async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = ChatReply(message: "Two cards", newCards: [
            .init(front: "Valid question", back: "Valid answer", sourceSlides: []),
            .init(front: "Invalid source", back: "Another answer", sourceSlides: [999])
        ])
        let response = AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        let provider = FakeAIProvider(responses: [response])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)

        let jobID = try await session.chat(question: "Add two cards", contextRefs: [], allowsCardCreation: allowsCreation)
        await runner.waitUntilIdle()
        try await session.refresh()

        let job = try #require(session.lecture.jobs.first(where: { $0.id == jobID }))
        #expect(job.state == .failed)
        let reason = allowsCreation ? "invalid source slides" : "not enabled"
        #expect(job.error?.contains(reason) == true)
        #expect(session.lecture.cards == lecture.cards)
        #expect(session.lecture.currentChat.messages.allSatisfy { $0.role == .user })
    }

    @Test(arguments: [1, 4]) @MainActor
    func editOnlyReplyKeepsApprovalAndUndoFlow(count: Int) async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let edits = try lecture.cards.prefix(count).map { card in
            ChatCardEdit(cardID: card.id, baseRevisionID: try #require(card.currentRevisionID),
                         front: card.front, back: "Revised")
        }
        let reply = ChatReply(message: "", edits: edits, newCards: [], deletions: [])
        let provider = FakeAIProvider(responses: [.init(content: try ChatContextJSON.encode(reply))], backend: .codexCLI)
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let refs: [ContextRef] = count == 1 ? [.card(lecture.cards[0].id)] : [.allCards]
        let jobID = try await session.chat(question: "Revise the answers", contextRefs: refs,
                                           backend: .codexCLI, model: "gpt-fixture")
        await runner.waitUntilIdle()
        try await session.refresh()

        let job = try #require(session.lecture.jobs.first { $0.id == jobID })
        try #require(job.state == .succeeded)
        let receipt = try #require(session.lecture.currentChat.messages.last { $0.role == .assistant })
        #expect(receipt.editJobID == jobID)
        #expect(receipt.text.isEmpty)
        #expect(job.chatEdits == edits)
        if count == 4 {
            #expect(job.chatEditDisposition == .proposed)
            #expect(session.lecture.cards == lecture.cards)
            try await session.resolveChatEdits(messageID: receipt.id, apply: true)
        }
        #expect(session.lecture.jobs.first { $0.id == jobID }?.chatEditDisposition == .applied)
        #expect(session.lecture.cards.prefix(count).allSatisfy { $0.back == "Revised" })
        #expect(session.lecture.cards.dropFirst(count) == lecture.cards.dropFirst(count))
        #expect(session.lecture.canUndoChatEdits(jobID: jobID))
        try await session.dispatch(.undoChatEdits(jobID: jobID))
        #expect(session.lecture.cards.map(\.back) == lecture.cards.map(\.back))
    }

    @Test(arguments: ["empty", "whitespace", "stale", "invalid"]) @MainActor
    func emptyOrInvalidEditOnlyReplyFailsWithoutChangingCards(_ scenario: String) async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let card = lecture.cards[0]
        let revision = try #require(card.currentRevisionID)
        var edits = [ChatCardEdit]()
        let reason: String
        switch scenario {
        case "stale":
            edits = [.init(cardID: card.id, baseRevisionID: UUID(), front: card.front, back: "Revised")]
            reason = "frozen flashcard revision"
        case "invalid":
            edits = [.init(cardID: card.id, baseRevisionID: revision, front: card.front, back: " ")]
            reason = "invalid exercise or text content"
        default:
            reason = "empty answer"
        }
        let reply = ChatReply(message: scenario == "whitespace" ? " \n " : "", edits: edits)
        let provider = FakeAIProvider(responses: [.init(content: try ChatContextJSON.encode(reply))], backend: .codexCLI)
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let jobID = try await session.chat(question: "Revise the answer", contextRefs: [.card(card.id)],
                                           backend: .codexCLI, model: "gpt-fixture")
        await runner.waitUntilIdle()
        try await session.refresh()
        let job = try #require(session.lecture.jobs.first { $0.id == jobID })
        #expect(job.state == .failed)
        #expect(job.error?.contains(reason) == true)
        #expect(session.lecture.cards == lecture.cards)
        #expect(session.lecture.currentChat.messages.map(\.role) == [.user])
    }

    @Test @MainActor func bulkWaitsForApprovalAndConflictKeepsAnswer() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: [try response(lecture.cards, count: 4), AIResponse(content: "{\"learningPoints\":[]}")])
        let runner = JobRunner(store: store, providers: [provider]); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: "Rewrite all", contextRefs: [.allCards]); await runner.waitUntilIdle(); try await session.refresh()
        #expect(session.lecture.cards == lecture.cards); #expect(session.lecture.currentChat.messages.last?.text == "Edited.")
        #expect(session.lecture.jobs.last(where: { $0.kind == .chat })?.chatEditDisposition == .proposed)
        try await session.resolveChatEdits(messageID: session.lecture.currentChat.messages.last!.id, apply: true)
        #expect(session.lecture.cards.allSatisfy { $0.back == "Revised" && $0.verdict == .unreviewed })
        #expect(session.lecture.canUndoChatEdits(jobID: session.lecture.jobs.last(where: { $0.kind == .chat })!.id))
        let requests = await provider.requests
        let directory = requests[0].workingDirectory
        let oneCard = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("cards/C1.json"))) as! [String: Any]
        #expect(oneCard["cardID"] as? String == lecture.cards[0].id.uuidString); #expect(oneCard["baseRevisionID"] as? String == lecture.cards[0].currentRevisionID?.uuidString)
        #expect(requests[0].pdf == nil); #expect(requests[0].chatSnapshot?.initialRefs == [.allCards])
    }

    @Test(arguments: [1, 4]) @MainActor
    func studyChatEditsKeepCurrentAndQueuedCardsApproved(editCount: Int) async throws {
        let (store, module, fixture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let lecture = try await store.updateLecture(moduleID: module.id, lectureID: fixture.id) { lecture in
            for index in lecture.cards.indices { lecture.cards[index].verdict = .good }
            lecture.cards[0].front = "Interpret $foo$."
            lecture.cards[0].history[0].front = lecture.cards[0].front
            lecture.cards[0].mathInterpretations = ["$foo$": .keepAsText]
        }
        let now = Date(timeIntervalSince1970: 1_767_312_000)
        let before = try await store.studyCatalog(now: now)
        let firstCard = try #require(before.decks.first?.approvedCards.first)
        let memory = try await store.gradeStudyCard(firstCard, rating: .good, eventID: UUID(), now: now,
                                                    answeringTime: 5, permitEarly: false, extraNewPerModule: 0)
        let provider = FakeAIProvider(responses: [try response(lecture.cards, count: editCount)])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)

        let jobID = try await session.chat(question: "Rewrite the answers", contextRefs: [.allCards],
                                           preservesCardApproval: true)
        await runner.waitUntilIdle()
        try await session.refresh()
        if editCount > 3 {
            #expect(session.lecture.jobs.first(where: { $0.id == jobID })?.chatEditDisposition == .proposed)
            #expect(session.lecture.cards == lecture.cards)
            let proposal = try #require(session.lecture.currentChat.messages.last(where: { $0.role == .assistant }))
            try await session.resolveChatEdits(messageID: proposal.id, apply: true)
        }

        #expect(session.lecture.jobs.first(where: { $0.id == jobID })?.chatEditDisposition == .applied)
        #expect(session.lecture.cards.allSatisfy { $0.verdict == .good })
        #expect(session.lecture.cards.prefix(editCount).allSatisfy { $0.back == "Revised" })
        #expect(session.lecture.cards[0].mathInterpretations == lecture.cards[0].mathInterpretations)
        #expect(session.lecture.canUndoChatEdits(jobID: jobID))
        let after = try await store.studyCatalog(now: now)
        let planned = after.plan(scope: .module(module.id), includeFuture: true, now: now).cards
        #expect(Set(planned.map(\.id)) == Set(lecture.cards.map(\.id)))
        #expect(planned.first(where: { $0.id == firstCard.id })?.memory == memory)
        let editedFirst = try #require(planned.first(where: { $0.id == firstCard.id }))
        #expect(try await store.setStudyCardDisabled(editedFirst, disabled: true).verdict == .unreviewed)
        let disabled = try await store.studyCatalog(now: now)
        #expect(!disabled.plan(scope: .module(module.id), includeFuture: true, now: now).cards.contains { $0.id == firstCard.id })
        #expect(disabled.decks.first?.memory[firstCard.id] == memory)
    }

    @Test(arguments: ["format", "key", "invalidKey", "missingExercise"])
    @MainActor func sidebarOmitsLegacySolveCards(change: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-chat-solve-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Accounting")
        let pdf = root.appendingPathComponent("Source.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()

        let sample = SolveCaseContent(
            prompt: "Revenue is 2400000 and costs are 1000000 and 300000. Calculate profit.",
            fields: [SolveField(prompt: "Profit", input: SolveInput(kind: .number, answers: ["1100000"]))],
            explanation: "Subtract both costs from revenue."
        )
        let draft = SolveDraft(skill: "Calculate profit", reason: "Apply the formula", variation: "Vary the costs", sample: sample)
        var card = Card(sourcePages: [1], front: sample.prompt, back: sample.explanation, verdict: .good)
        try card.setSolveDraft(draft)
        card.history[0].solve = draft
        var variant = sample
        variant.prompt = "Calculate profit if revenue is 3,000,000 and costs are 1,200,000."
        variant.fields[0].input?.answers = ["1800000"]
        card.solve?.cases.append(SolveCase(content: variant))
        let created = try await store.createLecture(
            Lecture(moduleID: module.id, name: "Profit", pageCount: 1, cards: [card]), sourceURL: pdf)
        let lecture = try await store.loadLecture(moduleID: module.id, lectureID: created.id)
        let original = try #require(lecture.cards.first)

        var revised = draft
        let question: String
        switch change {
        case "format":
            question = "Add thousands separators to the numbers in the question."
            revised.sample.prompt = "Revenue is 2,400,000 and costs are 1,000,000 and 300,000. Calculate profit."
        case "key":
            question = "Accept a tolerance of one in the answer."
            revised.sample.fields[0].input?.tolerance = 1
        default:
            question = "Revise the answer key."
            revised.sample.fields[0].input?.answers = []
        }
        let edit = ChatCardEdit(cardID: original.id, baseRevisionID: try #require(original.currentRevisionID),
                                front: revised.sample.prompt, back: revised.sample.explanation,
                                solve: change == "missingExercise" ? nil : revised)
        let reply = ChatReply(message: "Here is the requested revision.", edits: [edit])
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: question, contextRefs: [], allowsCardCreation: true)
        await runner.waitUntilIdle()
        try await session.refresh()
        let request = try #require(await provider.requests.first)
        let schema = try #require(request.outputSchema)
        let contract = try #require(JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
        let properties = try #require(contract["properties"] as? [String: Any])
        let edits = try #require(properties["edits"] as? [String: Any])
        let item = try #require(edits["items"] as? [String: Any])
        #expect((item["required"] as? [String])?.contains("solve") == false)
        #expect(!request.prompt.contains(original.id.uuidString))
        #expect(session.lecture.cards.first == original)
    }

    @Test @MainActor func deletionRequestsWaitForIndividualOrBatchApproval() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let cards = lecture.cards
        let reply = ChatReply(message: "Review the proposed deletions.", deletions: cards.map {
            ChatCardDeletion(cardID: $0.id, baseRevisionID: $0.currentRevisionID!)
        })
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        var preferences = lecture.viewPreferences
        preferences.selectedCardID = cards[0].id
        try await session.dispatch(.setViewPreferences(preferences))

        _ = try await session.chat(question: "Delete these cards", contextRefs: [.allCards])
        await runner.waitUntilIdle()
        try await session.refresh()
        let answer = try #require(session.lecture.currentChat.messages.last)
        let chatID = session.lecture.currentChat.id
        #expect(session.lecture.cards == cards)
        #expect(answer.deletionRequests?.map(\.front) == cards.map(\.front))
        #expect(answer.deletionRequests?.map(\.state) == [.pending, .pending, .pending, .pending])
        let schema = try #require(await provider.requests.first?.outputSchema)
        let object = try #require(JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
        #expect((object["required"] as? [String])?.contains("deletions") == true)

        try await session.newChat()
        try await session.openChat(id: chatID)
        try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: [cards[0].id], delete: true))
        #expect(session.lecture.cards.filter { !$0.isSuperseded }.map(\.id) == cards.dropFirst().map(\.id))
        #expect(session.lecture.viewPreferences.selectedCardID == nil)
        let jobID = try #require(answer.editJobID)
        #expect(session.lecture.jobs.first { $0.id == jobID }?.chatCitationCardIDs == cards.map(\.id))
        #expect(session.lecture.chatCitationCardID(number: 1, jobID: jobID) == nil)
        #expect(session.lecture.chatCitationCardID(number: 2, jobID: jobID) == cards[1].id)
        #expect(session.lecture.chatCitationCardID(number: 1, jobID: nil) == cards[1].id)

        var olderLecture = session.lecture
        let jobIndex = try #require(olderLecture.jobs.firstIndex { $0.id == jobID })
        olderLecture.jobs[jobIndex].chatCitationCardIDs = nil
        #expect(olderLecture.chatCitationCardID(number: 1, jobID: jobID) == nil)
        #expect(olderLecture.chatCitationCardID(number: 2, jobID: jobID) == cards[1].id)

        try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: [cards[1].id], delete: false))
        try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: [cards[2].id, cards[3].id], delete: true))
        await #expect(throws: AIError.self) { try await session.retryChat(messageID: answer.id) }
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.currentChat.messages.last?.deletionRequests?.map(\.state) == [.deleted, .kept, .deleted, .deleted])
        #expect(saved.cards.filter { !$0.isSuperseded } == [cards[1]])
        #expect(saved.cards[0].history == cards[0].history)
    }

    @Test @MainActor func staleDeletionCannotRemoveAnyCardInItsBatch() async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = Array(lecture.cards.prefix(2))
        let reply = ChatReply(message: "Review the proposed deletions.", deletions: targets.map {
            ChatCardDeletion(cardID: $0.id, baseRevisionID: $0.currentRevisionID!)
        })
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: "Delete two cards", contextRefs: [.allCards])
        await runner.waitUntilIdle()
        try await session.refresh()
        let answer = try #require(session.lecture.currentChat.messages.last)
        let chatID = session.lecture.currentChat.id
        try await session.dispatch(.commitEdit(cardID: targets[1].id, front: "Changed", back: targets[1].back, sourcePages: []))
        await #expect(throws: LectureError.self) {
            try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: Set(targets.map(\.id)), delete: true))
        }
        await #expect(throws: LectureError.self) {
            try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: [lecture.cards[2].id], delete: true))
        }
        #expect(session.lecture.cards.allSatisfy { !$0.isSuperseded })
        #expect(session.lecture.currentChat.messages.last?.deletionRequests?.map(\.state) == [.pending, .pending])
        try await session.dispatch(.resolveChatDeletions(chatID: chatID, messageID: answer.id, cardIDs: [targets[0].id], delete: true))
        #expect(session.lecture.cards[0].isSuperseded)
        #expect(!session.lecture.cards[1].isSuperseded)
    }

    @Test(arguments: [true, false]) @MainActor
    func deletionSelectionResolvesAllPendingRowsAtomically(deleteSelected: Bool) async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = Array(lecture.cards.prefix(3))
        let reply = ChatReply(message: "Review the proposed deletions.", deletions: targets.map {
            ChatCardDeletion(cardID: $0.id, baseRevisionID: $0.currentRevisionID!)
        })
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: "Delete three cards", contextRefs: [.allCards])
        await runner.waitUntilIdle()
        try await session.refresh()
        let answer = try #require(session.lecture.currentChat.messages.last)
        let chatID = session.lecture.currentChat.id
        let pendingIDs = Set(targets.map(\.id))
        try await session.dispatch(.commitEdit(cardID: targets[1].id, front: "Changed", back: targets[1].back, sourcePages: []))

        await #expect(throws: LectureError.self) {
            try await session.dispatch(.resolveChatDeletionSelection(
                chatID: chatID, messageID: answer.id, pendingCardIDs: pendingIDs,
                deleteCardIDs: [targets[0].id, targets[1].id]
            ))
        }
        await #expect(throws: LectureError.self) {
            try await session.dispatch(.resolveChatDeletionSelection(
                chatID: chatID, messageID: answer.id, pendingCardIDs: [targets[0].id], deleteCardIDs: [targets[0].id]
            ))
        }
        #expect(session.lecture.cards.allSatisfy { !$0.isSuperseded })
        #expect(session.lecture.currentChat.messages.last?.deletionRequests?.map(\.state) == [.pending, .pending, .pending])

        try await session.dispatch(.resolveChatDeletionSelection(
            chatID: chatID, messageID: answer.id, pendingCardIDs: pendingIDs,
            deleteCardIDs: deleteSelected ? [targets[0].id] : []
        ))
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.currentChat.messages.last?.deletionRequests?.map(\.state) == [deleteSelected ? .deleted : .kept, .kept, .kept])
        #expect(saved.cards.filter(\.isSuperseded).map(\.id) == (deleteSelected ? [targets[0].id] : []))
        #expect(saved.cards.first { $0.id == targets[1].id }?.front == "Changed")
    }

    @Test @MainActor func deletionProposalRejectsCardOutsideFrozenSnapshot() async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let reply = ChatReply(message: "Review the proposed deletion.", deletions: [.init(cardID: UUID(), baseRevisionID: UUID())])
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let jobID = try await session.chat(question: "Delete the first card", contextRefs: [.allCards])
        await runner.waitUntilIdle()
        try await session.refresh()
        #expect(session.lecture.jobs.first(where: { $0.id == jobID })?.state == .failed)
        #expect(session.lecture.currentChat.messages.allSatisfy { $0.deletionRequests == nil })
        #expect(session.lecture.cards == lecture.cards)
    }

    @Test @MainActor func concurrentChangesBecomePendingAndForceApplyIsExplicit() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let gate = V2Gate(try response(lecture.cards, count: 1)); let runner = JobRunner(store: store, providers: [gate]); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.chat(question: "Rewrite first", contextRefs: [.card(lecture.cards[0].id)])
        while !(await gate.started) { try await Task.sleep(for: .milliseconds(5)) }
        try await session.dispatch(.commitEdit(cardID: lecture.cards[0].id, front: "My edit", back: "Mine", sourcePages: []))
        await gate.release(); await runner.waitUntilIdle(); try await session.refresh()
        #expect(session.lecture.cards[0].back == "Mine"); #expect(session.lecture.currentChat.messages.last?.text == "Edited.")
        #expect(session.lecture.currentChat.messages.last?.conflictingCardIDs == [lecture.cards[0].id])
        try await session.resolveChatEdits(messageID: session.lecture.currentChat.messages.last!.id, apply: true, force: true)
        #expect(session.lecture.cards[0].back == "Revised")
    }
    @Test @MainActor func stopKeepsPartialAndRetryUsesFrozenContextAndReplacesAnswer() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let gate = V2Gate(try response(lecture.cards, count: 1)); let runner = JobRunner(store: store, providers: [gate]); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let jobID = try await session.chat(question: "Explain", contextRefs: [.card(lecture.cards[0].id)])
        let events = await runner.events()
        for await event in events where event.jobID == jobID && !event.streamedText.isEmpty { break }
        try await session.stopChat(); await runner.waitUntilIdle(); try await session.refresh()
        #expect(session.lecture.currentChat.messages.last?.stopped == true); #expect(session.lecture.currentChat.messages.last?.text == "Partial explanation")
        #expect(session.lecture.cards.first?.back == "Answer 1")
        #expect(await runner.currentProgress().first(where: { $0.jobID == jobID })?.streamedText == "Partial explanation")
        let answer = session.lecture.currentChat.messages.last!; await gate.release()
        try await session.retryChat(messageID: answer.id); await runner.waitUntilIdle(); try await session.refresh()
        #expect(session.lecture.currentChat.messages.count == 2); #expect(session.lecture.currentChat.messages.last?.text == "Edited.")
        #expect(session.lecture.currentChat.messages.last?.context == [.card(lecture.cards[0].id)])
        #expect(session.lecture.cards.first?.back == "Revised")
    }

    @Test @MainActor func switchingChatsKeepsAnswersAndCancellationIsolated() async throws {
        let (store, _, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [gate])
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let first = try await session.chat(question: "First", contextRefs: [])
        await #expect(throws: AIError.self) {
            try await session.chat(question: "Duplicate", contextRefs: [])
        }
        try await session.newChat()
        let second = try await session.chat(question: "Second", contextRefs: [])
        try await session.stopChat()
        await gate.release()
        await runner.waitUntilIdle()
        try await session.refresh()
        let saved = session.lecture
        #expect(saved.jobs.first { $0.id == first }?.state == .succeeded)
        #expect(saved.jobs.first { $0.id == second }?.state == .cancelled)
        #expect(saved.currentChat.messages.last?.stopped == true)
        #expect(saved.archivedChats.first?.messages.last?.editJobID == first)
        #expect(saved.archivedChats.first?.messages.last?.role == .assistant)
    }

    @Test func stoppingAQueuedChatNeverCallsTheProvider() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = V2Gate(try response(lecture.cards, count: 0))
        let runner = JobRunner(store: store, providers: [provider])
        var occupyingJobs = Set<UUID>()
        let unrelated = try await store.createLecture(Lecture(moduleID: module.id, name: "Unrelated"))
        for index in 1...3 {
            let active = try await store.createLecture(Lecture(moduleID: module.id, name: "Occupier \(index)"))
            occupyingJobs.insert(try await runner.chat(moduleID: module.id, lectureID: active.id, question: "Occupy a slot", contextRefs: []))
        }
        let jobID = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Queued", contextRefs: [])
        #expect(await runner.currentProgress().first(where: { $0.jobID == jobID })?.stage == "Queued")
        await #expect(throws: LectureError.missingJob(jobID)) {
            try await runner.stopLectureChat(moduleID: module.id, lectureID: unrelated.id, jobID: jobID)
        }
        #expect(await runner.currentProgress().first(where: { $0.jobID == jobID })?.stage == "Queued")
        try await runner.stopLectureChat(moduleID: module.id, lectureID: lecture.id, jobID: jobID)
        await provider.release()
        await runner.waitUntilIdle()
        #expect(Set(await provider.startedJobIDs) == occupyingJobs)
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.jobs.first(where: { $0.id == jobID })?.state == .cancelled)
        #expect(saved.currentChat.messages.last?.stopped == true)
    }
    @Test func promptIncludesOnlyCurrentLastTenTurnsAndSummary() throws {
        var lecture = Lecture(moduleID: UUID(), name: "History")
        lecture.currentChat.messages = (0..<24).map { ChatMessage(role: $0.isMultiple(of: 2) ? .user : .assistant, text: "turn-marker-\($0)-end") }
        lecture.currentChat.summary = "Remember older discussion"
        lecture.archivedChats = [LectureChat(messages: [ChatMessage(role: .user, text: "PRIVATE OLD CHAT")])]
        let snapshot = ChatSnapshot(slides: [], cards: [], initialRefs: [])
        let prompt = try JobRunner.chatPrompt(lecture: lecture, question: "Now", snapshot: snapshot)
        #expect(!prompt.contains("turn-marker-0-end")); #expect(prompt.contains("turn-marker-4-end")); #expect(prompt.contains("Remember older discussion")); #expect(!prompt.contains("PRIVATE OLD CHAT"))
    }

    @Test @MainActor func backgroundRevisionLogsIntoItsArchivedChat() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let revised = RevisedCards(cards: [WireCard(front: "Revised question", back: "Revised answer", sourceSlides: [])], rationale: "Made it clearer.")
        let gate = V2Gate(AIResponse(content: String(decoding: try JSONEncoder().encode(revised), as: UTF8.self)))
        let runner = JobRunner(store: store, providers: [gate]); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        _ = try await session.revise(cardID: lecture.cards[0].id, feedback: "Clarify this")
        while !(await gate.started) { try await Task.sleep(for: .milliseconds(5)) }
        try await session.refresh(); let originalID = session.lecture.currentChat.id
        try await session.newChat(); await gate.release(); await runner.waitUntilIdle(); try await session.refresh()
        #expect(session.lecture.currentChat.messages.isEmpty)
        #expect(session.lecture.archivedChats.first(where: { $0.id == originalID })?.messages.map(\.text) == ["Clarify this", "Made it clearer."])
        #expect(session.lecture.cards[0].proposal?.state == .ready)
    }

    @Test func reviewChatRendersNativePNGAndSavesOnlyValidSourceLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-v2-pdf-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pdf"); var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.setFillColor(CGColor(gray: 0.4, alpha: 1)); context.fill(CGRect(x: 20, y: 20, width: 50, height: 50)); context.endPDFPage(); context.closePDF()
        let store = LibraryStore(rootURL: root.appendingPathComponent("library")); let module = try await store.createModule(name: "PDF")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "PDF", pageCount: 1, slides: [SlideState(pageIndex: 0, note: "Important note")]), sourceURL: source)
        let provider = FakeAIProvider(responses: [AIResponse(content: #"{"message":"New card","edits":[],"newCards":[{"front":"Question","back":"Answer","sourceSlides":[1,1]}]}"#), AIResponse(content: "{\"learningPoints\":[],\"summary\":\"\"}")])
        let runner = JobRunner(store: store, providers: [provider]); let jobID = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Add a card for this slide", contextRefs: [.slide(1)], allowsCardCreation: true)
        await runner.waitUntilIdle(); let requests = await provider.requests
        #expect(requests[0].pdf == nil); #expect(requests[0].chatSnapshot?.slides.first?.note == "Important note")
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.first?.sourcePages == [1])
        #expect(saved.currentChat.messages.last?.createdCardIDs == saved.cards.map(\.id))
        let directory = store.jobDirectory(moduleID: module.id, lectureID: lecture.id, jobID: jobID)
        let bytes = try Data(contentsOf: directory.appendingPathComponent("slides/001.png"))
        #expect(Array(bytes.prefix(8)) == [137,80,78,71,13,10,26,10]); #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("input.pdf").path))
    }

    @Test func unreadablePDFThrowsTypedError() throws {
        let lecture = Lecture(moduleID: UUID(), name: "Missing source", pageCount: 1)
        let missing = URL(fileURLWithPath: "/private/tmp/missing-\(UUID()).pdf")
        #expect(throws: AIError.slideRead("The lecture PDF could not be opened. Restore its source file and try again.")) {
            try JobRunner.chatSnapshot(lecture: lecture, refs: [.slide(1)], source: missing, directory: FileManager.default.temporaryDirectory)
        }
    }

    @Test @MainActor func mutatedSnapshotAssetRejectsRetryBeforeChangingAnswerOrCards() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeAIProvider(responses: [try response(lecture.cards, count: 1), AIResponse(content: "{\"learningPoints\":[],\"summary\":\"\"}")])
        let runner = JobRunner(store: store, providers: [provider]); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let id = try await session.chat(question: "Rewrite first", contextRefs: [.card(lecture.cards[0].id)])
        await runner.waitUntilIdle(); try await session.refresh()
        let before = session.lecture; let calls = await provider.requests.count
        let requests = await provider.requests
        let cardFile = requests[0].workingDirectory.appendingPathComponent("cards/C1.json")
        try Data("tampered context".utf8).write(to: cardFile)
        await #expect(throws: AIError.self) { try await session.retryChat(messageID: before.currentChat.messages.last!.id) }
        try await session.refresh()
        #expect(session.lecture.currentChat.messages == before.currentChat.messages)
        #expect(session.lecture.cards == before.cards)
        #expect(session.lecture.canUndoChatEdits(jobID: id))
        #expect(await provider.requests.count == calls)
    }
    @Test func providerRejectsMutatedPNGBytesAndOldSnapshotStillDecodes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-v2-assets-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("slides"), withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("original image bytes".utf8); let image = root.appendingPathComponent("slides/001.png")
        try bytes.write(to: image)
        var snapshot = ChatSnapshot(slides: [ChatSlide(page: 1, text: "Frozen text", note: "", imagePath: "slides/001.png")], cards: [], initialRefs: [.slide(1)])
        let oldData = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(ChatSnapshot.self, from: oldData).assetHashes == nil)
        snapshot.assetHashes = ["slides/001.png": PromptBuilder.hash(bytes)]
        let request = AIRequest(jobID: UUID(), kind: .chat, model: "opus", prompt: "", pdf: nil, workingDirectory: root)
        let context = ChatProviderContext(request: request, snapshot: snapshot)
        #expect(try context.data("slides/001.png") == bytes)
        try Data("mutated image bytes".utf8).write(to: image)
        #expect(throws: AIError.self) { try context.image(page: 1) }
    }
    @Test @MainActor func delayedDraftSaveCannotOverwriteNewChatDraft() async throws {
        let (store, _, lecture, root) = try await fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let runner = JobRunner(store: store, providers: []); let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let previousID = session.lecture.currentChat.id
        try await session.setChatDraft("Old draft"); try await session.newChat()
        try await session.setChatDraft("New draft")
        try await session.setChatDraft("Late old draft", chatID: previousID)
        #expect(session.lecture.currentChat.draft == "New draft")
    }

}
