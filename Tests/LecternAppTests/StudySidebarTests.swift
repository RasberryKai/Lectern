import CoreGraphics
import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

private actor DelayedStudyProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private(set) var requests: [AIRequest] = []
    private var released = false

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard request.kind == .chat else { return AIResponse(content: #"{"learningPoints":[],"summary":""}"#) }
        requests.append(request)
        onEvent(.text("One partial reply"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !released, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return AIResponse(content: #"{"message":"One complete reply","edits":[]}"#)
    }

    func release() { released = true }
}

@MainActor
struct StudySidebarTests {
    @Test(arguments: [false, true])
    func askMentionsOfferOnlySupportedActions(inStudy: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let entry = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: entry)
        let studyModel = try #require(study.chatModel)
        let model = inStudy ? studyModel : LectureWindowModel(ref: studyModel.ref, session: studyModel.session, app: fixture.app)
        try #require(!model.lecture.slides.isEmpty)
        try #require(model.scopedCards.contains { $0.front == "Question 1" })

        let firstScope: ContextRef = inStudy ? .allCards : .allSlides
        let secondScope: ContextRef = inStudy ? .allSlides : .allCards
        model.chatContext.followsScreen = true
        model.chatContext.pin(secondScope)
        let choices = model.chatMentions
        #expect(choices.map(\.action) == [.followScreen, .pin(firstScope), .pin(secondScope), .openSources, .attachFile])

        var navigation = ChatMentionNavigation<ChatMention.ID>()
        let menu = ChatMentionMenu(choices: choices, query: "", navigation: navigation)
        #expect(menu.highlighted?.id == .pin(firstScope))
        navigation.move(by: 1, query: "", rowIDs: menu.enabledRowIDs)
        #expect(ChatMentionMenu(choices: choices, query: "", navigation: navigation).highlighted?.id == .openSources)
        navigation.move(by: 1, query: "", rowIDs: menu.enabledRowIDs)
        #expect(ChatMentionMenu(choices: choices, query: "", navigation: navigation).highlighted?.id == .attachFile)

        for query in ["slide 1", "card 1", "question 1"] {
            let filtered = ChatMentionMenu(choices: choices, query: query, navigation: navigation)
            #expect(filtered.rows.isEmpty)
            #expect(filtered.highlighted == nil)
        }
    }

    @Test func advancingKeepsClosedSidebarAndRefreshesAnExplicitlySelectedSlide() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()

        #expect(study.pane == nil)
        study.reveal()
        await study.grade(.good)
        #expect(study.pane == nil)
        #expect(study.sourcePage == 2)

        study.reveal()
        study.showSlide()
        study.showSlide(cycle: true)
        #expect(study.sourcePage == 4)
        await study.grade(.good)
        #expect(study.pane == .slide)
        #expect(study.sourcePage == 3)
        #expect(study.sourceIndex == 0)
        #expect(!study.revealed)
    }

    @Test func skippingToAFlipCardKeepsVariationsSelected() async throws {
        let fixture = try await Fixture(startsWithSolve: true)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        try #require(study.current?.card.solve != nil)
        study.showVariations()

        await study.skip()

        #expect(study.current?.card.solve == nil)
        #expect(study.pane == .variations)
    }

    @Test func undoingSkipRestoresChatContextWithoutReplacingTheConversation() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let original = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: original)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        study.reveal()

        await study.skip()
        let next = try #require(study.current)
        #expect(next.id != original.id)
        #expect(model.selectedCardID == next.id)

        await study.undoLast()
        #expect(study.current?.id == original.id)
        #expect(study.revealed)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.selectedCardID == original.id)
    }

    @Test func multipleAdvancesKeepTheSelectedConversationAndItsOriginalStream() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let original = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: original)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.earlierChats.first?.id == fixture.latestFinishedChatID)

        // Resuming a chat clears the composer pins. Add the starting card as the learner would.
        model.chatContext = ChatContext(followsScreen: false, pins: [.card(original.id)])
        model.setChatDraft("Explain the first card.")
        await model.sendChat()
        let jobID = try #require(model.runningChat?.id)
        try await waitFor { model.progress(jobID)?.streamedText == "One partial reply" }

        for expectedPage in [2, 3] {
            study.reveal()
            await study.grade(.good)
            let current = try #require(study.current)
            await study.loadAsk(for: current)
            #expect(study.sourcePage == expectedPage)
            #expect(study.pane == .ask)
            #expect(study.chatModel === model)
            #expect(model.displayedChat.id == fixture.selectedChatID)
            #expect(model.runningChat?.id == jobID)
            #expect(model.progress(jobID)?.streamedText == "One partial reply")
            #expect(model.chatMessages.last?.context == [.card(original.id)])
        }

        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.last?.text == "One complete reply" }
        #expect(study.pane == .ask)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.chatMessages.filter { $0.editJobID == jobID }.map(\.role) == [.user, .assistant])
        #expect(await fixture.provider.requests.map(\.jobID) == [jobID])
        #expect(model.earlierChats.first?.id == fixture.latestFinishedChatID)

        let currentID = try #require(study.current?.id)
        #expect(model.resolvedChatContext == [.card(currentID)])
        model.setChatDraft("Now explain the current card.")
        await model.sendChat()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.count == 6 }
        let requests = await fixture.provider.requests
        #expect(requests.count == 2)
        #expect(requests.map { $0.chatSnapshot?.initialRefs } == [[.card(original.id)], [.card(currentID)]])
        #expect(model.chatMessages.filter { $0.role == .user }.suffix(2).map(\.context) ==
            [[.card(original.id)], [.card(currentID)]])

        model.chatContext.followsScreen = true
        study.reveal()
        await study.grade(.good)
        let nextID = try #require(study.current?.id)
        #expect(model.chatContext.pins.isEmpty)
        #expect(model.resolvedChatContext == [.card(nextID), .slide(4)])
    }

    @Test func aLectureBoundaryKeepsTheSelectedConversation() async throws {
        let fixture = try await Fixture(firstLectureCount: 1)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        model.setChatDraft("Explain this lecture.")
        await model.sendChat()
        let jobID = try #require(model.runningChat?.id)
        try await waitFor { model.progress(jobID)?.streamedText == "One partial reply" }

        study.reveal()
        await study.grade(.good)
        let next = try #require(study.current)
        #expect(next.lectureID != first.lectureID)
        #expect(study.sourcePage == next.card.sourcePages.first)
        await study.loadAsk(for: next)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.runningChat?.id == jobID)
        #expect(model.displayedChat.id == fixture.selectedChatID)

        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.last?.text == "One complete reply" }
        study.closePane()
        study.showAsk()
        await study.loadAsk(for: next)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.displayedChat.id == fixture.selectedChatID)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-study-sidebar-\(UUID())")
        let provider = DelayedStudyProvider()
        let app: AppModel
        let scope: StudyScope
        let selectedChatID: UUID
        let latestFinishedChatID: UUID

        @MainActor
        init(firstLectureCount: Int = 4, startsWithSolve: Bool = false) async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("source.pdf")
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let pdf = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
            for _ in 1...4 {
                pdf.beginPDFPage(nil)
                pdf.endPDFPage()
            }
            pdf.closePDF()
            let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
            let module = try await store.createModule(name: "Study sidebar fixture")
            let moduleID = module.id
            let previous = LectureChat(title: "Previously selected", messages: [
                ChatMessage(role: .user, text: "Earlier question"),
                ChatMessage(role: .assistant, text: "Earlier answer")
            ], createdAt: Date(timeIntervalSinceNow: -3600))
            let latest = LectureChat(title: "Latest finished", messages: [
                ChatMessage(role: .user, text: "Other question"),
                ChatMessage(role: .assistant, text: "Other answer")
            ])
            selectedChatID = previous.id
            latestFinishedChatID = latest.id
            var cards = (1...4).map { page in
                Card(sourcePages: page == 2 ? [2, 4] : [page], front: "Question \(page)", back: "Answer \(page)", verdict: .good)
            }
            if startsWithSolve {
                let steps = ["Adjust", "Close", "Verify"]
                let sample = SolveCaseContent(prompt: "Put the closing stages in order.", fields: [
                    SolveField(prompt: "Closing stages", order: SolveOrder(items: steps, sequences: [steps]))
                ], explanation: "Adjust the balances, close the accounts, then verify the balances.")
                cards[0] = Card(sourcePages: [1], front: sample.prompt, back: sample.explanation, verdict: .good)
                cards[0].solve = SolveCard(draft: SolveDraft(skill: "Closing sequence", reason: "Recall the sequence",
                                                            variation: "Shuffle the steps", sample: sample))
            }
            var lecture = Lecture(moduleID: moduleID, name: "First lecture", pageCount: 4, cards: Array(cards.prefix(firstLectureCount)))
            lecture.currentChat = latest
            lecture.archivedChats = [previous]
            _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
            if firstLectureCount < cards.count {
                let next = Lecture(moduleID: moduleID, name: "Second lecture", pageCount: 4, cards: Array(cards.dropFirst(firstLectureCount)))
                _ = try await store.createLecture(next, sourceURL: source, slot: 2)
                scope = .lectures(moduleID: moduleID, lectureIDs: [lecture.id, next.id])
            } else {
                scope = .lectures(moduleID: moduleID, lectureIDs: [lecture.id])
            }
            app = AppModel(store: store, fixtureProviders: [provider])
        }

        @MainActor
        func startStudy() async throws -> StudySessionModel {
            var options = StudySessionOptions()
            options.spaceRelatedCards = false
            await app.startStudy(scope: scope, options: options)
            return try #require(app.studySession)
        }

        @MainActor
        func remove() {
            app.endStudy()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
