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

    private struct Scope: Equatable {
        let module: UUID
        let revision: Int
        let task: UUID
        let backend: AIBackend
        let model: String
    }

    private var scope: Scope?
    private var cache = [Key: State]()
    private var pending: Task<Void, Never>?
    private var active = Set<Key>()
    private var excerpt: Data?

    func pages(for item: PracticeSession.Item) -> Data? {
        scope?.task == item.task.id ? excerpt : nil
    }

    func prepared(_ item: PracticeSession.Item) async throws -> String? {
        let expected = scope
        if active.contains(item.key) { await pending?.value }
        try Task.checkCancellation()
        guard scope == expected else { throw LectureError.staleSnapshot }
        switch cache[item.key] {
        case .answer(let value): return value
        case .missingContext: return nil
        default: throw AIError.invalidResponse("Reference unavailable.")
        }
    }

    /// One in-flight request per exercise. Changing the selected part does not change its inputs.
    func prepare(_ item: PracticeSession.Item, controller: TopicController, runner: JobRunner,
                 backend: AIBackend, model: String, reference: String?, figures: [Int], retry: Bool) {
        guard let fileID = item.fileID, let page = item.pages,
              let file = controller.workspace.files.first(where: { $0.id == fileID }) else { return }
        let revision = controller.workspace.revision
        let context = Scope(module: controller.moduleID, revision: revision, task: item.task.id, backend: backend, model: model)
        if scope != context {
            clear()
            scope = context
        }
        guard pending == nil, cache[item.key] == nil || (retry && cache[item.key] == .failed) else { return }
        var question = item.question ?? PracticeWorkedQuestion(stem: item.task.facts, question: item.part.prompt)
        question.table = item.task.table
        let indices = item.task.visibleParts
        let prompts = Dictionary(uniqueKeysWithValues: indices.map { ($0, item.task.parts[$0].prompt) })
        let needsPages = !figures.isEmpty || indices.count > 1 || !question.table.isEmpty ||
            question.needsSource || item.task.requiresOriginal == true || (reference == nil && page.solution != nil)
        let keys = indices.map { Key(taskID: item.task.id, part: $0) }
        active = Set(keys)
        pending = Task { [weak self] in
            var results = [Key: State]()
            var pages: Data?
            do {
                try Task.checkCancellation()
                if needsPages {
                    pages = try await runner.practiceExcerpt(module: context.module, revision: revision, file: file,
                        question: page.question, figures: figures, solution: reference == nil ? page.solution : nil)
                }
                try Task.checkCancellation()
                guard controller.workspace.revision == revision else { throw LectureError.staleSnapshot }
                if let reference {
                    results[item.key] = .answer(reference)
                } else if indices.count > 1 {
                    let answers = try await runner.workedParts(stem: question.stem, prompts: prompts, first: item.index,
                        table: question.table, backend: backend, model: model, pages: pages, moduleID: context.module)
                    for key in keys { results[key] = answers[key.part].map(State.answer) ?? .missingContext }
                } else {
                    let answer = try await runner.workedAnswer(for: question, backend: backend, model: model, pages: pages, moduleID: context.module)
                    results[item.key] = answer.map(State.answer) ?? .missingContext
                }
            } catch {
                for key in keys { results[key] = .failed }
            }
            guard !Task.isCancelled, let self, self.scope == context else { return }
            guard controller.workspace.revision == revision else { self.clear(); return }
            self.cache = results
            self.excerpt = pages
            self.pending = nil
            self.active = []
        }
    }

    func clear() {
        cancel()
        scope = nil
        cache = [:]
        excerpt = nil
    }

    func state(for item: PracticeSession.Item) -> State {
        if active.contains(item.key) { return .loading }
        return cache[item.key] ?? (item.task.requiresOriginal == true || item.question?.needsSource == true ? .missingContext : .ready)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        active = []
    }

    @discardableResult
    func request(_ item: PracticeSession.Item, runner: JobRunner, backend: AIBackend, model: String) -> Task<Void, Never>? {
        guard let question = item.question, pending == nil,
              [.ready, .failed].contains(state(for: item)) else { return nil }
        let key = item.key
        active = [key]
        cache[key] = nil
        pending = Task { [weak self] in
            let result: State
            do {
                let answer = try await runner.workedAnswer(for: question, backend: backend, model: model)
                result = answer.map(State.answer) ?? .missingContext
            } catch {
                result = .failed
            }
            guard !Task.isCancelled, let self, self.active.contains(key) else { return }
            self.cache[key] = result
            self.active = []
            self.pending = nil
        }
        return pending
    }
}
