import Foundation
import Testing
@testable import LecternCore

@MainActor @Suite struct ResponsivenessTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-review-\(UUID())")
        let store: LibraryStore
        let module: Module
        let lecture: Lecture

        init(cardCount: Int = 1) async throws {
            store = LibraryStore(rootURL: root)
            module = try await store.createModule(name: "Fixture module")
            let cards = (1...cardCount).map { Card(front: "Question \($0)", back: "Answer \($0)") }
            lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Fixture lecture", cards: cards))
        }

        @MainActor func session() -> LectureSession {
            LectureSession(lecture: lecture, store: store, runner: JobRunner(store: store, providers: [])) {
                try await Task.sleep(for: .seconds(60))
            }
        }

        func load() async throws -> Lecture {
            try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func warmRowsDetectExternalWriteAndRetainSlotOrder() async throws {
        let f = try await Fixture()
        defer { f.cleanUp() }
        let other = LibraryStore(rootURL: f.root)
        let second = try await other.createLecture(Lecture(moduleID: f.module.id, name: "Second"), slot: 4)
        let initial = try await f.store.libraryRows()
        let cached = try await f.store.libraryRows()
        #expect(initial == cached)
        _ = try await other.updateLecture(moduleID: f.module.id, lectureID: second.id) { $0.name = "Renamed" }
        let updated = try await f.store.libraryRows()
        #expect(updated.rowsByModule[f.module.id]?.map(\.name) == ["Fixture lecture", "Renamed"])
        #expect(updated.dashboard.modules.first?.slots.map(\.lectureID) == [f.lecture.id, nil, nil, second.id])
        #expect(await f.store.libraryRowCache.decodes == 3)
    }

    @Test func invalidApprovalKeepsDraftAndWritesNothing() async throws {
        let f = try await Fixture()
        defer { f.cleanUp() }
        let session = f.session()
        let card = f.lecture.cards[0]
        session.stageCardEdit(cardID: card.id, front: "", back: card.back, sourcePages: [])
        #expect(throws: LectureError.invalidApproval(card.id)) {
            try session.prepareReviewVerdict(cardID: card.id, verdict: .good)
        }
        #expect(session.pendingCardEdit(cardID: card.id)?.front == "")
        #expect(try await f.load().cards[0].front == card.front)
        #expect(try await f.load().cards[0].currentRevisionID == card.currentRevisionID)
        session.discardPendingCardEdit(cardID: card.id)
        try await session.closeAndFlush()
    }

    @Test func tenMixedVerdictsAndGuardedUndoSurviveReload() async throws {
        let f = try await Fixture(cardCount: 10)
        defer { f.cleanUp() }
        let session = f.session()
        let cards = f.lecture.cards
        session.stageCardEdit(cardID: cards[0].id, front: "Revised question", back: cards[0].back, sourcePages: [])
        let commands = try cards.enumerated().map { index, card in
            let prepared = try session.prepareReviewVerdict(cardID: card.id, verdict: index.isMultiple(of: 2) ? .good : .bad)
            return try #require(prepared)
        }
        for command in commands { try await session.commitReviewVerdict(command) }
        try await session.undo(reviewOperationID: try #require(commands.last).id)
        try await session.closeAndFlush()
        let reopened = try await f.load()
        #expect(reopened.cards.map(\.verdict) == [.good, .bad, .good, .bad, .good, .bad, .good, .bad, .good, .unreviewed])
        #expect(reopened.cards[0].front == "Revised question")
        #expect(reopened.cards[0].history.count == 2)
    }

    @Test func scopedVerdictIgnoresBrokenSiblingAndRespectsModuleArchive() async throws {
        let f = try await Fixture()
        defer { f.cleanUp() }
        let sibling = try await f.store.createLecture(Lecture(moduleID: f.module.id, name: "Sibling"))
        let path = f.store.sourceURL(moduleID: f.module.id, lectureID: sibling.id).deletingLastPathComponent()
            .appendingPathComponent("lecture.json")
        let healthy = try Data(contentsOf: path)
        try Data("invalid JSON".utf8).write(to: path, options: .atomic)
        let session = f.session()
        try await session.setReviewVerdict(cardID: f.lecture.cards[0].id, verdict: .good)
        #expect(try await f.load().cards[0].verdict == .good)
        try healthy.write(to: path, options: .atomic)
        _ = try await f.store.setModuleArchived(moduleID: f.module.id, archived: true)
        await #expect(throws: (any Error).self) {
            try await session.setReviewVerdict(cardID: f.lecture.cards[0].id, verdict: .bad)
        }
        #expect(try await f.load().cards[0].verdict == .good)
    }

    @Test func conflictingDraftDoesNotOverwriteExternalChangeOrUndoAnOlderVerdict() async throws {
        let f = try await Fixture(cardCount: 2)
        defer { f.cleanUp() }
        let session = f.session()
        let cards = f.lecture.cards
        try await session.setReviewVerdict(cardID: cards[0].id, verdict: .bad)
        session.stageCardEdit(cardID: cards[1].id, front: "Unsaved local draft", back: cards[1].back, sourcePages: [])
        let prepared = try session.prepareReviewVerdict(cardID: cards[1].id, verdict: .good)
        let command = try #require(prepared)
        let external = LibraryStore(rootURL: f.root)
        _ = try await external.updateLecture(moduleID: f.module.id, lectureID: f.lecture.id) {
            try LectureReducer.reduce(&$0, action: .commitEdit(cardID: cards[1].id, front: "Externally saved",
                                                              back: cards[1].back, sourcePages: []))
        }
        await #expect(throws: LectureError.staleSnapshot) { try await session.commitReviewVerdict(command) }
        await #expect(throws: LectureError.staleSnapshot) { try await session.undo(reviewOperationID: command.id) }
        await #expect(throws: LectureError.staleSnapshot) { try await session.closeAndFlush() }
        let reopened = try await f.load()
        #expect(reopened.cards[0].verdict == .bad)
        #expect(reopened.cards[1].front == "Externally saved")
        #expect(session.pendingCardEdit(cardID: cards[1].id)?.front == "Unsaved local draft")
        session.discardPendingCardEdit(cardID: cards[1].id)
        try await session.closeAndFlush()
    }

    @Test func failedWriteLeavesDraftAvailableForRetry() async throws {
        let f = try await Fixture()
        defer { f.cleanUp() }
        let session = f.session()
        let card = f.lecture.cards[0]
        session.stageCardEdit(cardID: card.id, front: "Retain this draft", back: card.back, sourcePages: [])
        let backupPath = f.store.sourceURL(moduleID: f.module.id, lectureID: f.lecture.id).deletingLastPathComponent()
            .appendingPathComponent("lecture.json.bak")
        try FileManager.default.createDirectory(at: backupPath, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await session.setReviewVerdict(cardID: card.id, verdict: .good) }
        #expect(try await f.load().cards[0].verdict == .unreviewed)
        #expect(session.pendingCardEdit(cardID: card.id)?.front == "Retain this draft")
        try FileManager.default.removeItem(at: backupPath)
        try await session.setReviewVerdict(cardID: card.id, verdict: .good)
        #expect(try await f.load().cards[0].front == "Retain this draft")
        #expect(try await f.load().cards[0].verdict == .good)
        try await session.closeAndFlush()
    }
}
