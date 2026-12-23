import LecternCore
import SwiftUI

@Observable final class PracticeSession: Identifiable {
    struct Feedback {
        let marks: [Bool]
        var suggestion: PracticeVerdict? {
            guard !marks.isEmpty else { return nil }
            return marks.allSatisfy { $0 } ? .gotIt : marks.contains(true) ? .partly : .missed
        }
    }

    let id = UUID()
    let scope: PracticeScope
    let name: String
    let topics: [TopicMap.Topic]
    let tasks: [PracticeTask]
    let before: PracticeProgress
    let check: (PracticeTask.Part, [SolveAnswer]) async -> Feedback
    private(set) var finished: [PracticeAttempt] = []
    private(set) var responses: [PracticeAttempt.Response] = []
    private(set) var ended = false
    var answers: [SolveAnswer]
    var hint = false
    var helped = false
    var feedback: Feedback?
    var verdict: PracticeVerdict?
    var checking = false
    var loading = false
    var saving = false
    var error: String?

    var task: PracticeTask { tasks[min(finished.count, tasks.count - 1)] }
    var part: PracticeTask.Part { task.parts[responses.count] }
    var isTheme: Bool { if case .theme = scope { true } else { false } }

    init?(scope: PracticeScope, name: String, topics: [TopicMap.Topic], tasks: [PracticeTask],
          before: PracticeProgress, check: @escaping (PracticeTask.Part, [SolveAnswer]) async -> Feedback) {
        guard let first = tasks.first?.parts.first, tasks.allSatisfy({ !$0.parts.isEmpty }),
              Set(tasks.map(\.id)).count == tasks.count else { return nil }
        self.scope = scope
        self.name = name
        self.topics = topics
        self.tasks = tasks
        self.before = before
        self.check = check
        answers = Self.blank(first)
    }

    private static func blank(_ part: PracticeTask.Part) -> [SolveAnswer] {
        switch part.field {
        case .written: [.text("")]
        case .formula(let fields): fields.map { _ in .text("") }
        case .matching(let rows, _, _): rows.map { _ in .text("") }
        case .solve(let content):
            content.fields.map { field in
                if let order = field.order { return .order(order.items) }
                if field.choice != nil { return .choice([], none: false) }
                if let grid = field.grid { return .grid(grid.rows.map { $0.map { _ in "" } }) }
                return .text("")
            }
        }
    }

    func submit() async {
        guard !checking, feedback == nil, !ended else { return }
        checking = true
        let delay = Task {
            try await Task.sleep(for: .milliseconds(300))
            loading = true
        }
        defer {
            delay.cancel()
            checking = false
            loading = false
        }
        let result = await check(part, answers)
        guard !ended, !Task.isCancelled else { return }
        feedback = result
        verdict = helped && result.suggestion == .gotIt ? .partly : result.suggestion
    }

    func revise() {
        feedback = nil
        helped = true
        verdict = nil
        error = nil
    }

    func advance(save: (PracticeAttempt) async throws -> Void) async {
        guard let verdict, !ended, !saving, feedback != nil else { return }
        let response = PracticeAttempt.Response(answers: answers, verdict: verdict, helped: helped)
        if responses.count + 1 == task.parts.count {
            let attempt = PracticeAttempt(sessionID: id, scope: scope, task: task, responses: responses + [response])
            saving = true
            defer { saving = false }
            do { try await save(attempt) }
            catch {
                self.error = error.localizedDescription
                return
            }
            finished.append(attempt)
            responses = []
            ended = finished.count == tasks.count
        } else {
            responses.append(response)
        }
        feedback = nil
        self.verdict = nil
        hint = false
        helped = false
        error = nil
        if !ended { answers = Self.blank(part) }
    }

    func end() { ended = true }
}

/// Only slot bundles can play the synthetic examples. The array order and checker
/// below are fixture inputs, never a production planner or grading policy.
extension PracticeSession {
    static func fixture(scope: PracticeScope, workspace: ModuleWorkspace) -> PracticeSession? {
        guard QAFixture.isQA, let map = workspace.map, let record = workspace.practice else { return nil }
        let name: String
        let topics: [TopicMap.Topic]
        switch scope {
        case .topic(let id):
            guard let topic = map.topics.first(where: { $0.id == id }) else { return nil }
            topics = [topic]
            name = topic.title
        case .theme(let id):
            guard let theme = map.themes.first(where: { $0.id == id }) else { return nil }
            topics = map.topics.filter { theme.topicIDs.contains($0.id) }
            name = theme.name
        }
        let progress = PracticeProgress(workspace: workspace)
        let ids = progress.summary(topics.map(\.id)).taskIDs
        return PracticeSession(scope: scope, name: name, topics: topics,
                               tasks: record.tasks.filter { ids.contains($0.id) }, before: progress) { part, answers in
            try? await Task.sleep(for: .milliseconds(700))
            switch part.field {
            case .solve(let content):
                return Feedback(marks: SolveChecker.check(content, answers: answers).fields.map { $0.status == .correct })
            case .matching(_, _, let key):
                return Feedback(marks: zip(answers, key).map { $0 == .text(String($1)) })
            case .formula(let fields):
                // Only recognize supplied examples in QA. Equivalence is deferred.
                return Feedback(marks: zip(answers, fields).map { answer, field in
                    guard case .text(let value) = answer else { return false }
                    return field.numeratorExamples.contains(value)
                })
            case .written:
                return Feedback(marks: [])
            }
        }
    }
}
