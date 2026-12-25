import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor struct ScopePracticeTests {
    private func wait(_ session: PracticeSession, line: Int = #line, _ done: () -> Bool) async throws {
        for _ in 0..<400 {
            if done() { return }
            if session.round?.stage.interrupted == true { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw AIError.limit("No practice exercise at line \(line), stage \(String(describing: session.round?.stage))")
    }

    @Test func lectureOnlyScopes() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = ProcessInfo.processInfo.environment["LECTERN_SCOPE_QA_FIXTURE"]
        var root = temp.appendingPathComponent("Library")
        if let fixture {
            let dir = URL(fileURLWithPath: fixture).resolvingSymlinksInPath()
            try #require(dir.deletingLastPathComponent().lastPathComponent == "fixtures" && dir.lastPathComponent.count == 64)
            root = dir.appendingPathComponent("Library")
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let instructions = "Sessions 1–3 support MCQ and cases. Sessions 4–5 are MCQ only."
        let id = try await store.createModule(name: "Trade seminar", instructions: instructions).id
        func source(_ slot: Int, _ title: String, _ fact: String) async throws -> (TopicMap.Part, String) {
            let url = temp.appendingPathComponent("Session \(slot).pdf")
            let data = try CitedPracticeTests().pdf([fact, "OFF_TOPIC_SENTINEL"])
            try data.write(to: url)
            let lecture = try await store.importPDF(from: url, moduleID: id, slot: slot)
            return (.init(title: title, sources: [.init(lectureID: lecture.id, page: 1)]), try LibraryLayout.assetHash(store.sourceURL(moduleID: id, lectureID: lecture.id)))
        }
        let (offer, firstDigest) = try await source(1, "Identify an offer", "An offer communicates an intent to be bound on acceptance.")
        let (duty, fourthDigest) = try await source(4, "Identify a tariff", "A tariff is a duty on imports.")
        let module = try await store.loadModule(moduleID: id)
        let first = TopicMap.Topic(title: "Formation", parts: [offer])
        let fourth = TopicMap.Topic(title: "Tariffs", parts: [duty])
        var hidden = TopicMap.Part(title: "Private", sources: duty.sources)
        hidden.hidden = true
        let empty = TopicMap.Topic(title: "No sources", parts: [.init(title: "Orphan", sources: []), hidden])
        let contracts = TopicMap.Group(name: "Contracts", topicIDs: [first.id])
        let trade = TopicMap.Group(name: "Imports", topicIDs: [fourth.id])
        let none = TopicMap.Group(name: "Unlinked", topicIDs: [empty.id])
        let controller = TopicController(moduleID: id)
        controller.workspace = try await store.changeWorkspace(id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.readings[offer.sources[0].lectureID] = .init(digest: firstDigest, skills: [])
            map.readings[duty.sources[0].lectureID] = .init(digest: fourthDigest, skills: [])
            map.contents.topics = [first, fourth, empty]
            map.contents.themes = [contracts, trade, none]
            for i in map.contents.topics.indices {
                map.contents.topics[i].detail = .init(explanation: "Review the lecture examples.", question: "Which rule applies?", answer: "Read the facts.")
            }
            workspace.map = map
        }
        let caseDraft = #"{"skill":"\#(offer.id)","question":"A seller intends to be bound on acceptance. Is this an offer?","key":{"kind":"written","value":""},"solution":"Yes, the seller intends to be bound.","sources":[1],"rubrics":[{"skill":"\#(offer.id)","step":"an offer","criterion":"Recognise the intention to be bound.","source":1}]}"#
        let mcq = #"{"skill":"\#(duty.id)","question":"Which is a tariff? Choose one letter.\nA. Import duty\nB. Sales rebate","key":{"kind":"written","value":""},"solution":"A. The tax on imports is a tariff.","sources":[1],"rubrics":[{"skill":"\#(duty.id)","step":"a tariff","criterion":"Identify the duty on imports.","source":1}]}"#
        if fixture != nil {
            try Data(offer.id.uuidString.utf8).write(to: root.appendingPathComponent("lectern-format-target"))
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"))
            try JSONEncoder().encode([offer.id.uuidString: caseDraft, duty.id.uuidString: mcq])
                .write(to: root.appendingPathComponent("lectern-practice-replies.json"))
            return
        }
        func open(_ scope: PracticeScope) async throws -> PracticeSession? {
            try await PracticeSession.openLinked(scope, store: store, controller: controller, topicModule: module)
        }
        let workspace = controller.workspace
        let catalog = controller.catalog
        #expect(workspace.files.isEmpty)
        let targets = catalog.targets(in: .module, workspace: workspace, module: module)
        #expect(targets.map(\.skill) == [offer.id, duty.id])
        #expect(ModulePracticeAction.caption(controller.modulePractice.plan(now: .now), targets: targets).contains("lecture slides"))
        #expect(TopicIndex.sourceLabel(targets) == "AI · cited slides")
        #expect(try await open(.theme(none.id)) == nil)
        var excluded = workspace
        excluded.excludedLectures = Set(module.lectureIDs)
        #expect(PracticeCatalog(excluded).targets(in: .module, workspace: excluded, module: module).isEmpty)
        let fake = FakeAIProvider(responses: [.init(content: caseDraft), .init(content: mcq)])
        let runner = JobRunner(store: store, providers: [fake])
        func drive(_ session: PracticeSession) {
            session.round?.drive(session, controller: controller, module: module, runner: runner,
                                 store: store, backend: .claudeCLI, model: "opus")
        }
        func confirm(_ session: PracticeSession, _ answer: String) async throws {
            session.answers = [.text(answer)]
            await session.submit()
            session.verdict = .gotIt
            await session.advance { try await session.save($0, controller: controller, store: store) }
            try #require(session.error == nil && session.current == nil)
        }
        let all = try #require(try await open(.module))
        #expect(all.tasks.isEmpty && all.round?.skills == [offer.id, duty.id])
        drive(all)
        try await wait(all) { all.round?.stage == .ready && all.current != nil }
        #expect(all.variant?.topicID == first.id)
        try await confirm(all, "Yes")
        drive(all)
        try await wait(all) { all.variant?.topicID == fourth.id }
        #expect(all.current?.part.prompt.contains("A. Import duty") == true)
        all.round?.stop()
        let requests = await fake.requests
        try #require(requests.count == 2)
        for (index, request) in requests.enumerated() {
            #expect(request.pdf == nil && request.prompt.contains(instructions))
            #expect(request.prompt.contains("Lecture slot \(index == 0 ? 1 : 4), Session"))
            #expect(request.prompt.contains("multiple-choice-only") && !request.prompt.contains("OFF_TOPIC_SENTINEL"))
            #expect(!request.prompt.contains(index == 0 ? "duty on imports" : "intent to be bound"))
        }
        let theme = try #require(try await open(.theme(trade.id)))
        #expect(theme.round?.skills == [duty.id] && theme.topics.map(\.id) == [fourth.id])
        drive(theme)
        try await wait(theme) { theme.current != nil }
        #expect(theme.variant?.id == all.variant?.id)
        #expect(await fake.requests.count == 2)
        let task = try #require(theme.current?.task)
        let invalid = PracticeAttempt(sessionID: UUID(), scope: .theme(contracts.id), task: task,
                                      responses: [.init(answers: [.text("A")], verdict: .gotIt, helped: false)])
        await #expect(throws: LectureError.staleSnapshot) {
            try await store.savePracticeAttempt(invalid, moduleID: id, revision: controller.workspace.revision)
        }
        try await confirm(theme, "A")
        drive(theme)
        #expect(theme.round?.stage == .complete)
        let saved = try await store.workspace(id)
        #expect(saved.practice?.attempts.map(\.scope) == [.module, .theme(trade.id)])
        #expect(saved.practice?.goodSessions == [offer.id: 1, duty.id: 1])
        controller.workspace = try await store.changeWorkspace(id) { @Sendable workspace, _ in
            workspace.excludedLectures = Set(module.lectureIDs)
        }
        #expect(try await open(.module) == nil)
        #expect(try await open(.theme(trade.id)) == nil)
    }
}
