import AppKit
import LecternCore
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct CustomStudySettingsTests {
    @Test func everyStartUsesTheCustomSettingsAndARunningSessionKeepsThem() async throws {
        let f = try await Fixture(modules: 2)
        defer { f.remove() }
        let lectures = StudyScope.lectures(moduleID: f.modules[0], lectureIDs: [f.lectures[0]])
        f.set { $0.stop = .cards(2); $0.queueOrder = .mixed }
        for scope in [StudyScope.all, .module(f.modules[0]), lectures] {
            // The start waits for the save that is still running the first time round.
            await f.app.startStudy(scope: scope)
            let session = try #require(f.app.studySession)
            #expect(session.options.stop == .cards(2) && session.options.queueOrder == .mixed)
            #expect(session.custom.label == "Custom: 2 cards · Mixed")
        }

        await f.app.startStudy(scope: .module(f.modules[0]))
        let running = try #require(f.app.studySession)
        #expect(running.nextModule?.count == 2)
        f.app.resetCustomStudy()
        try await f.app.flushSettings()
        #expect(running.options.stop == .cards(2) && !running.custom.isEmpty)
        #expect(running.nextOptions.stop == .complete)
        #expect(running.nextModule?.count == 3)
        await f.app.startStudy(scope: .module(f.modules[1]))
        #expect(f.app.studySession?.options.stop == .complete)
        #expect(f.app.studySession?.custom.isEmpty == true)
    }

    @Test func aLiftedLimitIsNotShownAsCustom() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        f.set { $0.stop = .cards(2); $0.queueOrder = .mixed }
        try await f.app.flushSettings()
        var options = f.app.customStudyOptions
        options.stop = .complete
        await f.app.startStudy(scope: .all, options: options, limitNewInSession: 20)
        #expect(f.app.studySession?.options.stop == .complete)
        #expect(f.app.studySession?.custom.label == "Custom: Mixed")
    }

    @Test func quickEditsAllSaveAndExternalChangesAppearOnRefresh() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        f.set { $0.stop = .cards(25) }
        for _ in 1...3 {
            f.set { if case .cards(let count) = $0.stop { $0.stop = .cards(count + 1) } }
        }
        #expect(f.app.customStudy.stop == .cards(28))
        #expect(f.app.hasPendingSettings)
        try await f.app.flushSettings()
        #expect(!f.app.hasPendingSettings)
        let other = LibraryStore(rootURL: f.root)
        #expect(try await other.studyPreferences().activeCustom.stop == .cards(28))

        try await other.resetCustomStudyOptions()
        await f.app.refreshStudy()
        #expect(f.app.customStudy.isEmpty)
    }

    @Test func aPendingDefaultSurvivesACustomEdit() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        var draft = try await f.app.store.studyPreferences()
        draft.defaults.newCardLimit = 9
        f.app.studyPreferencesAutosave.schedule(draft)
        f.set { $0.queueOrder = .mixed }
        try await f.app.flushSettings()
        let saved = try await f.app.store.studyPreferences()
        #expect(saved.defaults.newCardLimit == 9)
        #expect(saved.activeCustom.queueOrder == .mixed)
    }

    @Test func aFailedSaveShowsAnErrorAndTheStoredSettings() async throws {
        let f = try await Fixture()
        defer { f.remove() }
        f.set { $0.queueOrder = .mixed }
        try await f.app.flushSettings()
        f.set { $0.stop = .cards(0) }
        await #expect(throws: LibraryError.self) { try await f.app.flushSettings() }
        #expect(f.app.customStudyError != nil)
        #expect(f.app.customStudy.label == "Custom: Mixed")

        // Study doesn't start with other settings than the ones just chosen.
        f.set { $0.stop = .cards(-1) }
        await f.app.startStudy(scope: .all)
        #expect(f.app.studySession == nil && f.app.errorMessage != nil)

        f.set { $0.stop = .cards(5) }
        #expect(f.app.customStudyError == nil)
        try await f.app.flushSettings()
        #expect(f.app.customStudy.stop == .cards(5))
    }

    @Test func progressCountsToTheCardLimitUntilItIsLifted() async throws {
        let f = try await Fixture(cards: 4)
        defer { f.remove() }
        f.set { $0.stop = .cards(2) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        #expect(session.progress == (0, 2))
        await grade(session, .again)
        #expect(session.progress == (1, 2))
        await session.undoLast()
        #expect(session.progress == (0, 2))
        await grade(session, .again)
        await grade(session, .good)
        #expect(session.status == .limited)
        #expect(session.progress == (2, 2))
        session.keepGoing()
        // Both cards stay done. The retry after the miss is one more piece of work.
        #expect(session.progress == (2, 5))
        for completed in 3...5 {
            await grade(session, .good)
            #expect(session.progress == (completed, 5))
        }
        #expect(session.status == .done)
    }

    /// Kai: "The progress bar shouldn't go down, just the max up."
    @Test(arguments: [1, 3]) func keepGoingKeepsTheDoneCount(misses: Int) async throws {
        let f = try await Fixture(cards: 57)
        defer { f.remove() }
        var preferences = try await f.app.store.studyPreferences()
        preferences.defaults.newCardLimit = 57
        try await f.app.store.saveStudyPreferences(preferences)
        await f.app.refreshStudy()
        f.set { $0.stop = .cards(4) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        for index in 0..<4 { await grade(session, index < misses ? .again : .good) }
        #expect(session.status == .limited && session.progress == (4, 4))
        session.keepGoing()
        #expect(session.progress == (4, 57 + misses))
        await session.skip()
        #expect(session.progress == (4, 57 + misses))
        await grade(session, .again)
        #expect(session.progress == (4, 57 + misses))
        await session.undoLast()
        await grade(session, .good)
        #expect(session.progress == (5, 57 + misses))
        await session.disable()
        #expect(session.progress == (6, 57 + misses))
    }

    @Test(arguments: [true, false]) func undoingTheLastLimitedCardAfterKeepGoingTakesBackOnlyThatCard(missedLast: Bool) async throws {
        let f = try await Fixture(cards: 4)
        defer { f.remove() }
        f.set { $0.stop = .cards(2) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        await grade(session, missedLast ? .good : .again)
        await grade(session, missedLast ? .again : .good)
        #expect(session.progress == (2, 2))
        await session.undoLast()
        #expect(session.progress == (1, 2))
        await grade(session, missedLast ? .again : .good)
        session.keepGoing()
        #expect(session.progress == (2, 5))
        await session.undoLast()
        #expect(session.progress == (1, missedLast ? 4 : 5))
        await grade(session, .good)
        #expect(session.progress == (2, missedLast ? 4 : 5))
    }

    @Test func aCardDisabledBeforeTheLimitDoesNotChangeTheDoneCountOnKeepGoing() async throws {
        let f = try await Fixture(cards: 5)
        defer { f.remove() }
        f.set { $0.stop = .cards(2) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        await session.disable()
        #expect(session.progress == (0, 2))
        await grade(session, .good)
        await grade(session, .good)
        session.keepGoing()
        #expect(session.progress == (2, 4))
        await grade(session, .good)
        await grade(session, .good)
        #expect(session.status == .done && session.progress == (4, 4))
    }

    @Test func aLimitThatCanNoLongerBeReachedKeepsTheDoneCount() async throws {
        let f = try await Fixture(cards: 4)
        defer { f.remove() }
        f.set { $0.stop = .cards(4) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        for _ in 1...3 { await grade(session, .again) }
        #expect(session.progress == (3, 4))
        await session.disable()
        #expect(session.progress == (3, 6))
        await session.undoLast()
        #expect(session.progress == (3, 4))
        await session.disable()
        for completed in 4...6 {
            await grade(session, .good)
            #expect(session.progress == (completed, 6))
        }
        #expect(session.status == .done)
    }

    @Test func aLimitThatComesIntoReachKeepsTheDoneCount() async throws {
        let f = try await Fixture(cards: 4)
        defer { f.remove() }
        // Two cards have reviews that come due during the session.
        var due = Date()
        for entry in try #require(f.app.studyCatalog.decks.first).approvedCards.suffix(2) {
            let state = try await f.app.store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: Date(),
                                                             answeringTime: 1, permitEarly: false, extraNewPerModule: 0)
            due = max(due, state.due)
        }
        await f.app.refreshStudy()
        f.set { $0.stop = .cards(3) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        #expect(session.progress == (0, 2))
        await session.disable()
        #expect(session.progress == (1, 2))
        let later = due.addingTimeInterval(1)
        session.admitDueCards(from: try await f.app.store.studyCatalog(now: later), at: later)
        #expect(session.progress == (1, 4))
    }

    /// A finished card that comes due again and Keep going both add work, and neither takes progress back.
    @Test(arguments: [StudyRating.good, .again]) func aReturningCardAndKeepGoingNeverLowerTheDoneCount(last: StudyRating) async throws {
        let f = try await Fixture(cards: 4)
        defer { f.remove() }
        f.set { $0.stop = .cards(3) }
        // Lets the returned card be graded without waiting for it.
        await f.app.startStudy(scope: .all, includeFuture: true)
        let session = try #require(f.app.studySession)
        let first = try #require(session.current?.id)
        await grade(session, .good)
        let later = f.app.studyNow.addingTimeInterval(900)
        session.admitDueCards(from: try await f.app.store.studyCatalog(now: later), at: later)
        #expect(session.progress == (1, 3))
        #expect(session.queueProgress == (1, 5))

        var shown = session.progress
        func check() {
            #expect(session.progress.completed >= shown.completed && session.progress.total >= shown.total)
            shown = session.progress
        }
        var returned = false
        var steps = 0
        while session.status == .studying, steps < 10 {
            returned = returned || session.current?.id == first
            await grade(session, session.distinctGradeCount == 2 && session.current?.id != first ? last : .good)
            check()
            steps += 1
        }
        #expect(session.status == .limited && shown == (3, 3))
        session.keepGoing()
        check()
        #expect(shown.completed == 3 && shown.total > 3)
        while session.status == .studying, steps < 20 {
            returned = returned || session.current?.id == first
            await grade(session, .good)
            check()
            steps += 1
        }
        #expect(returned && session.status == .done && shown.completed == shown.total)
    }

    @Test func aMinuteLimitKeepsTheDoneCountOnKeepGoing() async throws {
        let f = try await Fixture(cards: 3)
        defer { f.remove() }
        f.set { $0.stop = .minutes(1) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        await grade(session, .again)
        await grade(session, .good)
        let before = session.progress
        session.keepGoing()
        #expect(session.progress == before)
    }

    @Test func aLimitAboveTheQueueShowsTheQueue() async throws {
        let f = try await Fixture(cards: 2)
        defer { f.remove() }
        f.set { $0.stop = .cards(25) }
        await f.app.startStudy(scope: .all)
        let session = try #require(f.app.studySession)
        #expect(session.progress == (0, 2))
        await grade(session, .again)
        #expect(session.progress == session.queueProgress)
    }

    @Test func labels() {
        func custom(_ change: (inout StudyCustomOptions) -> Void) -> StudyCustomOptions {
            var custom = StudyCustomOptions()
            change(&custom)
            return custom
        }
        #expect(custom { $0.stop = .minutes(15); $0.newCardOrder = .shuffleWithinLecture }.label == "Custom: 15 min · Shuffled")
        #expect(custom { $0.stop = .complete; $0.queueOrder = .dueFirst }.label == "Custom: Whole queue · Due first")
        #expect(custom { $0.newCardOrder = .sequential; $0.spaceRelatedCards = true }.label == "Custom: Sequential · Spaced")
        let three = custom { $0.stop = .cards(1); $0.queueOrder = .mixed; $0.spaceRelatedCards = false }
        #expect(three.label == "3 custom settings")
        #expect(three.sentencePart == "3 custom settings")
        #expect(custom { $0.stop = .cards(25); $0.queueOrder = .mixed }.sentencePart == "a limit of 25 cards and mixed order")
        #expect(custom { $0.newCardOrder = .shuffleWithinLecture }.accessibilitySummary
                != custom { $0.newCardOrder = .shuffleAcrossSelection }.accessibilitySummary)
    }

    @Test func changingAnOptionDoesNotResizeThePopoverRows() {
        var changed = StudySessionOptions()
        changed.queueOrder = .mixed
        changed.newCardOrder = .shuffleAcrossSelection
        changed.spaceRelatedCards = false
        changed.stop = .minutes(100)
        let sizes = [StudySessionOptions(), changed].map { options in
            NSHostingView(rootView: CustomStudyControls(options: .constant(options), defaults: StudySessionOptions())).fittingSize
        }
        #expect(sizes[0].height == sizes[1].height)
        // 476 wide with 20 of padding on each side.
        #expect(sizes[1].width <= 436)
    }

    /// The popover is anchored to the trailing `iconWidth` of the settings button, right beside Study all.
    @Test func thePopoverAnchorStaysInsideTheSettingsButton() {
        func width<V: View>(_ view: V) -> CGFloat { NSHostingView(rootView: view).fittingSize.width }
        var one = StudyCustomOptions(), two = StudyCustomOptions(), three = StudyCustomOptions()
        one.queueOrder = .mixed
        two.queueOrder = .mixed; two.stop = .cards(25)
        three.queueOrder = .mixed; three.stop = .cards(25); three.spaceRelatedCards = false
        #expect(width(StudySettingsButton(custom: .init()) {}) == StudySettingsButton.iconWidth)
        for custom in [one, two, three] {
            for short in [false, true] {
                #expect(width(StudySettingsButton(custom: custom, shortLabel: short) {}) > StudySettingsButton.iconWidth)
            }
        }
        // Study all sits to its right, so its width must not follow the count.
        let widths = [1, 25, 157].map { width(StudyStartLabel(title: "Study all", count: $0, largestCount: 157)) }
        #expect(Set(widths).count == 1)
    }

    private func grade(_ session: StudySessionModel, _ rating: StudyRating) async {
        session.reveal()
        await session.grade(rating)
        #expect(session.error == nil)
    }

    @MainActor
    struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-study-app-\(UUID())")
        let app: AppModel
        var modules: [UUID] = []
        var lectures: [UUID] = []

        init(modules count: Int = 1, cards: Int = 3) async throws {
            let store = LibraryStore(rootURL: root)
            for index in 1...count {
                let module = try await store.createModule(name: "Module \(index)")
                let lecture = Lecture(moduleID: module.id, name: "Lecture \(index)", cards: (1...cards).map {
                    Card(front: "Question \($0)", back: "Answer \($0)", verdict: .good)
                })
                _ = try await store.createLecture(lecture)
                modules.append(module.id)
                lectures.append(lecture.id)
            }
            app = AppModel(store: store)
            await app.refreshStudy()
        }

        func set(_ change: (inout StudySessionOptions) -> Void) {
            var options = app.customStudyOptions
            change(&options)
            app.setCustomStudyOptions(options)
        }

        func remove() {
            app.endStudy()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
