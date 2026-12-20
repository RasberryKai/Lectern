import Foundation
import Testing
@testable import LecternCore

struct ChatSourcesTests {
    @Test func webReceiptKeepsSuccessfulToolDestinationsOnTheirOwnReply() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-web-chat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Company law")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Share capital"))
        let runner = JobRunner(store: store, providers: [WebReceiptFixture()])

        for question in ["fetch-pages", "search-only", "answer-only"] {
            _ = try await runner.chat(moduleID: module.id, lectureID: lecture.id, question: question, contextRefs: [])
            await runner.waitUntilIdle()
        }

        let reloaded = try await LibraryStore(rootURL: root).loadLecture(moduleID: module.id, lectureID: lecture.id)
        let replies = reloaded.currentChat.messages.filter { $0.role == .assistant }
        #expect(replies.count == 3)
        let receipt = try #require(replies.first?.webReceipt)
        #expect(receipt.searched)
        #expect(receipt.sources.map { $0.url.absoluteString } == ["https://example.com/capital", "https://example.com/costs"])
        #expect(receipt.sources.map(\.title) == ["Minimum capital", nil])
        #expect(replies.dropFirst().first?.webReceipt == ChatWebReceipt(searched: true, sources: []))
        #expect(replies.last?.webReceipt == nil)
    }

    private func module(_ name: String, numbers: [Int]) -> ChatSourceModule {
        let id = UUID()
        return ChatSourceModule(id: id, name: name, plannedLectureCount: 8, lectures: numbers.map {
            ChatSourceLecture(id: UUID(), moduleID: id, moduleName: name, name: "Topic \($0)",
                              number: $0, slideCount: 1, approvedCardCount: 0)
        })
    }

    @Test(arguments: [
        "Compare lectures 1–6 of Financial Accounting & Financial Statements.",
        "Compare lectures 1-6 of FAFS.",
        "Compare lectures 1-6 of F.A.F.S.",
        "Compare lectures 1–6 of “Financial Accounting & Financial Statements”.",
        "Compare lectures 1 to 6 of Financial Accounting.",
        "Compare Financial Accounting L1–6.",
        "What do lectures 1–6 of Financial Accounting cover?",
        "Compare lectures 1–6 of Financial Accounting and explain what they miss."
    ])
    func resolvesFullNameInitialsOrUniquePrefix(draft: String) {
        let source = module("Financial Accounting & Financial Statements", numbers: Array(1...6))
        let other = module("Microeconomics", numbers: Array(1...6))
        guard case .resolved(let selection, let range) = ChatSourceRange.parse(draft, catalog: [source, other]) else {
            Issue.record("The source range did not resolve: \(draft)")
            return
        }
        #expect(selection.lectureIDs == source.lectures.map(\.id))
        #expect(range.length > 0)
        #expect(Range(range, in: draft) != nil)
    }

    @Test func rejectsAmbiguityAndMissingSlots() {
        let one = module("Financial Accounting", numbers: [1, 3])
        let two = module("Financial Analysis", numbers: [1, 2, 3])
        #expect(ChatSourceRange.parse("Compare lectures 1–3 of Financial A.", catalog: [one, two]) == .unresolved)
        #expect(ChatSourceRange.parse("Compare lectures 1–3 of Financial Accounting.", catalog: [one, two]) == .unresolved)
        #expect(ChatSourceRange.parse("Compare lectures 1–3 of Unknown.", catalog: [one, two]) == .unresolved)
        #expect(ChatSourceRange.parse("Compare lectures 1–3 of Financial Analysis and lectures 1–3 of Financial Accounting.", catalog: [one, two]) == .unresolved)
        #expect(ChatSourceRange.parse("How does this differ from slide 3?", catalog: [one, two]) == nil)
    }

    @Test func sourceCitationsAndLegacyCitationsKeepTheirIdentities() throws {
        let text = "[L6 S14], [FA L6 S14], [L5 C9], [S4], [C12]"
        let pattern = try NSRegularExpression(pattern: ChatCitationMarkup.citationPattern)
        let input = text as NSString
        let captures = pattern.matches(in: text, range: NSRange(location: 0, length: input.length))
            .map { input.substring(with: $0.range(at: 1)) }
        #expect(captures == ["L6 S14", "FA L6 S14", "L5 C9", "S4", "C12"])
        #expect(captures.compactMap(ChatCitationMarkup.sourceReference(in:)) == ["L6 S14", "FA L6 S14", "L5 C9"])
        #expect(ChatCitationMarkup.targets(in: "S4")?.first?.1 == 4)
        #expect(ChatCitationMarkup.targets(in: "C12")?.first?.0 == "C")
        #expect(ChatCitationMarkup.remapSlides(in: text, using: [4: 5, 14: 3], removing: []) ==
                "[L6 S14], [FA L6 S14], [L5 C9], [S5], [C12]")
    }

    @Test func oldChatDecodesWithoutSourceSelection() throws {
        let json = #"{"id":"5D90F5F6-9151-40B1-97F9-4E581F40F04C","title":"Old","messages":[],"summary":"","draft":"","createdAt":0,"updatedAt":0}"#
        let old = try JSONDecoder().decode(LectureChat.self, from: Data(json.utf8))
        #expect(old.sources == nil)
        #expect(old.draftAttachments.isEmpty)
    }

    @Test func fullSourceChoicesRoundTripAndFollowRecognizedRanges() throws {
        let catalog = module("Accounting", numbers: [1, 2, 3])
        let ids = catalog.lectures.map(\.id)
        let legacy = Data(#"{"lectureIDs":[],"wholeModuleIDs":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ChatSources.self, from: legacy).fullLectures.isEmpty)

        let allCards = ChatSourceFullSelection(includeSlides: false)
        let noCards = ChatSourceFullSelection(cardIDs: [])
        let choices = ChatSources(lectureIDs: ids,
                                  fullLectures: [ids[0]: allCards, ids[1]: noCards, ids[2]: .init()])
        let restored = try JSONDecoder().decode(ChatSources.self, from: JSONEncoder().encode(choices))
        #expect(restored == choices)
        guard case let .resolved(range, _)? = ChatSourceRange.parse("Read lectures 1–2 of Accounting.", catalog: [catalog]) else {
            Issue.record("The fixture source range did not resolve.")
            return
        }
        #expect(range.inheritingFullSelections(from: restored).fullLectures == [ids[0]: allCards, ids[1]: noCards])
    }

    @Test func moduleSelectionAndRetriesKeepOriginalSourcesAndPaste() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-sources-chat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root.appendingPathComponent("library", isDirectory: true))
        let currentModule = try await store.createModule(name: "Corporate Finance")
        let sourceModule = try await store.createModule(name: "Accounting")
        let current = try await store.createLecture(Lecture(moduleID: currentModule.id, name: "Working capital"))
        let term = "contract modifications"
        let card = Card(front: "What are contract modifications?", back: "A change in scope.", verdict: .good)
        let source = try await store.createLecture(Lecture(moduleID: sourceModule.id, name: "Revenue", cards: [card]))
        let attachment = try await store.importChatAttachment(moduleID: currentModule.id, lectureID: current.id,
            data: Data("Study text about contract modifications.".utf8), filename: "Study text", mediaType: "text/plain")
        #expect(attachment.isText)
        #expect(attachment.wordCount == 5)
        let provider = ScriptedProvider { request in
            if request.kind == .distil { return AIResponse(content: #"{"learningPoints":[],"summary":""}"#) }
            let search = try SourceSearchService(jobDirectory: request.workingDirectory)
            let hits = try search.search(groups: [ChatSourceSearchGroup(idea: "Scope changes", terms: [term])])
            for hit in hits { _ = try search.read(refs: [hit.ref]) }
            return AIResponse(content: #"{"message":"See [L1 C1].","edits":[]}"#)
        }
        let runner = JobRunner(store: store, providers: [provider])
        let whole = ChatSources(wholeModuleIDs: [sourceModule.id])
        let first = try await runner.chat(moduleID: currentModule.id, lectureID: current.id, question: "Compare this.",
                                          contextRefs: [], attachments: [attachment], sources: whole)
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: currentModule.id, lectureID: current.id)
        let pinned = ChatSources(lectureIDs: [source.id])
        #expect(saved.currentChat.sources == pinned)
        #expect(saved.currentChat.messages.first?.sourceLectures?.map(\.id) == [source.id])
        let receipt = try #require(saved.currentChat.messages.last?.sourceReceipt)
        #expect(receipt.references["L1 C1"]?.cardID == card.id)
        #expect(receipt.cardCount == 1)
        let original = try #require(await provider.requests.first)
        #expect(original.prompt.contains("CURRENT PASTED TEXT"))
        #expect(original.prompt.contains("Study text about contract modifications."))
        #expect(original.chatSnapshot?.images == nil)

        let later = try await store.createLecture(Lecture(moduleID: sourceModule.id, name: "Provisions", cards: [cardWithNewID(card)]))
        try await runner.retryLectureChat(moduleID: currentModule.id, lectureID: current.id, jobID: first)
        await runner.waitUntilIdle()
        _ = try await runner.chat(moduleID: currentModule.id, lectureID: current.id, question: "What else?",
                                  contextRefs: [])
        await runner.waitUntilIdle()
        let requests = await provider.requests.filter { $0.kind == .chat }
        #expect(requests.map { $0.chatSnapshot?.sourceLectures?.map(\.id) } == [[source.id], [source.id], [source.id]])
        #expect(requests[1].prompt == original.prompt)
        #expect(requests[2].prompt.contains("PRIOR PASTED TEXT"))
        let after = try await store.loadLecture(moduleID: currentModule.id, lectureID: current.id)
        #expect(after.currentChat.messages.last?.sourceReceipt?.cardCount == 1)
        let service = try SourceSearchService(jobDirectory: requests[2].workingDirectory)
        #expect(throws: AIError.self) {
            try service.readLecture(arguments: ["lectureID": later.id.uuidString, "content": "cards"])
        }
        let backup = root.appendingPathComponent("lecture-backup.json")
        try await store.exportBackup(moduleID: currentModule.id, lectureID: current.id, to: backup)
        let restored = LibraryStore(rootURL: root.appendingPathComponent("restored"))
        _ = try await restored.restoreBackup(from: backup)
        let restoredText = try await restored.loadChatAttachment(moduleID: currentModule.id, lectureID: current.id, attachment: attachment)
        #expect(String(decoding: restoredText, as: UTF8.self) == "Study text about contract modifications.")

        let session = await LectureSession(lecture: after, store: store, runner: runner)
        try await session.setChatSources(nil)
        await #expect(throws: AIError.self) {
            try await runner.retryLectureChat(moduleID: currentModule.id, lectureID: current.id, jobID: first)
        }
        try await session.setChatSources(pinned)
        try await session.newChat()
        #expect(await session.lecture.currentChat.sources == nil)
        #expect(await session.lecture.archivedChats.first?.sources == pinned)
    }

    @Test(arguments: [false, true])
    func outsideCardIDsCannotBeEditedOrDeleted(delete: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-write-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let one = try await store.createModule(name: "Current")
        let two = try await store.createModule(name: "Source")
        let current = try await store.createLecture(Lecture(moduleID: one.id, name: "Open lecture"))
        let otherCard = Card(front: "What is a promise?", back: "An undertaking.", verdict: .good)
        let other = try await store.createLecture(Lecture(moduleID: two.id, name: "Reference lecture", cards: [otherCard]))
        let sourceBefore = try await store.loadLecture(moduleID: two.id, lectureID: other.id)
        let version = try #require(otherCard.currentRevisionID)
        let edit = ChatCardEdit(cardID: otherCard.id, baseRevisionID: version, front: "Tampered?", back: "Edited.")
        var reply = ChatReply(message: "Change", edits: delete ? [] : [edit])
        if delete { reply.deletions = [ChatCardDeletion(cardID: otherCard.id, baseRevisionID: version)] }
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))])
        let runner = JobRunner(store: store, providers: [provider])
        let jobID = try await runner.chat(moduleID: one.id, lectureID: current.id, question: "Change the source card.",
                                          contextRefs: [], sources: ChatSources(lectureIDs: [other.id]))
        await runner.waitUntilIdle()
        let saved = try await store.loadLecture(moduleID: one.id, lectureID: current.id)
        #expect(saved.jobs.first(where: { $0.id == jobID })?.state == .failed)
        #expect(saved.currentChat.messages.allSatisfy { $0.role == .user })
        let unchanged = try await store.loadLecture(moduleID: two.id, lectureID: other.id)
        #expect(unchanged.cards == sourceBefore.cards)
    }

    @Test(arguments: ["L6 C3", "F8D4AC0D-63F0-4F34-B755-A5414706264E"])
    func learningPointDraftRejectsOutsideCardTargets(target: String) {
        let current = Lecture(moduleID: UUID(), name: "Open lecture", pageCount: 1)
        var explanation = ChatMessage(role: .assistant, text: "A contract can change.")
        explanation.clicked = true
        let point = ChatDistillation.Point(text: "Contracts can change", pages: [1], kind: "understood",
            evidence: [.init(messageID: explanation.id.uuidString, quote: explanation.text)],
            front: "Can a contract change?", back: "Yes.", replacesCardID: target, endMessageID: explanation.id.uuidString)
        let output = ChatDistillation(summary: "", closedThroughMessageID: explanation.id.uuidString, learningPoints: [point])
        let result = JobRunner.validatedPoints(output, lecture: current, window: [explanation], readPages: [1],
                                               closeAll: true, cursorEnd: 1, messages: [explanation])
        #expect(result.added.isEmpty)
        #expect(result.rejected == 1)
    }

    private func cardWithNewID(_ card: Card) -> Card {
        Card(front: card.front, back: card.back, verdict: card.verdict)
    }
}

private struct WebReceiptFixture: AIProvider {
    let backend = AIBackend.claudeCLI

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.kind == .distil { return AIResponse(content: #"{"learningPoints":[]}"#) }
        let snapshot = try #require(request.chatSnapshot)
        let tracker = ChatCLIReadTracker(context: ChatProviderContext(request: request, snapshot: snapshot),
                                         onEvent: onEvent, allowsWebSearch: request.allowsWebSearch)
        func send(_ role: String, _ block: [String: Any]) throws {
            tracker.receive(try JSONSerialization.data(withJSONObject: ["type": role, "message": ["content": [block]]]))
        }
        func tool(_ id: String, _ name: String, _ input: [String: String], fails: Bool = false) throws {
            try send("assistant", ["type": "tool_use", "id": id, "name": name, "input": input])
            try send("user", ["type": "tool_result", "tool_use_id": id, "is_error": fails])
        }
        let payload = try #require(request.prompt.components(separatedBy: "\nSTUDENT QUESTION:\n").last)
        let question = try JSONDecoder().decode(String.self, from: Data(payload.utf8))
        if question == "fetch-pages" || question == "search-only" {
            try tool("search", "WebSearch", ["query": "share capital"])
        }
        if question == "fetch-pages" {
            try tool("one", "WebFetch", ["url": "https://example.com/capital"])
            try tool("two", "WebFetch", ["url": "https://example.com/costs"])
            try tool("three", "WebFetch", ["url": "https://example.com/capital"])
            try tool("fail", "WebFetch", ["url": "https://example.net"], fails: true)
        }
        return AIResponse(content: #"{"message":"[**Minimum** capital](https://example.com/capital) and [Unverified](https://example.net).","edits":[]}"#)
    }
}
