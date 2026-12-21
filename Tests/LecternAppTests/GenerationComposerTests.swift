import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct GenerationComposerTests {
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

    @Test func generateButtonSendsPendingDraftsAndOtherLectureContextWithoutSavedCurrentCards() async throws {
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
        let provider = FakeAIProvider(responses: [AIResponse(content: #"{"cards":[],"skipped":[]}"#)])
        let app = AppModel(store: store, fixtureProviders: [provider])
        let session = LectureSession(lecture: stored, store: store, runner: app.runner)
        let ref = LectureRef(moduleID: module.id, lectureID: stored.id)
        let model = LectureWindowModel(ref: ref, session: session, app: app)

        #expect(model.openGenerationComposer())
        model.generationDraft.sources = .init(lectureIDs: [stored.id, reference.id])
        #expect(model.canSubmitGeneration)
        await model.submitGeneration()
        await app.runner.waitUntilIdle()

        let request = try #require(await provider.requests.first)
        #expect(request.kind == .generate)
        #expect(request.prompt.contains("original source slides [1]"))
        let requestPDF = try #require(request.pdf)
        #expect(PDFDocument(data: requestPDF)?.pageCount == 1)
        for excluded in [linkedCard.front, linkedCard.back, linkedCard.id.uuidString,
                         otherCurrentCard.front, otherCurrentCard.back, "SAVED_DRAFT_FRONT", "SAVED_DRAFT_BACK"] {
            #expect(!request.prompt.contains(excluded))
        }
        #expect(request.prompt.contains("INDEPENDENT_LEARNING_POINT"))
        #expect(request.prompt.contains("PENDING_DRAFT_FRONT"))
        #expect(request.prompt.contains("PENDING_DRAFT_BACK"))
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
        let generated = try #require(saved.cards.first { saved.cardGenerationIDs[$0.id] == job.id })
        #expect(generated.front == "PENDING_DRAFT_FRONT")
        #expect(generated.sourcePages == [1])
        #expect(generated.learningPointID == pendingPoint.id)
        #expect(saved.learningPoints.first?.cardIDs == [linkedCard.id])
    }
}
