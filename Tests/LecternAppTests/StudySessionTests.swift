import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct StudySessionTests {
    @Test func undoSkipRestoresQueueWithoutUndoingPreviousGrade() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Study fixture")
        let cards = (1...3).map { Card(front: "Question \($0)", back: "Answer \($0)", verdict: .good) }
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "First lecture", cards: cards))
        let journal = store.moduleDirectory(module.id).appendingPathComponent("reviews.jsonl")
        let app = AppModel(store: store)
        var options = StudySessionOptions()
        options.spaceRelatedCards = false
        await app.startStudy(scope: .module(module.id), options: options)
        let session = try #require(app.studySession)

        #expect(session.current?.id == cards[0].id)
        await session.skip()
        #expect(session.current?.id == cards[1].id)
        #expect(session.canUndo)
        await session.undoLast()
        #expect(session.current?.id == cards[0].id)
        #expect(!session.revealed)
        #expect(!FileManager.default.fileExists(atPath: journal.path))

        session.reveal()
        await session.grade(.good)
        #expect(session.current?.id == cards[1].id)
        let savedGrade = try Data(contentsOf: journal)

        session.reveal()
        await session.skip()
        #expect(session.current?.id == cards[2].id)
        await session.undoLast()
        #expect(session.current?.id == cards[1].id)
        #expect(session.revealed)
        #expect(session.gradeCount == 1)
        #expect(try Data(contentsOf: journal) == savedGrade)

        await session.grade(.good)
        #expect(session.current?.id == cards[2].id)
        #expect(!session.canSkip)
        await session.skip()
        #expect(session.current?.id == cards[2].id)
        #expect(!session.revealed)
        await session.undoLast()
        #expect(session.current?.id == cards[1].id)
        #expect(session.revealed)
        #expect(session.gradeCount == 1)
        #expect(try Data(contentsOf: journal).split(separator: 0x0a).count == 3)

        await session.grade(.good)
        #expect(session.current?.id == cards[2].id)
        session.reveal()
        await session.grade(.good)
        #expect(session.status == .done)
        await session.undoLast()
        #expect(session.status == .studying)
        #expect(session.current?.id == cards[2].id)
        #expect(!session.canSkip)
        #expect(session.gradeCount == 2)
    }
}
