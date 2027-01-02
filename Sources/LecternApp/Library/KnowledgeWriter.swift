import LecternCore
import SwiftUI

/// Owned by the library, so a change made outside the notes page also updates
/// its text. Each module has its own debounce, cancellation and failure state.
@Observable final class KnowledgeWriter {
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    private(set) var failed: Set<UUID> = []

    func open(_ module: Module, app: AppModel) {
        if jobs[module.id] == nil { update(module, app: app) }
    }

    func update(_ module: Module, app: AppModel) {
        let id = module.id
        jobs.removeValue(forKey: id)?.cancel()
        failed.remove(id)
        guard app.imports.batches[id]?.inProgress != true, !module.knowledgeText.pending.isEmpty else { return }
        jobs[id] = Task { [weak app] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                guard let app, app.imports.batches[id]?.inProgress != true else { return }
                try await app.runner.writeKnowledgeText(moduleID: id, backend: app.settings.backend,
                                                        model: app.settings.selectedModel)
                try Task.checkCancellation()
                try await app.reloadNow()
            } catch {
                guard !Task.isCancelled else { return }
                failed.insert(id)
            }
            if !Task.isCancelled { jobs[id] = nil }
        }
    }
}
