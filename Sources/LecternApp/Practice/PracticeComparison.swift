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
    private var pending = [Key: Task<Void, Never>]()

    func state(for item: PracticeSession.Item) -> State {
        if pending[item.key] != nil { return .loading }
        return cache[item.key] ?? (item.task.requiresOriginal == true || item.question?.needsSource == true ? .missingContext : .ready)
    }

    func cancel() {
        for work in pending.values { work.cancel() }
        pending.removeAll()
    }

    func cancel(_ key: Key) {
        pending.removeValue(forKey: key)?.cancel()
    }

    @discardableResult
    func request(_ item: PracticeSession.Item, runner: JobRunner, backend: AIBackend, model: String) -> Task<Void, Never>? {
        guard let question = item.question, pending[item.key] == nil,
              [.ready, .failed].contains(state(for: item)) else { return nil }
        let key = item.key
        cache[key] = nil
        pending[key] = Task { [weak self] in
            let result: State
            do {
                let answer = try await runner.workedAnswer(for: question, backend: backend, model: model)
                result = answer.map(State.answer) ?? .missingContext
            } catch {
                result = .failed
            }
            guard !Task.isCancelled, let self, self.pending[key] != nil else { return }
            self.cache[key] = result
            self.pending[key] = nil
        }
        return pending[key]
    }
}
