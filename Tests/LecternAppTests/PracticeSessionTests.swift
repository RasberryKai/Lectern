import SwiftUI
import WebKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct PracticeSessionTests {
    @Test func feedbackRevisionAndSaveBoundary() async throws {
        let part = PracticeTask.Part(skillID: UUID(), name: "One", prompt: "Prompt", hint: "Hint",
                                     solution: "Solution", field: .written)
        let task = PracticeTask(source: "Test", title: "Test", facts: "", parts: [part, part])
        let session = try #require(PracticeSession(scope: .topic(UUID()), name: "Test", topics: [], tasks: [task],
                                                   before: PracticeProgress(workspace: .init())) { _, answers in
            .init(marks: answers == [.text("ok")] ? [true] : [])
        })
        await session.submit()
        #expect(session.verdict == nil)
        await session.advance { _ in Issue.record("No verdict") }
        session.revise()
        session.answers = [.text("ok")]
        await session.submit()
        #expect(session.feedback?.suggestion == .gotIt)
        #expect(session.verdict == nil)
        session.verdict = .gotIt
        await session.advance { _ in Issue.record("Incomplete task") }
        #expect(session.finished.isEmpty && session.responses.count == 1 && !session.helped)
        await session.submit()
        session.verdict = .missed
        await session.advance { _ in throw LectureError.staleSnapshot }
        #expect(session.error != nil && session.finished.isEmpty && !session.ended)
        await session.advance { attempt in
            #expect(attempt.verdict == .partly)
            #expect(attempt.responses.map(\.helped) == [true, false])
        }
        #expect(session.ended && session.finished.count == 1)
    }
}

extension PracticeSessionTests {
    private func fixture(_ fields: [PracticeTask.Field]) throws -> PracticeSession {
        let skill = TopicMap.Part(title: "Skill", sources: [])
        let topic = TopicMap.Topic(title: "Topic", parts: [skill])
        var map = TopicMap()
        map.contents.topics = [topic]
        var workspace = ModuleWorkspace()
        workspace.map = map
        let parts = fields.map {
            PracticeTask.Part(skillID: skill.id, name: "Part", prompt: "Prompt", hint: "Hint",
                              solution: "Solution", field: $0)
        }
        var record = PracticeRecord()
        record.tasks = [.init(source: "Test", title: "Test", facts: "", parts: parts)]
        workspace.practice = record
        let scope = PracticeScope.topic(topic.id)
        #expect(PracticeSession.fixture(scope: scope, workspace: workspace) == nil)
        return try #require(PracticeSession.fixtureSession(scope: scope, workspace: workspace))
    }

    private func solve(_ fields: SolveField...) -> PracticeTask.Field {
        .solve(.init(prompt: "Prompt", fields: fields, explanation: "Explanation"))
    }

    @Test func formulaLabelsRenderWithoutRewritingTheDraft() async throws {
        _ = NSApplication.shared
        let formula = PracticeTask.Formula(label: #"\(f'(x)=\)"#, denominator: #"\((x^2+3)^2\)"#,
                                           numeratorExamples: ["4x^2 - 12"])
        let session = try fixture([.formula([formula])])
        let draft = [SolveAnswer.text(#"\(4x^2-12\)"#)]
        session.answers = draft
        func previews(_ view: NSView) -> Int {
            if view is WKWebView { return 1 }
            return view.subviews.reduce(0) { $0 + previews($1) }
        }
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: PracticeFields(session: session)
                .frame(width: 380).environment(\.colorScheme, scheme))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            #expect(previews(host) == 2)
        }
        await session.submit()
        #expect(session.feedback?.marks == [])
        session.revise()
        #expect(session.answers == draft)
    }

    @Test func checkRequiresASeparateVerdictAndFinalContinue() async throws {
        let number = SolveInput(kind: .number, answers: ["2.1"], tolerance: 0.01)
        let session = try fixture([
            solve(.init(prompt: "Value", input: number)),
            .matching(rows: ["Mia", "Jon"], columns: ["A", "B"], key: [1, 0])
        ])
        session.answers = [.text("2.12")]
        await session.submit()
        #expect(session.feedback?.suggestion == .missed)
        #expect(session.verdict == nil)
        await session.advance { _ in Issue.record("No verdict") }
        #expect(session.responses.isEmpty && session.finished.isEmpty)
        session.revise()
        #expect(session.answers == [.text("2.12")] && session.feedback == nil)
        session.answers = [.text("2.11")]
        await session.submit()
        #expect(session.feedback?.suggestion == .gotIt)
        #expect(session.verdict == nil)
        session.verdict = .missed
        await session.advance { _ in Issue.record("Draft only") }
        #expect(session.responses.count == 1 && session.finished.isEmpty)
        session.answers = [.text("1"), .text("1")]
        await session.submit()
        #expect(session.feedback?.marks == [true, false])
        #expect(session.verdict == nil)
        session.verdict = .gotIt
        var saved = [PracticeAttempt]()
        await session.advance { saved.append($0) }
        #expect(saved.count == 1 && saved == session.finished)
        #expect(saved.first?.responses.map(\.verdict) == [.missed, .gotIt])
        #expect(saved.first?.responses.map(\.helped) == [true, false])
    }

    @Test func structuredSolveAndManualComparison() async throws {
        let choice = SolveChoice(options: ["A", "B"].map { .init(label: $0, reason: "Reason") },
                                 correct: ["A"], multiple: false, shuffle: false)
        let order = SolveOrder(items: ["A", "B"], sequences: [["B", "A"]])
        let grid = SolveGrid(columns: ["Value"], rows: [[.init(kind: .number, answers: ["7"])]],
                             options: [], rowOrderMatters: true, shuffle: false)
        let structured = solve(.init(prompt: "Choose", choice: choice), .init(prompt: "Arrange", order: order),
                               .init(prompt: "Fill", grid: grid))
        let session = try fixture([structured])
        session.answers = [.choice(["A"], none: false), .order(["B", "A"]), .grid([["7"]])]
        await session.submit()
        #expect(session.feedback?.marks == [true, true, true])
        session.revise()
        session.answers = [.choice(["B"], none: false), .order(["A", "B"]), .grid([["8"]])]
        await session.submit()
        #expect(session.feedback?.marks == [false, false, false])
        let manual: [(PracticeTask.Field, [SolveAnswer])] = [
            (structured, [.choice(["A"], none: false), .order(["B", "A"]), .grid([[" "]])]),
            (structured, [.choice([], none: false), .order(["B", "A"]), .grid([["7"]])]),
            (solve(.init(prompt: "Value", input: .init(kind: .number, answers: []))), [.text("2")]),
            (solve(.init(prompt: "Value", input: .init(kind: .number, answers: ["2"]))), [.text("2x")]),
            (solve(.init(prompt: "Term", input: .init(kind: .term, answers: ["word"]))), [.text("synonym")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: []), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: [2]), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "A"], key: [1]), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: [1]), [.text("")]),
            (.formula([.init(label: "f", denominator: "1", numeratorExamples: ["2x"])]), [.text("x+x")]),
            (.written, [.text("My explanation")])
        ]
        for (field, answers) in manual {
            let comparison = try fixture([field])
            comparison.answers = answers
            await comparison.submit()
            #expect(comparison.feedback?.marks == [])
            #expect(comparison.verdict == nil)
            await comparison.advance { _ in Issue.record("No verdict") }
            #expect(comparison.finished.isEmpty)
            comparison.verdict = .gotIt
            await comparison.advance { #expect($0.verdict == .gotIt) }
            #expect(comparison.ended)
        }
    }
}
