import Foundation
import LecternCore
import Observation

/// Session-only comparison material. It never enters a task, answer key or attempt.
@Observable final class PracticeComparison {
    struct Key: Hashable {
        let taskID: UUID
        let part: Int
    }

    enum State: Equatable {
        case ready, loading, answer(String), missingContext, failed
    }

    private var cache = [Key: State]()
    private var pending: Task<Void, Never>?
    private var active: Key?
    private var excerpts = [Key: Data]()

    func pages(for item: PracticeSession.Item) -> Data? { excerpts[item.key] }

    func prepared(_ item: PracticeSession.Item) async throws -> String? {
        if active == item.key { await pending?.value }
        try Task.checkCancellation()
        switch cache[item.key] {
        case .answer(let value): return value
        case .missingContext: return nil
        default: throw AIError.invalidResponse("Reference unavailable.")
        }
    }

    /// Start with the question only. The answer is sent later, on Check.
    func prepare(_ item: PracticeSession.Item, controller: TopicController, runner: JobRunner,
                 backend: AIBackend, model: String, reference: String?, figures: [Int], retry: Bool) {
        guard let fileID = item.fileID, let page = item.pages, pending == nil,
              let file = controller.workspace.files.first(where: { $0.id == fileID }) else { return }
        let key = item.key
        let revision = controller.workspace.revision
        var question = item.question ?? PracticeWorkedQuestion(stem: item.task.facts, question: item.part.prompt)
        question.previousQuestions = item.task.visibleParts.filter { $0 < item.index }.map { item.task.parts[$0].prompt }
        question.table = item.task.table
        let needsPages = !figures.isEmpty || !question.previousQuestions.isEmpty || !question.table.isEmpty ||
            question.needsSource || item.task.requiresOriginal == true || (reference == nil && page.solution != nil)
        let solution: String?
        switch cache[key] {
        case .answer(let value) where needsPages && excerpts[key] == nil: solution = value
        case .failed where retry: solution = reference
        case nil: solution = reference
        default: return
        }
        active = key
        pending = Task { [weak self] in
            var result: State = .failed
            var pages: Data?
            do {
                if needsPages {
                    pages = try await runner.practiceExcerpt(module: controller.moduleID, revision: revision, file: file,
                        question: page.question, figures: figures, solution: reference == nil ? page.solution : nil)
                }
                try Task.checkCancellation()
                if let solution { result = .answer(solution) }
                else {
                    let answer = try await runner.workedAnswer(for: question, backend: backend, model: model, pages: pages)
                    result = answer.map(State.answer) ?? .missingContext
                }
            } catch { result = .failed }
            guard !Task.isCancelled, let self, self.active == key else { return }
            self.cache[key] = controller.workspace.revision == revision ? result : .failed
            // Only keep the PDF for the active question.
            self.excerpts = pages.map { [key: $0] } ?? [:]
            self.pending = nil
            self.active = nil
        }
    }

    func invalidate(task: UUID) {
        cancel()
        cache = cache.filter { $0.key.taskID != task }
        excerpts = [:]
    }

    func state(for item: PracticeSession.Item) -> State {
        if active == item.key { return .loading }
        return cache[item.key] ?? (item.task.requiresOriginal == true || item.question?.needsSource == true ? .missingContext : .ready)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        active = nil
    }

    @discardableResult
    func request(_ item: PracticeSession.Item, runner: JobRunner, backend: AIBackend, model: String) -> Task<Void, Never>? {
        guard let question = item.question, pending == nil,
              [.ready, .failed].contains(state(for: item)) else { return nil }
        let key = item.key
        active = key
        cache[key] = nil
        pending = Task { [weak self] in
            let result: State
            do {
                let answer = try await runner.workedAnswer(for: question, backend: backend, model: model)
                result = answer.map(State.answer) ?? .missingContext
            } catch {
                result = .failed
            }
            guard !Task.isCancelled, let self, self.active == key else { return }
            self.cache[key] = result
            self.active = nil
            self.pending = nil
        }
        return pending
    }
}
