import Foundation
import Testing
@testable import LecternApp
import LecternCore

@MainActor
struct ModuleLectureCardCountTests {
    @Test func moduleRowsDisplayApprovedCardsOrFallBackToExistingCards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-module-cards-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(Module(name: "History", plannedLectureCount: 5))
        let draft = Card(front: "Draft", back: "Answer")
        let replaced = Card(front: "Original", back: "Answer", verdict: .good, supersededBy: [draft.id])
        let approved = Card(front: "Approved", back: "Answer", verdict: .good)
        let secondApproved = Card(front: "Also approved", back: "Answer", verdict: .good)
        let generationID = UUID()
        let generatedDraft = Card(front: "Generated draft", back: "Answer", origin: .generated(jobID: generationID))
        let manualApproved = Card(front: "Manual approved", back: "Answer", verdict: .good)
        var scoped = Lecture(moduleID: module.id, name: "Selected set", cards: [manualApproved, generatedDraft])
        scoped.viewPreferences.reviewCardScope = .generation(generationID)
        let lectures = [
            Lecture(moduleID: module.id, name: "Empty"),
            Lecture(moduleID: module.id, name: "Drafts", cards: [draft, replaced]),
            Lecture(moduleID: module.id, name: "Mixed", cards: [approved, secondApproved,
                                                               Card(front: "Pending", back: "Answer")]),
            scoped
        ]
        for (index, lecture) in lectures.enumerated() {
            _ = try await store.createLecture(lecture, slot: index + 1)
        }

        let app = AppModel(store: store)
        app.selection = .module(module.id)
        try await app.reloadNow()

        let rows = app.lectureRows(in: module.id)
        #expect(rows.map(Format.moduleLectureCardCount) == ["0 cards", "1 card", "2 approved cards", "2 cards"])
        #expect(rows.first { $0.id == lectures[1].id }?.progress.status == .toReview)
        let slots = try #require(app.dashboard?.modules.first { $0.id == module.id }?.slots)
        #expect(slots.map(\.lectureID) == lectures.map { Optional($0.id) } + [nil])
        #expect(slots.last?.status == .notImported)

        _ = try await store.updateLecture(moduleID: module.id, lectureID: lectures[1].id) { lecture in
            try LectureReducer.reduce(&lecture, action: .setVerdict(cardID: draft.id, .good))
        }
        try await app.reloadNow()
        let updatedRow = try #require(app.lectureRows(in: module.id).first { $0.id == lectures[1].id })
        #expect(Format.moduleLectureCardCount(updatedRow) == "1 approved card")
    }
}
