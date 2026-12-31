import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct ChatQuestionTests {
    private func question() throws -> ChatQuestion {
        try ChatQuestion(arguments: ["question": "Which card?", "options": [
            ["label": "Card 7", "detail": "Weighted average"], ["label": "Card 9"], ["label": "Both"]
        ]])
    }

    @Test(arguments: ["Card 9", "Card 7,\nkeep the example", "Skipped", nil] as [String?])
    func lectureAnswerRestoresDraftAndDoesNotReuseFiles(_ choice: String?) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Question test")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Accounting"))
        let prompt = try question()
        let provider = FakeAIProvider(responses: [
            AIResponse(question: prompt), AIResponse(content: #"{"message":"Done.","edits":[]}"#)
        ])
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let model = LectureWindowModel(ref: LectureRef(moduleID: module.id, lectureID: lecture.id), session: session, app: app)
        model.setChatDraft("Shorten the weighted average card.")
        await model.sendChat()
        let file = try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
            data: Data("Unsent file".utf8), filename: "Draft.txt", mediaType: "text/plain")
        model.chatDraftAttachments = [file]
        model.setChatDraft("Unsent draft")
        await app.runner.waitUntilIdle()
        try await session.refresh()
        #expect(model.displayedRunningChat == nil)
        #expect(model.chatMessages.last?.questionPrompt == prompt)
        let stored = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(stored.currentChat.messages.last?.questionPrompt == prompt)
        await model.sendChat()
        #expect(model.chatMessages.count == 2)
        await model.sendChat(answering: prompt.answer(choice))
        await app.runner.waitUntilIdle()
        try await session.refresh()
        #expect(model.chatMessages.map(\.text) == ["Shorten the weighted average card.", "Which card?", choice ?? "Skipped", "Done."])
        let sent = try #require(model.chatMessages.last { $0.role == .user })
        #expect(sent.attachments.isEmpty)
        #expect((sent.skippedQuestion == true) == (choice == nil))
        #expect(model.chatDraft == "Unsent draft")
        #expect(model.chatDraftAttachments == [file])
        let request = try #require(await provider.requests.last { $0.kind == .chat })
        #expect(request.prompt.contains("Weighted average"))
        #expect(request.prompt.contains("best guess") == (choice == nil))
        #expect(!request.prompt.contains("Unsent file"))
        await model.sendChat(answering: prompt.answer(choice))
        #expect(model.chatMessages.count == 4)
    }

    @Test func modulePromptSurvivesHistorySwitchAndSkipKeepsDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Question test")
        let prompt = try question()
        let provider = FakeAIProvider(responses: [
            AIResponse(question: prompt),
            AIResponse(content: #"{"message":"I assumed card 7.","edits":[],"proposalID":null}"#)
        ])
        let app = AppModel(store: store, fixtureProviders: [provider])
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.workspace(module.id)
        controller.ask(app, "Which card should I study?", overview: true)
        try await waitForResponse(controller)
        let current = try await store.workspace(module.id)
        #expect(current.conversation.pendingQuestion == prompt)
        let file = try MapAttachment(data: Data("Private file".utf8), filename: "Draft.txt", mediaType: "text/plain")
        controller.askDraft = "Next message"
        controller.askFiles = [file]
        let links = ChatSources(lectureIDs: [UUID()])
        controller.draftSources = links
        controller.newChat(app)
        try await waitForResponse(controller)
        let empty = controller.workspace.conversation
        #expect(empty.pendingQuestion == nil)
        #expect(controller.askFiles.isEmpty && controller.askDraft.isEmpty && controller.sources.isEmpty)
        let archived = try #require(empty.earlierChats.first)
        controller.resumeChat(app, archived.id)
        try await waitForResponse(controller)
        #expect(controller.workspace.conversation.pendingQuestion == prompt)
        let answer = prompt.answer(nil)
        controller.ask(app, answer.message, overview: true, answer: answer)
        try await waitForResponse(controller)
        let chat = try await store.workspace(module.id).conversation
        #expect(chat.pendingQuestion == nil)
        #expect(chat.skippedAnswers == [2])
        #expect(chat.messages == ["Which card should I study?", "Which card?", "Skipped", "I assumed card 7."])
        #expect(controller.askDraft == "Next message")
        #expect(controller.sources == links)
        #expect(controller.askFiles.map(\.id) == [file.id])
        let request = try #require(await provider.requests.last)
        #expect(request.prompt.contains("best guess"))
        #expect(!request.prompt.contains("Private file"))
        #expect(request.mapLookup?.scopedTools.contains { $0["name"] as? String == "ask_question" } == true)
    }

    private func waitForResponse(_ controller: TopicController) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.working && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!controller.working)
        try #require(controller.askFailure == nil)
    }
}
