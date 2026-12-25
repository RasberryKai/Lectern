import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct PracticeTests {
    private func examples(_ ids: [UUID]) -> [PracticeTask] {
        typealias Part = PracticeTask.Part
        func solve(_ fields: [SolveField]) -> PracticeTask.Field {
            .solve(.init(prompt: "Complete the exercise.", fields: fields, explanation: "Compare with the solution."))
        }
        let numbers = [SolveField(prompt: "Mia", input: .init(kind: .number, answers: ["2.16"])),
                       SolveField(prompt: "Jon", input: .init(kind: .number, answers: ["2.1"]))]
        let force = Part(skillID: ids[0], name: "Motivational force", prompt: "Calculate the motivational force of each.",
                         hint: "Motivation is the product of all three values.",
                         solution: "Multiply all three values. Mia gets 0.9 × 0.3 × 8 = 2.16. Jon gets 0.5 × 0.7 × 6 = 2.10.",
                         field: solve(numbers))
        let change = Part(skillID: ids[1], name: "First change", prompt: "Which value would you change first?",
                          hint: "Look for the lowest of the two probabilities.",
                          solution: "For Mia the weakest link is instrumentality (0.3), for Jon expectancy (0.5).",
                          field: .matching(rows: ["Mia", "Jon"], columns: ["Expectancy", "Instrumentality", "Valence"], key: [1, 0]))
        let bonus = Part(skillID: ids[2], name: "Bonus", prompt: "Split the bonus and justify it in three sentences.",
                         hint: "Think about what sales figures leave out.",
                         solution: "An equal split gives each person 3,000 and rewards the help that sales figures leave out.",
                         field: .written)
        let math = Part(skillID: ids[3], name: "Derivatives", prompt: #"Find \(f'(x)\) and \(f''(x)\)."#,
                        hint: #"Use the quotient rule: \(\left(\frac{u}{v}\right)'=\frac{u'v-uv'}{v^2}\)."#, solution: #"The numerators are \(4x^2-12\) and \(8x(9-x^2)\)."#,
                        field: .formula([.init(label: #"\(f'(x)=\)"#, denominator: #"\((x^2+3)^2\)"#, numeratorExamples: ["4x^2 - 12", "4x² − 12"]),
                                         .init(label: #"\(f''(x)=\)"#, denominator: #"\((x^2+3)^3\)"#, numeratorExamples: ["8x(9-x^2)", "8x (9 − x²)"])]))
        let extrema = Part(skillID: ids[3], name: "Extrema", prompt: #"Classify the stationary points of \(f\)."#,
                           hint: #"Look at the sign of \(f'\)."#, solution: #"A maximum at \(-\sqrt{3}\), a minimum at \(\sqrt{3}\)."#,
                           field: .matching(rows: [#"\(-\sqrt{3}\)"#, #"\(\sqrt{3}\)"#], columns: ["Maximum", "Minimum", "Neither"], key: [0, 1]),
                           given: #"Uses the correct \(f'(x)=\frac{4x^2-12}{(x^2+3)^2}\), so one slip costs you once."#)
        let options = ["Diffusion of responsibility", "Pluralistic ignorance", "Evaluation apprehension"]
        let choice = SolveChoice(options: options.map { .init(label: $0, reason: "Compare the definitions.") },
                                 correct: [options[1]], multiple: false, shuffle: false)
        var term = SolveInput(kind: .term, answers: [options[1]])
        term.allowTypo = true
        let steps = ["Claim against the firm", "Did R act for the firm?", "Does the cap bind Z?", "Personal liability"]
        let order = SolveOrder(items: steps.reversed(), sequences: [steps])
        let grid = SolveGrid(columns: ["Debit", "Credit", "Amount (€)"],
                             rows: [[.init(kind: .option, answers: ["Cash"]), .init(kind: .option, answers: ["Unearned revenue"]),
                                     .init(kind: .number, answers: ["50000"])]],
                             options: ["Cash", "Unearned revenue"], rowOrderMatters: true, shuffle: false)
        return [
            .init(source: "Tutorial 4 · Question 1", title: "Split a team bonus",
                  facts: "You can hand out a bonus of 9,000 to three team members.",
                  table: [["", "Sales", "Helps others"], ["Ida", "120", "Rarely"], ["Paul", "90", "Often"], ["Sara", "75", "Every day"]],
                  parts: [bonus]),
            .init(source: "Tutorial 3 · Question 1", title: "Compare motivational force",
                  facts: "Mia and Jon rated what they expect from extra effort at work.",
                  table: [["", "Mia", "Jon"], ["Expectancy", "0.9", "0.5"], ["Instrumentality", "0.3", "0.7"], ["Valence", "8", "6"]],
                  parts: [force, change]),
            .init(source: "Tutorial 3 · Question 2", title: "Read a room", facts: "Nobody else looks worried, so it can’t be serious.",
                  parts: [.init(skillID: ids[0], name: "Mechanism", prompt: "Which mechanism?",
                                hint: "Consider what calm signals.", solution: options[1],
                                field: solve([.init(prompt: "Select one", choice: choice)])),
                          .init(skillID: ids[0], name: "Term", prompt: "Name the effect.",
                                hint: "Two words.", solution: options[1], field: solve([.init(prompt: "Term", input: term)]))]),
            .init(source: "Worksheet 1", title: "Study a function", facts: #"\[f(x)=2-\frac{4x}{x^2+3}\]"#, parts: [math, extrema]),
            .init(source: "Worksheet 2", title: "Liability", facts: "R acts for a firm with a €5,000 cap.",
                  parts: [.init(skillID: ids[4], name: "Order", prompt: "Put the steps of your answer to Z in order.",
                                hint: "Start with the claim.", solution: steps.joined(separator: " → "),
                                field: solve([.init(prompt: "Steps", order: order)]))]),
            .init(source: "Worksheet 3", title: "Payment", facts: "The customer paid €50,000 in advance.",
                  parts: [.init(skillID: ids[5], name: "Booking", prompt: "Record the payment on 1 January.",
                                hint: "No revenue has been earned.", solution: "Debit Cash, credit Unearned revenue for €50,000.",
                                field: solve([.init(prompt: "Entry", grid: grid)]))])
        ]
    }

    @Test func syntheticLibrary() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        var root = temp.appendingPathComponent("Library")
        let path = ProcessInfo.processInfo.environment["LECTERN_PRACTICE_QA_FIXTURE"]
        if let path {
            let fixture = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures" && fixture.lastPathComponent.count == 64)
            root = fixture.appendingPathComponent("Library")
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Psychology & OB")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let url = temp.appendingPathComponent("Introduction.pdf")
        try #require(pdf.write(to: url))
        _ = try await store.importPDF(from: url, moduleID: module.id)
        let names = ["Diagnose motivation through expectations and fairness", "Evaluate performance incentives",
                     "Study a function", "Test liability", "Record payments"] + (6...20).map { "Topic \($0)" }
        var skills = names.map { TopicMap.Skill(topic: $0, part: "Explain how to \($0.lowercased())", pages: [1]) }
        skills.insert(.init(topic: names[0], part: "Identify the weakest link", pages: [1]), at: 1)
        let groups = [TopicMap.Placement(name: "Motivation and rewards", topics: [1, 2, 6]),
                      TopicMap.Placement(name: "Applications", topics: [3, 4, 5]),
                      TopicMap.Placement(name: "Further reading", topics: Array(7...20))]
        let provider = FakeAIProvider(responses: [
            .init(content: try PromptBuilder.json(["skills": skills])),
            .init(content: #"{"topics":[],"parts":[],"themes":\#(try PromptBuilder.json(groups))}"#)
        ])
        let result = try await JobRunner(store: store, providers: [provider])
            .generateMap(module.id, backend: .claudeCLI, model: "opus") { _, _, _ in }
        let map = try #require(result.map)
        #expect(map.themes.count == 3)
        #expect(PracticeProgress(workspace: result).levels.count == 20)
        #expect(PracticeProgress(workspace: result).levels.values.allSatisfy { $0 == .notYet })
        let old = try JSONEncoder().encode(result)
        #expect(try JSONDecoder().decode(ModuleWorkspace.self, from: old).practice == nil)
        let ids = names.flatMap { name in map.topics.first { $0.title == name }?.parts.map(\.id) ?? [] }
        try #require(ids.count == 21)
        var record = PracticeRecord()
        record.tasks = examples(ids)
        let function = try #require(record.tasks.first { $0.title == "Study a function" })
        #expect(function.facts == #"\[f(x)=2-\frac{4x}{x^2+3}\]"#)
        #expect(function.parts.last?.given?.contains(#"\frac"#) == true)
        for part in record.tasks.flatMap(\.parts) {
            if case .solve(let content) = part.field { #expect(content.checkedContent != nil) }
        }
        let initial = record
        var workspace = try await store.changeWorkspace(module.id) { workspace, _ in
            workspace.practice = initial
            for i in map.topics.indices {
                workspace.map?.contents.topics[i].detail = .init(
                    explanation: "Motivation depends on three beliefs. Can effort improve performance? Will performance lead to a reward? How much does that reward matter?",
                    question: "Why might a valuable reward fail to motivate?",
                    answer: "If effort is unlikely to lead to that reward, its value alone is not enough.")
            }
        }
        if path != nil { return }
        let task = record.tasks[0]
        let topic = try #require(map.topics.first { $0.parts.contains { $0.id == ids[2] } })
        let scope = PracticeScope.topic(topic.id)
        for (verdict, expected) in [(PracticeVerdict.gotIt, PracticeLevel.shaky), (.gotIt, .solid), (.missed, .shaky)] {
            let attempt = PracticeAttempt(sessionID: UUID(), scope: scope, task: task,
                                          responses: [.init(answers: [.text("test")], verdict: verdict, helped: false)])
            workspace = try await store.savePracticeAttempt(attempt, moduleID: module.id, revision: workspace.revision)
            #expect(PracticeProgress(workspace: workspace).levels[topic.id] == expected)
            let summary = PracticeProgress(workspace: workspace).summary([topic.id, UUID()])
            #expect(summary.total == 2 && summary.solid == (expected == .solid ? 1 : 0))
        }
        let incomplete = PracticeAttempt(sessionID: UUID(), scope: scope, task: task, responses: [])
        await #expect(throws: LectureError.self) {
            try await store.savePracticeAttempt(incomplete, moduleID: module.id, revision: workspace.revision)
        }
        let last = try #require(workspace.practice?.attempts.last)
        await #expect(throws: LectureError.self) {
            try await store.savePracticeAttempt(last, moduleID: module.id, revision: workspace.revision - 1)
        }
        let changed = try await store.changeWorkspace(module.id, expected: workspace.revision) { value, _ in
            value.map?.previous = map.contents
            value.map?.contents.topics.removeAll { $0.id == topic.id }
        }
        #expect(PracticeProgress(workspace: changed).levels[topic.id] == nil)
        workspace = try await store.acknowledgeMap(module.id, revision: changed.revision, undo: true)
        #expect(PracticeProgress(workspace: workspace).levels[topic.id] == .shaky)
        let deleted = try await store.deleteMap(module.id, revision: workspace.revision)
        let restored = try await store.restoreMap(module.id, revision: deleted.revision)
        let reopened = try await LibraryStore(rootURL: root).workspace(module.id)
        #expect(restored.practice == reopened.practice && reopened.practice?.attempts.count == 3)
        #expect(PracticeProgress(workspace: reopened).levels[topic.id] == .shaky)
    }

    @Test func twoGoodSessionsDetermineCircleFill() throws {
        let a = TopicMap.Part(title: "A", sources: [])
        let b = TopicMap.Part(title: "B", sources: [])
        let c = TopicMap.Part(title: "C", sources: [])
        let topic = TopicMap.Topic(title: "Visible", parts: [a, b, .init(title: "Hidden", sources: [], hidden: true)])
        let other = TopicMap.Topic(title: "Other", parts: [c])
        var workspace = ModuleWorkspace(), map = TopicMap(), record = PracticeRecord()
        map.contents.topics = [topic, other]
        workspace.map = map
        func add(_ skill: UUID, _ verdict: PracticeVerdict?, session: UUID = UUID(), helped: Bool = false) throws {
            let task = PracticeTask(source: "Test", title: "Practice", facts: "", parts: [
                .init(skillID: skill, name: "Part", prompt: "Write your answer", hint: "", solution: "", field: .written)
            ])
            let response = verdict.map { PracticeAttempt.Response(answers: [.text("answer")], verdict: $0, helped: helped) }
                ?? .init(answers: [.text("answer")], helped: false, observations: [])
            try record.append(.init(sessionID: session, scope: .module, task: task, responses: [response]), material: [task])
            workspace.practice = record
        }
        try add(a.id, .gotIt)
        try add(c.id, .gotIt)
        try add(c.id, .gotIt)
        #expect(PracticeProgress(workspace: workspace).ratings[topic.id] == 0.25)
        try add(b.id, .partly)
        let partial = PracticeProgress(workspace: workspace)
        #expect(partial.mastery(for: b.id).level == .notYet && partial.ratings[topic.id] == 0.25)
        let summary = partial.summary([topic.id, other.id])
        #expect(summary.solid == 1 && summary.shaky == 1 && summary.total == 2)
        try add(b.id, .gotIt)
        try add(b.id, .gotIt)
        try add(a.id, .gotIt)
        #expect(PracticeProgress(workspace: workspace).ratings[topic.id] == 1)
        let same = UUID()
        try add(a.id, .missed, session: same)
        try add(a.id, .gotIt, session: same)
        try add(a.id, .gotIt, session: same)
        try add(a.id, .gotIt, helped: true)
        try add(a.id, nil)
        let mixed = PracticeProgress(workspace: workspace)
        #expect(mixed.mastery(for: a.id).label == "Shaky" && mixed.ratings[topic.id] == 0.75)
        #expect(record.skillHistory[a.id]?.verdict == .missed)
        try add(a.id, .gotIt)
        try add(a.id, .gotIt)
        try add(a.id, .missed)
        let missed = PracticeProgress(workspace: workspace)
        #expect(missed.mastery(for: a.id).label == "Shaky" && missed.ratings[topic.id] == 0.75)
        #expect(record.goodSessions[a.id] == 1)
    }

    @Test func onlyOneStepPerSkillPerSession() throws {
        let id = UUID()
        var record = PracticeRecord()
        record.tasks = examples(Array(repeating: id, count: 6))
        let session = UUID()
        for i in 0...2 {
            let task = record.tasks[i]
            let responses = task.parts.map { _ in
                PracticeAttempt.Response(answers: [.text("work")], verdict: i == 2 ? .missed : .gotIt, helped: false)
            }
            let attempt = PracticeAttempt(sessionID: session, scope: .theme(id), task: task, responses: responses)
            try record.append(attempt)
            try record.append(attempt)
            #expect(record.goodSessions[id] == (i == 2 ? 0 : 1))
            #expect(record.attempts.count == i + 1)
        }
    }
}
