import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct StudySessionTimerTests {
    @Test func timerPauseAndPerSessionToggleAreIndependent() async throws {
        let (session, root) = try await makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let timer = try #require(session.timerSnapshot)
        #expect(timer.isEnabled)
        #expect(timer.totalSeconds >= 60)
        #expect(timer.totalSeconds.isMultiple(of: 60))

        session.setTimerPopoverPresented(true)
        #expect(session.timerSnapshot?.isPopoverPresented == true)
        #expect(session.timerSnapshot?.isPaused == true)
        session.setTimerPopoverPresented(false)
        #expect(session.timerSnapshot?.isPaused == false)

        session.pauseTimer()
        #expect(session.timerSnapshot?.isManuallyPaused == true)
        session.resumeTimer()
        #expect(session.timerSnapshot?.isManuallyPaused == false)

        session.setTimerEnabledForSession(false)
        #expect(session.timerSnapshot?.isEnabled == false)
        session.setTimerEnabledForSession(true)
        #expect(session.timerSnapshot?.isEnabled == true)
    }

    @Test func skippedAttemptKeepsItsPlannedWorkUntilItIsGraded() async throws {
        let (session, root) = try await makeSession(cardCount: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let skippedID = try #require(session.current?.id)
        let before = try #require(session.timerSnapshot)
        #expect(before.remainingPlannedCount == before.plan.newCount + before.plan.reviewCount)

        await session.skip()

        let after = try #require(session.timerSnapshot)
        #expect(after.completedPlannedCount == 0)
        #expect(after.remainingPlannedCount == before.remainingPlannedCount)
        #expect(session.current?.id != skippedID)
    }

    private func makeSession(cardCount: Int = 2) async throws -> (StudySessionModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Timer fixture")
        let cards = (1...cardCount).map { Card(front: "Question \($0)", back: "Answer \($0)", verdict: .good) }
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "Timer lecture", cards: cards))
        let app = AppModel(store: store)
        var options = StudySessionOptions()
        options.spaceRelatedCards = false
        await app.startStudy(scope: .module(module.id), options: options)
        return (try #require(app.studySession), root)
    }
}
