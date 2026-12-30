import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct FileConversionTests {
    private struct Fixture {
        let root: URL
        let store: LibraryStore
        let module: Module
        let pdf: Data
        let file: PracticeFile
        init() async throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
            try await store.initializeEmptyLibrary()
            module = try await store.createModule(name: "Conversion")
            let document = PDFDocument()
            document.insert(PDFPage(), at: 0)
            pdf = try #require(document.dataRepresentation())
            file = PracticeFile(name: "Original exam", kind: .exam,
                questions: [.init(page: 1, text: "Calculate profit", type: "Calculation")], pageCount: 1, digest: PromptBuilder.hash(pdf))
            _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func changingTypeRoundTripsOriginalLectureAndPracticeIndex() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let lecture = try await f.store.convertToLecture(moduleID: f.module.id, file: f.file)
        #expect(try await f.store.workspace(f.module.id).files.isEmpty)
        _ = try await f.store.transaction(moduleID: f.module.id, lectureID: lecture.id) { lecture in
            lecture.slides[0].note = "My annotation"
            lecture.currentChat.messages = [ChatMessage(role: .user, text: "Keep this chat")]
        }
        let changed = try await f.store.convertToOther(moduleID: f.module.id, lectureID: lecture.id, file: f.file)
        #expect(changed.files == [f.file])
        #expect(try await f.store.loadLecture(moduleID: f.module.id, lectureID: lecture.id).isArchived)
        let restored = try await f.store.convertToLecture(moduleID: f.module.id, file: f.file)
        #expect(restored.id == lecture.id)
        #expect(restored.slides[0].note == "My annotation")
        #expect(restored.currentChat.messages.first?.text == "Keep this chat")
        #expect(try Data(contentsOf: f.store.sourceURL(moduleID: f.module.id, lectureID: lecture.id)) == f.pdf)
        #expect(try await f.store.loadModule(moduleID: f.module.id).lectureIDs == [lecture.id])
    }

    @Test func cardsBlockConversionAndUploadUndoWithoutPartialMutation() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let lecture = try await f.store.convertToLecture(moduleID: f.module.id, file: f.file)
        _ = try await f.store.transaction(moduleID: f.module.id, lectureID: lecture.id) { lecture in
            lecture.cards = [Card(front: "Saved card", back: "Keep me")]
        }
        await #expect(throws: LibraryError.self) {
            try await f.store.convertToOther(moduleID: f.module.id, lectureID: lecture.id, file: f.file)
        }
        await #expect(throws: LibraryError.self) {
            try await f.store.undoUploadedFiles(moduleID: f.module.id, files: [f.file.id], lectures: [lecture.id])
        }
        #expect(try await f.store.loadLecture(moduleID: f.module.id, lectureID: lecture.id).cards.count == 1)
        #expect(try await f.store.loadLecture(moduleID: f.module.id, lectureID: lecture.id).isArchived == false)
    }

    @Test func undoRetiresDerivedMapSourcesAndPreservesLectureAnnotations() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let lecture = try await f.store.convertToLecture(moduleID: f.module.id, file: f.file)
        _ = try await f.store.transaction(moduleID: f.module.id, lectureID: lecture.id) { lecture in
            lecture.slides[0].note = "Preserved after Undo"
        }
        _ = try await f.store.changeWorkspace(f.module.id) { workspace, _ in
            var map = TopicMap()
            map.readings[lecture.id] = .init(digest: f.file.digest, skills: [])
            map.contents.topics = [.init(title: "Derived", parts: [.init(title: "Only this lecture", sources: [.init(lectureID: lecture.id, page: 1)])])]
            map.previous = map.contents
            workspace.map = map
        }
        let undone = try await f.store.undoUploadedFiles(moduleID: f.module.id, files: [], lectures: [lecture.id])
        #expect(undone.map?.readings[lecture.id] == nil)
        #expect(undone.map?.topics.isEmpty == true)
        #expect(undone.map?.canUndo == false)
        let archived = try await f.store.loadLecture(moduleID: f.module.id, lectureID: lecture.id)
        #expect(archived.isArchived)
        #expect(archived.slides[0].note == "Preserved after Undo")
    }

    @Test func uploadUndoFinalizerSharesTransactionAndRetainsRecoveryData() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let before = try await f.store.workspace(f.module.id)
        await #expect(throws: LectureError.self) {
            try await f.store.undoUploadedFiles(moduleID: f.module.id, files: [f.file.id], lectures: [], finalize: { _, _ in
                throw LectureError.staleSnapshot
            })
        }
        #expect(try await f.store.workspace(f.module.id) == before)
        let undone = try await f.store.undoUploadedFiles(moduleID: f.module.id, files: [f.file.id], lectures: [])
        #expect(undone.files.isEmpty)
        #expect(undone.undoneUploadFiles?[f.file.id] == f.file)
        #expect(try await f.store.practicePDF(moduleID: f.module.id, file: f.file) == f.pdf)
        var fresh = f.file
        fresh.id = UUID()
        let imported = try await f.store.addPractice([(fresh, f.pdf)], moduleID: f.module.id)
        #expect(imported.files == [fresh])
    }
}
