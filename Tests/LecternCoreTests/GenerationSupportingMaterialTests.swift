import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct GenerationSupportingMaterialTests {
    @Test(arguments: [AIBackend.claudeCLI, .messagesAPI, .codexCLI])
    func generationKeepsSupportingMaterialsOutOfPrimaryCoverage(backend: AIBackend) async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.store
        let module = fixture.module
        let primary = fixture.primary
        let reference = fixture.reference
        let textFile = try GenerationSupportingFile.load(from: fixture.notesURL)
        let pdfFile = try GenerationSupportingFile.load(from: fixture.examURL)
        let response = try Self.response(cards: [
            WireCard(front: "Current lecture objective", back: "Current lecture answer", sourceSlides: [1]),
            WireCard(front: "Standalone attachment objective", back: "Unsupported answer", sourceSlides: []),
            WireCard(front: "Referenced lecture objective", back: "Outside the selected slides", sourceSlides: [2]),
            WireCard(front: "Mixed attribution", back: "Includes an unselected page", sourceSlides: [1, 2])
        ])
        let noSupport = try Self.response(cards: [
            WireCard(front: "Another current lecture objective", back: "Another answer", sourceSlides: [1])
        ])
        let provider = FakeAIProvider(responses: [.init(content: "invalid JSON"), response, noSupport], backend: backend)
        let runner = JobRunner(store: store, providers: [provider])
        let session = await LectureSession(lecture: primary, store: store, runner: runner)
        let first = try await session.generate(backend: backend, additionalInstructions: "Use the mock exam's question style.",
                                               createNewSet: true, supportingSources: .init(lectureIDs: [primary.id, reference.id]),
                                               supportingFiles: [textFile, pdfFile])
        await runner.waitUntilIdle()
        let failed = try await store.loadLecture(moduleID: module.id, lectureID: primary.id)
        #expect(failed.jobs.first?.state == .failed)
        let original = try #require(await provider.requests.first)
        #expect(original.generationUsesSupportingMaterial == true)
        #expect(original.prompt.contains("SUPPORTING MATERIAL"))
        #expect(original.systemPrompt.contains("Omit objectives that appear only in supporting material"))
        #expect(original.prompt.contains("original source slides [1]"))
        #expect(original.prompt.contains("REFERENCE_PDF_TEXT"))
        #expect(original.prompt.contains("REFERENCE_CARD_ANSWER"))
        #expect(!original.prompt.contains("UNAPPROVED_REFERENCE_CARD"))
        #expect(original.prompt.contains("SUPPORTING_NOTE_SENTINEL"))
        #expect(original.prompt.contains("SUPPORTING_EXAM_PDF_SENTINEL"))
        #expect(!original.prompt.contains("PRIMARY_UNSELECTED_PDF_TEXT"))
        let pdfBytes = try #require(original.pdf)
        let pdf = try #require(PDFDocument(data: pdfBytes))
        #expect(pdf.pageCount == 1)
        #expect(pdf.string?.contains("PRIMARY_SELECTED_PDF_TEXT") == true)

        try Data("CHANGED_FILE_CONTENT".utf8).write(to: fixture.notesURL)
        try FileManager.default.removeItem(at: fixture.examURL)
        _ = try await store.updateLecture(moduleID: reference.moduleID, lectureID: reference.id) { $0.cards.removeAll() }
        try await runner.retry(moduleID: module.id, lectureID: primary.id, jobID: first)
        await runner.waitUntilIdle()
        let retried = try await store.loadLecture(moduleID: module.id, lectureID: primary.id)
        #expect(retried.jobs.last?.pages == [1])
        #expect(retried.jobs.last?.state == .succeeded)
        #expect(retried.cards.map(\.front) == ["Current lecture objective"])
        #expect(retried.cards.map(\.allowedSourcePages) == [[1]])
        #expect(retried.coverage(page: 2) == 0)
        #expect(retried.skippedSlides.isEmpty)
        #expect(await provider.requests.last == original)

        // Clear all supporting selections and send a fresh request through the session.
        _ = try await session.generate(backend: backend, createNewSet: true)
        await runner.waitUntilIdle()
        let fresh = try await store.loadLecture(moduleID: module.id, lectureID: primary.id)
        let request = try #require(await provider.requests.last)
        #expect(request.generationUsesSupportingMaterial == nil)
        #expect(!request.prompt.contains("SUPPORTING MATERIAL"))
        #expect(!request.prompt.contains("SUPPORTING_NOTE_SENTINEL"))
        #expect(!request.prompt.contains("SUPPORTING_EXAM_PDF_SENTINEL"))
        #expect(!request.prompt.contains("REFERENCE_PDF_TEXT"))
        #expect(fresh.jobs.last?.state == .succeeded)
        #expect(fresh.cards.map(\.sourcePages) == [[1], [1]])
    }

    @Test func supportingMaterialCannotReplaceThePrimarySelectionOrSkipAnUnselectedSlide() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let provider = FakeAIProvider(responses: [
            try Self.response(cards: [], skipped: [.init(slide: 2, reason: "Only in a supporting lecture")])
        ])
        let runner = JobRunner(store: fixture.store, providers: [provider])
        let sources = ChatSources(lectureIDs: [fixture.reference.id])
        let moduleID = fixture.module.id
        let lectureID = fixture.primary.id
        let selectionChanged = AIError.configuration(
            "Your slide selection changed while preparing generation. Review the selected slides and try again."
        )
        await #expect(throws: selectionChanged) {
            try await runner.generate(moduleID: moduleID, lectureID: lectureID,
                                      createNewSet: true, supportingSources: sources, expectedPrimaryPages: [2])
        }
        #expect(await provider.requests.isEmpty)
        let jobID = try await runner.generate(moduleID: moduleID, lectureID: lectureID,
                                              createNewSet: true, supportingSources: sources, expectedPrimaryPages: [1])
        await runner.waitUntilIdle()
        let lecture = try await fixture.store.loadLecture(moduleID: moduleID, lectureID: lectureID)
        #expect(lecture.jobs.first { $0.id == jobID }?.state == .failed)
        #expect(lecture.cards.isEmpty)
        #expect(lecture.skippedSlides.isEmpty)

        _ = try await fixture.store.updateLecture(moduleID: moduleID, lectureID: lectureID) {
            $0.slides[0].isSelected = false
        }
        await #expect(throws: AIError.self) {
            try await runner.generate(moduleID: moduleID, lectureID: lectureID,
                                      createNewSet: true, supportingSources: sources)
        }
        #expect(await provider.requests.count == 1)
    }

    private static func response(cards: [WireCard], skipped: [SkippedSlide] = []) throws -> AIResponse {
        let data = try JSONEncoder().encode(GeneratedCards(cards: cards, skipped: skipped))
        return AIResponse(content: String(decoding: data, as: UTF8.self))
    }

    private struct Fixture {
        let root: URL
        let store: LibraryStore
        let module: Module
        let primary: Lecture
        let reference: Lecture
        let notesURL: URL
        let examURL: URL

        init() async throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-generation-support-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let primaryURL = root.appendingPathComponent("Primary.pdf")
            let referenceURL = root.appendingPathComponent("Reference.pdf")
            notesURL = root.appendingPathComponent("Notes.txt")
            examURL = root.appendingPathComponent("Mock exam.pdf")
            try Self.writePDF(at: primaryURL, pages: ["PRIMARY_SELECTED_PDF_TEXT", "PRIMARY_UNSELECTED_PDF_TEXT"])
            try Self.writePDF(at: referenceURL, pages: ["REFERENCE_PDF_TEXT", "OTHER_REFERENCE_PDF_TEXT"])
            try Self.writePDF(at: examURL, pages: ["SUPPORTING_EXAM_PDF_SENTINEL"])
            try Data("SUPPORTING_NOTE_SENTINEL".utf8).write(to: notesURL)
            store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
            module = try await store.createModule(name: "Primary module")
            let referenceModule = try await store.createModule(name: "Reference module")
            let imported = try await store.importPDF(from: primaryURL, moduleID: module.id)
            primary = try await store.updateLecture(moduleID: module.id, lectureID: imported.id) {
                $0.slides[0].isSelected = true
                $0.slides[1].isSelected = false
            }
            let source = try await store.importPDF(from: referenceURL, moduleID: referenceModule.id)
            reference = try await store.updateLecture(moduleID: referenceModule.id, lectureID: source.id) {
                $0.cards = [
                    Card(sourcePages: [2], front: "Reference card", back: "REFERENCE_CARD_ANSWER", verdict: .good),
                    Card(sourcePages: [1], front: "UNAPPROVED_REFERENCE_CARD", back: "Not approved yet")
                ]
            }
        }

        private static func writePDF(at url: URL, pages: [String]) throws {
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
            for text in pages {
                context.beginPDFPage(nil)
                context.textPosition = CGPoint(x: 20, y: 100)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text)), context)
                context.endPDFPage()
            }
            context.closePDF()
        }
    }
}
