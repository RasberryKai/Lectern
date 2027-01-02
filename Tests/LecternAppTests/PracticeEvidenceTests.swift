import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

private actor PausedPracticeProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private(set) var requests = [AIRequest]()
    private(set) var cancelled = 0
    private var replies = [Int: String]()

    func release(_ number: Int, with reply: String) { replies[number] = reply }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        requests.append(request)
        let number = requests.count
        do {
            for _ in 0..<1200 {
                try Task.checkCancellation()
                if let reply = replies[number] { return .init(content: reply) }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw AIError.transport("Fixture timeout")
        } catch {
            if Task.isCancelled { cancelled += 1 }
            throw error
        }
    }

    func waitFor(_ count: Int) async throws {
        for _ in 0..<600 where requests.count < count { try await Task.sleep(for: .milliseconds(5)) }
        try #require(requests.count == count)
    }
}

private actor DelayedGrade: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private var pending: CheckedContinuation<AIResponse, Never>?
    var waiting: Bool { pending != nil }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.outputSchemaOverride?.contains("workedAnswer") == true {
            return .init(content: #"{"parts":[{"part":1,"sufficientContext":true,"workedAnswer":"Find margin."},{"part":2,"sufficientContext":true,"workedAnswer":"Divide."}]}"#)
        }
        return await withCheckedContinuation { pending = $0 }
    }

    func finish(_ content: String) {
        pending?.resume(returning: .init(content: content))
        pending = nil
    }
}

@MainActor struct PracticeEvidenceTests {
    let margin = TopicMap.Part(title: "Contribution margin", sources: [])
    let volume = TopicMap.Part(title: "Break-even volume", sources: [])
    let unrelated = TopicMap.Part(title: "Inventory turnover", sources: [])
    let work = "20 - 12 = 6\n120 / 6 = 20"
    let question = "Price is 20, variable cost 12 and fixed costs 120. Find the unit margin and break-even volume. Show both steps."

    @MainActor struct Lab {
        let store: LibraryStore
        let module: Module
        let controller: TopicController
        let topic: TopicMap.Topic

        func open() async throws -> PracticeSession {
            let session = try await PracticeSession.openLinked(.module, store: store, controller: controller)
            return try #require(session)
        }

        func save(_ session: PracticeSession) async {
            await session.advance { try await session.save($0, controller: controller, store: store) }
        }

        func grade(_ session: PracticeSession, runner: JobRunner, template: String = PracticePrompt.grading.standard) async throws {
            let item = try #require(session.current)
            session.grade(item, controller: controller, module: module, runner: runner,
                          backend: .claudeCLI, model: "opus", template: template)
            await session.grading?.value
        }
    }

    private func lab(_ root: URL, multipart: Bool = false, fourParts: Bool = false) async throws -> Lab {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let created = try await store.createModule(name: "Cost accounting")
        let instruction = "Use consistent currency units."
        let configured = try await store.updateModuleSettings(moduleID: created.id, name: created.name, plannedLectureCount: 1,
                                                               examDate: nil, instructions: instruction)
        let url = root.deletingLastPathComponent().appendingPathComponent("Margin.pdf")
        let pdf = try CitedPracticeTests().pdf(["Contribution margin is price less variable cost. Divide fixed costs by margin."])
        try pdf.write(to: url)
        let lecture = try await store.importPDF(from: url, moduleID: configured.id)
        let module = try await store.loadModule(moduleID: configured.id)
        let digest = try LibraryLayout.assetHash(store.sourceURL(moduleID: module.id, lectureID: lecture.id))
        let extra = fourParts ? " (c) Verify the margin. (d) Explain your result." : ""
        let prompt = multipart ? "Price 20, variable cost 12, fixed costs 120. (a) Find the unit margin. (b) Use your result to find break-even volume." + extra : question
        let sheet = try CitedPracticeTests().pdf([prompt])
        let file = PracticeFile(name: "Costs", kind: .exercises, questions: [.init(page: 1, text: prompt, type: "Exercise")],
                                pageCount: 1, digest: PromptBuilder.hash(sheet))
        _ = try await store.addPractice([(file, sheet)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        let topic = TopicMap.Topic(title: "Cost analysis", parts: [margin, volume, unrelated])
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.readings[lecture.id] = .init(digest: digest, skills: [])
            map.contents.themes = []
            map.contents.topics = [topic]
            map.contents.topics[0].detail = .init(explanation: "Work through price, unit cost and volume.",
                                                  question: "What is margin?", answer: "Price less variable cost.")
            map.contents.topics[0].parts[0].sources = [.init(lectureID: lecture.id, page: 1)]
            // Exercise libraries created by the original matcher have just one link.
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: topic.parts[0].id)]
            map.material = [file.id: .exercises]
            workspace.map = map
            if multipart {
                let starts = ["(a) Find", "(b) Use"] + (fourParts ? ["(c) Verify", "(d) Explain"] : [])
                workspace.files[0].layouts = [0: ExerciseLayout(partStarts: starts, mathSpans: [])]
            }
            workspace.files[0].review = .init(finished: true)
        }
        let refreshed = try await JobRunner(store: store, providers: []).generateMap(module.id, backend: .claudeCLI,
            model: "opus", automatic: true) { _, _, _ in }
        #expect(refreshed == controller.workspace)
        return Lab(store: store, module: module, controller: controller, topic: topic)
    }

    private func diagnosis(_ session: PracticeSession, uncertain: Bool = false) throws -> String {
        let rows = try #require(session.review?.rows)
        let results = rows.map { row -> [String: Any] in
            let first = margin.id == row.skillID
            let other = unrelated.id == row.skillID
            return ["id": row.id, "skillID": row.skillID.uuidString, "certain": !uncertain && !other,
                    "decision": other ? "unassessed" : first ? "error" : "carried",
                    "quote": other ? "" : first ? "20 - 12 = 6" : "120 / 6 = 20",
                    "reason": other ? "No evidence." : first ? "Subtraction error." : "Correct method using the earlier value."]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["rating": uncertain ? "unassessed" : "partial", "feedback": "Check the unit margin.", "observations": results], options: [.withoutEscapingSlashes]), as: UTF8.self)
    }

    @Test func returnFollowsBackgroundChecksAcrossVisits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"), multipart: true, fourParts: true)
        let session = try await lab.open()
        let provider = PausedPracticeProvider()
        let runner = JobRunner(store: lab.store, providers: [provider])
        let first = try #require(session.current)
        try #require(first.task.visibleParts == [0,1,2,3])
        session.prepareReference(first, controller: lab.controller, runner: runner, backend: .claudeCLI, model: "opus")
        try await provider.waitFor(1)
        let refs = (1...4).map { ["part": $0, "sufficientContext": true, "workedAnswer": "Subtract twelve."] as [String: Any] }
        await provider.release(1, with: String(decoding: try JSONSerialization.data(withJSONObject: ["parts": refs]), as: UTF8.self))
        var checks = [Task<Void, Never>]()
        var replies = [String: String]()
        for i in 0..<3 {
            let item = try #require(session.current)
            session.answers = [.text(work)]
            await session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                      backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
            checks.append(try #require(session.grading))
            #expect(session.primaryAction(for: item) == nil)
            let rubric = try #require(session.review?.rows.first?.id)
            replies[rubric] = try diagnosis(session)
            session.selectPart(i + 1)
        }
        session.answers = [.text("Draft on D")]
        for i in 0..<3 {
            try await provider.waitFor(i + 2)
            // Reference preparation wakes all three tasks. Their order of arrival
            // at the provider is independent of the order of visits.
            let prompt = await provider.requests[i + 1].prompt
            let rubric = try #require(replies.keys.first { prompt.contains($0) })
            let matched = replies.removeValue(forKey: rubric)
            let reply = try #require(matched)
            await provider.release(i + 2, with: reply)
        }
        for check in checks { await check.value }
        #expect(replies.isEmpty)
        #expect(session.current?.index == 3 && session.responses.isEmpty)
        session.selectPart(0)
        let stale = try #require(session.current)
        let oldAction = try #require(session.primaryAction(for: stale))
        session.selectPart(3)
        session.selectPart(0)
        await session.perform(oldAction, for: stale) { _ in Issue.record("Stale visit") }
        #expect(session.responses.isEmpty)
        for i in 0..<3 {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: Key.returnKey))
            var request: (PracticeSession.PrimaryAction, PracticeSession.Item)?
            let handled = PracticePresentation.handleExerciseKey(key, editing: false, session: session,
                select: { _, _ in Issue.record("Return moved without confirmation") }, perform: { request = ($0, $1) })
            #expect(handled)
            let (action, item) = try #require(request)
            #expect(item.index == i && session.result == .partial)
            await session.perform(action, for: item) { _ in Issue.record("D unfinished") }
            #expect(session.current?.index == i + 1 && session.responses.count == i + 1)
            #expect(session.responses[i]?.observations?.first?.verdict == .missed)
        }
        #expect(session.answers == [.text("Draft on D")] && session.finished.isEmpty)
        #expect(await provider.requests.count == 4)
    }

    @Test func moduleEvidence() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        if let location = ProcessInfo.processInfo.environment["LECTERN_EVIDENCE_QA_FIXTURE"] {
            let fixture = URL(fileURLWithPath: location).resolvingSymlinksInPath()
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures" && fixture.lastPathComponent.count == 64)
            let root = fixture.appendingPathComponent("Library")
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            let parts = ProcessInfo.processInfo.environment["LECTERN_MULTIPART_QA"]
            let fixtureLab = try await lab(root, multipart: parts == "1" || parts == "4", fourParts: parts == "4")
            if ProcessInfo.processInfo.environment["LECTERN_MASTERY_QA"] == "1" {
                let other = TopicMap.Topic(title: "Sales planning", parts: [volume])
                _ = try await fixtureLab.store.changeWorkspace(fixtureLab.module.id) { @Sendable workspace, _ in
                    workspace.map?.contents.topics[0].parts.remove(at: 1)
                    workspace.map?.contents.topics.append(other)
                }
            }
            try Data(margin.id.uuidString.utf8).write(to: root.appendingPathComponent("lectern-format-target"))
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"))
            return
        }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let initial = lab.controller.workspace
        let session = try await lab.open()
        session.answers = [.text(work)]
        await session.submit()
        let reply = try diagnosis(session)
        let fake = FakeAIProvider(responses: [.init(content: reply.replacingOccurrences(of: margin.id.uuidString, with: UUID().uuidString)),
                                               .init(content: reply)])
        let job = JobRunner(store: lab.store, providers: [fake])
        let suite = "Lectern.PracticeEvidence.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prompt = PracticePrompt.grading
        try prompt.save("GRADE CUSTOM\n" + prompt.standard, in: defaults)
        try await lab.grade(session, runner: job, template: prompt.effective(in: defaults))
        #expect(session.review?.failure == true)
        #expect(session.review?.rows.compactMap(\.verdict).isEmpty == true)
        try prompt.save(prompt.standard, in: defaults)
        try await lab.grade(session, runner: job, template: prompt.effective(in: defaults))
        let requests = await fake.requests
        #expect(requests.count == 2 && requests[0].prompt.contains("GRADE CUSTOM") && !requests[1].prompt.contains("GRADE CUSTOM"))
        #expect(requests.allSatisfy { $0.prompt.contains(lab.module.instructions) && $0.prompt.contains("120 / 6") && $0.pdf == nil })
        #expect(session.review?.rows.map(\.verdict) == [.missed, .gotIt, nil])
        #expect(session.review?.rows[1].carried == true)
        #expect(try await lab.store.workspace(lab.module.id) == initial)
        await lab.save(session)
        let reopened = try await LibraryStore(rootURL: lab.store.rootURL).workspace(lab.module.id)
        let record = try #require(reopened.practice)
        #expect(session.finished == record.attempts && record.attempts.count == 1)
        #expect(record.goodSessions == [margin.id: 0, volume.id: 1])
        let savedRows = try #require(record.attempts.first?.responses.first?.observations)
        #expect(savedRows.count == 3 && savedRows.allSatisfy { $0.reason.isEmpty && $0.quote.isEmpty && $0.proposal == nil })
        let results = record.skillHistory
        let date = try #require(record.attempts.first?.finished)
        #expect(results[margin.id]?.reviewDate(scheduling: .spaced) == date)
        #expect(results[volume.id]?.reviewDate(scheduling: .spaced) == date.addingTimeInterval(3 * 86400))
        #expect(results.values.allSatisfy { $0.reviewDate() == nil })
        #expect(lab.controller.modulePractice.plan(now: date).reviews == 0)
        let after = PracticeProgress(workspace: reopened)
        #expect(after.ratings[lab.topic.id] == 1.0 / 6)
        #expect(PracticeProgress(workspace: initial).mastery(for: margin.id).label == "Untested")
        #expect(after.mastery(for: margin.id).level == .notYet && after.mastery(for: margin.id).label == "Not yet")
        #expect(after.mastery(for: volume.id).level == .shaky && after.mastery(for: volume.id).label == "Shaky")
        #expect(after.mastery(for: lab.topic.parts[2].id).label == "Untested")
        let pilot = try #require(session.sheets.first)
        for _ in 0..<2 {
            let next = try PracticeSession.sheet(pilot, topicID: lab.topic.id, workspace: lab.controller.workspace)
            next.answers = [.text(work)]
            await next.submit()
            try await lab.grade(next, runner: JobRunner(store: lab.store, providers: [FakeAIProvider(responses: [.init(content: reply)])]))
            next.review?.rows[0].verdict = .gotIt
            await lab.save(next)
        }
        let final = lab.controller.workspace
        #expect(final.practice?.goodSessions == [margin.id: 1, volume.id: 1])
        let progress = PracticeProgress(workspace: final, linked: lab.controller.catalog)
        #expect(progress.mastery(for: margin.id).level == .shaky && progress.mastery(for: margin.id).label == "Shaky")
        #expect(progress.ratings[lab.topic.id] == 2.0 / 6 && progress.levels[lab.topic.id] == .shaky)
        #expect(final.files == initial.files && final.map == initial.map)
    }

    @Test(arguments: ["skip", "assisted", "empty", "uncertain", "revision", "instructions", "cancel"])
    func boundaries(_ mode: String) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let session = try await lab.open()
        session.answers = [.text(mode == "empty" ? "  \n" : work)]
        await session.submit()
        if mode == "assisted" {
            session.revise()
            await session.submit()
        }
        let fake = FakeAIProvider(responses: [.init(content: try diagnosis(session, uncertain: mode == "uncertain"))])
        let runner = JobRunner(store: lab.store, providers: [fake])
        if mode == "cancel" {
            let item = try #require(session.current)
            session.grade(item, controller: lab.controller, module: lab.module, runner: runner,
                          backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)
            await session.skipEmptyQuestion()
            await Task.yield()
            #expect(session.review == nil && session.finished.isEmpty)
        } else {
            try await lab.grade(session, runner: runner)
            if mode == "empty" || mode == "assisted" { #expect(await fake.requests.isEmpty) }
            if mode == "revision" {
                _ = try await lab.store.changeWorkspace(lab.module.id) { @Sendable workspace, _ in workspace.practiceOptions = PracticeSettings() }
            }
            if mode == "instructions" {
                _ = try await lab.store.updateModuleSettings(moduleID: lab.module.id, name: lab.module.name,
                                                            plannedLectureCount: 1, examDate: nil, instructions: "Changed after grading")
            }
            if mode == "skip" { await session.skipEmptyQuestion() }
            else { await lab.save(session) }
        }
        let latest = try await lab.store.workspace(lab.module.id)
        if ["revision", "instructions", "skip", "cancel"].contains(mode) {
            #expect(latest.practice == nil)
        } else {
            #expect(latest.practice?.attempts.count == 1)
            #expect(latest.practice?.goodSessions.isEmpty == true)
        }
    }

    @Test(arguments: ["check", "swap", "leave", "settings", "revision", "invalidParts"])
    func prepareOnOpen(_ path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"), multipart: true)
        let session = try await lab.open()
        let provider = PausedPracticeProvider()
        let runner = JobRunner(store: lab.store, providers: [provider])
        func openPart(_ model: String = "opus") throws -> PracticeSession.Item {
            let item = try #require(session.current)
            session.prepareReference(item, controller: lab.controller, runner: runner, backend: .claudeCLI, model: model)
            return item
        }
        let first = try openPart()
        try await provider.waitFor(1)
        #expect(!session.hasAnswer && session.grading == nil && session.comparison.state(for: first) == .loading)
        let solution = #"{"parts":[{"part":2,"sufficientContext":true,"workedAnswer":"Divide by eight."},{"part":1,"sufficientContext":true,"workedAnswer":"Subtract twelve."}]}"#
        let request = try #require(await provider.requests.first)
        #expect(request.prompt.contains("unit margin") && request.prompt.contains("break-even volume"))
        #expect(!request.prompt.contains("20 - 12 = 6") && !request.prompt.contains("Current submission:"))
        #expect(request.chatSnapshot == nil && request.pdf != nil)
        if path == "leave" {
            await session.skipEmptyQuestion()
            for _ in 0..<500 {
                if await provider.cancelled == 1 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await provider.cancelled == 1 && session.ended)
            #expect(session.comparison.state(for: first) != .loading)
            return
        }
        if path == "settings" {
            _ = try openPart("sonnet")
            try await provider.waitFor(2)
            #expect(await provider.cancelled == 1)
            #expect(await provider.requests.last?.model == "sonnet")
            await provider.release(2, with: solution)
            #expect(try await session.comparison.prepared(first) == "Subtract twelve.")
            return
        }
        if path == "revision" {
            lab.controller.workspace = try await lab.store.changeWorkspace(lab.module.id) { @Sendable value, _ in
                value.practiceOptions = PracticeSettings()
            }
            await provider.release(1, with: solution)
            await #expect(throws: (any Error).self) { try await session.comparison.prepared(first) }
            #expect(session.comparison.state(for: first) != .answer("Subtract twelve."))
            return
        }
        session.answers = [.text(work)]
        func check(_ item: PracticeSession.Item) async {
            await session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                      backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
        }
        await check(first)
        let original = try #require(session.grading)
        let firstReply = try diagnosis(session)
        if path == "swap" {
            session.selectPart(1)
            let second = try openPart()
            #expect(session.grading == nil && session.comparison.state(for: second) == .loading)
            session.answers = [.text(work)]
            await check(second)
        }
        let current = try #require(session.current)
        let pending = try #require(session.grading)
        #expect(await provider.requests.count == 1 && session.comparison.state(for: current) == .loading)
        if path == "invalidParts" {
            await provider.release(1, with: solution.replacingOccurrences(of: #""part":2"#, with: #""part":1"#))
            await pending.value
            #expect(session.review?.failure == true && session.result == .unassessed)
            #expect(await provider.requests.count == 1)
            return
        }
        await provider.release(1, with: solution)
        let secondReply = try diagnosis(session)
        var references = Set<String>()
        for number in 2...(path == "swap" ? 3 : 2) {
            try await provider.waitFor(number)
            let grade = try #require(await provider.requests.last)
            #expect(grade.prompt.contains("20 - 12 = 6"))
            let firstGrade = grade.prompt.contains("Subtract twelve.")
            #expect(firstGrade != grade.prompt.contains("Divide by eight."))
            references.insert(firstGrade ? "A" : "B")
            await provider.release(number, with: firstGrade ? firstReply : secondReply)
        }
        #expect(references == (path == "swap" ? ["A", "B"] : ["A"]))
        await pending.value
        await original.value
        #expect(session.result == .partial && session.finished.isEmpty)
        session.selectPart(path == "swap" ? 0 : 1)
        let revisited = try openPart()
        #expect(try await session.comparison.prepared(revisited) == (path == "swap" ? "Subtract twelve." : "Divide by eight."))
        if path == "swap" { #expect(session.result == .partial) }
        else { #expect(session.feedback == nil && session.review == nil) }
        #expect(await provider.requests.count == (path == "swap" ? 3 : 2))
        #expect(await provider.cancelled == 0)
    }

    @Test func powerRuleWithUnrelatedWorksheetSkill() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Calculus")
        let question = "Differentiate each function. (a) Find the derivative of x/(x+1). (b) Find the derivative of g(w)=w^-5."
        let pdf = try CitedPracticeTests().pdf([question])
        let file = PracticeFile(name: "Sheet", kind: .exercises, questions: [.init(page: 1, text: question, type: "Exercise")],
                                pageCount: 1, digest: PromptBuilder.hash(pdf))
        let quotient = TopicMap.Part(title: "Differentiate quotients with the quotient rule", sources: [])
        let topic = TopicMap.Topic(title: "Derivatives", parts: [quotient])
        _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: quotient.id)]
            workspace.map = map
            workspace.files[0].layouts = [0: ExerciseLayout(partStarts: ["(a) Find", "(b) Find"], mathSpans: [])]
        }
        let opened = try await PracticeSession.openLinked(.module, store: store, controller: controller)
        let session = try #require(opened)
        session.selectPart(1)
        let item = try #require(session.current)
        try #require(item.index == 1)
        let rubric = try #require(item.part.rubrics?.first)
        let reply = #"{"rating":"correct","feedback":"The power rule gives -5w^-6.","observations":[{"id":"\#(rubric.id)","skillID":"\#(quotient.id)","decision":"unassessed","certain":false,"quote":"","reason":"No quotient in this part."}]}"#
        let reference = #"{"parts":[{"part":1,"sufficientContext":true,"workedAnswer":"Apply the quotient rule."},{"part":2,"sufficientContext":true,"workedAnswer":"Apply the power rule."}]}"#
        let provider = FakeAIProvider(responses: [.init(content: reference), .init(content: reply)])
        let runner = JobRunner(store: store, providers: [provider])
        session.answers = [.text("-5w^-6")]
        session.prepareReference(item, controller: controller, runner: runner, backend: .claudeCLI, model: "opus")
        for _ in 0..<2 {
            await session.checkAnswer(item, controller: controller, module: module, runner: runner, backend: .claudeCLI,
                                      model: "opus", template: "CUSTOM {{context}} {{work}}")?.value
        }
        await session.grading?.value
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(!requests[0].prompt.contains("-5w^-6") && requests[0].prompt.contains("x+1"))
        #expect(requests[0].pdf != nil && requests[1].pdf == requests[0].pdf)
        #expect(requests[1].prompt.contains("CUSTOM") && requests[1].prompt.contains("-5w^-6"))
        #expect(requests[1].prompt.contains("no rubric applies") && requests[1].prompt.contains("Apply the power rule."))
        #expect(session.review?.assessment?.rating == .correct)
        #expect(session.review?.assessment?.feedback.contains("power rule") == true)
        #expect(session.review?.rows.first?.verdict == nil && session.verdict == nil)
        #expect(try await store.workspace(module.id).practice == nil)
        let checked = try #require(session.current)
        #expect(session.primaryAction(for: checked) == .proceed)
        await session.perform(.proceed, for: checked) { _ in Issue.record("Part A remains unanswered") }
        #expect(session.responses[1]?.observations?.first?.verdict == nil)
        session.selectPart(1)
        #expect(session.review?.assessment?.rating == .correct)
        session.selectPart(0)
        await session.submit()
        await session.advance { try await session.save($0, controller: controller, store: store) }
        #expect(session.finished.count == 1 && PracticeRecord.results(session.finished).isEmpty)
    }

    @Test(arguments: ["correct", "partial", "incorrect", "unassessed", "local", "blank", "helped", "stale", "retry", "cancel"])
    func checkWithoutRubric(_ mode: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Writing")
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.workspace(module.id)
        let field: PracticeTask.Field = mode == "local" ? .matching(rows: ["A"], columns: ["Yes", "No"], key: [0]) : .written
        let task = PracticeTask(source: "Lab", title: "Essay", facts: "Study", parts: [
            .init(skillID: UUID(), name: "Essay", prompt: "Explain the effect.", hint: "", solution: "Model answer for this task", field: field)])
        let session = try #require(PracticeSession(scope: .topic(UUID()), name: "Lab", topics: [], tasks: [task],
                                                   before: PracticeProgress(workspace: controller.workspace),
                                                   check: PracticeSession.Feedback.deterministic))
        session.revision = controller.workspace.revision
        let item = try #require(session.current)
        let expected = PracticeAssessment.Rating(rawValue: mode) ?? .correct
        let reply = #"{"rating":"\#(expected.rawValue)","feedback":"Review the mechanism.","observations":[]}"#
        let fake = FakeAIProvider(responses: (mode == "retry" ? ["{}", reply] : [reply]).map { .init(content: $0) })
        let runner = JobRunner(store: store, providers: [fake])
        session.prepareReference(item, controller: controller, runner: runner, backend: .claudeCLI, model: "opus")
        #expect(await fake.requests.isEmpty)
        session.answers = [.text(mode == "local" ? "0" : mode == "blank" ? "   " : "An explanation.")]
        session.helped = mode == "helped"
        if mode == "stale" { session.revision = controller.workspace.revision + 1 }
        await session.checkAnswer(item, controller: controller, module: module, runner: runner,
                                  backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
        let pending = session.grading
        if mode == "cancel" { await session.skipEmptyQuestion() }
        await pending?.value
        if ["local", "blank", "helped", "stale"].contains(mode) {
            #expect(await fake.requests.isEmpty && session.review?.assessment == nil)
            if mode == "local" { #expect(session.feedback?.suggestion == .gotIt) }
            if mode == "stale" { #expect(session.error != nil) }
            return
        }
        if mode == "cancel" {
            #expect(session.review == nil && session.finished.isEmpty && session.grading == nil)
            return
        }
        if mode == "retry" {
            #expect(session.review?.failure == true && session.review?.assessment == nil)
            for _ in 0..<2 {
                session.grade(item, controller: controller, module: module, runner: runner,
                              backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)
            }
            await session.grading?.value
        }
        let calls = await fake.requests
        #expect(calls.count == (mode == "retry" ? 2 : 1))
        #expect(calls.allSatisfy { $0.prompt.contains("Model answer for this task") && $0.prompt.contains("Candidate rubrics: []") })
        #expect(session.review?.assessment?.rating == expected && session.review?.rows.isEmpty == true)
        await session.advance { attempt in
            var record = PracticeRecord()
            try record.append(attempt, material: [task])
            #expect(record.goodSessions.isEmpty)
        }
        #expect(session.finished.count == 1 && session.answerRating(for: task) == expected)
    }

    @Test(arguments: ["red", "green", "both", "legacy", "empty", "invalid", "mixed", "unassessed"])
    func checkMultilineAnnotations(_ mode: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"))
        let session = try await lab.open()
        let item = try #require(session.current)
        let answer = "The price is twenty.\nI added the cost instead."
        let red = "added the cost"
        let green = #"The margin is \(20 - 12 = 8\)."#
        let second = "This is the amount available to cover fixed costs."
        let rows = try #require(item.part.rubrics).map { row -> [String: Any] in
            // A suggestion cannot serve as evidence, even if the grader also quotes it.
            ["id": row.id, "skillID": row.skillID.uuidString, "certain": true, "decision": "correct",
             "quote": row.skillID == margin.id ? green : "not written", "reason": "Claimed work."]
        }
        var payload: [String: Any] = ["rating": mode == "unassessed" ? "unassessed" : "partial",
                                      "feedback": "Review your method.", "observations": rows]
        switch mode {
        case "red": payload["mistake"] = red
        case "green": payload["additions"] = [green]
        case "both": payload["mistake"] = red; payload["additions"] = [green]
        case "empty": payload["mistake"] = ""; payload["additions"] = []
        case "invalid": payload["mistake"] = 123; payload["additions"] = ["content": "wrong type"]
        case "mixed":
            payload["mistake"] = "added the COST"
            payload["additions"] = [NSNull(), 4, ["bad": true], " ", answer, red, #"broken \(x"#,
                                    "https://example.org", String(repeating: "a", count: 241),
                                    "  \(green)  ", green, second, "Over the limit."] as [Any]
        case "unassessed": payload["mistake"] = red; payload["additions"] = [green]
        default: break
        }
        let reply = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        let reference = #"{"sufficientContext":true,"workedAnswer":"Subtract variable cost from price."}"#
        let provider = FakeAIProvider(responses: [.init(content: reference), .init(content: reply)])
        let runner = JobRunner(store: lab.store, providers: [provider])
        session.answers = [.text(answer)]
        await session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                  backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
        await session.grading?.value
        let assessment = try #require(session.review?.assessment)
        #expect(assessment.rating == (mode == "unassessed" ? .unassessed : .partial))
        #expect(assessment.feedback == "Review your method.")
        #expect(assessment.rows.allSatisfy { $0.proposal == nil && $0.verdict == nil })
        #expect(assessment.mistake == (["red", "both"].contains(mode) ? red : ""))
        let expected = mode == "mixed" ? [green, second] : ["green", "both"].contains(mode) ? [green] : []
        #expect(assessment.additions == expected)
        #expect(session.answers == [.text(answer)])
        #expect(await provider.requests.count == 2)
        session.tryAgain()
        #expect(session.answers == [.text(answer)] && session.review == nil)
    }

    @Test func gradingAnnotationSchema() throws {
        for backend in [AIBackend.codexCLI, .claudeCLI] {
            let data = Data(PracticeDiagnosis.schema(for: backend).utf8)
            let schema = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let required = try #require(schema["required"] as? [String])
            let props = try #require(schema["properties"] as? [String: Any])
            #expect(props["additions"] != nil && required.contains("additions") == (backend == .codexCLI))
        }
    }

    @Test(arguments: ["draft", "queue", "skip", "end", "error"])
    func backgroundPartCheck(_ path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"), multipart: true)
        let session = try await lab.open()
        let provider = PausedPracticeProvider()
        let runner = JobRunner(store: lab.store, providers: [provider])
        func check(_ item: PracticeSession.Item) -> Task<Void, Never>? {
            session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)
        }
        let first = try #require(session.current)
        session.prepareReference(first, controller: lab.controller, runner: runner, backend: .claudeCLI, model: "opus")
        try await provider.waitFor(1)
        await provider.release(1, with: #"{"parts":[{"part":1,"sufficientContext":true,"workedAnswer":"Subtract twelve."},{"part":2,"sufficientContext":true,"workedAnswer":"Divide by eight."}]}"#)
        session.answers = [.text(work)]
        let local = try #require(check(first))
        #expect(check(first) == nil)
        // Leave before even the deterministic phase has yielded its result.
        session.selectPart(1)
        await local.value
        try await provider.waitFor(2)
        session.selectPart(0)
        let a = try #require(session.grading)
        let reply = try diagnosis(session).replacingOccurrences(
            of: #""feedback":"#, with: #""mistake":"20 - 12 = 6","additions":["Include the margin per unit."],"feedback":"#)
        let revisit = try #require(session.current)
        #expect(check(revisit) == nil && session.result == nil)
        session.selectPart(1)
        let second = try #require(session.current)
        session.prepareReference(second, controller: lab.controller, runner: runner, backend: .claudeCLI, model: "opus")
        session.answers = [.text("15")]
        #expect(!session.checking && session.grading == nil && session.isCheckingPart(0))
        #expect(check(first) == nil)
        if path == "draft" || path == "error" {
            await provider.release(2, with: path == "draft" ? reply : "{}")
            await a.value
            #expect(session.isCurrent(second) && session.answers == [.text("15")])
            #expect(session.review == nil && session.feedback == nil && session.error == nil && !session.hasPendingChecks)
            session.answers = [.text("15 units")]
            session.selectPart(0)
            #expect(session.answers == [.text(work)] && session.review?.failure == (path == "error"))
            #expect(session.result == (path == "error" ? .unassessed : .partial))
            session.selectPart(1)
            #expect(session.answers == [.text("15 units")] && session.result == nil)
            #expect(await provider.requests.count == 2)
            #expect(session.responses.isEmpty && session.finished.isEmpty)
            return
        }

        await check(second)?.value
        let b = try #require(session.grading)
        #expect(check(second) == nil && session.isCheckingPart(0) && session.isCheckingPart(1))
        #expect(await provider.requests.count == 2)
        if path == "skip" || path == "end" {
            await session.leaveQuestion(ending: path == "end") { _ in Issue.record("Pending checks must not save") }
            await a.value
            await b.value
            #expect(session.ended && !session.hasPendingChecks && session.finished.isEmpty)
            #expect(try await lab.store.workspace(lab.module.id).practice == nil)
            return
        }
        let rows = try #require(session.review?.rows).map { row in
            ["id": row.id, "skillID": row.skillID.uuidString, "certain": false, "decision": "unassessed",
             "quote": "", "reason": "No method shown."] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "rating": "correct", "feedback": "Check the volume.", "observations": rows
        ])
        let secondReply = String(decoding: data, as: UTF8.self)
        await provider.release(2, with: reply)
        await a.value
        try await provider.waitFor(3)
        let lastRequest = try #require(await provider.requests.last)
        #expect(!lastRequest.prompt.contains("Include the margin per unit."))
        #expect(lastRequest.prompt.contains("Divide by eight.") && lastRequest.prompt.contains(#"Current submission: "15""#))
        #expect(session.isCurrent(second) && session.result == nil && session.grading != nil)
        session.selectPart(0)
        #expect(session.result == .partial && session.review?.assessment?.feedback == "Check the unit margin.")
        #expect(session.review?.assessment?.additions == ["Include the margin per unit."])
        #expect(session.review?.assessment?.mistake == "20 - 12 = 6")
        #expect(session.answers == [.text(work)])
        #expect(session.responses.isEmpty && session.completedParts == 0)
        await lab.save(session)
        #expect(session.current?.index == 1 && session.grading != nil && session.completedParts == 1)
        await provider.release(3, with: secondReply)
        await b.value
        #expect(session.result == .correct && session.review?.assessment?.feedback == "Check the volume.")
        #expect(session.review?.assessment?.additions == [] && session.review?.assessment?.mistake == "")
        #expect(session.answers == [.text("15")] && !session.hasPendingChecks)
        await lab.save(session)
        #expect(await provider.requests.count == 3)
        #expect(await provider.cancelled == 0)
        let record = try #require(try await lab.store.workspace(lab.module.id).practice)
        #expect(record.attempts.count == 1 && record.attempts.first?.responses.count == 2)
        let persisted = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!persisted.contains("Include the margin per unit."))
    }

    @Test(arguments: ["revision", "edit", "cancel", "skip", "part", "timeout", "end", "newSession"])
    func lateGradesAreDiscarded(_ action: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"), multipart: true)
        let session = try await lab.open()
        let item = try #require(session.current)
        if action == "timeout" { session.checkTimeout = .milliseconds(750) }
        let provider = DelayedGrade()
        let runner = JobRunner(store: lab.store, providers: [provider])
        session.answers = [.text(work)]
        await session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                  backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
        let pending = try #require(session.grading)
        for _ in 0..<400 {
            if await provider.waiting { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await provider.waiting)
        let reply = try diagnosis(session)
        await session.advance { _ in Issue.record("Confirmed during grading") }
        switch action {
        case "revision":
            lab.controller.workspace = try await lab.store.changeWorkspace(lab.module.id) { @Sendable value, _ in
                value.practiceOptions = PracticeSettings()
            }
        case "edit": session.revise()
        case "cancel": session.cancelGrading()
        case "skip", "end", "newSession":
            session.selectPart(1)
            await session.leaveQuestion(ending: action != "skip") { _ in Issue.record("No grade to persist") }
            #expect(session.ended)
        case "timeout":
            try await Task.sleep(for: .milliseconds(800))
            #expect(session.review?.failure == true && session.answers == [.text(work)])
        default:
            session.selectPart(1)
            session.selectPart(0)
            session.answers = [.text("Newer answer")]
        }
        let replacement = action == "newSession" ? try await lab.open() : nil
        replacement?.answers = [.text(work)]
        await provider.finish(reply)
        await pending.value
        #expect(replacement?.review == nil && replacement?.feedback == nil)
        #expect(session.grading == nil && session.review?.assessment == nil)
        #expect(session.responses.isEmpty && session.finished.isEmpty)
        if action == "revision" { #expect(session.error != nil) }
        if action == "cancel" { #expect(session.review?.cancelled == true) }
        if action == "part" {
            #expect(session.feedback == nil && session.review == nil && session.answers == [.text("Newer answer")])
        }
    }

    @Test func validationAndTemplates() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let session = try await lab.open()
        session.answers = [.text(work)]
        await session.submit()
        let item = try #require(session.current)
        let input = try #require(PracticeSubmission(task: item.task, index: 0, answers: session.answers, earlier: [:], generated: false))
        let good = try diagnosis(session)
        let prompt = try input.prompt(module: lab.module, template: "Custom {{context}} {{work}}")
        #expect(prompt.contains(#"inline LaTeX delimited by \( and \)"#))
        #expect(prompt.contains(#"The factor is \\(t^{2} \\cdot x\\)."#))
        #expect(prompt.contains("Never add delimiters or change notation in mistake or quote"))
        var payload = try #require(JSONSerialization.jsonObject(with: Data(good.utf8)) as? [String: Any])
        let formula = #"The margin is \(20 - 12 = 8\)."#
        let reason = #"Compute \(\frac{120}{8}\) after correcting the margin."#
        payload["feedback"] = formula
        payload["mistake"] = "20 - 12 = 6"
        var observations = try #require(payload["observations"] as? [[String: Any]])
        observations[0]["reason"] = reason
        payload["observations"] = observations
        let parsed = try JSONDecoder().decode(PracticeDiagnosis.self, from: JSONSerialization.data(withJSONObject: payload))
        let checked = try parsed.validated(for: input)
        #expect(checked.feedback == formula && checked.rows.first?.reason == reason)
        #expect(checked.mistake == "20 - 12 = 6" && checked.rows.first?.quote == "20 - 12 = 6")
        #expect(PracticeText(checked.feedback, feedback: true).preview == formula)
        #expect(PracticeText(reason, feedback: true).preview == reason)
        let missingQuote = good.replacingOccurrences(of: #""feedback":"#, with: #""mistake":"missing text","feedback":"#)
        let unmatched = try JSONDecoder().decode(PracticeDiagnosis.self, from: Data(missingQuote.utf8))
        #expect(try unmatched.validated(for: input).mistake.isEmpty)
        let invented = good.replacingOccurrences(of: "20 - 12", with: "invented")
        let retained = try JSONDecoder().decode(PracticeDiagnosis.self, from: Data(invented.utf8)).validated(for: input)
        #expect(retained.rows.first?.verdict == nil && retained.rows[1].verdict == .gotIt && retained.rating == .partial)
        let id = try #require(session.review?.rows.first?.id)
        for bad in [good.replacingOccurrences(of: "partial", with: "unrecognized"),
                    good.replacingOccurrences(of: "Check the unit margin.", with: "  "),
                    good.replacingOccurrences(of: id, with: "foreign"),
                    good.replacingOccurrences(of: margin.id.uuidString, with: UUID().uuidString),
                    good.replacingOccurrences(of: "\"certain\":", with: "\"extra\":0,\"certain\":"),
                    good.replacingOccurrences(of: "carried", with: "unknown"), #"{"observations":[]}"#] {
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(PracticeDiagnosis.self, from: Data(bad.utf8)).validated(for: input)
            }
        }
        for kind in PracticePrompt.allCases {
            #expect(kind.valid(kind.standard))
            for invalid in ["", "No fields", kind.standard + "{{context}}", kind.standard + "{{unknown}}",
                            kind.standard + "{{", kind.standard + "}}", String(repeating: "a", count: 12_001) + kind.standard] {
                #expect(!kind.valid(invalid))
            }
        }
        #expect(!PracticePrompt.grading.valid("Only {{context}}"))
        #expect(try PracticePrompt.grading.render("First {{context}} then {{work}}", context: "{{work}}", work: "{{context}}")
                == "First {{work}} then {{context}}")
    }

    @Test func followThroughAcrossSubparts() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"), multipart: true)
        let session = try await lab.open()
        try #require(session.current?.task.parts.count == 2)
        session.answers = [.text("20 - 12 = 6")]
        await session.submit()
        session.review?.rows[0].verdict = .missed
        await lab.save(session)
        #expect(session.current?.index == 1)
        session.answers = [.text("120 / 6 = 20")]
        await session.submit()
        let initial = try diagnosis(session)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(initial.utf8)) as? [String: Any])
        var rows = try #require(json["observations"] as? [[String: Any]])
        rows[0]["decision"] = "unassessed"
        rows[0]["quote"] = ""
        json["observations"] = rows
        let second = try JSONSerialization.data(withJSONObject: json)
        let fake = FakeAIProvider(responses: [.init(content: String(decoding: second, as: UTF8.self))])
        try await lab.grade(session, runner: JobRunner(store: lab.store, providers: [fake]))
        #expect(await fake.requests.first?.prompt.contains("20 - 12 = 6") == true)
        #expect(session.review?.rows[1].carried == true)
        await lab.save(session)
        #expect(PracticeRecord.results(session.finished) == [margin.id: .missed, volume.id: .gotIt])
    }

    @Test func generatedPartsKeepSeparateKeysAndTopicEvidence() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let outsider = TopicMap.Part(title: "Other topic only", sources: [])
        let other = TopicMap.Topic(title: "Unrelated worksheet", parts: [outsider])
        lab.controller.workspace = try await lab.store.changeWorkspace(lab.module.id) { @Sendable value, _ in
            value.map?.contents.topics.append(other)
            value.map?.contents.evidence.append(.init(fileID: value.files[0].id, question: 1, partID: outsider.id))
            value.map?.contents.topics[0].parts[2].hidden = true
        }
        let opened = try await PracticeSession.openLinked(.topic(lab.topic.id), store: lab.store,
            controller: lab.controller, topicModule: lab.module)
        let session = try #require(opened)
        let round = try #require(session.round)
        defer { round.stop() }
        #expect(round.skills == [margin.id])
        let file = try #require(session.current)
        #expect(file.part.rubrics?.map(\.skillID) == [margin.id, volume.id])
        session.answers = [.text(work)]
        await session.submit()
        session.choose(.missed, skill: margin.id)
        await lab.save(session)
        let baseline = lab.controller.workspace
        func scope(_ workspace: ModuleWorkspace, target: UUID) -> VariantScope? {
            VariantScope(module: lab.module, workspace: workspace, catalog: PracticeCatalog(workspace),
                         topicID: lab.topic.id, skillID: target, topicFocus: [target])
        }
        #expect(scope(baseline, target: outsider.id) == nil && scope(baseline, target: unrelated.id) == nil)
        let choice = try #require(scope(baseline, target: margin.id))
        let context = #"A shop sells an item at \(20\) euros. Variable cost is \(12\) and fixed costs are \(120\)."#
        let content = #"""
        {"skill":"\#(margin.id)","context":"A shop sells an item at \\(20\\) euros. Variable cost is \\(12\\) and fixed costs are \\(120\\).","sources":[1],"parts":[
          {"question":"Find the unit margin.","solution":"Subtract twelve from twenty to obtain eight.","key":{"kind":"number","value":"8"},"rubrics":[{"skill":"\#(margin.id)","step":"unit margin","criterion":"Subtract the variable cost from the price.","source":1}]},
          {"question":"Find the break-even volume.","solution":"Divide the fixed costs by eight to obtain fifteen.","key":{"kind":"number","value":"15"},"rubrics":[{"skill":"\#(volume.id)","step":"break-even volume","criterion":"Divide rent by the margin.","source":1}]},
          {"question":"Explain why the break-even volume covers rent.","solution":"At fifteen units, total margin equals rent.","key":{"kind":"written","value":""},"rubrics":[{"skill":"\#(volume.id)","step":"break-even volume","criterion":"Explain how the total margin equals fixed costs.","source":1}]}]}
        """#
        for invalid in [content.replacingOccurrences(of: volume.id.uuidString, with: UUID().uuidString),
                        content.replacingOccurrences(of: volume.id.uuidString, with: unrelated.id.uuidString),
                        content.replacingOccurrences(of: #""step":"unit margin""#, with: #""step":"break-even volume""#),
                        content.replacingOccurrences(of: #""value":"8""#, with: #""value":"NaN""#),
                        content.replacingOccurrences(of: #""source":1"#, with: #""source":2"#)] {
            let fake = FakeAIProvider(responses: [.init(content: invalid)])
            await #expect(throws: VariantFailure.self) {
                try await JobRunner(store: lab.store, providers: [fake]).practiceVariant(choice, backend: .claudeCLI, model: "opus")
            }
        }
        #expect(try await lab.store.workspace(lab.module.id) == baseline)
        let provider = PausedPracticeProvider()
        let runner = JobRunner(store: lab.store, providers: [provider])
        await provider.release(1, with: content)
        round.drive(session, controller: lab.controller, module: lab.module, runner: runner, store: lab.store,
                    backend: .claudeCLI, model: "opus")
        for _ in 0..<500 where session.variant == nil { try await Task.sleep(for: .milliseconds(5)) }
        let variant = try #require(session.variant)
        let task = variant.task
        #expect(task.facts == context && task.parts.count == 3)
        #expect(task.parts.indices.map { PracticeRun.part(task, $0) } == ["A","B","C"])
        #expect(task.parts.map { $0.rubrics?.map(\.skillID) ?? [] } == [[margin.id],[volume.id],[volume.id]])
        let reopened = try await LibraryStore(rootURL: lab.store.rootURL).workspace(lab.module.id)
        let pending = try #require(scope(reopened, target: margin.id))
        let (same, _) = try await runner.practiceVariant(pending, backend: .claudeCLI, model: "opus")
        #expect(same.task == task && same.id == variant.id)
        #expect(await provider.requests.count == 1)
        #expect(await provider.requests.first?.prompt.contains(outsider.id.uuidString) == true)
        let first = try #require(session.current)
        session.answers = [.text("20 - 12 = 8")]
        await session.checkAnswer(first, controller: lab.controller, module: lab.module, runner: runner,
                                  backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
        let grading = try #require(session.grading)
        try await provider.waitFor(2)
        let input = try #require(await provider.requests.last)
        #expect(input.prompt.contains("Subtract twelve") && !input.prompt.contains("Divide the fixed"))
        #expect(input.prompt.contains("Generated key (verify independently): 8") && input.prompt.contains(volume.id.uuidString))
        let row = try #require(first.part.rubrics?.first)
        session.selectPart(1)
        session.answers = [.text("15")]
        await provider.release(2, with: #"{"rating":"correct","feedback":"Correct subtraction.","observations":[{"id":"\#(row.id)","skillID":"\#(margin.id)","decision":"correct","certain":true,"quote":"20 - 12 = 8","reason":"Correct method."}]}"#)
        await grading.value
        #expect(session.answers == [.text("15")] && session.result == nil)
        session.selectPart(0)
        #expect(session.result == .correct && session.linked(first) == [margin.id])
        await lab.save(session)
        #expect(session.answers == [.text("15")])
        await session.submit()
        session.choose(.missed, skill: volume.id)
        await lab.save(session)
        await session.leaveQuestion(ending: true) { try await session.save($0, controller: lab.controller, store: lab.store) }
        let restored = try await LibraryStore(rootURL: lab.store.rootURL).workspace(lab.module.id)
        let pendingPart = try #require(scope(restored, target: margin.id))
        let (resumed, _) = try await runner.practiceVariant(pendingPart, backend: .claudeCLI, model: "opus")
        #expect(resumed.id == task.id)
        let next = try #require(PracticeSession.generated(resumed, workspace: restored))
        let last = try #require(next.current)
        #expect(last.index == 2 && next.linked(last) == [volume.id] && next.completedParts == 2)
        next.answers = [.text("15.0")]
        await next.submit()
        await lab.save(next)
        let finished = try await lab.store.workspace(lab.module.id)
        let record = try #require(finished.practice)
        let attempts = record.attempts.filter { $0.taskID == task.id }
        #expect(attempts.count == 2 && attempts.last?.responses.count == 3)
        #expect(PracticeRecord.results(attempts) == [margin.id: .gotIt, volume.id: .missed])
        #expect(scope(finished, target: margin.id)?.pending == nil)
        #expect(PracticeSession.generated(resumed, workspace: finished) == nil)
        #expect(!record.goodSessions.keys.contains(outsider.id) && !record.goodSessions.keys.contains(unrelated.id))
        #expect(await provider.requests.count == 2)
    }

    @Test func generatedMixedExercise() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let session = try await lab.open()
        session.answers = [.text("First attempt")]
        await session.submit()
        session.review?.rows[0].verdict = .gotIt
        await lab.save(session)
        let baseline = lab.controller.workspace
        let scope = try #require(ModulePractice.challenge(module: lab.module, workspace: baseline, catalog: lab.controller.catalog))
        #expect(scope.target == margin.id)
        let draft = #"{"skill":"\#(margin.id)","coverage":"pop up store","question":"A shop pays 120 in rent. Its sales ledger shows 200 in revenue and 120 in variable costs for 10 items. Find the unit margin and the break-even volume.","key":{"kind":"number","value":"15"},"sources":[1],"solution":"The margin is 8 per sale, so 15 sales cover the rent.","rubrics":[{"skill":"\#(margin.id)","step":"unit margin","criterion":"Subtract cost from selling price.","source":1},{"skill":"\#(volume.id)","step":"break-even volume","criterion":"Divide rent by the calculated margin, even if carried forward.","source":1}]}"#
        let suite = "Lectern.PracticeGeneration.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prompt = PracticePrompt.generation
        try prompt.save("GENERATE CUSTOM\n{{context}}", in: defaults)
        for invalid in [draft.replacingOccurrences(of: volume.id.uuidString, with: UUID().uuidString),
                        draft.replacingOccurrences(of: volume.id.uuidString, with: margin.id.uuidString),
                        draft.replacingOccurrences(of: #""step":"unit margin""#, with: #""step":"nonexistent step""#),
                        draft.replacingOccurrences(of: #""source":1"#, with: #""source":2"#)] {
            let fake = FakeAIProvider(responses: [.init(content: invalid)])
            let job = JobRunner(store: lab.store, providers: [fake])
            do {
                _ = try await job.practiceVariant(scope, backend: .claudeCLI, model: "opus", template: prompt.effective(in: defaults))
                Issue.record("Invalid rubric persisted")
            } catch VariantFailure.unsuitable {}
            let requests = await fake.requests
            try #require(requests.count == 1)
            #expect(requests[0].prompt.contains("GENERATE CUSTOM"))
            #expect(requests[0].prompt.contains("same or similar skills"))
            #expect(requests.allSatisfy { $0.prompt.contains(lab.module.instructions) && !$0.prompt.contains("First attempt") })
            #expect(try await lab.store.workspace(lab.module.id) == baseline)
        }
        try prompt.save(prompt.standard, in: defaults)
        let fake = FakeAIProvider(responses: [.init(content: draft)])
        let job = JobRunner(store: lab.store, providers: [fake])
        let (variant, saved) = try await job.practiceVariant(scope, backend: .claudeCLI, model: "opus", template: prompt.effective(in: defaults))
        #expect(await fake.requests.count == 1)
        #expect(await fake.requests.first?.prompt.hasPrefix(prompt.standard.components(separatedBy: "{{context}}")[0]) == true)
        lab.controller.workspace = saved
        let generated = try #require(PracticeSession.generated(variant, workspace: saved, moduleSession: true))
        generated.answers = [.text(work)]
        await generated.submit()
        let provider = FakeAIProvider(responses: [.init(content: try diagnosis(generated))])
        try await lab.grade(generated, runner: JobRunner(store: lab.store, providers: [provider]))
        #expect(generated.review?.rows.map(\.verdict) == [.missed, .gotIt])
        let rows = try #require(generated.review?.rows)
        let response = PracticeAttempt.Response(answers: [.text(work)], helped: false, observations: rows)
        let wrongOwner = PracticeAttempt(sessionID: generated.id, scope: .module, task: variant.task,
                                         responses: [response], ownerTopic: UUID())
        let rightOwner = PracticeAttempt(sessionID: generated.id, scope: .module, task: variant.task,
                                         responses: [response], ownerTopic: lab.topic.id)
        for (attempt, revision) in [(wrongOwner, saved.revision), (rightOwner, baseline.revision)] {
            await #expect(throws: LectureError.self) {
                try await lab.store.savePracticeAttempt(attempt, moduleID: lab.module.id, revision: revision)
            }
        }
        let stored = try #require(saved.files.first)
        let pdf = try await lab.store.practicePDF(moduleID: lab.module.id, file: stored)
        // Simulate file loss without modifying the workspace revision in a disposable library.
        func replaceSource(_ data: Data) async throws {
            let id = lab.module.id
            _ = try await lab.store.changeWorkspace(id, newRevision: false) { @Sendable _, db in
                try db.execute("UPDATE practice_pdfs SET pdf=? WHERE module_id=? AND id=?",
                               [.blob(data), .text(id.uuidString), .text(stored.id.uuidString)])
            }
        }
        try await replaceSource(Data("changed".utf8))
        await lab.save(generated)
        #expect(generated.error != nil && generated.finished.isEmpty)
        #expect(try await lab.store.workspace(lab.module.id) == saved)
        try await replaceSource(pdf)
        await lab.save(generated)
        let reopened = try await LibraryStore(rootURL: lab.store.rootURL).workspace(lab.module.id)
        let mixed = try #require(reopened.practice?.attempts.last)
        #expect(mixed.scope == .module && mixed.owner == lab.topic.id && mixed.verdict == .partly)
        struct Previous: Decodable {
            struct Response: Decodable { let answers: [SolveAnswer]; let verdict: PracticeVerdict; let helped: Bool }
            let taskID: UUID
            let scope: PracticeScope
            let skills: [UUID]
            let responses: [Response]
        }
        let oldView = try JSONDecoder().decode(Previous.self, from: JSONEncoder().encode(mixed))
        #expect(oldView.taskID == variant.id && oldView.scope == .topic(lab.topic.id))
        #expect(oldView.responses.first?.answers == [.text(work)] && oldView.responses.first?.verdict == .partly)
        #expect(oldView.skills == [margin.id] && oldView.responses.first?.helped == false)
        #expect(reopened.practice?.attempts.filter { $0.taskID == variant.id }.count == 1)
        #expect(reopened.variants == [variant])
        #expect(reopened.practice?.goodSessions == [margin.id: 0, volume.id: 1])
        #expect(reopened.map == baseline.map && reopened.files == baseline.files)

        // The overall verdict is Partly. A follow-up should use the specific missed skill.
        let next = try #require(ModulePractice.challenge(module: lab.module, workspace: reopened, catalog: PracticeCatalog(reopened)))
        #expect(next.target == margin.id)
        let invalid = draft.replacingOccurrences(of: "[1]", with: "[2]")
        let followUp = FakeAIProvider(responses: [.init(content: invalid)])
        let runner = JobRunner(store: lab.store, providers: [followUp])
        await #expect(throws: VariantFailure.unsuitable) {
            try await runner.practiceVariant(next, backend: .claudeCLI, model: "opus")
        }
        let request = try #require(await followUp.requests.first)
        #expect(request.prompt.contains("missed target skill") && !request.prompt.contains("20 - 12 = 6"))
        #expect(try await lab.store.workspace(lab.module.id) == reopened)
    }

    @Test func legacyReopenAndPriorities() throws {
        let task = PracticeTask(source: "Legacy", title: "Test", facts: "", parts: [.init(skillID: margin.id,
            name: "Cost", prompt: question, hint: "", solution: "Subtract the unit cost.", field: .written)])
        let legacy = PracticeAttempt(sessionID: UUID(), scope: .topic(UUID()), task: task,
                                     responses: [.init(answers: [.text("20 - 12 = 8")], verdict: .gotIt, helped: false)])
        let data = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("observations"))
        let old = try JSONDecoder().decode(PracticeAttempt.self, from: data)
        var record = PracticeRecord()
        record.tasks = [task]
        try record.append(old)
        #expect(record.goodSessions == [margin.id: 1])
        let ids = [margin.id, volume.id]
        #expect(PracticeRecord.priority(ids, record: record, now: old.finished) == [volume.id, margin.id])
        #expect(PracticeRecord.priority(ids, record: record, now: old.finished.addingTimeInterval(4 * 86400)) == [volume.id, margin.id])
        let assisted = PracticeAttempt(sessionID: UUID(), scope: old.scope, task: task,
                                       responses: [.init(answers: [.text("worked answer")], verdict: .gotIt, helped: true)])
        try record.append(assisted)
        #expect(record.goodSessions == [margin.id: 1] && record.skillHistory[margin.id]?.finished == old.finished)
        let variant = PracticeVariant(id: UUID(), topicID: UUID(), skillID: margin.id, title: margin.title, preferences: "",
                                      inventory: [], references: [], question: question, solution: "The margin is 8.", coverage: "costs")
        let reopened = try JSONDecoder().decode(PracticeVariant.self, from: JSONEncoder().encode(variant))
        #expect(reopened == variant && reopened.task.parts[0].rubrics?.map(\.skillID) == [margin.id])
    }

    @Test func generationSnapshotsPromptAndPreservesInventory() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let session = try await lab.open()
        session.answers = [.text(work)]
        await session.submit()
        session.review?.rows[0].verdict = .missed
        await lab.save(session)
        func scope() throws -> VariantScope {
            try #require(ModulePractice.challenge(module: lab.module, workspace: lab.controller.workspace, catalog: lab.controller.catalog))
        }
        let prompt = PracticePrompt.generation
        let suite = "Lectern.Snapshot.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try prompt.save("VERSION A\n" + prompt.standard, in: defaults)
        let draft = #"{"skill":"\#(margin.id)","coverage":"shop","question":"A shop charges 20 and pays 12 per unit. Find the unit margin.","key":{"kind":"number","value":"8"},"sources":[1],"solution":"The price minus variable cost gives 8.","rubrics":[{"skill":"\#(margin.id)","step":"unit margin","criterion":"Subtract cost from selling price.","source":1}]}"#
        let fake = FakeAIProvider(responses: Array(repeating: .init(content: draft), count: 3))
        let job = JobRunner(store: lab.store, providers: [fake])
        let first = try scope()
        let (a, saved) = try await job.practiceVariant(first, backend: .claudeCLI, model: "opus", template: prompt.effective(in: defaults))
        try prompt.save("VERSION B\n" + prompt.standard, in: defaults)
        lab.controller.workspace = saved
        let b = prompt.effective(in: defaults)
        #expect(b.hasPrefix("VERSION B"))
        let (same, _) = try await job.practiceVariant(scope(), backend: .claudeCLI, model: "opus", template: b)
        #expect(same == a && saved.variants?.count == 1 && same.inventory == a.inventory)
        #expect(await fake.requests.count == 1)
        var current = a
        for _ in 0..<2 {
            let next = try #require(PracticeSession.generated(current, workspace: lab.controller.workspace, moduleSession: true))
            next.answers = [.text("20 - 12 = 8")]
            await next.submit()
            next.review?.rows[0].verdict = .gotIt
            await lab.save(next)
            let (variant, value) = try await job.practiceVariant(scope(), backend: .claudeCLI, model: "opus", template: b)
            current = variant
            lab.controller.workspace = value
        }
        let requests = await fake.requests
        try #require(requests.count == 3)
        #expect(requests[0].prompt.hasPrefix("VERSION A") && requests[1].prompt.hasPrefix("VERSION B"))
        #expect(requests[0].prompt.contains("missed target skill"))
        #expect(current.question == a.question && current.id != a.id)
        #expect(lab.controller.workspace.variants?.count == 3 && lab.controller.workspace.variants?.first == a)
        try prompt.save(prompt.standard, in: defaults)
        let last = try #require(PracticeSession.generated(current, workspace: lab.controller.workspace, moduleSession: true))
        last.answers = [.text("20 - 12 = 8")]
        await last.submit()
        last.review?.rows[0].verdict = .gotIt
        await lab.save(last)
        #expect(ModulePractice.challenge(module: lab.module, workspace: lab.controller.workspace, catalog: lab.controller.catalog) == nil)
    }

    @Test(arguments: [true, false])
    func preserveGradedPartsOnEndOrSkip(ending: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"), multipart: true)
        let session = try await lab.open()
        let first = try #require(session.current)
        session.answers = [.text("20 - 12 = 8")]
        await session.submit()
        session.choose(.gotIt, skill: margin.id)
        await lab.save(session)
        #expect(session.current?.index == 1 && session.finished.isEmpty)
        session.answers = [.text("never save this draft")]
        await session.leaveQuestion(ending: ending) { try await session.save($0, controller: lab.controller, store: lab.store) }
        let reopened = try await lab.store.workspace(lab.module.id)
        let attempt = try #require(reopened.practice?.attempts.first)
        #expect(attempt.taskID == first.task.id && attempt.responses.count == 2)
        #expect(attempt.responses[1].answers.isEmpty)
        #expect(reopened.practice?.goodSessions == [margin.id: 1])
        #expect(session.ended && PracticeRun(session: session).rows.first?.after == .shaky)
        let store = LibraryStore(rootURL: lab.store.rootURL)
        let controller = TopicController(moduleID: lab.module.id)
        controller.workspace = try await store.workspace(lab.module.id)
        let resumed = try #require(try await PracticeSession.openLinked(.topic(lab.topic.id), store: store,
            controller: controller, topicModule: lab.module))
        #expect(resumed.current?.task.id == first.task.id && resumed.current?.index == 1)
        #expect(resumed.completedParts == 1 && !resumed.hasAnswer && resumed.responses.isEmpty)
        #expect(resumed.current?.responses[0]?.answers == [.text("20 - 12 = 8")])
        resumed.answers = [.text("120 / 8 = 15")]
        await resumed.submit()
        resumed.choose(.gotIt, skill: volume.id)
        await resumed.advance { try await resumed.save($0, controller: controller, store: store) }
        #expect(resumed.ended && resumed.finished.count == 1)
        let freshStore = LibraryStore(rootURL: lab.store.rootURL)
        controller.workspace = try await freshStore.workspace(lab.module.id)
        let saved = try #require(controller.workspace.practice)
        #expect(saved.attempts.count == 2 && saved.attempts.last?.responses.first?.answers.isEmpty == true)
        #expect(saved.goodSessions == [margin.id: 1, volume.id: 1])
        #expect(try await PracticeSession.openLinked(.module, store: freshStore, controller: controller) == nil)
        let next = try #require(try await PracticeSession.openLinked(.topic(lab.topic.id), store: freshStore,
            controller: controller, topicModule: lab.module))
        #expect(next.tasks.isEmpty && next.round != nil)
    }

    @Test func retryRetainsAnswerAndReferenceWithoutCreditingMastery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"))
        let session = try await lab.open()
        let item = try #require(session.current)
        session.answers = [.text(work)]
        await session.submit()
        let reply = try diagnosis(session).replacingOccurrences(of: #""feedback":"#, with: #""mistake":"20 - 12 = 6","feedback":"#)
        session.feedback = nil
        let reference = #"{"sufficientContext":true,"workedAnswer":"Margin is eight."}"#
        let provider = FakeAIProvider(responses: [reference, reply, reply].map { .init(content: $0) })
        let runner = JobRunner(store: lab.store, providers: [provider])
        func check() async {
            await session.checkAnswer(item, controller: lab.controller, module: lab.module, runner: runner,
                                      backend: .claudeCLI, model: "opus", template: PracticePrompt.grading.standard)?.value
            await session.grading?.value
        }
        await check()
        #expect(session.review?.assessment?.mistake == "20 - 12 = 6")
        session.tryAgain()
        #expect(session.answers == [.text(work)] && session.feedback == nil)
        await check()
        #expect(await provider.requests.count == 3)
        session.choose(.gotIt, skill: margin.id)
        #expect(PracticeRun(session: session, proposing: true).rows.allSatisfy { $0.before == $0.after })
        await lab.save(session)
        #expect(session.finished.first?.responses.first?.retried == true)
        #expect(lab.controller.workspace.practice?.goodSessions[margin.id] == nil)
    }


    @Test func practiceMoreGeneratesOnceAfterModuleWorksheets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await lab(root.appendingPathComponent("Library"))
        let session = try await lab.open()
        #expect(session.round == nil && session.tasks.count == 1)
        session.answers = [.text(work)]
        await session.submit()
        session.choose(.missed, skill: margin.id)
        await lab.save(session)
        let opened = try await PracticeSession.openLinked(.module, store: lab.store, controller: lab.controller,
                                                          topicModule: lab.module, extra: true)
        let more = try #require(opened)
        let round = try #require(more.round)
        #expect(more.current == nil && more.isModule)
        let draft = #"{"skill":"\#(margin.id)","coverage":"shop","question":"A shop charges 20 and pays 12 per unit. Find the unit margin.","key":{"kind":"number","value":"8"},"sources":[1],"solution":"The price minus variable cost gives 8.","rubrics":[{"skill":"\#(margin.id)","step":"unit margin","criterion":"Subtract cost from selling price.","source":1}]}"#
        let fake = FakeAIProvider(responses: [.init(content: draft)])
        let runner = JobRunner(store: lab.store, providers: [fake])
        round.drive(more, controller: lab.controller, module: lab.module, runner: runner, store: lab.store,
                    backend: .claudeCLI, model: "opus")
        for _ in 0..<500 where more.current == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(more.current?.task.id == more.variant?.id && more.variant != nil)
        #expect(await fake.requests.count == 1)
        #expect(more.current?.part.solution.contains("8") == true)
    }

    @Test func sourceExcerptIsLimitedAndDeduplicated() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Diagramme")
        let question = "Erkläre die Abbildung und berechne die Steigung."
        let pdf = try CitedPracticeTests().pdf(["Unrelated", question, "Figure", "Unrelated end"])
        let file = PracticeFile(name: "Test", kind: .exercises, questions: [.init(page: 2, text: question, type: "Exercise")],
                                pageCount: 4, digest: PromptBuilder.hash(pdf))
        _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        let workspace = try await store.workspace(module.id)
        let fake = FakeAIProvider(responses: [])
        let runner = JobRunner(store: store, providers: [fake])
        let pages = try await runner.practiceExcerpt(module: module.id, revision: workspace.revision, file: file,
                                                      question: 1, figures: [2, 3, 3], solution: nil)
        let excerpt = try #require(PDFDocument(data: pages))
        #expect(excerpt.pageCount == 2 && excerpt.string?.contains("Unrelated") == false)
        await #expect(throws: (any Error).self) {
            _ = try await runner.practiceExcerpt(module: module.id, revision: workspace.revision, file: file,
                                                 question: 1, figures: [4], solution: nil)
        }
        #expect(await fake.requests.isEmpty)
    }


    @Test(arguments: ["skip", "endOnA", "replace", "unconfirmedRetry", "saveFailure", "nothing", "noGrade"])
    func navigateAndLeaveQuestion(_ action: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Navigation")
        let prompts = ["Compute. (a) Find A. (b) Find B. (c) Find C. (d) Find D.", "Next exercise."]
        let pdf = try CitedPracticeTests().pdf(prompts)
        let file = PracticeFile(name: "Practice", kind: .exercises, questions: prompts.enumerated().map {
            .init(page: $0.offset + 1, text: $0.element, type: "Exercise")
        }, pageCount: 2, digest: PromptBuilder.hash(pdf))
        _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        let topic = TopicMap.Topic(title: "Navigation", parts: [margin, volume, unrelated])
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [1, 2].map { .init(fileID: file.id, question: $0, partID: topic.parts[0].id) }
            workspace.map = map
            workspace.files[0].layouts = [0: ExerciseLayout(partStarts: ["(a) Find", "(b) Find", "(c) Find", "(d) Find"], mathSpans: [])]
        }
        let lab = Lab(store: store, module: module, controller: controller, topic: topic)
        let opened = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
        let session = try #require(opened)
        let first = try #require(session.current)
        try #require(first.task.visibleParts == [0, 1, 2, 3] && session.tasks.count == 2)
        session.answers = [.text("Draft A")]
        session.selectPart(3)
        session.answers = [.text("Draft D")]
        session.selectPart(2)
        session.answers = [.text(work)]
        await session.submit()
        let reply = try diagnosis(session)
        let provider = FakeAIProvider(responses: [.init(content: reply)])
        let runner = JobRunner(store: store, providers: [provider])
        try await lab.grade(session, runner: runner)
        session.reveal(try #require(session.current))
        session.selectPart(0)
        #expect(!session.isCurrent(first) && session.answers == [.text("Draft A")])
        session.selectPart(3)
        #expect(session.answers == [.text("Draft D")] && session.feedback == nil)
        session.selectPart(2)
        #expect(session.result == .partial && session.review?.assessment?.feedback == "Check the unit margin.")
        #expect(session.hasRevealed(try #require(session.current)))
        #expect(session.completedParts == 0 && PracticeRun(session: session).rows.isEmpty)
        var saves = 0
        func leave() async {
            await session.leaveQuestion(ending: action == "endOnA") { attempt in
                saves += 1
                try await session.save(attempt, controller: controller, store: store)
            }
        }
        if action == "nothing" {
            await leave()
            #expect(saves == 0 && session.position == 1 && session.finished.isEmpty)
            #expect(try await store.workspace(module.id).practice == nil)
            return
        }
        session.selectPart(0)
        session.answers = [.text(work)]
        await session.submit()
        let second = FakeAIProvider(responses: [.init(content: try diagnosis(session))])
        try await lab.grade(session, runner: JobRunner(store: store, providers: [second]))
        session.choose(.gotIt, skill: margin.id)
        await lab.save(session)
        #expect(session.current?.index == 1 && session.completedParts == 1)
        session.answers = [.text("Confirmed B")]
        await session.submit()
        if action == "noGrade" {
            await session.continueWithoutGrade { _ in Issue.record("Saved too early") }
            #expect(session.current?.index == 2 && session.responses[1] == nil)
            session.selectPart(1)
        }
        session.choose(.gotIt, skill: margin.id)
        await lab.save(session)
        #expect(session.current?.index == 2 && session.completedParts == 2 && session.result == .partial)
        for _ in 0..<2 {
            session.selectPart(0)
            let current = try #require(session.current)
            #expect(session.result == .partial && session.answers == [.text(work)])
            #expect(session.picks(current).first?.1 == .gotIt)
            #expect(session.completedParts == 2 && session.responses.count == 2)
            #expect(PracticeRun(session: session).rows.first { $0.id == margin.id }?.marks.map(\.part) == ["A", "B"])
            session.selectPart(2)
        }
        if action == "replace" || action == "unconfirmedRetry" || action == "endOnA" {
            session.selectPart(0)
            if action == "replace" {
                session.choose(.missed, skill: margin.id)
                await lab.save(session)
                #expect(session.current?.index == 2 && session.completedParts == 2)
            } else if action == "unconfirmedRetry" {
                session.tryAgain()
                session.answers = [.text("Unconfirmed replacement")]
                #expect(session.responses.count == 2)
            }
        }
        if action == "saveFailure" {
            await session.leaveQuestion(ending: false) { _ in throw LectureError.staleSnapshot }
            #expect(session.error != nil && session.position == 0 && session.responses.count == 2)
        }
        await leave()
        #expect(saves == 1 && session.position == 1 && session.finished.count == 1)
        #expect(action == "endOnA" ? session.ended : session.current?.task.id == session.tasks[1].id)
        let reopened = try await LibraryStore(rootURL: root).workspace(module.id)
        let record = try #require(reopened.practice)
        #expect(record.attempts == session.finished)
        let attempt = try #require(record.attempts.first)
        #expect(attempt.responses.map(\.answers) == [[.text(work)], [.text("Confirmed B")], [], []])
        #expect(record.goodSessions == [margin.id: action == "replace" ? 0 : 1, volume.id: 1])
        let recap = PracticeRun(session: session)
        #expect(recap.rows.first { $0.id == margin.id }?.marks.map(\.part) == ["A", "B"])
        #expect(recap.rows.first { $0.id == volume.id }?.marks.map(\.part) == ["A"])
        #expect(recap.rows.first { $0.id == margin.id }?.after == (action == "replace" ? .notYet : .shaky))
        #expect(await provider.requests.count == 1)
        #expect(await second.requests.count == 1)
    }

    @Test func normalPracticeLibraryRouting() async throws {
        // Resolve the default without starting the app or opening a user library.
        let app = AppModel()
        #expect(!QAFixture.isQA)
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LECTERN_LIBRARY_ROOT"], !path.isEmpty else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            #expect(app.store.rootURL == support.appendingPathComponent("Lectern/Library", isDirectory: true))
            return
        }
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        try #require(app.store.rootURL == root)
        // Optional old-release fixture, never select the default library for this exercise.
        guard let copy = environment["LECTERN_MIGRATION_QA_COPY"] else { return }
        try #require(copy == path && root.lastPathComponent == "migration-copy")
        let parent = root.resolvingSymlinksInPath().deletingLastPathComponent()
        try #require(parent.lastPathComponent.hasPrefix("lectern-unify."))
        try #require(parent.deletingLastPathComponent().path == URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path)
        let modules = try await app.store.modules()
        let module = try #require(modules.first { $0.name == "Math Pilot" })
        let controller = TopicController(moduleID: module.id)
        let original = try await app.store.workspace(module.id)
        controller.workspace = original
        // The first sheet awaits formatting. The second already has four indexed parts.
        for (name, count) in [("Random draws", 1), ("Algebra workshop", 4)] {
            let topic = try #require(original.map?.topics.first { $0.title == name })
            let opened = try await PracticeSession.openLinked(.topic(topic.id), store: app.store, controller: controller, topicModule: module)
            let run = try #require(opened)
            let item = try #require(run.current)
            try #require(run.round != nil && run.usesAI(item))
            try #require(item.task.parts.count == count)
            try #require(item.part.rubrics?.isEmpty == false)
        }
        #expect(try await app.store.workspace(module.id) == original)
        print("Verified automatic checking on the copied four-part Math Pilot worksheet.")
    }

    @Test func previousManualSupportingStepRemainsUnassessed() throws {
        struct DevResponse: Codable {
            let answers: [SolveAnswer]
            let verdict: PracticeVerdict
            let helped: Bool
            let unassessed: Bool?
        }
        let data = try JSONEncoder().encode(DevResponse(answers: [.text("15")], verdict: .gotIt, helped: false, unassessed: true))
        let response = try JSONDecoder().decode(PracticeAttempt.Response.self, from: data)
        let task = PracticeTask(source: "AI-generated exercise", title: "Cost", facts: "",
            parts: [.init(skillID: margin.id, name: "Practice", prompt: "Write the value.", hint: "", solution: "15", field: .written)])
        let attempt = PracticeAttempt(sessionID: UUID(), scope: .topic(UUID()), task: task, responses: [response])
        var record = PracticeRecord()
        try record.append(attempt, material: [task])
        #expect(record.goodSessions.isEmpty && PracticeRecord.results([attempt]).isEmpty)
        #expect(PracticeCompletion(record).finished.contains(task.id))
        #expect(try JSONDecoder().decode(DevResponse.self, from: JSONEncoder().encode(response)).unassessed == true)
    }
}

extension PracticeEvidenceTests {
    @Test func roundingNotesAndAssessmentOutage() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let lab = try await lab(temp.appendingPathComponent("Library"))
        let id = lab.module.id
        let other = try await lab.store.createModule(name: "Other course")
        try await lab.store.changeNotes(moduleID: other.id, edits: [.init(text: "FOREIGN_ROUNDING")], source: "You", evidence: [])
        let first = try await lab.open()
        first.answers = [.text(work)]
        await first.submit()
        first.choose(.gotIt, skill: margin.id)
        await lab.save(first)
        let baseline = lab.controller.workspace
        let pilot = try #require(first.sheets.first)
        let score = try #require(baseline.practice?.skillHistory[margin.id]?.score)
        var noteID: UUID?
        for rule in ["Round to two decimals.", "Round to three decimals.", nil] {
            try await lab.store.changeNotes(moduleID: id, edits: [.init(id: noteID, text: rule)], source: "You", evidence: [])
            let module = try await lab.store.loadModule(moduleID: id)
            noteID = module.activeNotes.first?.id
            let session = try PracticeSession.sheet(pilot, topicID: lab.topic.id, workspace: baseline)
            let item = try #require(session.current)
            session.answers = [.text(work)]
            await session.submit()
            let reference = #"{"sufficientContext":true,"workedAnswer":"Subtract the unit cost."}"#
            let fixture = FakeAIProvider(responses: [reference, try diagnosis(session), PracticeVariantTests.tiles(margin.id),
                try masteryReply([margin.id: 50])].map { .init(content: $0) })
            let job = JobRunner(store: lab.store, providers: [fixture])
            _ = try await job.workedAnswer(for: .init(stem: "", question: question), backend: .claudeCLI, model: "opus", moduleID: id)
            session.grade(item, controller: lab.controller, module: module, runner: job, backend: .claudeCLI, model: "opus",
                          template: PracticePrompt.grading.standard)
            await session.grading?.value
            let scope = try #require(VariantScope(module: module, workspace: baseline, catalog: lab.controller.catalog,
                                                   topicID: lab.topic.id, skillID: margin.id))
            _ = try await job.prepareVariant(scope, workspace: baseline, backend: .claudeCLI, model: "opus")
            let attempt = try #require(first.finished.first)
            let fresh = PracticeAttempt(sessionID: UUID(), scope: session.scope, task: item.task, responses: attempt.responses)
            _ = try await job.assessPractice(fresh, task: item.task, workspace: baseline, moduleID: id, backend: .claudeCLI, model: "opus")
            let calls = await fixture.requests
            try #require(calls.count == 4)
            for request in calls {
                #expect(!request.prompt.contains("FOREIGN_ROUNDING"))
                #expect(request.prompt.contains("Round to two decimals.") == (rule == "Round to two decimals."))
                #expect(request.prompt.contains("Round to three decimals.") == (rule == "Round to three decimals."))
            }
            #expect(try await lab.store.workspace(id) == baseline)
            if rule == nil {
                let failed = JobRunner(store: lab.store, providers: [])
                await session.advance {
                    try await session.save($0, controller: lab.controller, store: lab.store,
                        assessor: .init(runner: failed, backend: .claudeCLI, model: "opus"))
                }
                let after = try await lab.store.workspace(id)
                #expect(after.practice?.attempts.count == 2 && after.practice?.attempts.last?.estimates == [:])
                #expect(after.practice?.skillHistory[margin.id]?.score == score)
            }
        }
    }
}
