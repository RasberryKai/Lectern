import CoreGraphics
import Foundation
import Testing
@testable import LecternCore

struct ChatSlideAssetTests {
    @Test func priorSnapshotsCoverMemoryMissesAndRejectChangedBytes() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("lectern-frozen-assets-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.pdf")
        try writePDF(to: source, gray: 0.25)
        let version = try PDFSourceVersion(at: source)
        let lecture = Lecture(moduleID: UUID(), name: "Fixture", pageCount: 1)
        let slidePath = "slides/001.png"
        var cache = ChatSlideAssetCache(byteLimit: 1)

        func prepare(_ name: String) throws -> (URL, PreparedChatSlides) {
            let directory = root.appendingPathComponent(name)
            try files.createDirectory(at: directory.appendingPathComponent("slides"), withIntermediateDirectories: true)
            return (directory, try cache.prepare(lecture, source: source, version: version,
                                                 directory: directory, slideTexts: [1: "Fixture"]))
        }

        let (_, first) = try prepare("first")
        cache.retain(try #require(first.manifest))
        let (cancelledDirectory, _) = try prepare("cancelled")
        try files.removeItem(at: cancelledDirectory)
        #expect(cache.metrics.renders == 1)
        #expect(cache.metrics.residentBytes == 0)
        let (secondDirectory, second) = try prepare("second")
        #expect(cache.metrics.renders == 1)
        #expect(cache.metrics.snapshotHits == 2)
        #expect(first.hashes[slidePath] == second.hashes[slidePath])
        cache.retain(try #require(second.manifest))

        let tamperedURL = secondDirectory.appendingPathComponent(slidePath)
        var tampered = try Data(contentsOf: tamperedURL)
        tampered[tampered.startIndex] ^= 0xFF
        try tampered.write(to: tamperedURL, options: .atomic)
        let (_, third) = try prepare("third")
        #expect(cache.metrics.renders == 2)
        #expect(cache.metrics.snapshotHits == 2)
        #expect(first.hashes[slidePath] == third.hashes[slidePath])
    }

    @Test func repeatSendReusesRendersAndReplacementLeavesFrozenJobsIntact() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("lectern-chat-assets-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let original = root.appendingPathComponent("fixture.pdf")
        try writePDF(to: original, gray: 0.25)
        let store = LibraryStore(rootURL: root.appendingPathComponent("library"))
        let module = try await store.createModule(name: "Asset fixture")
        let lecture = try await store.importPDF(from: original, moduleID: module.id)
        let provider = FakeAIProvider(responses: Array(repeating: AIResponse(content: #"{"message":"Fixture answer","edits":[]}"#), count: 3))
        let runner = JobRunner(store: store, providers: [provider])
        let slidePath = "slides/001.png"
        func send() async throws -> (directory: URL, image: Data) {
            let id = try await runner.chat(moduleID: module.id, lectureID: lecture.id,
                                           question: "What is shown?", contextRefs: [.slide(1)])
            await runner.waitUntilIdle()
            let directory = store.jobDirectory(moduleID: module.id, lectureID: lecture.id, jobID: id)
            return (directory, try Data(contentsOf: directory.appendingPathComponent(slidePath)))
        }

        let first = try await send()
        let cold = await runner.chatSlideAssetMetrics()
        #expect(cold.renders == 1)
        #expect(cold.hits == 0)
        let second = try await send()
        let warm = await runner.chatSlideAssetMetrics()
        #expect(warm.renders == cold.renders)
        #expect(warm.hits == 1)
        #expect(first.image == second.image)

        let replacement = root.appendingPathComponent("replacement.pdf")
        try writePDF(to: replacement, gray: 0.75)
        let managedPDF = store.sourceURL(moduleID: module.id, lectureID: lecture.id)
        let modified = try #require(try files.attributesOfItem(atPath: managedPDF.path)[.modificationDate] as? Date)
        try Data(contentsOf: replacement).write(to: managedPDF, options: .atomic)
        try files.setAttributes([.modificationDate: modified], ofItemAtPath: managedPDF.path)
        let third = try await send()
        let replaced = await runner.chatSlideAssetMetrics()
        #expect(replaced.renders == warm.renders + 1)
        #expect(third.image != first.image)
        #expect(try Data(contentsOf: first.directory.appendingPathComponent(slidePath)) == first.image)
        let requests = await provider.requests
        #expect(requests.filter { $0.kind == .chat }.count == 3)
        #expect(requests.first?.chatSnapshot?.assetHashes?[slidePath] == PromptBuilder.hash(first.image))
    }

    private func writePDF(to url: URL, gray: CGFloat) throws {
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
    }
}
