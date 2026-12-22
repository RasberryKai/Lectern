import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct ModuleWorkspaceTests {
    @Test func versionFourUpgradeIsRecoverableAndAtomic() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Financial Accounting")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let url = folder.appendingPathComponent("FS1.pdf")
        try #require(pdf.write(to: url))
        let card = Card(sourcePages: [1], front: "What is equity?", back: "Assets less liabilities", verdict: .good)
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "FS1", pageCount: 1, cards: [card]), sourceURL: url)
        let file = LibraryLayout.database(in: root)
        do {
            let db = try LibrarySQLite(url: file, access: .readWrite)
            try db.execute("DROP TABLE practice_pdfs; DROP TABLE module_workspace; PRAGMA user_version=4")
        }
        let before = try Data(contentsOf: file)
        let backup = try LibraryUpgradeBackup.save(root: root)
        #expect(try Data(contentsOf: backup) == before)
        #expect(throws: LibraryError.self) {
            try LibrarySQLite.upgradeStagedDatabase(in: root) { throw LibraryError.invalid("Injected failure") }
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(try await store.loadModule(moduleID: module.id).look.icon == .ledger)
        #expect(try await store.loadLecture(moduleID: module.id, lectureID: lecture.id).cards.first?.id == card.id)
        try LibrarySQLite.upgradeStagedDatabase(in: root)
        let restored = folder.appendingPathComponent("Recovery")
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: backup, to: LibraryLayout.database(in: restored))
        try LibrarySQLite.upgradeStagedDatabase(in: restored)
        let db = try LibrarySQLite(url: LibraryLayout.database(in: restored), access: .readOnly)
        try db.validateIntegrity()
        #expect(try db.lecture(moduleID: module.id, id: lecture.id).cards.first?.id == card.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backup.deletingLastPathComponent().path).count == 1)
    }

    @Test func practiceUsesScopedPDFAndAtomicBatches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let url = root.appendingPathComponent("Final.pdf")
        try #require(pdf.write(to: url))
        let provider = FakeAIProvider(responses: [.init(content: #"{"kind":"Exam","questions":[{"text":"Calculate profit","page":1,"type":"Calculation"}]}"#)])
        let runner = JobRunner(store: store, providers: [provider])
        let first = try await runner.importPractice([url, url], moduleID: module.id, backend: .claudeCLI, model: "opus")
        let file = try #require(first.files.first)
        #expect(first.files.count == 1 && file.kind == .exam)
        let bytes = try Data(contentsOf: url)
        #expect(await provider.requests.first?.pdf == bytes)
        #expect(try await store.practicePDF(moduleID: module.id, file: file) == bytes)
        let changed = try await store.setPracticeKind(.exercises, moduleID: module.id, fileID: file.id)
        #expect(changed.files.first?.kind == .exercises)
        _ = try await store.setPracticeKind(nil, moduleID: module.id, fileID: file.id)
        await #expect(throws: LibraryError.self) { try await store.addPractice([(file, bytes), (file, bytes)], moduleID: module.id) }
        #expect(try await store.workspace(module.id).files.isEmpty)
        await #expect(throws: LibraryError.self) { try await store.practicePDF(moduleID: module.id, file: file) }
    }
}
