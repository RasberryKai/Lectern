import Foundation
import Testing
@testable import LecternCore

struct PracticeReturnTests {
    private let start = Date(timeIntervalSince1970: 1_767_312_000)
    private let utc = TimeZone(secondsFromGMT: 0)!

    private struct Fixture {
        let root: URL
        let store: LibraryStore
        let module: Module
        let topic: TopicMap.Topic
        let tasks: [PracticeTask]
        let sessionID: UUID
        let card: Card
        let finished: Date
    }

    private func fixture(_ verdict: PracticeVerdict = .missed) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-practice-return-\(UUID())")
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Synthetic recap")
        let card = Card(front: "How do you calculate an average?", back: "Divide the total by the count.", verdict: .good)
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "Synthetic lecture", cards: [card]))
        let skills = [TopicMap.Part(title: "Recall the formula", sources: []),
                      TopicMap.Part(title: "Apply the formula after a return", sources: [])]
        let topic = TopicMap.Topic(title: "Averages", parts: skills)
        let tasks = skills.map { skill in
            PracticeTask(source: "Synthetic worksheet", title: skill.title, facts: "A disposable test case.", parts: [
                .init(skillID: skill.id, name: skill.title, prompt: "Explain your calculation.", hint: "", solution: "Use the current total and count.", field: .written)
            ])
        }
        let session = UUID(), finished = start.addingTimeInterval(60)
        var record = PracticeRecord()
        record.tasks = tasks
        for task in tasks {
            let attempt = PracticeAttempt(sessionID: session, scope: .topic(topic.id), task: task,
                responses: [.init(answers: [.text("I divided before updating the total.")], verdict: verdict, helped: false)], finished: finished)
            try record.append(attempt)
        }
        var map = TopicMap(); map.contents.topics = [topic]
        let frozenMap = map, frozenRecord = record
        _ = try await store.changeWorkspace(module.id) { workspace, _ in
            workspace.map = frozenMap
            workspace.practice = frozenRecord
        }
        return Fixture(root: root, store: store, module: module, topic: topic, tasks: tasks,
                       sessionID: session, card: card, finished: finished)
    }

    private func entry(_ fixture: Fixture, at date: Date) async throws -> StudyCard {
        try #require(try await fixture.store.studyCatalog(now: date, timeZone: utc)
            .decks.first { $0.id == fixture.module.id }?.approvedCards.first { $0.id == fixture.card.id })
    }

    private func grade(_ fixture: Fixture, entry: StudyCard, at date: Date) async throws -> StudyMemoryState {
        try await fixture.store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: date,
            answeringTime: 1, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
    }

    private func recapResponse(_ fixture: Fixture, card: UUID?) -> AIResponse {
        let cardJSON = card.map { "\"\($0.uuidString)\"" } ?? "null"
        return AIResponse(content: """
        {"results":[
          {"skill":"\(fixture.topic.parts[0].id)","forgottenFact":true,"cardID":\(cardJSON),"reason":"You forgot the formula."},
          {"skill":"\(fixture.topic.parts[1].id)","forgottenFact":false,"cardID":\(cardJSON),"reason":"You averaged before adjusting the total."}
        ]}
        """)
    }

    @Test func recapUsesReviewedCardForFactAndNewQuestionForProcedureAndIsIdempotent() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        _ = try await grade(f, entry: entry(f, at: start), at: start)
        let provider = FakeAIProvider(responses: [recapResponse(f, card: f.card.id)])
        let runner = JobRunner(store: f.store, providers: [provider])
        let workspace = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                      backend: .claudeCLI, model: "synthetic")
        let items = try #require(workspace.practice).returns(for: f.sessionID)
        #expect(items.count == 2)
        #expect(items[0].cardID == f.card.id && items[0].title == f.card.front)
        #expect(items[0].reason == "You forgot the formula.")
        #expect(items[1].cardID == nil && items[1].title == f.topic.parts[1].title)
        #expect(workspace.practice?.nextSkills == [f.topic.parts[1].id])
        let repeated = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                     backend: .claudeCLI, model: "synthetic")
        #expect(repeated.practice?.returns(for: f.sessionID) == items)
        #expect(await provider.requests.count == 1)
    }

    @Test func skipUndoPersistAndReturningCardCanBeGradedBeforeOriginalDueDate() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let original = try await grade(f, entry: entry(f, at: start), at: start)
        #expect(original.due > f.finished)
        let provider = FakeAIProvider(responses: [recapResponse(f, card: f.card.id)])
        let runner = JobRunner(store: f.store, providers: [provider])
        let workspace = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                      backend: .claudeCLI, model: "synthetic")
        let item = try #require(workspace.practice?.returns(for: f.sessionID).first { $0.cardID != nil })
        #expect(try await entry(f, at: f.finished).memory?.due == f.finished)
        _ = try await f.store.skipPracticeReturn(moduleID: f.module.id, id: item.id, skipped: true)
        #expect(try await entry(f, at: f.finished).memory == original)
        let reopened = LibraryStore(rootURL: f.root.appendingPathComponent("Library"))
        #expect(try await reopened.workspace(f.module.id).practice?.returns(for: f.sessionID).first?.skipped == true)
        _ = try await reopened.skipPracticeReturn(moduleID: f.module.id, id: item.id, skipped: false)
        let returning = try await entry(f, at: f.finished)
        #expect(returning.memory?.due == f.finished)
        let graded = try await grade(f, entry: returning, at: f.finished.addingTimeInterval(1))
        #expect(graded.lastReview > f.finished)
        #expect(try await entry(f, at: f.finished.addingTimeInterval(2)).memory == graded)
    }

    @Test func nextPracticePrioritySurvivesUndoAndEndsAfterSubsequentAttempt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let provider = FakeAIProvider(responses: [recapResponse(f, card: nil)])
        let runner = JobRunner(store: f.store, providers: [provider])
        var workspace = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                       backend: .claudeCLI, model: "synthetic")
        let item = try #require(workspace.practice?.returns(for: f.sessionID).first)
        let second = try #require(workspace.practice?.returns(for: f.sessionID).last)
        workspace = try await f.store.skipPracticeReturn(moduleID: f.module.id, id: item.id, skipped: true)
        workspace = try await f.store.skipPracticeReturn(moduleID: f.module.id, id: second.id, skipped: true)
        #expect(workspace.practice?.nextSkills.isEmpty == true)
        workspace = try await f.store.skipPracticeReturn(moduleID: f.module.id, id: item.id, skipped: false)
        #expect(workspace.practice?.nextSkills == [item.skillID])
        #expect(PracticeRecord.priority([second.skillID, item.skillID], record: workspace.practice).first == item.skillID)
        let task = f.tasks[0]
        let attempt = PracticeAttempt(sessionID: UUID(), scope: .topic(f.topic.id), task: task,
            responses: [.init(answers: [.text("Adjust total first.")], verdict: .gotIt, helped: false)],
            finished: f.finished.addingTimeInterval(1))
        workspace = try await f.store.savePracticeAttempt(attempt, moduleID: f.module.id, revision: workspace.revision)
        #expect(workspace.practice?.nextSkills.isEmpty == true)
        #expect(workspace.practice?.returns(for: f.sessionID).count == 2)
    }

    @Test(arguments: [PracticeVerdict.gotIt, .partly])
    func noMissesMakeNoProviderCall(_ verdict: PracticeVerdict) async throws {
        let f = try await fixture(verdict)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let provider = FakeAIProvider(responses: [])
        let runner = JobRunner(store: f.store, providers: [provider])
        let before = try await f.store.workspace(f.module.id)
        let after = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                  backend: .claudeCLI, model: "synthetic")
        #expect(after == before)
        #expect(await provider.requests.isEmpty)
    }

    @Test func neverStudiedCardCannotBeReturnedEvenIfProviderSelectsIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let provider = FakeAIProvider(responses: [recapResponse(f, card: f.card.id)])
        let runner = JobRunner(store: f.store, providers: [provider])
        let workspace = try await runner.practiceRecap(moduleID: f.module.id, sessionID: f.sessionID, tasks: f.tasks,
                                                      backend: .claudeCLI, model: "synthetic")
        #expect(workspace.practice?.returns(for: f.sessionID).allSatisfy { $0.cardID == nil } == true)
        #expect(workspace.practice?.nextSkills == Set(f.topic.parts.map(\.id)))
    }

    @Test func dueOverlayNeverPostponesOrOverridesASubsequentGrade() {
        let id = UUID(), skill = UUID(), finished = start.addingTimeInterval(60)
        let item = PracticeReturn(id: UUID(), sessionID: UUID(), skillID: skill, finished: finished,
                                  title: "Synthetic", reason: "Forgotten fact", cardID: id)
        var record = PracticeRecord(); record.followUps = [item]
        let earlier = StudyMemoryState(stability: 1, difficulty: 5, due: start, lastReview: start.addingTimeInterval(-60), reps: 1, lapses: 0, phase: .review)
        #expect(record.returningCards([id: earlier])[id] == earlier)
        let newer = StudyMemoryState(stability: 2, difficulty: 5, due: finished.addingTimeInterval(600), lastReview: finished, reps: 2, lapses: 0, phase: .review)
        #expect(record.returningCards([id: newer])[id] == newer)
    }
}
