import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct PracticePilotTests {
    @Test func sheetLifecycle() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        var root = temp.appendingPathComponent("Library")
        let path = ProcessInfo.processInfo.environment["LECTERN_PILOT_QA_FIXTURE"]
        if let path {
            let fixture = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures" && fixture.lastPathComponent.count == 64)
            root = fixture.appendingPathComponent("Library")
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Math Pilot")
        let functions = "Compare the rates ηₓʸ for these models: (a) z = e^(bt) (b) z = ln t (c) z = t^q e^(bt) (d) z = t^q ln t"
        let models = """
        Algebra workshop
        Reference 12/04/2025
        r(u) = u² − 3u
        Compare these functions:
        (a) z = e^t + e^(−3t)
        (b) m(u) = (4u − 3)/(u² + 7)
        (c) w = ln u − 7u, for u > 0
        (d) ψ(t) = αt⁻¹² + βt³
        """
        let single = "q(s) = (s² + 9)/(s − 4)"
        let pdf = PDFDocument()
        for (index, text) in ["A. Add 2 and 3.   B. Explain your method.\n" + functions, "C. Double 4.", "A. Five.   C. Eight.", models, single].enumerated() {
            let page = PDFPage()
            let annotation = PDFAnnotation(bounds: CGRect(x: 50, y: 450, width: 480, height: 100),
                                           forType: .freeText, withProperties: nil)
            annotation.contents = text
            annotation.font = .systemFont(ofSize: 18)
            page.addAnnotation(annotation)
            pdf.insert(page, at: index)
        }
        let url = temp.appendingPathComponent("Arithmetic.pdf")
        try #require(pdf.write(to: url))
        let lecture = try await store.importPDF(from: url, moduleID: module.id)
        let data = try Data(contentsOf: url)
        let skill = TopicMap.Part(title: "Add", sources: [.init(lectureID: lecture.id, page: 1)])
        let secondSkill = TopicMap.Part(title: "Compute", sources: skill.sources)
        let topic = TopicMap.Topic(title: "Arithmetic", parts: [skill, secondSkill])
        let other = TopicMap.Topic(title: "Growth models", parts: [.init(title: "Read", sources: skill.sources)])
        let empty = TopicMap.Topic(title: "Reading", parts: [.init(title: "Review", sources: skill.sources)])
        let algebra = TopicMap.Topic(title: "Algebra workshop", parts: [.init(title: "Factor", sources: skill.sources)])
        let questions = ["A. Add 2 and 3.", functions, "B. Explain your method.", "C. Double 4.", models, single]
        let file = PracticeFile(name: "Sheet.pdf", kind: .exercises, questions: questions.enumerated().map {
            .init(page: [1, 1, 1, 2, 4, 5][$0.offset], text: $0.element, type: "Exercise")
        }, pageCount: 5, digest: PromptBuilder.hash(data))
        let extra = PDFDocument()
        let page = PDFPage()
        let note = PDFAnnotation(bounds: CGRect(x: 50, y: 450, width: 480, height: 100), forType: .freeText, withProperties: nil)
        note.contents = "D. Add 6 and 1."
        page.addAnnotation(note)
        extra.insert(page, at: 0)
        let more = try #require(extra.dataRepresentation())
        let second = PracticeFile(name: "More.pdf", kind: .exercises,
                                  questions: [.init(page: 1, text: "D. Add 6 and 1.", type: "Exercise")],
                                  pageCount: 1, digest: PromptBuilder.hash(more))
        extra.insert(PDFPage(), at: 1)
        let examData = try #require(extra.dataRepresentation())
        let exam = PracticeFile(name: "Exam.pdf", kind: .exam, questions: second.questions,
                                pageCount: 2, digest: PromptBuilder.hash(examData))
        _ = try await store.addPractice([(file, data), (second, more), (exam, examData)], moduleID: module.id)
        var workspace = try await store.changeWorkspace(module.id) { @Sendable workspace, _ in
            var map = TopicMap()
            map.readings[lecture.id] = .init(digest: file.digest, skills: [])
            map.contents.topics = [topic, other, empty, algebra]
            map.contents.evidence = [4, 1, 3].map { .init(fileID: file.id, question: $0, partID: skill.id) }
            map.contents.evidence += [
                .init(fileID: file.id, question: 5, partID: algebra.parts[0].id),
                .init(fileID: file.id, question: 6, partID: algebra.parts[0].id),
                .init(fileID: second.id, question: 1, partID: secondSkill.id),
                .init(fileID: exam.id, question: 1, partID: skill.id),
                .init(fileID: file.id, question: 2, partID: other.parts[0].id),
                .init(fileID: file.id, question: 1, partID: secondSkill.id)
            ]
            workspace.map = map
        }
        var template = try #require(PracticePilot.template(topicID: topic.id, file: file, workspace: workspace))
        #expect(template.entries.map(\.question) == [1, 3, 4])
        for (index, answer) in [(0, "5"), (2, "8")] {
            template.entries[index].verified = true
            template.entries[index].numbers = [.init(label: "Result", answer: answer)]
            template.entries[index].solutionPage = 3
            template.entries[index].solution = "Verified value is \(answer).\n" + (index == 0 ? "2 + 3 = 5" : "2 × 4 = 8")
        }
        let bytes = try JSONEncoder().encode(template)
        if path != nil {
            let draw = "A jar holds 8 green and 4 blue tiles. (a) Count all tiles. (b) Find the blue fraction. (c) Draw twice without replacement. (d) Contrast your estimate with (a) and explain."
            let data = try Self.qaPDF(draw)
            let sheet = PracticeFile(name: "Tiles", kind: .exercises,
                                     questions: [.init(page: 1, text: draw, type: "Calculation")],
                                     pageCount: 1, digest: PromptBuilder.hash(data))
            _ = try await store.addPractice([(sheet, data)], moduleID: module.id)
            let draws = TopicMap.Topic(title: "Random draws", parts: [.init(title: "Count outcomes", sources: skill.sources)])
            let target = draws.parts[0].id
            _ = try await store.changeWorkspace(module.id) { @Sendable value, _ in
                value.map?.contents.topics.append(draws)
                value.map?.contents.evidence.append(.init(fileID: sheet.id, question: 1, partID: target))
                value.map?.material = Dictionary(uniqueKeysWithValues: value.files.map { ($0.id, $0.kind) })
            }
            let fresh = "An urn contains 9 amber beads. (a) Count the beads. (b) Evaluate t² + 1 for t = 3."
            try Self.qaPDF(fresh).write(to: root.deletingLastPathComponent().appendingPathComponent("Beads.pdf"))
            try Data(target.uuidString.utf8).write(to: root.appendingPathComponent("lectern-format-target"))
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"), options: .withoutOverwriting)
            try bytes.write(to: root.deletingLastPathComponent().appendingPathComponent("Pilot.json"), options: .withoutOverwriting)
            return
        }
        let pilot = try JSONDecoder().decode(PracticePilot.self, from: bytes)
        let controller = TopicController(moduleID: module.id)
        controller.workspace = workspace
        let exercise = try await PracticeSession.openTopic(algebra.id, store: store, controller: controller)
        let math = try #require(exercise)
        let firstMath = try #require(math.current)
        #expect(firstMath.pages?.question == 5 && firstMath.task.parts.count == 4)
        #expect(PracticeEquation.display(firstMath.task.facts).contains(#"\(r(u) = u^{2} - 3u\)"#))
        for i in 0..<4 {
            math.selectPart(i)
            let item = try #require(math.current)
            let heading = PracticeEquation.display(item.part.prompt)
            #expect(heading == PracticeEquation.display(item.task.parts[i].name))
            #expect(MathPreviewAnalysis(text: heading).mathText != nil)
        }
        math.skip()
        #expect(math.current?.part.prompt == single)
        #expect(PracticeEquation.display(single).contains(#"\frac{s^{2} + 9}{s - 4}"#))
        #expect(try await store.workspace(module.id) == workspace)
        let direct = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
        let linked = try #require(direct)
        #expect(linked.tasks.map(\.parts[0].prompt) == [questions[0], questions[2], questions[3], second.questions[0].text])
        #expect(try await PracticeSession.openTopic(empty.id, store: store, controller: controller) == nil)
        #expect(linked.current?.fileID == file.id)
        linked.skip()
        linked.skip()
        linked.skip()
        #expect(linked.current?.fileID == second.id && linked.current?.pages?.question == 1)
        #expect(try await store.workspace(module.id) == workspace)
        let session = try await PracticeSession.openSheet(bytes, topicID: topic.id, store: store, controller: controller)
        let retained = try await PracticeSession.openTopic(topic.id, store: store, controller: controller, supplied: [pilot])
        #expect(retained?.current?.supplied == true && retained?.tasks.count == 4)
        try await exerciseComparison(store: store, controller: controller, topicID: other.id, supplied: session)
        #expect(try await store.workspace(module.id) == workspace)
        var binary = pilot
        binary.entries[0].numbers = []
        binary.entries[0].yesNo = [.init(label: "Is the result odd?", answer: true)]
        let decision = try PracticeSession.sheet(binary, topicID: topic.id, workspace: workspace)
        decision.answers = [.text("0")]
        await decision.submit()
        #expect(decision.feedback?.suggestion == .gotIt && decision.verdict == nil)
        binary.entries[0].verified = false
        let manual = try PracticeSession.sheet(binary, topicID: topic.id, workspace: workspace)
        let manualItem = try #require(manual.current)
        #expect(manualItem.part.field == .written && !manualItem.part.solution.contains("Verified value"))
        #expect(throws: (any Error).self) { try PracticeSession.sheet(pilot, topicID: UUID(), workspace: workspace) }
        #expect(session.tasks.map(\.parts[0].prompt) == [questions[0], questions[2], questions[3]])
        #expect(try await store.practicePDF(moduleID: module.id, file: file) == data)
        let first = try #require(session.current)
        #expect(first.pages?.question == 1 && first.pages?.solution == 3)
        for (answer, verdict) in [("5", PracticeVerdict.missed), ("9", .gotIt)] {
            let displayed = try #require(session.current)
            session.answers = [.text(answer)]
            await session.submit()
            #expect(session.verdict == nil)
            #expect(session.feedback?.suggestion == (answer == "5" ? .gotIt : .missed))
            session.verdict = verdict
            await session.advance { attempt in
                workspace = try await store.savePracticeAttempt(attempt, moduleID: module.id,
                                                                revision: workspace.revision, pilot: pilot)
            }
            #expect(!session.isCurrent(displayed))
            if answer == "9" {
                #expect(session.current == nil && pilot.pages(at: session.position) == nil)
                #expect(displayed.pages?.question == 4 && displayed.pages?.solution == 3)
            }
            if answer == "5" {
                session.answers = [.text("unfinished")]
                await session.submit()
                #expect(session.feedback?.suggestion == nil)
                session.verdict = .gotIt
                session.skip()
                #expect(session.answers == [.text("")] && session.feedback == nil && session.verdict == nil)
            }
        }
        #expect(session.ended && session.finished.count == 2)
        let reopened = LibraryStore(rootURL: root)
        let saved = try await reopened.workspace(module.id)
        #expect(saved.practice?.tasks.isEmpty == true)
        #expect(saved.practice?.attempts.map(\.taskID) == [session.tasks[0].id, session.tasks[2].id])
        #expect(saved.practice?.attempts.map(\.verdict) == [.missed, .gotIt])
        let payload = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        #expect(!payload.contains("unfinished") && !payload.contains("Verified value"))
        let newController = TopicController(moduleID: module.id)
        newController.workspace = saved
        let replay = try await PracticeSession.openSheet(bytes, topicID: topic.id, store: reopened, controller: newController)
        replay.skip()
        #expect(replay.current?.task.id == session.tasks[1].id)
        replay.skip()
        replay.skip()
        #expect(replay.ended && replay.finished.isEmpty)
        #expect(replay.current == nil && pilot.pages(at: replay.position) == nil)
        replay.skip()
        await replay.submit()
        #expect(replay.position == replay.tasks.count && replay.feedback == nil)
        #expect(try await reopened.workspace(module.id) == saved)
        let last = try PracticeSession.sheet(pilot, topicID: topic.id, workspace: saved)
        await last.submit()
        last.verdict = .gotIt
        await last.advance { _ in }
        last.skip()
        last.skip()
        #expect(last.ended && last.finished.count == 1)
        #expect(last.current == nil && pilot.pages(at: last.position) == nil)
        manual.end()
        #expect(manual.current == nil && !manual.isCurrent(manualItem))
        var changed = saved
        changed.files[0].kind = .exam
        #expect(throws: (any Error).self) { try pilot.material(in: changed) }
        changed = saved
        changed.files[0].questions[0] = .init(page: 1, text: "Reindexed", type: "Exercise")
        #expect(throws: (any Error).self) { try pilot.material(in: changed) }
        changed = saved
        changed.map?.contents.evidence.removeFirst()
        #expect(throws: (any Error).self) { try pilot.material(in: changed) }
        await linked.submit()
        #expect(linked.feedback?.suggestion == nil && linked.verdict == nil)
        linked.verdict = .gotIt
        var updated = saved
        await linked.advance { attempt in
            updated = try await reopened.savePracticeAttempt(attempt, moduleID: module.id, revision: saved.revision,
                                                             pilot: linked.source(for: attempt.taskID))
        }
        #expect(linked.ended && updated.practice?.attempts.count == 3)
        newController.workspace = updated
        let again = try await PracticeSession.openTopic(topic.id, store: reopened, controller: newController)
        #expect(again?.tasks == linked.tasks && again?.answers == [.text("")])
        let opened = try await PracticeSession.openTopic(other.id, store: reopened, controller: newController)
        let parts = try #require(opened)
        let original = try #require(parts.current)
        #expect(parts.tasks.count == 1 && original.pages?.question == 2)
        #expect(original.task.facts.contains(#"\(\eta_{x}^{y}\)"#))
        #expect(original.task.parts.map(\.prompt) == [#"\(z = e^{bt}\)"#, #"\(z = \ln t\)"#,
                                                    #"\(z = t^{q} e^{bt}\)"#, #"\(z = t^{q} \ln t\)"#])
        var keyed = try #require(parts.sheets.first)
        keyed.entries[0].verified = true
        keyed.entries[0].solution = "Whole question"
        keyed.entries[0].numbers = [.init(label: "Total", answer: "4")]
        let whole = try #require(try keyed.material(in: updated).first)
        #expect(whole.id == original.task.id && whole.parts.count == 1)
        parts.answers = [.text("draft")]
        parts.selectPart(2)
        #expect(parts.answers == [.text("")])
        parts.selectPart(0)
        #expect(parts.answers == [.text("draft")])
        for i in [2, 0, 1, 3] {
            parts.selectPart(i)
            parts.answers = [.text(String(i))]
            await parts.submit()
            parts.verdict = i == 1 ? .missed : .gotIt
            await parts.advance { attempt in
                #expect(i == 3)
                updated = try await reopened.savePracticeAttempt(attempt, moduleID: module.id, revision: updated.revision,
                                                                 pilot: parts.source(for: attempt.taskID))
            }
        }
        let result = try #require(parts.finished.first)
        #expect(parts.ended && parts.finished.count == 1 && result.verdict == .partly)
        #expect(result.responses.map(\.answers) == (0...3).map { [SolveAnswer.text(String($0))] })
        #expect(PracticeRecord.results([result])[other.parts[0].id] == .missed)
        newController.workspace = updated
        let restored = try await PracticeSession.openTopic(other.id, store: reopened, controller: newController)
        let skip = try #require(restored)
        await skip.submit()
        skip.verdict = .gotIt
        await skip.advance { _ in Issue.record("Partial write") }
        skip.skip()
        #expect(skip.ended && skip.finished.isEmpty && skip.responses.isEmpty)
        #expect(try await reopened.workspace(module.id) == updated)
        let removed = try await reopened.setPracticeKind(nil, moduleID: module.id, fileID: file.id, expected: updated.revision)
        #expect(throws: (any Error).self) { try pilot.material(in: removed) }
        #expect(removed.practice == updated.practice)
    }
}

extension PracticePilotTests {
    private func exerciseComparison(store: LibraryStore, controller: TopicController, topicID: UUID,
                                    supplied: PracticeSession) async throws {
        let provider = FakeAIProvider(responses: [
            .init(content: "invalid"),
            .init(content: #"{"sufficientContext":true,"workedAnswer":"Apply the chain rule."}"#),
            .init(content: #"{"sufficientContext":false,"workedAnswer":"Ignore me"}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let keyed = try #require(supplied.current)
        await supplied.submit()
        #expect(supplied.comparison.request(keyed, runner: runner, backend: .claudeCLI, model: "opus") == nil)
        supplied.revise()
        let incomplete = PracticeWorkedQuestion(stem: "", question: "Measure the graph shown below.")
        #expect(try await runner.workedAnswer(for: incomplete, backend: .claudeCLI, model: "opus") == nil)
        let opened = try await PracticeSession.openTopic(topicID, store: store, controller: controller)
        let session = try #require(opened)
        session.answers = [.text("LEARNER_PRIVATE")]
        await session.submit()
        #expect(await provider.requests.isEmpty)
        let item = try #require(session.current)
        let comparison = session.comparison
        func ask(_ target: PracticeSession.Item) -> Task<Void, Never>? {
            comparison.request(target, runner: runner, backend: .claudeCLI, model: "opus")
        }
        let first = try #require(ask(item))
        #expect(ask(item) == nil)
        await first.value
        #expect(comparison.state(for: item) == .failed)
        await ask(item)?.value
        #expect(comparison.state(for: item) == .answer("Apply the chain rule."))
        #expect(ask(item) == nil && session.verdict == nil && session.feedback?.marks == [])
        let requests = await provider.requests
        #expect(requests.count == 2)
        let request = try #require(requests.last)
        #expect(request.pdf == nil && request.chatSnapshot == nil && request.model == "opus")
        #expect(request.prompt.contains("Compare the rates") && request.prompt.contains("e^{bt}"))
        #expect(!request.prompt.contains("LEARNER_PRIVATE") && !request.prompt.contains("ln t"))
        #expect(!request.prompt.contains("Sheet.pdf") && !request.prompt.contains("Double 4"))
        session.selectPart(1)
        let next = try #require(session.current)
        await session.submit()
        await ask(next)?.value
        #expect(comparison.state(for: next) == .missingContext)
        session.selectPart(0)
        #expect(comparison.state(for: item) == .answer("Apply the chain rule."))
        session.selectPart(2)
        await session.submit()
        let third = try #require(session.current)
        let pending = try #require(ask(third))
        session.skip()
        await pending.value
        #expect(pending.isCancelled && comparison.state(for: third) == .ready)
        #expect(session.finished.isEmpty && session.ended)
    }

    private static func qaPDF(_ text: String) throws -> Data {
        let pdf = PDFDocument(), page = PDFPage()
        let note = PDFAnnotation(bounds: CGRect(x: 40, y: 360, width: 500, height: 300),
                                 forType: .freeText, withProperties: nil)
        note.contents = text
        note.font = .systemFont(ofSize: 17)
        page.addAnnotation(note)
        pdf.insert(page, at: 0)
        return try #require(pdf.dataRepresentation())
    }
}

extension PracticePilotTests {
    @Test func legacyCheckIsScopedAndRunsOnlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Review")
        let text = "A jar holds tiles. (a) Count tiles. (b) Compare to (a) and explain."
        let pdf = try Self.qaPDF(text), other = try Self.qaPDF("Unlinked sheet")
        let file = PracticeFile(name: "Jar", kind: .exercises, questions: [.init(page: 1, text: text, type: "Task")],
                                pageCount: 1, digest: PromptBuilder.hash(pdf))
        let second = PracticeFile(name: "Other", kind: .exercises, questions: [.init(page: 1, text: "Unlinked sheet", type: "Task")],
                                  pageCount: 1, digest: PromptBuilder.hash(other))
        _ = try await store.addPractice([(file, pdf), (second, other)], moduleID: module.id)
        let skill = TopicMap.Part(title: "Count", sources: [])
        let topic = TopicMap.Topic(title: "Tiles", parts: [skill])
        let old = try await store.changeWorkspace(module.id) { @Sendable value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.material = [file.id: .exercises, second.id: .exercises]
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: skill.id)]
            value.map = map
        }
        let reply = #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"correct","needsPage":false,"partStarts":["(a) Count","(b) Compare"],"mathSpans":[]}]}"#
        let providers = AIBackend.allCases.map { FakeAIProvider(responses: [.init(content: reply)], backend: $0) }
        let app = AppModel(store: store, fixtureProviders: providers)
        let provider = try #require(providers.first { $0.backend == app.settings.backend })
        let controller = app.topics(module.id)
        controller.workspace = old
        for _ in 0..<2 {
            await controller.preparePractice(topic.id, app: app)
            let session = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
            #expect(session?.tasks.first?.parts.map(\.prompt) == ["Count tiles.", "Compare to (a) and explain."])
            controller.workspace = try await store.workspace(module.id)
        }
        let requests = await provider.requests
        #expect(requests.count == 1 && requests.first?.pdf == pdf)
        #expect(controller.workspace.files[1] == second && controller.workspace.map == old.map)
    }
}
