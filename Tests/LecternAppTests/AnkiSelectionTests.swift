import Foundation
import Testing
import LecternCore
@testable import LecternApp

@MainActor
struct AnkiSelectionTests {
    @Test func exportingImmediatelyAfterSelectingDraftOnlySetDoesNotFallBackToAllCards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "History")
        let generation = UUID()
        let draft = Card(front: "Draft", back: "Answer", origin: .generated(jobID: generation))
        let approved = Card(front: "Approved", back: "Answer", verdict: .good)
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Intro", cards: [draft, approved]))
        let app = AppModel(store: store)
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let ref = LectureRef(moduleID: module.id, lectureID: lecture.id)
        let window = LectureWindowModel(ref: ref, session: session, app: app)
        app.register(window)
        defer { app.unregister(window) }
        let output = root.appendingPathComponent("History.apkg")
        window.setReviewScope(.generation(generation))
        await #expect(throws: LibraryError.self) {
            try await app.exportAnkiPackage(moduleID: module.id, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try await store.studyCatalog().decks.first?.approvedCards.isEmpty == true)

        window.setReviewScope(.all)
        try await app.exportAnkiPackage(moduleID: module.id, to: output)
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(try await store.studyCatalog().decks.first?.approvedCards.map(\.id) == [approved.id])
    }
}
