import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct BatchIntakeTests {
    /// Distinct page widths make byte comparisons independent of PDFKit timestamps.
    private func pdf(_ number: Int, in root: URL, locked: Bool = false) throws -> URL {
        let url = root.appendingPathComponent("Lecture \(number).pdf")
        let pdf = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 300 + number, height: 400), for: .mediaBox)
        pdf.insert(page, at: 0)
        let options: [PDFDocumentWriteOption: Any] = locked ? [.ownerPasswordOption: "owner", .userPasswordOption: "reader"] : [:]
        try #require(pdf.write(to: url, withOptions: options))
        return url
    }

    @Test func validatesBeforeNumberingAndRetainsOnlyAcceptedOriginals() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        _ = try await f.store.createLecture(.init(moduleID: id, name: "Reserved"), slot: 6)
        let two = try pdf(2, in: f.root)
        let ten = try pdf(10, in: f.root)
        let locked = try pdf(1, in: f.root, locked: true)
        let broken = f.root.appendingPathComponent("Lecture 3.pdf")
        try Data("broken".utf8).write(to: broken)
        let text = f.root.appendingPathComponent("Lecture 4.txt")
        try Data("text".utf8).write(to: text)
        let copy = f.root.appendingPathComponent("Lecture 5.pdf")
        try FileManager.default.copyItem(at: two, to: copy)
        let inputs = [ten, text, copy, broken, locked, two].map { ModuleUpload($0, to: .lecture, slot: 5) }
        let batch = try await f.store.admit(inputs, moduleID: id)
        #expect(batch.items.map(\.id) == [inputs[5].id, inputs[0].id])
        #expect(batch.items.map(\.slot) == [5, 7])
        #expect(batch.leftOut.map(\.reason) == ["Needs a password", "Can’t be opened", "Not a PDF", "Already here as 05 Lecture 2"])
        let module = try await f.store.loadModule(moduleID: id)
        #expect(module.plannedLectureCount == 7)
        #expect(module.lectureSlots.count == 4)
        #expect(module.lectureSlots[inputs[5].id] == 5)
        #expect(module.lectureSlots[inputs[0].id] == 7)
        let saved = try await f.store.loadLecture(moduleID: id, lectureID: inputs[5].id)
        #expect(saved.sourceFilename == two.lastPathComponent)
        let original = try Data(contentsOf: two)
        try FileManager.default.removeItem(at: two)
        let reopened = LibraryStore(rootURL: f.store.rootURL)
        #expect(try await reopened.stagedData(batch.items[0], moduleID: id) == original)
        try await reopened.saveStagedLecture(batch.items[0], moduleID: id)
        #expect(try await reopened.loadModule(moduleID: id).lectureIDs == module.lectureIDs)
        let joined = try await reopened.admit([.init(ten, to: .other)], moduleID: id)
        #expect(joined.items == batch.items)
        #expect(joined.leftOut.last?.reason == "Already here as 07 Lecture 10")
    }

    @Test func originalsMayMoveBeforeSortingOrSavingPractice() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        let one = try pdf(1, in: f.root)
        let two = try pdf(2, in: f.root)
        let inputs = [ModuleUpload(one, to: .automatic), ModuleUpload(two, to: .other)]
        let original = try Data(contentsOf: one)
        let other = try Data(contentsOf: two)
        let batch = try await f.store.admit(inputs, moduleID: id)
        #expect(batch.items.allSatisfy { $0.slot == nil })
        #expect(try await f.store.loadModule(moduleID: id).lectureIDs == [f.lecture.id])
        let repeated = try await f.store.admit([.init(two, to: .lecture)], moduleID: id)
        #expect(repeated.leftOut.last?.reason == "Already here as Lecture 2")
        #expect(repeated.items == batch.items)
        try FileManager.default.removeItem(at: one)
        try FileManager.default.removeItem(at: two)
        let reopened = LibraryStore(rootURL: f.store.rootURL)
        let first = batch.items[0], second = batch.items[1]
        #expect(try await reopened.stagedData(first, moduleID: id) == original)
        #expect(try await reopened.stagedData(second, moduleID: id) == other)
        let file = PracticeFile(id: second.id, name: second.name, kind: .exam, questions: [], pageCount: 1, digest: second.digest)
        for _ in 0..<2 {
            try await reopened.saveStagedLecture(first, moduleID: id)
            try await reopened.saveStagedPractice(file, moduleID: id, after: nil)
        }
        let recovered = try await reopened.workspace(id)
        #expect(recovered.batch?.items.first?.slot == 2)
        #expect(recovered.batch?.items.map(\.isLecture) == [true, false])
        #expect(recovered.files == [file])
        #expect(try await reopened.stagedData(first, moduleID: id) == original)
        #expect(try await reopened.practicePDF(moduleID: id, file: file) == other)
        #expect(try await reopened.loadModule(moduleID: id).lectureIDs == [f.lecture.id, first.id])
    }

    @Test func discardPreservesCompletedAndEditedLecturesWithoutRenumbering() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        _ = try await f.store.updateModuleSettings(moduleID: id, name: "Economics", plannedLectureCount: 6, examDate: nil)
        try await f.store.setEmptySlotStatus(.done, slotID: .init(moduleID: id, index: 3))
        let uploads = try (1...7).map { ModuleUpload(try pdf($0, in: f.root), to: $0 == 7 ? .other : .lecture) }
        let batch = try await f.store.admit(uploads, moduleID: id)
        let ids = batch.items.map(\.id)
        _ = try await f.store.updateLecture(moduleID: id, lectureID: ids[2]) {
            $0.cards.append(Card(sourcePages: [1], front: "Question", back: "Answer"))
        }
        _ = try await f.store.updateLecture(moduleID: id, lectureID: ids[3]) { $0.slides[0].note = "Keep this" }
        _ = try await f.store.updateLecture(moduleID: id, lectureID: ids[4]) { $0.slides[0].isSelected = false }
        try await f.store.changeWorkspace(id) { value, _ in
            value.batch?.items[0].stage = .done
            value.batch?.pause = .manual
        }
        try await f.store.removePending(Set(ids), moduleID: id)
        let reopened = LibraryStore(rootURL: f.store.rootURL)
        try await reopened.removePending(Set(ids), moduleID: id)
        let module = try await reopened.loadModule(moduleID: id)
        #expect(module.lectureIDs == [f.lecture.id, ids[0], ids[2], ids[3], ids[4]])
        #expect(module.lectureSlots[ids[4]] == 6)
        #expect(module.lectureSlots[ids[1]] == nil)
        #expect(module.slotStatusOverrides[3] == .done)
        #expect(!FileManager.default.fileExists(atPath: reopened.sourceURL(moduleID: id, lectureID: ids[1]).path))
        #expect(try await reopened.loadLecture(moduleID: id, lectureID: ids[2]).cards.count == 1)
        let updated = try #require(try await reopened.workspace(id).batch)
        #expect(updated.items.map(\.id) == [ids[0]])
        #expect(updated.removed == 3)
        #expect(updated.pause == nil)
        await #expect(throws: LibraryError.self) { try await reopened.stagedData(batch.items[6], moduleID: id) }
    }

    @Test(arguments: [ModuleUpload.Destination.lecture, .automatic, .other])
    func restartAfterSaveBeforeWorkerCheckpoint(_ destination: ModuleUpload.Destination) async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        let url = try pdf(12, in: f.root)
        let uploaded = try await f.store.admit([.init(url, to: destination)], moduleID: id)
        let item = try #require(uploaded.items.first)
        try FileManager.default.removeItem(at: url)
        switch destination {
        case .lecture: break
        case .automatic: try await f.store.saveStagedLecture(item, moduleID: id)
        case .other:
            let file = PracticeFile(id: item.id, name: item.name, kind: .exam, questions: [], pageCount: 1, digest: item.digest)
            try await f.store.saveStagedPractice(file, moduleID: id, after: nil)
        }

        // Recreate both objects before the worker records that indexing completed.
        let reopened = LibraryStore(rootURL: f.store.rootURL)
        let provider = FakeAIProvider(responses: [.init(content: #"{"notes":["No formula sheet"],"guidance":"Closed book."}"#)])
        let runner = JobRunner(store: reopened, providers: [provider])
        let interrupted = try #require(try await reopened.workspace(id).batch)
        #expect(interrupted.active?.stage == .index)
        try await runner.stepImport(interrupted, backend: .claudeCLI, model: "test") { _, _ in }
        #expect(await provider.requests.isEmpty)
        let saved = try #require(try await reopened.workspace(id).batch)
        #expect(saved.active?.stage == .guidance)
        try await runner.stepImport(saved, backend: .claudeCLI, model: "test") { _, _ in }
        #expect(await provider.requests.count == 1)
        let final = LibraryStore(rootURL: f.store.rootURL)
        let workspace = try await final.workspace(id)
        let module = try await final.loadModule(moduleID: id)
        #expect(workspace.batch?.completed.map(\.id) == [item.id])
        #expect(module.activeNotes.map(\.text) == ["No formula sheet"])
        #expect(workspace.files.map(\.id) == (destination == .other ? [item.id] : []))
        #expect(module.lectureIDs == (destination == .other ? [f.lecture.id] : [f.lecture.id, item.id]))
    }

    @Test func failedRemovalRollsBackQueuePracticeAndEveryLecture() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        let uploads = try (1...3).map { ModuleUpload(try pdf($0, in: f.root), to: $0 == 3 ? .other : .lecture) }
        let batch = try await f.store.admit(uploads, moduleID: id)
        let expected = try await f.store.loadModule(moduleID: id)
        do {
            let db = try LibrarySQLite(url: LibraryLayout.database(in: f.store.rootURL), access: .readWrite)
            try db.execute("CREATE TRIGGER reject_delete BEFORE DELETE ON lectures BEGIN SELECT RAISE(ABORT, 'fixture failure'); END")
        }
        await #expect(throws: (any Error).self) {
            try await f.store.removePending(Set(batch.items.map(\.id)), moduleID: id)
        }
        let reopened = LibraryStore(rootURL: f.store.rootURL)
        #expect(try await reopened.workspace(id).batch == batch)
        #expect(try await reopened.loadModule(moduleID: id) == expected)
        for (upload, item) in zip(uploads, batch.items) {
            let original = try Data(contentsOf: upload.url)
            #expect(try await reopened.stagedData(item, moduleID: id) == original)
        }
    }
}
