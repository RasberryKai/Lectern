import Foundation
import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

/// Pause each file's AI work independently of the filesystem and SwiftUI run loop.
private actor UploadGate: AIProvider {
    nonisolated let backend: AIBackend
    init(_ backend: AIBackend) { self.backend = backend }
    private var allowed = 0
    private(set) var started = 0
    func allow(_ count: Int) { allowed = count }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let schema = request.outputSchemaOverride ?? ""
        if schema.contains("\"guidance\"") {
            return AIResponse(content: #"{"notes":[],"guidance":"Background."}"#)
        }
        if schema.contains("\"support\"") { return AIResponse(content: #"{"topics":[],"parts":[]}"#) }
        started += 1
        while started > allowed { try await Task.sleep(for: .milliseconds(5)) }
        if schema.contains("\"skills\"") {
            return AIResponse(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[1]}]}"#)
        }
        return AIResponse(content: #"{"kind":"Exam","questions":[{"page":1,"type":"Theory","text":"How?"}],"notes":[]}"#)
    }
}

@MainActor
struct ModuleUploadTests {
    @Test(arguments: [ModuleUpload.Destination.lecture, .other])
    func queuedRowsBecomeSavedInOrder(_ destination: ModuleUpload.Destination) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(Module(name: "Routing", plannedLectureCount: 6))
        let providers = AIBackend.allCases.map(UploadGate.init)
        let app = AppModel(store: store, fixtureProviders: providers)
        try await app.reloadNow()
        app.selection = .module(module.id)
        let gate = try #require(providers.first { $0.backend == app.settings.backend })
        let controller = app.topics(module.id)
        let box = PracticeMaterialBox(moduleID: module.id, controller: controller, archived: false)
        let urls = try (1...3).map { i in
            let url = root.appendingPathComponent("Document \(i).pdf")
            let document = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 400 + i, height: 600), for: .mediaBox)
            document.insert(page, at: 0)
            try #require(document.write(to: url))
            return url
        }
        // The two native drop delegates share the same ordered file URL extraction.
        let selection = urls + [urls[0]]
        let providersForDrop = selection.map { NSItemProvider(object: $0 as NSURL) }
        let dropped = await PDFDropDelegate.urls(from: providersForDrop)
        try #require(dropped == selection)
        controller.addFiles(dropped, to: destination, app: app, slot: destination == .lecture ? 3 : nil)
        let batch = try #require(controller.uploadBatch)
        let ids = batch.items.map(\.id)
        #expect(batch.items.map(\.url) == urls)
        #expect(controller.readingID == ids.first)
        #expect(box.rows.map(\.id) == (destination == .other ? ids : []))
        #expect(box.rows.filter(\.reading).count == (destination == .other ? 1 : 0))
        let task = try #require(controller.fileTask)
        defer { task.cancel() }
        for i in urls.indices {
            for _ in 0..<1000 where await gate.started < i + 1 { try await Task.sleep(for: .milliseconds(5)) }
            try #require(await gate.started == i + 1)
            #expect(controller.readingID == ids[i])
            #expect(controller.uploadBatch?.pending.map(\.id) == Array(ids.dropFirst(i)))
            #expect(app.selection == .module(module.id))
            if destination == .lecture {
                #expect(box.rows.isEmpty)
                #expect(batch.items.compactMap(\.slot) == [3, 4, 5])
                #expect(app.lectureRows(in: module.id).map(\.id) == Array(ids.prefix(i + 1)))
            } else {
                #expect(box.rows.map(\.id) == ids)
                #expect(box.rows.filter(\.reading).map(\.id) == [ids[i]])
                #expect(box.rows.compactMap(\.file).map(\.id) == Array(ids.prefix(i)))
                #expect(box.rows.dropFirst(i + 1).allSatisfy { $0.detail == "Queued" })
            }
            if i == 2 && destination == .other { task.cancel() }
            else { await gate.allow(i + 1) }
        }
        await gate.allow(100)
        await task.value
        #expect(controller.readingID == nil && controller.uploadBatch == nil && !controller.working)
        let saved = try await store.workspace(module.id)
        if destination == .other {
            #expect(saved.files.map(\.id) == Array(ids.prefix(2)))
            #expect(box.rows.map(\.id) == Array(ids.prefix(2)))
            #expect(controller.practiceError?.contains("stopped") == true)
        } else {
            #expect(try await store.loadModule(moduleID: module.id).lectureIDs == ids)
            #expect(controller.lectureUploadError == nil)
        }
    }
}
