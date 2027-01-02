import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

extension PracticeSession {
    /// A deterministic assessment provider for existing session, navigation and persistence fixtures.
    func save(_ attempt: PracticeAttempt, controller: TopicController, store: LibraryStore) async throws {
        let scores = PracticeRecord.results([attempt]).mapValues { $0 == .missed ? 22 : 52 }
        let provider = FakeAIProvider(responses: [.init(content: try masteryReply(scores))])
        try await save(attempt, controller: controller, store: store,
                       assessor: .init(runner: JobRunner(store: store, providers: [provider]), backend: .claudeCLI, model: "opus"))
    }
}

func masteryReply(_ scores: [UUID: Int], recognized: Bool = false) throws -> String {
    let rows = scores.map { id, score -> [String: Any] in
        ["skill": id.uuidString, "score": score, "recognized": recognized]
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: ["estimates": rows]), as: UTF8.self)
}

@MainActor struct PracticeMasteryTests {

    @Test func lagrangeAcrossTopics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Optimization")
        let setup = TopicMap.Part(title: "Set up the Lagrangian", sources: [])
        let chain = TopicMap.Part(title: "Apply the chain rule", sources: [])
        let algebra = TopicMap.Part(title: "Solve simultaneous equations", sources: [])
        let hidden = TopicMap.Part(title: "Hidden", sources: [])
        let topic = TopicMap.Topic(title: "Optimization", parts: [setup])
        let differentiation = TopicMap.Topic(title: "Differentiation", parts: [chain])
        let equations = TopicMap.Topic(title: "Algebra", parts: [algebra])
        let excluded = TopicMap.Topic(title: "Archived", parts: [hidden])
        let question = "Use Lagrange multipliers to maximize ln(2x+1)+ln(y) for positive x and y with x+y=10."
        let data = try CitedPracticeTests().pdf([question])
        let file = PracticeFile(name: "Optimization", kind: .exercises, questions: [.init(page: 1, text: question, type: "Exercise")],
                                pageCount: 1, digest: PromptBuilder.hash(data))
        _ = try await store.addPractice([(file, data)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.contents.topics = [topic, differentiation, equations, excluded]
            map.contents.topics[3].hidden = true
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: setup.id)]
            workspace.map = map
        }
        let session = try #require(try await PracticeSession.openTopic(topic.id, store: store, controller: controller))
        let item = try #require(session.current)
        let row = try #require(item.part.rubrics?.first)
        session.answers = [.text("L=f+t(10-x-y); dx=2/(2x+1); y=10+x; PRIVATE_SUBMISSION")]
        await session.submit()
        let grade = #"""
        {"rating":"partial","feedback":"Check substitution.","observations":[
          {"id":"\#(row.id)","skillID":"\#(setup.id)","certain":true,"decision":"correct","quote":"L=f+t(10-x-y)","reason":"Included multiplier.","role":"primary","transfer":false},
          {"id":"\#(chain.id)","skillID":"\#(chain.id)","certain":true,"decision":"error","quote":"dx=2/(2x+1)","reason":"OUTDATED RATIONALE","role":"embedded","transfer":true},
          {"id":"\#(algebra.id)","skillID":"\#(algebra.id)","certain":true,"decision":"error","quote":"y=10+x","reason":"Sign changed in substitution.","role":"embedded","transfer":false}]}
        """#
        let scores = [setup.id: 61, chain.id: 83, algebra.id: 21]
        let provider = FakeAIProvider(responses: [.init(content: grade), .init(content: try masteryReply(scores, recognized: true))])
        let runner = JobRunner(store: store, providers: [provider])
        session.grade(item, controller: controller, module: module, runner: runner, backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)
        await session.grading?.value
        #expect(session.picks(item).map(\.1) == [.gotIt, .missed, .missed])
        session.choose(.gotIt, skill: chain.id)
        #expect(session.primaryAction(for: item) == .proceed)
        await session.perform(.proceed, for: item) {
            try await session.save($0, controller: controller, store: store,
                assessor: .init(runner: runner, backend: .claudeCLI, model: "opus"))
        }
        let saved = try await store.workspace(module.id)
        let record = try #require(saved.practice)
        let attempt = try #require(record.attempts.first)
        #expect(attempt.scope == .topic(topic.id))
        #expect(attempt.estimates == scores)
        #expect(record.skillHistory.compactMapValues(\.score) == scores)
        let evidence = record.recentEvidence(for: Set(scores.keys), target: chain.id)
        #expect(evidence.count == 1 && evidence.first?.steps.map(\.verdict) == [.gotIt, .gotIt, .missed])
        #expect(evidence.first?.steps.map(\.role) == [.primary, .embedded, .embedded])
        let run = PracticeRun(session: session)
        #expect(run.rows.first { $0.id == chain.id }?.after == .solid)
        #expect(session.progress?.levels[differentiation.id] == .solid)
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(!requests[0].prompt.contains(hidden.id.uuidString) && !requests[0].prompt.contains("Recent confirmed"))
        #expect(!requests[1].prompt.contains("OUTDATED RATIONALE") && requests[1].prompt.contains("Student corrected"))
        #expect(!requests[1].prompt.contains("PRIVATE_SUBMISSION"))
        let resaved = try await store.savePracticeAttempt(attempt, moduleID: module.id, revision: saved.revision,
                                                          pilot: session.source(for: item.task.id))
        #expect(resaved.practice == record)
        let scope = try #require(VariantScope(module: module, workspace: resaved, catalog: PracticeCatalog(resaved),
                                               topicID: topic.id, skillID: setup.id))
        let draft = #"""
        {"skill":"\#(setup.id)","sources":[1],"question":"Maximize profit under the budget constraint. Show your steps.","key":{"kind":"written","value":""},"solution":"Combine the objective with a multiplier times the budget constraint and differentiate.","rubrics":[
        {"skill":"\#(setup.id)","step":"Maximize profit","criterion":"Include the constraint with multiplier.","source":1},
        {"skill":"\#(chain.id)","step":"Show your steps","criterion":"Include the derivative of the inner function.","source":1}]}
        """#
        let generator = FakeAIProvider(responses: [.init(content: draft)])
        let (variant, _) = try await JobRunner(store: store, providers: [generator]).practiceVariant(scope, backend: .claudeCLI, model: "opus")
        #expect(variant.criteria?.map(\.skillID) == [setup.id, chain.id])
        let prompt = try #require(await generator.requests.first?.prompt)
        #expect(prompt.components(separatedBy: attempt.attemptID).count == 2)
        #expect(prompt.contains("Sign changed in substitution.") && prompt.contains("Student corrected"))
        #expect(!prompt.contains("PRIVATE_SUBMISSION") && !prompt.contains("OUTDATED RATIONALE"))
    }

}

extension PracticeMasteryTests {
    @Test func independentEvidenceAndLegacyReplay() throws {
        let id = UUID()
        let task = PracticeTask(source: "Exercise", title: "Differentiation", facts: "",
            parts: [.init(skillID: id, name: "Derivative", prompt: "Differentiate the expression.", hint: "",
                          solution: "PRIVATE_SOLUTION", field: .written)])
        var record = PracticeRecord()
        record.tasks = [task]
        func attempt(_ grade: PracticeVerdict, retry: Bool = false, hint: Bool = false) -> PracticeAttempt {
            var response = PracticeAttempt.Response(answers: [.text("PRIVATE_SUBMISSION")], verdict: grade, helped: hint)
            response.retried = retry
            return PracticeAttempt(sessionID: UUID(), scope: .topic(UUID()), task: task, responses: [response])
        }
        let optimistic = PracticeEstimate(estimates: [.init(skill: id, score: 97, recognized: true)])
        for _ in 0..<2 {
            var drill = attempt(.gotIt)
            drill.estimates = try optimistic.validated(current: .init(drill, skills: [id]), history: record.skillHistory)
            try record.append(drill)
            try record.append(drill)
        }
        #expect(record.attempts.count == 2 && record.skillHistory[id]?.score == 74)
        let retry = attempt(.gotIt, retry: true)
        #expect(try optimistic.validated(current: .init(retry, skills: [id]), history: record.skillHistory).isEmpty)
        let hint = attempt(.missed, hint: true)
        #expect(PracticeEvidence(hint, skills: [id]).steps.isEmpty)
        let invalid = PracticeEstimate(estimates: optimistic.estimates + optimistic.estimates)
        #expect(throws: AIError.self) {
            try invalid.validated(current: PracticeEvidence(retry, skills: [id]), history: record.skillHistory)
        }
        #expect([0,34,35,74,75,100].map(PracticeLevel.init(score:)) == [.notYet,.notYet,.shaky,.shaky,.solid,.solid])
        var legacy = PracticeRecord()
        legacy.tasks = [task]
        for _ in 0..<2 { try legacy.append(attempt(.gotIt)) }
        let oldData = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: oldData, as: UTF8.self).contains("estimates"))
        var restored = try JSONDecoder().decode(PracticeRecord.self, from: oldData)
        var outage = attempt(.missed)
        outage.estimates = [:]
        try restored.append(outage)
        #expect(restored.goodSessions[id] == 2 && restored.skillHistory[id]?.score == nil)
        var fresh = attempt(.missed)
        fresh.estimates = [id: 20]
        try restored.append(fresh)
        #expect(restored.goodSessions[id] == 0 && restored.attempts.count == 4)
    }

    @Test func twoPerSkillTargetFirstAndFiveDistinct() throws {
        let ids = (0..<4).map { _ in UUID() }
        var record = PracticeRecord()
        for skill in ids {
            for _ in 0..<3 {
                let task = PracticeTask(source: "Practice", title: "Proof", facts: "", parts: [
                    .init(skillID: skill, name: "Step", prompt: "Show the method.", hint: "", solution: "PRIVATE_SOLUTION", field: .written)])
                record.tasks.append(task)
                try record.append(.init(sessionID: UUID(), scope: .module, task: task,
                    responses: [.init(answers: [.text("PRIVATE_SUBMISSION")], verdict: .gotIt, helped: false)],
                    finished: Date(timeIntervalSince1970: Double(record.tasks.count))))
            }
        }
        let selected = record.recentEvidence(for: Set(ids), target: ids[0])
        #expect(selected.map { Int($0.time.timeIntervalSince1970) } == [3,2,12,11,9])
        #expect(Set(selected.map(\.attemptID)).count == 5)
        let json = try PromptBuilder.json(selected)
        #expect(!json.contains("PRIVATE_"))
        var context = PracticeGenerationContext(text: String(repeating: "ä", count: 15_950))
        try context.require("Source", ["retain this"])
        let added = context.append("Evidence", json: json)
        #expect(!added)
        #expect(context.text.contains("retain this") && context.remaining >= 0)
        var sources = PracticeGenerationContext(text: "Apply all exam rules.")
        let kept = try sources.sources([String(repeating: "ä", count: 16_000), "Usable source"], label: "Sources", reserving: 200)
        #expect(kept == ["", "Usable source"] && sources.remaining >= 200)
    }
}
