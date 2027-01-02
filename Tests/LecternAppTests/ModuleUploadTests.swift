import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import LecternApp
@testable import LecternCore

/// Pause each file's AI work independently of the filesystem and SwiftUI run loop.
private actor UploadGate: AIProvider {
    nonisolated let backend: AIBackend
    init(_ backend: AIBackend) { self.backend = backend }
    private var allowed = 0
    private(set) var started = 0
    func allow(_ count: Int) { allowed = count }

    private func waitForFile() async throws {
        started += 1
        while started > allowed { try await Task.sleep(for: .milliseconds(5)) }
    }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let schema = request.outputSchemaOverride ?? ""
        if schema.contains("\"guidance\"") {
            if request.prompt.contains("Check this Lecture") { try await waitForFile() }
            return AIResponse(content: #"{"notes":[],"guidance":"Background."}"#)
        }
        if schema.contains("\"support\"") { return AIResponse(content: #"{"topics":[],"parts":[]}"#) }
        if schema.contains("\"skills\"") {
            return AIResponse(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[1]}]}"#)
        }
        try await waitForFile()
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
        for _ in 0..<1000 where await gate.started == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let batch = try #require(controller.uploadBatch)
        let ids = batch.items.map(\.id)
        #expect(batch.items.map(\.name) == urls.map { $0.deletingPathExtension().lastPathComponent })
        #expect(batch.leftOut.count == 1)
        #expect(!controller.working)
        for url in urls { try FileManager.default.removeItem(at: url) }
        #expect(controller.readingID == ids.first)
        #expect(box.rows.map(\.id) == (destination == .other ? ids : []))
        #expect(box.rows.filter(\.reading).count == (destination == .other ? 1 : 0))
        for i in urls.indices {
            for _ in 0..<1000 where await gate.started < i + 1 { try await Task.sleep(for: .milliseconds(5)) }
            try #require(await gate.started == i + 1)
            #expect(controller.readingID == ids[i])
            #expect(controller.uploadBatch?.pending.map(\.id) == Array(ids.dropFirst(i)))
            #expect(app.selection == .module(module.id))
            if destination == .lecture {
                #expect(box.rows.isEmpty)
                #expect(batch.items.compactMap(\.slot) == [3, 4, 5])
                #expect(app.lectureRows(in: module.id).map(\.id) == ids)
            } else {
                #expect(box.rows.map(\.id) == ids)
                #expect(box.rows.filter(\.reading).map(\.id) == [ids[i]])
                #expect(box.rows.compactMap(\.file).map(\.id) == Array(ids.prefix(i)))
                #expect(box.rows.dropFirst(i + 1).allSatisfy { $0.detail == "Queued" })
            }
            if i == 2 && destination == .other {
                app.imports.pause(module.id)
                for _ in 0..<1000 where app.imports.running != nil { try await Task.sleep(for: .milliseconds(5)) }
                let paused = try await store.workspace(module.id)
                #expect(paused.batch?.pause == .manual)
                #expect(paused.files.map(\.id) == Array(ids.prefix(2)))
                #expect(box.rows.map(\.id) == ids)
                app.imports.resume(module.id)
            }
            await gate.allow(i + 1)
        }
        await gate.allow(100)
        for _ in 0..<1500 where controller.uploadBatch?.phase != .finished { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.readingID == nil && controller.uploadBatch?.phase == .finished && !controller.working)
        let saved = try await store.workspace(module.id)
        #expect(saved.conversation.fileReceipts?.count == 1)
        if destination == .other {
            #expect(saved.files.map(\.id) == ids)
            #expect(box.rows.map(\.id) == ids)
            #expect(controller.practiceError == nil)
        } else {
            #expect(try await store.loadModule(moduleID: module.id).lectureIDs == ids)
            #expect(controller.lectureUploadError == nil)
        }
    }
}

extension ModuleUploadTests {
    @Test func dropReadsFileURLRepresentationsAndIgnoresWebURLs() async throws {
        let root = FileManager.default.temporaryDirectory
        let paths = [root.appendingPathComponent("Week 10.pdf"), root.appendingPathComponent("Week 2.pdf"),
                     root.appendingPathComponent("Old exams", isDirectory: true)]
        let providers = paths.map { url in
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
                completion(url.dataRepresentation, nil)
                return nil
            }
            return provider
        }
        let web = try #require(URL(string: "https://example.invalid/lecture.pdf"))
        let result = await PDFDropDelegate.urls(from: providers + [NSItemProvider(object: web as NSURL)])
        #expect(result == paths)
    }

    @Test func folderRoutesGroupsAndLeavesOutAdminUntilChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        for path in ["Lectures/10.pdf", "Lectures/2.pdf", "Lectures/info.txt", "Old exams/2024/Exam.pdf", "Admin/Syllabus.pdf"] {
            let url = root.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let flat = try await FolderPlan.scan([root.appendingPathComponent("Lectures")], destination: .lecture, slot: 4)
        #expect(!flat.asks && flat.uploads.count == 3)
        var plan = try await FolderPlan.scan([root], destination: .automatic, slot: nil)
        #expect(plan.asks)
        #expect(plan.groups.map(\.name) == ["Admin", "Lectures", "Old exams"])
        #expect(plan.groups[1].sample == "2 to 10")
        #expect(plan.rejected.count == 1)
        #expect(plan.uploads.filter { $0.destination == .lecture }.map(\.name) == ["2", "10"])
        #expect(plan.uploads.filter { $0.destination == .other }.map(\.name) == ["Exam"])
        plan.groups[0].choice = .other
        #expect(plan.uploads.filter { $0.destination == .other }.map(\.name) == ["Syllabus", "Exam"])
    }
}
