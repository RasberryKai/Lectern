import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor struct QuestionInputTests {
    private func mixed(_ id: UUID) -> String {
        func part(_ prompt: String, _ explanation: String, _ kind: String, _ rows: [(String, String, String)], none: String = "") -> [String: Any] {
            let fields = rows.map { ["label": $0.0, "answer": $0.1, "reason": $0.2] }
            return ["question": prompt, "solution": explanation, "key": ["kind": "written", "value": ""],
                    "input": ["kind": kind, "rows": fields, "noneReason": none] as [String: Any],
                    "rubrics": [["skill": id.uuidString, "step": prompt, "criterion": "Use the stated price and cost to identify the unit margin.", "source": 1] as [String: Any]]]
        }
        let parts = [
            part("Which amount is the unit margin?", "Subtract the cost from the selling price to get eight euros.", "one",
                 [("Eight euros", "true", "This is the price less cost."), ("Twelve euros", "false", "This is the cost.")]),
            part("Which changes raise the unit margin?", "A higher price or a lower cost increases the difference.", "several",
                 [("Raise the price", "true", "Each sale earns more."), ("Lower the cost", "true", "Each sale costs less."),
                  ("Raise the cost", "false", "This reduces the margin.")], none: "Two changes raise the margin."),
            part("True or false?", "The selling price exceeds the cost. A price cut reduces margin.", "trueFalse",
                 [("The margin is positive.", "true", ""), ("A price cut raises the margin.", "false", "")]),
            part("Calculate both amounts for the shop.", "Margin is eight euros per sale. Ten sales earn eighty euros.", "numbers",
                 [("Unit margin in €", "8", ""), ("Margin on ten sales in €", "80", "")])
        ]
        let value: [String: Any] = ["skill": id.uuidString, "context": "A shop sells each item for twenty euros. Each costs twelve euros.",
                                    "parts": parts, "sources": [1]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    @Test func numericAndNoneKeys() throws {
        let sample = mixed(UUID()).replacingOccurrences(of: #""answer":"80""#, with: #""answer":"1960""#)
            .replacingOccurrences(of: #""answer":"true","label":"Raise the price""#, with: #""answer":"false","label":"Raise the price""#)
            .replacingOccurrences(of: #""answer":"true","label":"Lower the cost""#, with: #""answer":"false","label":"Lower the cost""#)
        let draft = try JSONDecoder().decode(VariantDraft.self, from: Data(sample.utf8))
        func part(_ index: Int) throws -> PracticeTask.Part {
            let step = draft.parts[index]
            return .init(skillID: draft.skill, name: "Local", prompt: step.question, hint: "", solution: step.solution,
                         field: try #require(step.input), generatedKey: step.key)
        }
        let values = try part(3)
        let choice = try part(1)
        let numbers = PracticeSession.Feedback.deterministic(values, answers: [.text("€ 8"), .text("1,960")])
        #expect(numbers.suggestion == .gotIt && PracticeKeyedFields.display("1960") == "1,960")
        #expect(PracticeKeyedFields.display("3/4") == "3/4")
        #expect(PracticeSession.Feedback.deterministic(choice, answers: [.choice([], none: true)]).suggestion == .gotIt)
        #expect(PracticeSession.Feedback.deterministic(choice, answers: [.choice(["Raise the cost"], none: true)]).suggestion == nil)
    }

    @Test func invalidInputs() throws {
        let skill = UUID()
        let sample = mixed(skill)
        func decode(_ json: String) throws -> VariantDraft { try JSONDecoder().decode(VariantDraft.self, from: Data(json.utf8)) }
        #expect(try decode(sample).parts.count == 4)
        for (original, change) in [("Eight euros", "Twelve euros"), ("\"8\"", "\"NaN\""),
                                   ("\"false\"", "\"true\""), ("\"true\"", "\"unknown\""),
                                   ("\"numbers\"", "\"order\""), ("\"one\"", "\"unknown\""),
                                   ("\"This is the cost.\"", "\"\""), ("\"noneReason\":\"\"", "\"noneReason\":\"Unexpected\""),
                                   ("\"key\":", "\"xyz\":1,\"key\":")] {
            let invalid = sample.replacingOccurrences(of: original, with: change)
            #expect(invalid != sample)
            #expect(throws: (any Error).self) { try decode(invalid) }
        }
        let legacy = PracticeVariant(id: UUID(), topicID: UUID(), skillID: skill, title: "Old question", preferences: "",
                                     inventory: [], references: [], question: "Choose a letter.\nA. Red\nB. Blue",
                                     solution: "Red is the first option.", coverage: "Example")
        let data = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("\"input\""))
        let existing = try JSONDecoder().decode(PracticeVariant.self, from: data).task
        #expect(existing.parts.count == 1 && existing.parts.first?.field == .written)
    }

    @Test func generatedFields() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = ProcessInfo.processInfo.environment["LECTERN_INPUT_QA_FIXTURE"]
        var root = temp.appendingPathComponent("Library")
        if let fixture {
            let dir = URL(fileURLWithPath: fixture).resolvingSymlinksInPath()
            try #require(dir.deletingLastPathComponent().lastPathComponent == "fixtures" && dir.lastPathComponent.count == 64)
            root = dir.appendingPathComponent("Library")
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Shop workshop", instructions: "Use short cases with choice, true or false and number questions.").id
        let pdf = temp.appendingPathComponent("Margin.pdf")
        try CitedPracticeTests().pdf(["Unit margin is selling price less variable cost. Multiply margin by quantity for total margin."]).write(to: pdf)
        let lecture = try await store.importPDF(from: pdf, moduleID: id)
        let module = try await store.loadModule(moduleID: id)
        let digest = try LibraryLayout.assetHash(store.sourceURL(moduleID: id, lectureID: lecture.id))
        let skill = TopicMap.Part(title: "Calculate unit margin", sources: [.init(lectureID: lecture.id, page: 1)])
        let topic = TopicMap.Topic(title: "Margin", parts: [skill])
        let controller = TopicController(moduleID: id)
        controller.workspace = try await store.changeWorkspace(id) { @Sendable value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.topics[0].detail = .init(explanation: "Subtract variable cost.", question: "What is margin?", answer: "Price less cost.")
            map.contents.themes = [.init(name: "Accounting", topicIDs: [topic.id])]
            map.readings[lecture.id] = .init(digest: digest, skills: [])
            value.map = map
        }
        let response = mixed(skill.id)
        let bad = response.replacingOccurrences(of: "\"80\"", with: "\"NaN\"")
        let provider = FakeAIProvider(responses: [.init(content: bad), .init(content: response)])
        let runner = JobRunner(store: store, providers: [provider])
        let session = try #require(try await PracticeSession.openLinked(.module, store: store, controller: controller, topicModule: module))
        session.round?.drive(session, controller: controller, module: module, runner: runner, store: store, backend: .claudeCLI, model: "opus")
        for _ in 0..<600 where session.current == nil { try await Task.sleep(for: .milliseconds(5)) }
        let item = try #require(session.current)
        let variant = try #require(session.variant)
        let saved = try await LibraryStore(rootURL: root).workspace(id)
        #expect(saved.variants == [variant] && variant.task == saved.variants?.first?.task)
        #expect(item.task.parts.count == 4 && item.task.parts.allSatisfy(\.locallyKeyed))
        #expect(await provider.requests.count == 2)
        if fixture != nil {
            try Data(skill.id.uuidString.utf8).write(to: root.appendingPathComponent("lectern-format-target"))
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"))
            try JSONEncoder().encode([skill.id.uuidString: response]).write(to: root.appendingPathComponent("lectern-practice-replies.json"))
            return
        }
        func check(_ expected: PracticeAssessment.Rating, marks: [Bool]) async throws {
            let part = try #require(session.current)
            #expect(!session.usesAI(part))
            let before = session.answers
            await session.checkAnswer(part, controller: controller, module: module, runner: runner, backend: .claudeCLI,
                                      model: "opus", template: PracticePrompt.grading.standard)?.value
            #expect(session.result == expected && session.grading == nil && session.feedback?.marks == marks)
            #expect(session.picks(part).first?.1 == (expected == .correct ? .gotIt : .missed))
            #expect(session.review?.assessment?.feedback.contains(part.part.solution) == true)
            #expect(before == session.answers)
        }
        func fresh(_ index: Int) throws -> PracticeSession.Item {
            session.selectPart(index)
            let part = try #require(session.current)
            #expect(!session.hasAnswer)
            #expect(session.checkAnswer(part, controller: controller, module: module, runner: runner, backend: .claudeCLI,
                                        model: "opus", template: PracticePrompt.grading.standard) == nil)
            return part
        }
        func save() async throws {
            let part = try #require(session.current)
            let action = try #require(session.primaryAction(for: part))
            await session.perform(action, for: part) { try await session.save($0, controller: controller, store: store) }
            #expect(session.error == nil)
        }
        let one = try fresh(0)
        session.pick("Twelve euros", in: one)
        try await check(.incorrect, marks: [false, false])
        session.tryAgain()
        #expect(session.answers == [.choice(["Twelve euros"], none: false)])
        session.pick("Eight euros", in: one)
        try await check(.correct, marks: [true, true])
        try await save()
        let many = try fresh(1)
        session.pick("Raise the price", in: many)
        session.pick(nil, in: many)
        #expect(session.answers == [.choice([], none: true)])
        try await check(.incorrect, marks: [false, false, true, false])
        session.tryAgain()
        session.pick("Raise the price", in: many)
        session.pick("Raise the cost", in: many)
        try await check(.partial, marks: [true, false, false, true])
        #expect(session.review?.assessment?.feedback.contains("1 of 2 right answers and picked 1 wrong") == true)
        session.tryAgain()
        session.pick("Raise the cost", in: many)
        session.pick("Lower the cost", in: many)
        try await check(.correct, marks: [true, true, true, true])
        try await save()
        let statements = try fresh(2)
        session.enter("1", at: 0, in: statements)
        try await check(.incorrect, marks: [false, false])
        session.tryAgain()
        session.enter("0", at: 0, in: statements)
        try await check(.partial, marks: [true, false])
        session.tryAgain()
        session.enter("1", at: 1, in: statements)
        try await check(.correct, marks: [true, true])
        try await save()
        let numbers = try fresh(3)
        session.enter("2", at: 0, in: numbers)
        try await check(.incorrect, marks: [false, false])
        session.tryAgain()
        session.enter("€ 8.00", at: 0, in: numbers)
        session.enter("1,200", at: 1, in: numbers)
        try await check(.partial, marks: [true, false])
        session.tryAgain()
        session.enter("80", at: 1, in: numbers)
        try await check(.correct, marks: [true, true])
        session.choose(.missed, skill: skill.id)
        try await save()
        #expect(await provider.requests.count == 2)
        let record = try #require(try await LibraryStore(rootURL: root).workspace(id).practice)
        let attempt = try #require(record.attempts.first)
        #expect(attempt.responses.map(\.answers) == [[.choice(["Eight euros"], none: false)],
            [.choice(["Raise the price", "Lower the cost"], none: false)], [.text("0"), .text("1")], [.text("€ 8.00"), .text("80")]])
        #expect(attempt.responses.map(\.verdict) == [.gotIt, .gotIt, .gotIt, .missed])
        #expect(attempt.responses.allSatisfy { $0.observations?.first?.skillID == skill.id })
        #expect(PracticeCatalog(try await store.workspace(id)).completion.finished.contains(variant.id))
    }
}
