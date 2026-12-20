import Foundation
import Observation

@Observable
final class SettingsAutosave<Value: Sendable> {
    private(set) var hasPendingChanges = false
    private(set) var savedValue: Value?
    private(set) var error: String?

    @ObservationIgnored private var pending: Value?
    @ObservationIgnored private var delayTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Error>?
    private let delay: Duration
    private let persist: (Value) async throws -> Void

    init(delay: Duration = .milliseconds(300), persist: @escaping (Value) async throws -> Void) {
        self.delay = delay
        self.persist = persist
    }

    func schedule(_ value: Value) {
        pending = value
        hasPendingChanges = true
        error = nil
        delayTask?.cancel()
        delayTask = Task { [weak self, delay] in
            do {
                try await Task.sleep(for: delay)
                try await self?.flush()
            } catch {
                // flush keeps failed edits available to retry.
            }
        }
    }

    func discardFailedChanges() {
        guard error != nil, saveTask == nil else { return }
        pending = nil
        hasPendingChanges = false
        error = nil
    }

    func flush() async throws {
        delayTask?.cancel()
        delayTask = nil
        if let saveTask {
            return try await saveTask.value
        }
        guard pending != nil else { return }
        let task = Task {
            defer { saveTask = nil }
            while let value = pending {
                pending = nil
                do {
                    try await persist(value)
                    savedValue = value
                    error = nil
                } catch {
                    // A newer edit takes precedence over the failed write.
                    guard pending == nil else { continue }
                    pending = value
                    self.error = error.localizedDescription
                    throw error
                }
            }
            hasPendingChanges = false
        }
        saveTask = task
        try await task.value
    }
}
