import Foundation
import LecternCore
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct StudySessionProgressTests {
    @Test(arguments: [StudyStop.complete, .minutes(1)])
    func repeatedMissesAndSkipLeaveProgressUnchangedUntilTheRetryIsCleared(stop: StudyStop) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let session = try await fixture.start(stop: stop)
        expectProgress(session, 0, of: 2)

        let first = try #require(session.current?.id)
        await grade(session, .again)
        #expect(session.current?.id != first)
        expectProgress(session, 0, of: 2)

        await session.skip()
        #expect(session.current?.id == first)
        expectProgress(session, 0, of: 2)
        await session.undoLast()
        #expect(session.current?.id != first)
        expectProgress(session, 0, of: 2)

        await grade(session, .good)
        expectProgress(session, 1, of: 2)
        #expect(session.current?.id == first)
        await grade(session, .again)
        #expect(session.againCount == 1)
        expectProgress(session, 1, of: 2)
        await session.undoLast()
        expectProgress(session, 1, of: 2)

        await grade(session, .good)
        #expect(session.status == .done)
        expectProgress(session, 2, of: 2)
        await session.undoLast()
        #expect(session.current?.id == first)
        expectProgress(session, 1, of: 2)
    }

    @Test
    func visibleSessionHeaderIsIdenticalWhenAMissQueuesARetry() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let session = try await fixture.start()
        let before = try renderHeader(of: session)

        await grade(session, .again)
        #expect(session.againCount == 1)
        expectProgress(session, 0, of: 2)
        let after = try renderHeader(of: session)

        #expect(before == after)
    }

    private func renderHeader(of session: StudySessionModel) throws -> Data {
        // Clip the Study view to its header while preserving the full window's layout proposal.
        let renderer = ImageRenderer(content: StudySessionView(session: session, isSettingsOpen: true)
            .frame(width: 1000, height: 640)
            .frame(height: 56, alignment: .top)
            .clipped()
            .environment(\.colorScheme, .light))
        let image = try #require(renderer.cgImage)
        #expect(image.height == 56)
        let pixels = try #require(image.dataProvider?.data)
        return pixels as Data
    }

    @Test
    func finalMissDisableAndUnavailableCardsCompleteQueueWork() async throws {
        let fixture = try await Fixture(retryAfterMiss: false)
        defer { fixture.remove() }
        let session = try await fixture.start()

        await grade(session, .again)
        #expect(session.againCount == 0)
        expectProgress(session, 1, of: 2)
        await session.disable()
        #expect(session.status == .done)
        expectProgress(session, 2, of: 2)
        await session.undoLast()
        expectProgress(session, 1, of: 2)

        let id = try #require(session.current?.id)
        _ = try await fixture.app.store.updateLecture(moduleID: fixture.moduleID, lectureID: fixture.lectureID) {
            $0.cards.removeAll { $0.id == id }
        }
        await session.refreshCurrentCard()
        #expect(session.status == .done)
        #expect(session.gradeCount == 1)
        expectProgress(session, 2, of: 2)
    }

    @Test
    func liveDueAdmissionGrowsTheTotalOnlyForNewCards() async throws {
        let fixture = try await Fixture(cardCount: 3)
        defer { fixture.remove() }
        let dueLater = try #require(try await fixture.app.store.studyCatalog().decks.first?.approvedCards.last)
        _ = try await fixture.app.store.gradeStudyCard(dueLater, rating: .again, eventID: UUID(), now: Date(),
                                                        answeringTime: 0, permitEarly: false, extraNewPerModule: 0)
        let session = try await fixture.start()
        expectProgress(session, 0, of: 2)

        await grade(session, .good)
        expectProgress(session, 1, of: 2)

        let later = fixture.app.studyNow.addingTimeInterval(120)
        let catalog = try await fixture.app.store.studyCatalog(now: later)
        session.admitDueCards(from: catalog, at: later)
        session.admitDueCards(from: catalog, at: later)
        expectProgress(session, 1, of: 3)

        let afterLearningStep = later.addingTimeInterval(600)
        session.admitDueCards(from: catalog, at: afterLearningStep)
        // The first card is due again, so it is pending but still represents the same card.
        expectProgress(session, 0, of: 3)
    }

    @Test
    func cardLimitStopsOnDistinctGradesAndPreservesOutstandingQueueWork() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let session = try await fixture.start(stop: .cards(1))

        await grade(session, .again)
        #expect(session.status == .limited)
        expectProgress(session, 0, of: 2)
        session.keepGoing()
        expectProgress(session, 0, of: 2)
        await grade(session, .good)
        expectProgress(session, 1, of: 2)
        await grade(session, .good)
        #expect(session.status == .done)
        expectProgress(session, 2, of: 2)
    }

    @Test
    func matchingCardIDsInDifferentLecturesCountSeparately() async throws {
        let fixture = try await Fixture(cardCount: 1)
        defer { fixture.remove() }
        let store = fixture.app.store
        let first = try await store.loadLecture(moduleID: fixture.moduleID, lectureID: fixture.lectureID)
        let otherModule = try await store.createModule(name: "Second module")
        _ = try await store.createLecture(Lecture(moduleID: otherModule.id, name: "Second lecture", cards: first.cards))
        await fixture.app.startStudy(scope: .all)
        let session = try #require(fixture.app.studySession)

        expectProgress(session, 0, of: 2)
        await grade(session, .good)
        expectProgress(session, 1, of: 2)
    }

    private func grade(_ session: StudySessionModel, _ rating: StudyRating) async {
        session.reveal()
        await session.grade(rating)
        #expect(session.error == nil)
    }

    private func expectProgress(_ session: StudySessionModel, _ completed: Int, of total: Int,
                                sourceLocation: SourceLocation = #_sourceLocation) {
        let progress = session.queueProgress
        #expect(progress.completed == completed, sourceLocation: sourceLocation)
        #expect(progress.total == total, sourceLocation: sourceLocation)
    }

    @MainActor
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("study-progress-\(UUID())")
        let app: AppModel
        let moduleID: UUID
        let lectureID: UUID

        init(cardCount: Int = 2, retryAfterMiss: Bool = true) async throws {
            let store = LibraryStore(rootURL: root)
            let module = try await store.createModule(name: "Progress fixture")
            var preferences = StudyPreferences()
            preferences.defaults.retryAfterMiss = retryAfterMiss
            try await store.saveStudyPreferences(preferences)
            let cards = (1...cardCount).map {
                Card(front: "Question \($0)", back: "Answer \($0)", verdict: .good)
            }
            let lecture = Lecture(moduleID: module.id, name: "Synthetic lecture", cards: cards)
            _ = try await store.createLecture(lecture)
            moduleID = module.id
            lectureID = lecture.id
            app = AppModel(store: store)
        }

        func start(stop: StudyStop = .complete) async throws -> StudySessionModel {
            var options = StudySessionOptions()
            options.stop = stop
            await app.startStudy(scope: .module(moduleID), options: options)
            return try #require(app.studySession)
        }

        func remove() {
            app.endStudy()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
