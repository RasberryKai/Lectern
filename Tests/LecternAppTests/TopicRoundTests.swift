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
    var allowedCalls = 1
    func allowRedraft() { allowedCalls = 2 }
    init(skill: UUID, source: Int = 1) { self.skill = skill; self.source = source }
    func resume() { released = true }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        calls += 1
        if calls > allowedCalls { throw AIError.configuration("No more fixtures") }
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

    @Test(arguments: ["explanation", "early", "late", "skip", "mastered", "cancel", "stale", "covered"])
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
        let round = TopicRound(scope: .topic(topic.id), targets: [], tasks: session.tasks,
                               workspace: controller.workspace, extra: false)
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
        if path == "covered" {
            await finish(.gotIt)
            #expect(session.current?.pages?.question == 2 && round.stage != .complete)
            await finish(.gotIt)
            #expect(session.ended && round.stage == .complete)
            #expect(controller.workspace.practice?.goodSessions == [skill.id: 1])
            #expect(await provider.calls == 0)
            return
        }
        await finish(.missed)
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
        let redraft = ["early", "late", "explanation"].contains(path)
        if redraft { await provider.allowRedraft() }
        if path == "early" || path == "mastered" {
            await provider.resume()
            try await until { round.stage == .ready }
            #expect(try await store.workspace(module.id).variants == nil)
        }
        if path == "skip" || path == "cancel" || path == "stale" {
            await session.skipEmptyQuestion()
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
        #expect(await provider.calls == (redraft ? 2 : 1))
        let generated = session.current?.task.id
        await session.skipEmptyQuestion()
        drive()
        try await until { round.stage == .failed }
        #expect(session.current == nil && generated != nil)
        #expect(try await store.workspace(module.id) == saved)
        #expect(await provider.calls == (redraft ? 3 : 2))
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

        let extraRow = mixed ? #",{"skill":"\#(topic.parts[1].id)","step":"total cost","criterion":"Multiply the count by the unit price.","source":1}"# : ""
        let solution = mixed ? "Add to get five tiles, then double to get ten euros." : "Two plus three gives five tiles."
        let draft = #"{"skill":"\#(skill.id)","question":"\#(original)","key":{"kind":"number","value":"\#(mixed ? 10 : 5)"},"sources":[1],"solution":"\#(solution)","rubrics":[{"skill":"\#(skill.id)","step":"How many tiles","criterion":"Combine both groups to find the total.","source":1}\#(extraRow)]}"#
        let provider = FakeAIProvider(responses: [.init(content: draft)])
        let runner = JobRunner(store: store, providers: [provider])
        round.drive(session, controller: controller, module: module, runner: runner, store: store, backend: .claudeCLI, model: "opus")
        try await until { session.variant != nil || round.stage.interrupted }
        let requests = await provider.requests
        try #require(requests.count == 1)
        #expect(session.variant?.question == original && session.variant?.solution == solution)
        #expect(session.variant?.coverage == skill.title && session.current?.part.prompt == original)
        #expect(session.variant?.rubrics?.count == (mixed ? 2 : 1))
        #expect(requests[0].prompt.contains("same or similar skills"))
        #expect(requests[0].prompt.contains("vary the setting"))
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
            try await until { round.stage == (state == "replaced" ? .noSource : .failed) }
            #expect(session.current == nil)
            #expect(try await store.workspace(id).variants == nil)
            #expect(await provider.calls == 1)
        }
        round.stop()
    }

    @MainActor private struct RoundLab {
        let store: LibraryStore
        let module: Module
        let controller: TopicController
        let topic: TopicMap.Topic
        var a: UUID { topic.parts[0].id }
        var b: UUID { topic.parts[1].id }

        func open() async throws -> PracticeSession {
            let session = try await PracticeSession.openLinked(.topic(topic.id), store: store, controller: controller, topicModule: module)
            return try #require(session)
        }

        func drive(_ session: PracticeSession, _ runner: JobRunner) {
            session.round?.drive(session, controller: controller, module: module, runner: runner,
                                 store: store, backend: .claudeCLI, model: "opus", template: "TOPIC {{context}}")
        }

        func confirm(_ session: PracticeSession, _ grades: [UUID: PracticeVerdict]) async throws {
            session.answers = [.text("Two plus three is five.")]
            await session.submit()
            for (id, grade) in grades {
                try #require(session.review?.rows.contains { $0.skillID == id } == true)
                session.choose(grade, skill: id)
            }
            await session.advance { try await session.save($0, controller: controller, store: store) }
            try #require(session.error == nil)
        }
    }

    private func roundLab(_ root: URL, mixed: Bool = false) async throws -> RoundLab {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Practice")
        let add = TopicMap.Part(title: "Add", sources: [])
        let cost = TopicMap.Part(title: "Find cost", sources: [])
        let topic = TopicMap.Topic(title: "Tiles", parts: [add, cost])
        let prompt = "Add two red and three blue tiles. Find the cost at two euros each."
        let data = try CitedPracticeTests().pdf([prompt])
        let file = PracticeFile(name: "Sheet", kind: .exercises, questions: [.init(page: 1, text: prompt, type: "Exercise")],
                                pageCount: 1, digest: PromptBuilder.hash(data))
        _ = try await store.addPractice([(file, data)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = (mixed ? [add, cost] : [add]).map { .init(fileID: file.id, question: 1, partID: $0.id) }
            workspace.map = map
        }
        return RoundLab(store: store, module: module, controller: controller, topic: topic)
    }

    @Test func worksheetSavedThenFourthFollowUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root)
        let fake = FakeAIProvider(responses: Array(repeating: .init(content: PracticeVariantTests.tiles(lab.a)), count: 5))
        let job = JobRunner(store: lab.store, providers: [fake])
        let old = try await lab.open()
        try await lab.confirm(old, [lab.a: .missed])
        lab.drive(old, job)
        try await until { old.variant != nil }
        let saved = try #require(old.variant)
        old.round?.stop()
        lab.controller.workspace = try await LibraryStore(rootURL: root).workspace(lab.module.id)
        let session = try await lab.open()
        let round = try #require(session.round)
        defer { round.stop() }
        #expect(session.current == nil && session.tasks.isEmpty)
        lab.drive(session, job)
        try await until { session.variant == saved }
        #expect(session.tasks.count == 1 && session.current?.task.id == saved.id)
        #expect(await fake.requests.count == 1)
        for count in 2...5 {
            try await lab.confirm(session, [lab.a: .missed])
            lab.drive(session, job)
            lab.drive(session, job)
            try await until { session.current != nil || round.stage.interrupted }
            try #require(session.current != nil)
            #expect(lab.controller.workspace.variants?.count == count)
            #expect(await fake.requests.count == count)
        }
        try await lab.confirm(session, [lab.a: .gotIt])
        lab.drive(session, job)
        #expect(session.ended && round.stage == .complete)
        let latest = try await LibraryStore(rootURL: root).workspace(lab.module.id)
        #expect(latest.practice?.attempts.count == 6 && latest.variants?.count == 5)
        #expect(latest.practice?.goodSessions[lab.a] == 1)
        #expect(VariantScope(module: lab.module, workspace: latest, catalog: PracticeCatalog(latest),
                            topicID: lab.topic.id, skillID: lab.a) == nil)
        #expect(await fake.requests.last?.prompt.hasPrefix("TOPIC ") == true)
    }

    @Test func revisitingSavedQueueAfterSkippingNewest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root)
        let fake = FakeAIProvider(responses: Array(repeating: .init(content: PracticeVariantTests.tiles(lab.a)), count: 2))
        let job = JobRunner(store: lab.store, providers: [fake])
        let first = try await lab.open()
        await first.skipEmptyQuestion()
        lab.drive(first, job)
        try await until { first.variant != nil }
        let old = try #require(first.variant)
        await first.skipEmptyQuestion()
        lab.drive(first, job)
        try await until { first.current != nil }
        let newer = try #require(first.variant)
        #expect(old.id != newer.id)
        first.round?.stop()
        let next = try await lab.open()
        let round = try #require(next.round)
        defer { round.stop() }
        await next.skipEmptyQuestion()
        lab.drive(next, job)
        try await until { next.variant == newer && round.stage == .ready }
        await next.skipEmptyQuestion()
        lab.drive(next, job)
        try await until { next.variant == old }
        try await lab.confirm(next, [lab.a: .gotIt])
        lab.drive(next, job)
        #expect(round.stage == .complete)
        #expect(await fake.requests.count == 2)
        let saved = try await lab.store.workspace(lab.module.id)
        #expect(saved.practice?.attempts.map(\.taskID) == [old.id])
        #expect(saved.practice?.goodSessions == [lab.a: 1])
    }

    @Test func mixedEvidenceClosesOnlyDemonstratedSkills() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root, mixed: true)
        let session = try await lab.open()
        let round = try #require(session.round)
        defer { round.stop() }
        let mixed = #"{"skill":"\#(lab.b)","coverage":"tiles","question":"Count the tiles in groups of two and three. Find the cost at two euros per tile.","key":{"kind":"number","value":"10"},"sources":[1],"solution":"Five tiles at two euros each cost ten euros.","rubrics":[{"skill":"\#(lab.a)","step":"Count the tiles","criterion":"Add the two quantities.","source":1},{"skill":"\#(lab.b)","step":"Find the cost","criterion":"Multiply by the unit price.","source":1}]}"#
        let fake = FakeAIProvider(responses: [mixed, PracticeVariantTests.tiles(lab.a), mixed].map { .init(content: $0) })
        let job = JobRunner(store: lab.store, providers: [fake])
        lab.drive(session, job)
        try await until { round.stage == .ready }
        #expect(round.target == lab.b)
        await session.skipEmptyQuestion()
        lab.drive(session, job)
        try await until { session.variant != nil && round.stage == .ready }
        #expect(round.target == lab.a)
        #expect(await fake.requests.count == 2)
        #expect(lab.controller.workspace.variants?.count == 1)
        try await lab.confirm(session, [lab.a: .gotIt, lab.b: .missed])
        #expect(round.needed(session) == [lab.b])
        lab.drive(session, job)
        try await until { session.current != nil }
        #expect(session.variant?.skillID == lab.b)
        #expect(lab.controller.workspace.variants?.map(\.skillID) == [lab.b, lab.b])
        #expect(await fake.requests.count == 3)
        try await lab.confirm(session, [lab.b: .gotIt])
        lab.drive(session, job)
        #expect(round.stage == .complete && session.ended)
        #expect(lab.controller.workspace.practice?.goodSessions == [lab.a: 1, lab.b: 1])
        let recap = PracticeRun(session: session)
        #expect(recap.rows.first { $0.id == lab.a }?.marks.count == 1)
        #expect(recap.rows.first { $0.id == lab.b }?.marks.count == 2)
    }

    @Test func solidAndUntestedDoNotShareCoverage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root, mixed: true)
        let initial = try await lab.open()
        let sheet = try #require(initial.sheets.first)
        // Preserve a previously Solid legacy skill alongside an untested one.
        let task = try #require(initial.current?.task)
        for _ in 0..<2 {
            let legacy = PracticeAttempt(sessionID: UUID(), scope: initial.scope, task: task,
                                         responses: [.init(answers: [.text("Five")], verdict: .gotIt, helped: false)])
            lab.controller.workspace = try await lab.store.savePracticeAttempt(legacy, moduleID: lab.module.id,
                revision: lab.controller.workspace.revision, pilot: sheet)
        }
        let session = try await lab.open()
        let round = try #require(session.round)
        #expect(round.needed(session) == [lab.b])
        #expect(session.before.mastery(for: lab.a).level == .solid)
        #expect(session.tasks.isEmpty)
        let candidate = PracticeVariantTests.tiles(lab.b)
        let runner = JobRunner(store: lab.store, providers: [FakeAIProvider(responses: [.init(content: candidate)])])
        lab.drive(session, runner)
        try await until { session.current != nil }
        #expect(session.variant?.skillID == lab.b)
        try await lab.confirm(session, [lab.b: .gotIt])
        #expect(round.needed(session).isEmpty)
        #expect(lab.controller.workspace.practice?.goodSessions == [lab.a: 2, lab.b: 1])
    }

    @Test(arguments: ["invalid", "timeout", "provider", "replacement"])
    func failureIsRetryable(_ path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root)
        let session = try await lab.open()
        let round = try #require(session.round)
        defer { round.stop() }
        let valid = PracticeVariantTests.tiles(lab.a)
        let invalid = valid.replacingOccurrences(of: #""sources":[1]"#, with: #""sources":[9]"#)
        let responses = path == "provider" ? [] : [invalid, path == "replacement" ? valid : invalid]
        let provider = FakeAIProvider(responses: responses.map { .init(content: $0) })
        let paused = PausedGenerator(skill: lab.a)
        if path == "timeout" { round.generationTimeout = .milliseconds(350) }
        let job = JobRunner(store: lab.store, providers: path == "timeout" ? [paused] : [provider])
        try await lab.confirm(session, [lab.a: .missed])
        lab.drive(session, job)
        lab.drive(session, job)
        try await until { session.current != nil || round.stage.interrupted }
        if path == "replacement" {
            #expect(session.variant != nil)
            #expect(await provider.requests.count == 2)
            return
        }
        let expected: TopicRound.Stage = path == "timeout" ? .timedOut : path == "invalid" ? .rejected : .failed
        #expect(round.stage == expected && session.current == nil)
        lab.drive(session, job)
        #expect(round.stage == expected)
        if path == "timeout" { await paused.resume() }
        else { #expect(await provider.requests.count == (path == "invalid" ? 2 : 1)) }
        let stored = try await lab.store.workspace(lab.module.id)
        #expect(stored.practice?.attempts == session.finished && stored.variants == nil)
        let retry = FakeAIProvider(responses: [.init(content: valid)])
        round.generationTimeout = .seconds(60)
        round.retry()
        lab.drive(session, JobRunner(store: lab.store, providers: [retry]))
        try await until { session.variant != nil }
        #expect(await retry.requests.count == 1)
        #expect(lab.controller.workspace.variants?.count == 1)
        #expect(lab.controller.workspace.practice?.attempts == session.finished)
    }
}

extension TopicRoundTests {
    @Test(arguments: ["embeddedSuccess", "embeddedMiss", "unrelated"])
    func valuationWhileWACCIsPrewarming(_ path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await roundLab(root, mixed: true)
        lab.controller.workspace = try await lab.store.changeWorkspace(lab.module.id) { @Sendable workspace, _ in
            workspace.map?.contents.topics[0].parts[0].title = "Value a business"
            workspace.map?.contents.topics[0].parts[1].title = "Compute WACC"
        }
        let session = try await lab.open()
        let round = try #require(session.round)
        defer { round.stop() }
        func exercise(_ name: String) -> AIResponse {
            .init(content: #"{"skill":"\#(lab.b)","question":"\#(name) Compute the cost of capital.","key":{"kind":"written","value":""},"sources":[1],"solution":"Weight debt and equity by their market proportions.","rubrics":[{"skill":"\#(lab.b)","step":"cost of capital","criterion":"Use appropriate weights for debt and equity.","source":1}]}"#)
        }
        let provider = FakeAIProvider(responses: [exercise("Pending drill."), exercise("Updated exercise.")])
        let runner = JobRunner(store: lab.store, providers: [provider])
        lab.drive(session, runner)
        try await until { round.stage == .ready }
        #expect(round.target == lab.b && lab.controller.workspace.variants == nil)
        let active = try #require(session.current)
        #expect(active.part.skillID == lab.a)
        var verdicts = [lab.a: PracticeVerdict.gotIt]
        if path != "unrelated" { verdicts[lab.b] = path == "embeddedSuccess" ? .gotIt : .missed }
        try await lab.confirm(session, verdicts)
        lab.drive(session, runner)
        if path == "embeddedSuccess" {
            #expect(round.stage == .complete && session.ended)
            #expect(lab.controller.workspace.variants == nil)
            #expect(await provider.requests.count == 1)
        } else {
            try await until { session.variant != nil }
            let shown = try #require(session.current)
            #expect(shown.part.prompt.hasPrefix(path == "unrelated" ? "Pending drill." : "Updated exercise."))
            #expect(await provider.requests.count == (path == "unrelated" ? 1 : 2))
            lab.drive(session, runner)
            #expect(session.current?.task == shown.task)
            #expect(lab.controller.workspace.variants?.count == 1)
        }
    }
}
