import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct PDFExporterTests {
    private func fixture() throws -> (root: URL, source: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-pdf-export-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Source.pdf")
        var box = CGRect(x: 0, y: 0, width: 144, height: 100)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.fill(CGRect(x: 10, y: 10, width: 50, height: 40))
        pdf.endPDFPage()
        pdf.closePDF()
        return (root, source)
    }

    @Test func preparesTickedSlideGenerationWhenPDFKitWrapsAfterHyphen() async throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Statistics")
        let imported = try await store.importPDF(from: source, moduleID: module.id)
        let lecture = try await store.updateLecture(moduleID: module.id, lectureID: imported.id) {
            // At 144pt, this padding places the line break just after "cost-".
            $0.slides[0].note = "mmmmmm cost-benefit"
        }

        let provider = FakeAIProvider(responses: [
            AIResponse(content: #"{"cards":[{"front":"Why compare?","back":"To weigh the trade-off.","sourceSlides":[1],"flag":null}],"skipped":[]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let session = await LectureSession(lecture: lecture, store: store, runner: runner)
        let instructions = "Make cards from the ticked slides."
        let submission = ChatDraftSubmission(persisted: lecture.currentChat, editorText: instructions,
                                             editorAttachments: [], remainingText: "", remainingAttachments: [])
        let turn = GenerationTurn(chatID: lecture.currentChat.id, messageID: UUID(), submission: submission)
        let jobID = try await session.generate(additionalInstructions: instructions,
            includeReplacementDrafts: true, expectedPrimaryPages: [1], turn: turn)
        await runner.waitUntilIdle()

        let request = try #require(await provider.requests.first)
        let bytes = try #require(request.pdf)
        let output = try #require(PDFDocument(data: bytes))
        let extracted = try #require(output.page(at: 0)?.string)
        #expect(output.pageCount == 1)
        #expect(extracted.range(of: #"cost-\s*\R\s*benefit"#, options: .regularExpression) != nil)
        #expect(extracted.contains("Source slide 1"))
        let saved = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(saved.jobs.first { $0.id == jobID }?.state == .succeeded)
    }

    @Test func wrappedNoteDoesNotHideMissingTextOrFooter() async throws {
        let (root, source) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Export.pdf")
        let plan = PDFExportPlan(sourceURL: source, selectedPageIndices: [0],
                                 notesByPageIndex: [0: "mmmmmm cost-benefit"])
        _ = try await PDFExporter().export(plan, to: destination)
        let output = try #require(PDFDocument(url: destination))
        #expect(!outputContainsExpectedContent(output, selected: [0], notes: [0: "mmmmmm cost-benefits"]))
        #expect(!outputContainsExpectedContent(output, selected: [0], notes: [0: "mmmmmm costbenefit"]))
        #expect(!outputContainsExpectedContent(output, selected: [1], notes: [:]))
    }
}
