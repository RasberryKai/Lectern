import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import LecternApp
@testable import LecternCore

private actor PracticeGate: AIProvider {
    nonisolated let backend: AIBackend
    init(_ backend: AIBackend) { self.backend = backend }
    private var allowed = 1
    func allow(_ count: Int) { allowed = count }
    private(set) var calls = 0
    private(set) var active = 0
    private(set) var peak = 0
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.outputSchemaOverride?.contains("missingQuestions") == true {
            return AIResponse(content: #"{"missingQuestions":false,"checks":[]}"#)
        }
        calls += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        while calls > allowed { try await Task.sleep(for: .milliseconds(5)) }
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
        await provider.allow(4)
        for _ in 0..<1000 where await provider.calls < 5 { try await Task.sleep(for: .milliseconds(5)) }
        let prefix = a.workspace.files
        try #require(prefix.count == 4)
        a.stopPractice()
        for _ in 0..<1000 where a.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.practiceBatch == nil && a.workspace.files == prefix)
        #expect(a.practiceError?.contains("Stopped") == true)
        #expect(await provider.calls == 5)
        let box = PracticeMaterialBox(moduleID: first, controller: a, archived: false)
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        a.importPractice(urls, app: app)
        #expect(box.rows.map(\.name) == names)
        for _ in 0..<1000 where await provider.calls < 6 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.practiceBatch?.skipped == 4 && a.practiceBatch?.saved == 0)
        #expect(box.rows.map(\.name) == names)
        #expect(box.rows.prefix(4).compactMap(\.file) == prefix)
        #expect(box.rows.filter { $0.started != nil }.map(\.name) == [names[4]])
        await provider.allow(12)
        for _ in 0..<1000 where a.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(a.workspace.files.count == 11 && a.practiceError == nil)
        #expect(box.rows.map(\.name) == names)
        let reopened = try await LibraryStore(rootURL: root).workspace(first)
        #expect(reopened.files.map(\.name) == names)
        #expect(Array(reopened.files.prefix(4)) == prefix)
        #expect(await provider.calls == 12)
        #expect(await provider.peak == 1)
    }

    @Test func selectionRowsBecomeSavedInPlaceAndKeepTheirOrderOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Synthetic").id
        let urls = try (0...3).map { i in
            let folder = root.appendingPathComponent(String(i))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Sheet.pdf")
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 400 + i, height: 600), for: .mediaBox)
            pdf.insert(page, at: 0)
            try #require(pdf.write(to: url))
            return url
        }
        let providers = AIBackend.allCases.map(PracticeGate.init)
        let app = AppModel(store: store, fixtureProviders: providers)
        try await app.reloadNow()
        let provider = try #require(providers.first { $0.backend == app.settings.backend })
        let controller = app.topics(id)
        let box = PracticeMaterialBox(moduleID: id, controller: controller, archived: false)
        controller.importPractice([urls[0]], app: app)
        for _ in 0..<1000 where controller.working { try await Task.sleep(for: .milliseconds(5)) }
        let existing = try #require(box.rows.first?.id)
        controller.importPractice([urls[3], urls[1], urls[2], urls[1]], app: app)
        let ids = box.rows.map(\.id)
        try #require(ids.count == 5 && Set(ids).count == 5 && ids.last == existing)
        for index in 0..<3 {
            for _ in 0..<1000 where await provider.calls < index + 2 { try await Task.sleep(for: .milliseconds(5)) }
            let rows = box.rows
            #expect(rows.map(\.id) == ids)
            #expect(rows.filter { $0.started != nil }.map(\.id) == [ids[index]])
            #expect(rows.prefix(index).allSatisfy { $0.file != nil && $0.detail == "Exercises, 0 tasks · Practice ready" })
            #expect(rows[index + 1].detail == "Queued")
            let preview = PracticePDFWindow(controller: controller, selection: existing)
            #expect(preview.neighbor(-1) == (index == 0 ? nil : ids[index - 1]))
            #expect(preview.neighbor(1) == nil)
            await provider.allow(index + 2)
        }
        for _ in 0..<1000 where controller.working { try await Task.sleep(for: .milliseconds(5)) }
        let expected = Array(ids.prefix(3)) + [existing]
        #expect(box.rows.map(\.id) == expected)
        #expect(try await LibraryStore(rootURL: root).workspace(id).files.map(\.id) == expected)
        #expect(await provider.calls == 4)
        for (index, row) in box.rows.enumerated() {
            let preview = PracticePDFWindow(controller: controller, selection: row.id)
            #expect(preview.neighbor(-1) == (index == 0 ? nil : expected[index - 1]))
            #expect(preview.neighbor(1) == (index == 3 ? nil : expected[index + 1]))
        }
        let file = try #require(box.rows.first?.file)
        let source = PracticeDocument(store: store, moduleID: id, file: file)
        let document = try #require(try await source.load())
        let view = MapPDFPage(page: 1, fullPDF: true) { document }.makePDFView()
        #expect(view.displayMode == .singlePageContinuous)
        #expect(view.document?.page(at: 0)?.bounds(for: .mediaBox).width == 403)
        let preview = PracticePDFWindow(controller: controller, selection: file.id)
        for scheme in [ColorScheme.light, .dark] {
            let list = NSHostingView(rootView: box.environment(app).environment(\.colorScheme, scheme).frame(width: 316))
            #expect(list.fittingSize.height > 100)
            let sheet = NSHostingView(rootView: preview.environment(app).environment(\.colorScheme, scheme))
            #expect(sheet.fittingSize.width >= 480)
        }
        controller.workspace = try await store.setPracticeKind(nil, moduleID: id, fileID: file.id)
        #expect(preview.index == nil && preview.neighbor(1) == nil)
        await #expect(throws: LibraryError.self) { _ = try await source.load() }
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
