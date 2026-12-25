import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

private actor PausedGenerator: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    var calls = 0
    var released = false
    let skill: UUID
    let source: Int
    init(skill: UUID, source: Int = 1) { self.skill = skill; self.source = source }
    func resume() { released = true }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        calls += 1
        if calls > 1 { throw AIError.configuration("No more fixtures") }
        while !released { try await Task.sleep(for: .milliseconds(5)) }
        return .init(content: PracticeVariantTests.tiles(skill, source: source))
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

    @Test(arguments: ["explanation", "early", "late", "skip", "mastered", "cancel", "stale"])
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
        let provider = PausedGenerator(skill: skill.id)
        let runner = JobRunner(store: store, providers: [provider])
        let round = TopicRound(topic: topic.id, tasks: session.tasks, workspace: controller.workspace,
                               extra: false)
        session.round = round
        func drive() {
            round.drive(session, controller: controller, module: module, runner: runner, store: store,
                        backend: .claudeCLI, model: "opus")
        }
        func finish(_ result: PracticeVerdict) async {
            session.answers = [.text("4 + 5 = 9")]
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
        try await until { await provider.calls == 1 }
        #expect(session.current?.pages?.question == 2)
        #expect(controller.workspace.variants == nil)
        if path == "explanation" {
            let map = try #require(controller.workspace.map)
            let detail = TopicMap.Explanation(explanation: "Combine the groups.", question: "One plus one?", answer: "Two.")
            let updated = try await store.saveExplanation(detail, topicID: topic.id, readFrom: map, moduleID: module.id)
            #expect(updated.revision == controller.workspace.revision)
            controller.workspace.takeExplanation(for: topic.id, from: updated)
        }
        if path == "early" || path == "mastered" {
            await provider.resume()
            try await until { round.stage == .ready }
            #expect(try await store.workspace(module.id).variants == nil)
        }
        if path == "skip" || path == "cancel" || path == "stale" {
            session.skip()
            drive()
            #expect(round.stage == .drafting && session.ended)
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
            #expect(await provider.calls == 1)
            return
        }
        try await until { session.current?.task.id == session.variant?.id && session.variant != nil }
        let saved = try await store.workspace(module.id)
        #expect(saved.variants?.count == 1)
        if path == "explanation" { #expect(saved.map?.topics.first?.detail?.answer == "Two.") }
        #expect(saved.practice?.attempts.count == (path == "skip" ? 1 : 2))
        #expect(saved.practice?.attempts == session.finished)
        #expect(session.variant?.matchedKey == nil)
        #expect(await provider.calls == 1)
        let generated = session.current?.task.id
        session.skip()
        drive()
        try await until { round.stage == .failed }
        #expect(session.current == nil && generated != nil)
        #expect(try await store.workspace(module.id) == saved)
        #expect(await provider.calls == 2)
        round.stop()
    }

    @Test(arguments: [false, true])
    func repeatedWorksheetQuestionUsesOneRequest(mixed: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Workshop")
        let skill = TopicMap.Part(title: "Add", sources: [])
        let topic = TopicMap.Topic(title: "Arithmetic", parts: [skill, .init(title: "Multiply", sources: [])])
        let extra = mixed ? " Find the total cost at 2 euros per tile." : ""
        let original = "A tray has 2 red and 3 blue tiles. How many tiles are there in total?" + extra
        let pdf = try CitedPracticeTests().pdf([original])
        let file = PracticeFile(name: "Sheet", kind: .exercises, questions: [.init(page: 1, text: original, type: "Exercise")],
                                pageCount: 1, digest: PromptBuilder.hash(pdf))
        _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: skill.id)]
            workspace.map = map
        }
        let opened = try await PracticeSession.openLinked(.topic(topic.id), store: store, controller: controller, topicModule: module)
        let session = try #require(opened)
        let round = try #require(session.round)
        defer { round.stop() }
        session.answers = [.text(mixed ? "5 tiles, 10 euros" : "private wrong answer")]
        await session.submit()
        session.verdict = .missed
        await session.advance { attempt in
            controller.workspace = try await store.savePracticeAttempt(attempt, moduleID: module.id,
                revision: controller.workspace.revision, pilot: session.source(for: attempt.taskID))
        }
        try #require(session.ended && session.finished.count == 1)

        let solution = mixed ? "Add to get five tiles, then double to get ten euros." : "Two plus three gives five tiles."
        let draft = #"{"skill":"\#(skill.id)","question":"\#(original)","key":{"kind":"number","value":"\#(mixed ? 10 : 5)"},"sources":[1],"solution":"\#(solution)","rubrics":[{"skill":"\#(skill.id)","step":"How many tiles","criterion":"Combine both groups to find the total.","source":1}]}"#
        let provider = FakeAIProvider(responses: [.init(content: draft)])
        let runner = JobRunner(store: store, providers: [provider])
        round.drive(session, controller: controller, module: module, runner: runner, store: store, backend: .claudeCLI, model: "opus")
        try await until { session.variant != nil || [.failed, .exhausted].contains(round.stage) }
        let requests = await provider.requests
        try #require(requests.count == 1)
        #expect(session.variant?.question == original && session.variant?.solution == solution)
        #expect(session.variant?.coverage == skill.title && session.current?.part.prompt == original)
        #expect(session.variant?.rubrics?.count == 1)
        #expect(requests[0].prompt.contains("same or similar skills"))
        #expect(requests[0].prompt.contains("same method with fresh inputs"))
        #expect(requests[0].prompt.contains("missed target skill"))
        #expect(!requests[0].prompt.contains("private wrong answer"))
        #expect(try await store.workspace(module.id).practice?.attempts == session.finished)
    }

    @Test(arguments: ["current", "replaced", "excluded"])
    func nonconsecutiveSlides(_ state: String) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = LibraryStore(rootURL: temp.appendingPathComponent("Library"))
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Tiles").id
        let file = temp.appendingPathComponent("Groups.pdf")
        let pages = (1...23).map { index in
            index == 17 ? "Quantities have units." : index == 23 ? "Add counts of disjoint groups for a total." : "Unrelated."
        }
        try CitedPracticeTests().pdf(pages).write(to: file)
        let lecture = try await store.importPDF(from: file, moduleID: id)
        let module = try await store.loadModule(moduleID: id)
        let url = store.sourceURL(moduleID: id, lectureID: lecture.id)
        let digest = try LibraryLayout.assetHash(url)
        let skill = TopicMap.Part(title: "Add", sources: [17, 23].map { .init(lectureID: lecture.id, page: $0) })
        let topic = TopicMap.Topic(title: "Groups", parts: [skill])
        let controller = TopicController(moduleID: id)
        controller.workspace = try await store.changeWorkspace(id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.readings[lecture.id] = .init(digest: digest, skills: [])
            map.contents.topics = [topic]
            workspace.map = map
        }
        let opened = try await PracticeSession.openLinked(.topic(topic.id), store: store, controller: controller, topicModule: module)
        let session = try #require(opened)
        let round = try #require(session.round)
        let provider = PausedGenerator(skill: skill.id, source: 2)
        let runner = JobRunner(store: store, providers: [provider])
        round.drive(session, controller: controller, module: module, runner: runner, store: store,
                    backend: .claudeCLI, model: "opus")
        try await until { await provider.calls == 1 }
        if state == "replaced" {
            try CitedPracticeTests().pdf(Array(repeating: "Different course content.", count: 23)).write(to: url, options: .atomic)
        } else if state == "excluded" {
            _ = try await store.changeWorkspace(id) { @Sendable workspace, _ in workspace.excludedLectures = [lecture.id] }
        }
        await provider.resume()
        if state == "current" {
            try await until { session.current != nil }
            let ref = try #require(session.variant?.references.first)
            #expect(ref.page == 23 && ref.fileID == lecture.id && ref.lectureDigest == digest)
            #expect(session.variant?.inventory.count == 2)
        } else {
            try await until { round.stage == .failed || round.stage == .noSource }
            #expect(session.current == nil)
            #expect(try await store.workspace(id).variants == nil)
            #expect(await provider.calls == 1)
        }
        round.stop()
    }

}
