import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

private actor PausedSolver: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    var calls = 0
    var released = false
    let skill: UUID
    init(skill: UUID) { self.skill = skill }
    func resume() { released = true }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        calls += 1
        if calls == 1 {
            return .init(content: #"{"skill":"\#(skill)","worthwhile":true,"coverage":"combined quantities","question":"A tray has \\(7\\) red and \\(5\\) blue tiles. How many tiles are there in total?","key":{"kind":"number","value":"12"},"sources":[1]}"#)
        }
        if calls > 2 { throw AIError.configuration("No more fixtures") }
        while !released { try await Task.sleep(for: .milliseconds(5)) }
        return .init(content: #"{"key":{"kind":"number","value":"12"},"solution":"Combine the two groups: \\(7 + 5 = 12\\) tiles.","checks":{"correctWorkedSolution":true,"solvableAlone":true,"exactSkill":true,"groundedCitations":true,"novelMethodOrApplication":true,"necessaryCoverage":true,"matchesPreferences":true,"noAnswerLeakage":true,"validInlineMath":true}}"#)
    }
}

@MainActor struct TopicRoundTests {
    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw AIError.limit("Timed out waiting for the topic queue")
    }

    @Test(arguments: ["early", "late", "skip", "mastered", "cancel", "stale", "disabled"])
    func singleBuffer(_ path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Workshop")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        let data = try #require(doc.dataRepresentation())
        let file = PracticeFile(name: "Sheet", kind: .exercises, questions: [
            .init(page: 1, text: "Add 2 and 3.", type: "Exercise"),
            .init(page: 1, text: "Add 5 and 4.", type: "Exercise")
        ], pageCount: 1, digest: PromptBuilder.hash(data))
        let skill = TopicMap.Part(title: "Add", sources: [])
        let topic = TopicMap.Topic(title: "Arithmetic", parts: [skill])
        _ = try await store.addPractice([(file, data)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [1,2].map { .init(fileID: file.id, question: $0, partID: skill.id) }
            value.map = map
        }
        let opened = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
        let session = try #require(opened)
        let provider = PausedSolver(skill: skill.id)
        let runner = JobRunner(store: store, providers: [provider])
        let round = TopicRound(topic: topic.id, tasks: session.tasks, workspace: controller.workspace,
                               enabled: path != "disabled", extra: false)
        session.round = round
        func drive() {
            round.drive(session, controller: controller, module: module, runner: runner, store: store,
                        backend: .claudeCLI, model: "opus")
        }
        func finish(_ result: PracticeVerdict) async {
            await session.submit()
            session.verdict = result
            await session.advance { attempt in
                controller.workspace = try await store.savePracticeAttempt(attempt, moduleID: module.id,
                    revision: controller.workspace.revision, pilot: session.source(for: attempt.taskID))
            }
            drive()
        }
        drive()
        #expect(await provider.calls == 0)
        await finish(.gotIt)
        drive()
        if path == "disabled" {
            session.skip()
            drive()
            #expect(await provider.calls == 0 && round.stage == .offline)
            return
        }
        try await until { await provider.calls == 2 }
        #expect(session.current?.pages?.question == 2)
        #expect(controller.workspace.variants == nil)
        if path == "early" || path == "mastered" {
            await provider.resume()
            try await until { round.stage == .ready }
            #expect(try await store.workspace(module.id).variants == nil)
        }
        if path == "skip" || path == "cancel" || path == "stale" {
            session.skip()
            drive()
            #expect(round.stage == .checking && session.ended)
        } else { await finish(path == "mastered" ? .gotIt : .missed) }
        if path == "stale" {
            try await store.updateModuleSettings(moduleID: module.id, name: module.name,
                                                 plannedLectureCount: 1, examDate: nil, instructions: "Use new methods")
        }
        if path == "cancel" { round.stop() }
        await provider.resume()
        if ["cancel", "mastered", "stale"].contains(path) {
            if path == "stale" { try await until { round.stage == .failed } }
            if path == "mastered" { #expect(round.stage == .complete) }
            #expect(try await store.workspace(module.id).variants == nil)
            #expect(await provider.calls == 2)
            return
        }
        try await until { session.current?.task.id == session.variant?.id && session.variant != nil }
        let saved = try await store.workspace(module.id)
        #expect(saved.variants?.count == 1)
        #expect(saved.practice?.attempts.count == (path == "skip" ? 1 : 2))
        #expect(saved.practice?.attempts == session.finished)
        #expect(session.variant?.matchedKey == true)
        let generated = session.current?.task.id
        session.skip()
        drive()
        try await until { round.stage == .failed }
        #expect(session.current == nil && generated != nil)
        #expect(try await store.workspace(module.id) == saved)
        #expect(await provider.calls == 3)
        round.stop()
    }
}
