import Foundation
import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

private actor PracticeGate: AIProvider {
    nonisolated let backend: AIBackend
    init(_ backend: AIBackend) { self.backend = backend }
    private(set) var calls = 0
    private(set) var active = 0
    private(set) var peak = 0
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        calls += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if calls == 2 { try await Task.sleep(for: .seconds(30)) }
        return AIResponse(content: #"{"kind":"Exercises","questions":[]}"#)
    }
}

@MainActor
struct PracticeBatchTests {
    @Test func reportsQueuedAndSavedFilesAndCancelsWithoutTakingAnotherSlot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let first = try await store.createModule(name: "First").id
        let second = try await store.createModule(name: "Second").id
        let urls = try (1...11).map { i in
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 600 + i, height: 480), for: .mediaBox)
            pdf.insert(page, at: 0)
            let url = root.appendingPathComponent("Assignment \(i).pdf")
            try #require(pdf.write(to: url))
            return url
        }
        let providers = AIBackend.allCases.map(PracticeGate.init)
        let app = AppModel(store: store, fixtureProviders: providers)
        try await app.reloadNow()
        let provider = try #require(providers.first { $0.backend == app.settings.backend })
        let a = app.topics(first), b = app.topics(second)
        a.importPractice(urls, app: app)
        for _ in 0..<1000 where await provider.calls < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let batch = try #require(a.practiceBatch)
        #expect(batch.done == 1 && batch.saved == 1 && batch.pending.count == 10)
        #expect(batch.readingSince != nil)
        #expect(batch.pending.indices.filter { batch.started(at: $0) != nil } == [1])
        var stopping = batch
        stopping.stopping = true
        #expect(stopping.pending.indices.allSatisfy { stopping.started(at: $0) == nil })
        #expect(batch.label(at: 1) == "Reading…" && batch.label(at: 2) == "Queued")
        #expect(a.workspace.files.count == 1 && app.topics(first) === a)
        #expect(try await LibraryStore(rootURL: root).workspace(first).files.count == 1)
        b.importPractice(urls, app: app)
        try await Task.sleep(for: .milliseconds(50))
        #expect(b.practiceBatch?.readingSince == nil)
        #expect(b.practiceBatch?.label(at: 0) == "Queued")
        #expect(await provider.calls == 2)
        b.stopPractice()
        for _ in 0..<1000 where b.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(b.practiceBatch == nil && b.workspace.files.isEmpty)
        a.stopPractice()
        for _ in 0..<1000 where a.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.practiceBatch == nil && a.workspace.files.count == 1)
        #expect(a.practiceError?.contains("Stopped") == true)
        #expect(await provider.calls == 2)
        a.importPractice(urls, app: app)
        for _ in 0..<1000 where a.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.workspace.files.count == 11 && a.practiceError == nil)
        #expect(await provider.calls == 12)
        #expect(await provider.peak == 1)
    }

    @Test func stoppingRelabelLeavesOriginalFileIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Synthetic").id
        let url = root.appendingPathComponent("Notes.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: url))
        let providers = AIBackend.allCases.map(PracticeGate.init)
        let app = AppModel(store: store, fixtureProviders: providers)
        try await app.reloadNow()
        let provider = try #require(providers.first { $0.backend == app.settings.backend })
        let controller = app.topics(id)
        controller.importPractice([url], app: app)
        for _ in 0..<1000 where controller.working { try await Task.sleep(for: .milliseconds(5)) }
        let file = try #require(controller.workspace.files.first)
        controller.changePractice(file, to: .other, app: app)
        for _ in 0..<1000 where await provider.calls < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.reclassifyingSince != nil)
        controller.stopPractice()
        for _ in 0..<1000 where controller.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.reclassifying == nil && controller.reclassifyingSince == nil)
        #expect(controller.practiceError?.contains("Stopped") == true)
        #expect(try await LibraryStore(rootURL: root).workspace(id).files == [file])
        #expect(await provider.calls == 2)
    }
}
