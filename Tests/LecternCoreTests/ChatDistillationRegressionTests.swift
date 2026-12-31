import Foundation
import CoreGraphics
import Testing
@testable import LecternCore

@Suite(.serialized) struct ChatDistillationRegressionTests {
    private func fixture(pages: Int = 1) async throws -> (LibraryStore, Module, Lecture, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-distil-regression-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        for _ in 0..<pages { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        let store = LibraryStore(rootURL: root.appendingPathComponent("library"))
        let module = try await store.createModule(name: "Distillation regression")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Regression", pageCount: pages), sourceURL: source)
        return (store, module, lecture, root)
    }

    private func seedHistory(_ store: LibraryStore, module: Module, lecture: Lecture) async throws {
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { latest in
            latest.currentChat.messages = (0..<24).map { index in
                ChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant, text: "Earlier message \(index)")
            }
        }
    }

    @Test func longChatsSummarizeOlderMessagesWithoutCreatingLearningPoints() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try await seedHistory(store, module: module, lecture: lecture)
        let provider = ScriptedProvider { request in
            if request.kind == .chat { return AIResponse(content: #"{"message":"Current answer","edits":[]}"#) }
            #expect(request.kind == .distil)
            #expect(request.prompt.contains("Summarize older messages only"))
            #expect(request.prompt.contains("Earlier message 0"))
            return AIResponse(content: #"{"summary":"Older discussion retained.\nSecond line.\nThird line.\nDiscard this fourth line."}"#)
        }
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Current question", contextRefs: [.slide(1)])
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.currentChat.messages.count == 26)
        #expect(saved.currentChat.summary == "Older discussion retained.\nSecond line.\nThird line.")
        #expect(saved.currentChat.summarizedMessageCount == 6)
        #expect(saved.learningPoints.isEmpty)
        #expect(saved.currentChat.messages.allSatisfy { $0.suggestion == nil })
        #expect(await provider.requests.map(\.kind) == [.chat, .distil])
    }

    @Test(arguments: [false, true])
    func summaryLandsOnlyOnItsUnchangedConversation(archive: Bool) async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try await seedHistory(store, module: module, lecture: lecture)
        let gate = DistillationGate()
        let provider = ScriptedProvider { request in
            if request.kind == .chat { return AIResponse(content: #"{"message":"Current answer","edits":[]}"#) }
            await gate.block()
            return AIResponse(content: #"{"summary":"Captured older discussion"}"#)
        }
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "Current question", contextRefs: [])
        await gate.waitUntilBlocked()
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { latest in
            if archive {
                latest.archivedChats.append(latest.currentChat)
                latest.currentChat = LectureChat(messages: [ChatMessage(role: .user, text: "Different conversation")], summary: "New chat summary")
            } else {
                latest.currentChat.messages.append(ChatMessage(role: .user, text: "Later message"))
                latest.currentChat.summary = "Newer summary"
            }
        }
        await gate.release()
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        if archive {
            #expect(saved.currentChat.summary == "New chat summary")
            #expect(saved.archivedChats.first?.id == lecture.currentChat.id)
            #expect(saved.archivedChats.first?.summary == "Captured older discussion")
        } else {
            #expect(saved.currentChat.summary == "Newer summary")
            #expect(saved.currentChat.messages.last?.text == "Later message")
        }
        #expect(saved.learningPoints.isEmpty)
    }

    @Test func shortLegacyChatRetainsHiddenFieldsWithoutNewBackgroundWork() async throws {
        let (store, module, lecture, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var answer = ChatMessage(role: .assistant, text: "Earlier explanation")
        answer.clicked = true
        answer.suggestion = CardSuggestion(reason: "Hidden legacy suggestion", cardID: nil, baseRevisionID: nil,
            front: "Hidden legacy front", back: "Hidden legacy back", sourcePages: [1])
        let oldAnswer = answer
        let oldPoint = LearningPoint(text: "Hidden legacy learning point", pages: [1])
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { latest in
            latest.currentChat.messages = [ChatMessage(role: .user, text: "Earlier question"), oldAnswer]
            latest.currentChat.pointCursor = 2
            latest.currentChat.processedClickedAnswerIDs = [oldAnswer.id]
            latest.learningPoints = [oldPoint]
        }
        let persisted = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let provider = ScriptedProvider { request in
            #expect(request.kind == .chat)
            #expect(!request.prompt.contains("Hidden legacy suggestion"))
            #expect(!request.prompt.contains("Hidden legacy front"))
            #expect(!request.prompt.contains("Hidden legacy learning point"))
            return AIResponse(content: #"{"message":"New answer","edits":[]}"#)
        }
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: "A new question", contextRefs: [])
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.learningPoints == [oldPoint])
        #expect(saved.currentChat.messages[1] == persisted.currentChat.messages[1])
        #expect(saved.currentChat.pointCursor == 2)
        #expect(saved.currentChat.processedClickedAnswerIDs == [oldAnswer.id])
        #expect(await provider.requests.map(\.kind) == [.chat])
    }
}

private actor DistillationGate {
    private var isBlocked = false
    private var blockedWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func block() async {
        isBlocked = true
        blockedWaiter?.resume(); blockedWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitUntilBlocked() async {
        if isBlocked { return }
        await withCheckedContinuation { blockedWaiter = $0 }
    }
    func release() { releaseWaiter?.resume(); releaseWaiter = nil }
}
