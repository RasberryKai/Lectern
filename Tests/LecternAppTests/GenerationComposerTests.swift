import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct GenerationComposerTests {
    @Test func makeCardsWhileBusyStartsANewDraftAndStopsOnlyThatChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("scope.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: source))
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Parallel")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Scope", pageCount: 1), sourceURL: source)
        let provider = WaitingGenerationProvider()
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let model = LectureWindowModel(ref: LectureRef(moduleID: module.id, lectureID: lecture.id), session: session, app: app)
        await model.openGenerationComposer()
        await model.sendChat()
        let first = try #require(model.runningChat)
        await model.openGenerationComposer()
        #expect(model.displayedChat.id != first.threadID)
        #expect(model.usesTickedSlides)
        #expect(model.cardRuns.count == 1)
        await model.sendChat()
        #expect(model.cardRuns.count == 2)
        #expect(model.hiddenRuns.map(\.id) == [first.id])
        await model.stopCurrentChat()
        #expect(model.displayedChat.messages.last?.stopped == true)
        #expect(model.cardRuns.map(\.id) == [first.id])
        await provider.finish()
        await app.runner.waitUntilIdle()
        try await session.refresh()
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.cards.count == 1)
        #expect(saved.cards.first?.creationRunID == first.id)
        #expect(saved.archivedChats.first?.messages.last?.createdCardIDs == saved.cards.map(\.id))
        #expect(saved.currentChat.messages.last?.stopped == true)
        #expect(model.runChatName(first) == "Chat 1")
        #expect(saved.currentChat.messages.last?.editJobID.flatMap { id in saved.jobs.first { $0.id == id } }.map(model.runChatName) == "Chat 2")
        // Idle, but this chat has messages: Make cards still opens a new one, and pressing it again keeps that one.
        let finished = model.displayedChat.id
        await model.openGenerationComposer()
        let fresh = model.displayedChat.id
        #expect(fresh != finished)
        #expect(model.usesTickedSlides)
        await model.openGenerationComposer()
        #expect(model.displayedChat.id == fresh)
        // Both runs used slide 1, but nobody asked a question about it.
        #expect(!model.hasChat(forPage: 1))
    }

    @Test func firstChatLandingSelectsACardAndLaterRunsKeepSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-first-run-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Creation")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "No slides"))
        let provider = FakeAIProvider(responses: ["First", "Second"].map { title in
            AIResponse(content: #"{"message":"Done","edits":[],"newCards":[{"front":"\#(title)","back":"Answer","sourceSlides":[]}]}"#)
        })
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let model = LectureWindowModel(ref: LectureRef(moduleID: module.id, lectureID: lecture.id), session: session, app: app)
        #expect(model.isAskVisible)
        for _ in 0..<2 {
            try await session.chat(question: "Make cards", contextRefs: [], allowsCardCreation: true)
            await app.runner.waitUntilIdle()
            try await session.refresh()
            model.syncEditor()
            #expect(model.selectedCard?.front == "First")
        }
        #expect(model.activeCards.count == 2)
    }

    @Test func justAddedKeepsRatedCardsInSidebarOrderUntilTheLectureReopens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-just-added-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Just added")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "No slides"))
        let provider = FakeAIProvider(responses: [["A", "B"], ["C", "D", "E"]].map { fronts in
            let cards = fronts.map { #"{"front":"\#($0)","back":"Answer \#($0)","sourceSlides":[]}"# }.joined(separator: ",")
            return AIResponse(content: #"{"message":"Done","edits":[],"newCards":[\#(cards)]}"#)
        })
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let ref = LectureRef(moduleID: module.id, lectureID: lecture.id)
        let model = LectureWindowModel(ref: ref, session: session, app: app)
        func land() async throws {
            try await session.chat(question: "Make cards", contextRefs: [], allowsCardCreation: true)
            await app.runner.waitUntilIdle()
            try await session.refresh()
            model.syncEditor()
        }

        // The first cards of a lecture belong to the main list.
        try await land()
        #expect(model.reviewList.justAdded.isEmpty)
        #expect(model.reviewList.rest.map(\.front) == ["A", "B"])

        try await land()
        #expect(model.reviewList.justAdded.map { $0.cards.map(\.front) } == [["C", "D", "E"]])
        #expect(model.visibleCards.map(\.front) == ["C", "D", "E", "A", "B"])

        // Rated cards keep their place and show their verdict.
        model.selectCard(model.visibleCards[1].id)
        await model.setVerdict(.good)
        model.syncEditor()
        #expect(model.selectedCard?.front == "E")
        #expect(model.reviewList.justAdded.first?.cards.map(\.verdict) == [.unreviewed, .good, .unreviewed])
        await model.setVerdict(.bad)
        #expect(model.selectedCard?.front == "A")
        #expect(model.visibleCards.map(\.front) == ["C", "D", "E", "A", "B"])
        model.stepCard(-1)
        #expect(model.selectedCard?.front == "E")
        model.stepCard(-1)
        #expect(model.selectedCard?.front == "D")

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let reopened = LectureWindowModel(ref: ref, session: LectureSession(lecture: saved, store: store, runner: app.runner), app: app)
        #expect(reopened.reviewList.justAdded.isEmpty)
        #expect(reopened.visibleCards.map(\.front) == ["A", "B", "C", "D", "E"])
    }

    @Test func generateButtonExcludesLegacyLearningPointsAndPreservesTheirStoredData() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-generation-composer-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("slides.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &bounds, nil))
        for _ in 0..<2 {
            pdf.beginPDFPage(nil)
            pdf.endPDFPage()
        }
        pdf.closePDF()

        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Generate Cards fixture")
        var savedPoint = LearningPoint(text: "INDEPENDENT_LEARNING_POINT", pages: [1], reviewed: true)
        savedPoint.draft = LearningPointDraft(front: "SAVED_DRAFT_FRONT", back: "SAVED_DRAFT_BACK")
        var linkedCard = Card(sourcePages: [1], front: "LINKED_CARD_FRONT", back: "LINKED_CARD_BACK", verdict: .good)
        linkedCard.learningPointID = savedPoint.id
        savedPoint.cardIDs = [linkedCard.id]
        let otherCurrentCard = Card(sourcePages: [2], front: "CURRENT_CARD_FRONT", back: "CURRENT_CARD_BACK", verdict: .good)
        var pendingPoint = LearningPoint(text: "Pending clarification", pages: [1, 2])
        pendingPoint.draft = LearningPointDraft(front: "PENDING_DRAFT_FRONT", back: "PENDING_DRAFT_BACK", replacesCardID: linkedCard.id)
        var lecture = Lecture(moduleID: module.id, name: "Current lecture", pageCount: 2, cards: [linkedCard, otherCurrentCard])
        lecture.learningPoints = [savedPoint, pendingPoint]
        lecture.slides[1].isSelected = false
        _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
        let stored = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let referenceCard = Card(sourcePages: [], front: "OTHER_LECTURE_FRONT", back: "OTHER_LECTURE_BACK", verdict: .good)
        let reference = Lecture(moduleID: module.id, name: "Supporting lecture", pageCount: 0, cards: [referenceCard])
        _ = try await store.createLecture(reference, slot: 2)
        let provider = FakeAIProvider(responses: [AIResponse(content: #"{"cards":[{"front":"GENERATED_FRONT","back":"GENERATED_BACK","sourceSlides":[1]}],"skipped":[]}"#)])
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: stored, store: store, runner: app.runner)
        let ref = LectureRef(moduleID: module.id, lectureID: stored.id)
        let model = LectureWindowModel(ref: ref, session: session, app: app)

        await model.openGenerationComposer()
        #expect(model.usesTickedSlides)
        #expect(model.generationPages == [1])
        #expect(model.isAskVisible)
        #expect(!model.chatDraft.isEmpty)
        #expect(await provider.requests.isEmpty)
        #expect(try await store.loadLecture(moduleID: module.id, lectureID: stored.id).jobs.isEmpty)
        model.setChatDraft("EDITED_DRAFT")
        await model.sendChat(sources: .init(lectureIDs: [stored.id, reference.id]))
        await app.runner.waitUntilIdle()

        let request = try #require(await provider.requests.first)
        #expect(request.kind == .generate)
        #expect(request.prompt.contains("EDITED_DRAFT"))
        #expect(request.prompt.contains("original source slides [1]"))
        let requestPDF = try #require(request.pdf)
        #expect(PDFDocument(data: requestPDF)?.pageCount == 1)
        for excluded in [linkedCard.front, linkedCard.back, linkedCard.id.uuidString,
                         otherCurrentCard.front, otherCurrentCard.back, "SAVED_DRAFT_FRONT", "SAVED_DRAFT_BACK",
                         "INDEPENDENT_LEARNING_POINT", "Pending clarification", "PENDING_DRAFT_FRONT", "PENDING_DRAFT_BACK"] {
            #expect(!request.prompt.contains(excluded))
        }
        #expect(!request.prompt.contains(referenceCard.front))
        #expect(!request.prompt.contains(referenceCard.back))
        let lookup = try SourceSearchService(jobDirectory: request.workingDirectory)
        let page = try lookup.readLecture(arguments: ["lectureID": reference.id.uuidString, "content": "cards"])
        #expect(page.contains(referenceCard.front))
        #expect(page.contains(referenceCard.back))
        #expect(throws: AIError.self) {
            try lookup.readLecture(arguments: ["lectureID": stored.id.uuidString, "content": "cards"])
        }

        let saved = try await store.loadLecture(moduleID: module.id, lectureID: stored.id)
        let job = try #require(saved.jobs.last)
        #expect(job.state == .succeeded)
        #expect(Array(saved.cards.prefix(stored.cards.count)) == stored.cards)
        let generated = try #require(saved.cards.first { $0.origin == .generated(jobID: job.id) })
        #expect(saved.currentChat.messages.first?.text == "EDITED_DRAFT")
        #expect(saved.currentChat.messages.last?.createdCardIDs == [generated.id])
        #expect(saved.currentChat.draftUsesTickedSlides == nil)
        #expect(generated.creationRunID == job.id)
        #expect(generated.front == "GENERATED_FRONT")
        #expect(generated.back == "GENERATED_BACK")
        #expect(generated.sourcePages == [1])
        #expect(generated.learningPointID == nil)
        #expect(saved.learningPoints == stored.learningPoints)
        #expect(saved.learningPoints.first?.cardIDs == [linkedCard.id])
    }
}

private actor WaitingGenerationProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private var ready = false
    func finish() { ready = true }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        for _ in 0..<500 where !ready { try await Task.sleep(for: .milliseconds(10)) }
        try Task.checkCancellation()
        return AIResponse(content: #"{"cards":[{"front":"One","back":"Answer","sourceSlides":[1]}],"skipped":[]}"#)
    }
}
