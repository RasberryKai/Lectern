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
