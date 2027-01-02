import Foundation
import Observation

/// One library-wide worker, owned by the application, independent of windows,
/// navigation and the module chat. It yields between files, never between a
/// file's dependent index/review/guidance stages when another module asks to go first.
@MainActor @Observable
package final class ImportQueue {
    package private(set) var batches: [UUID: ImportBatch] = [:]
    package private(set) var running: UUID?
    package private(set) var fraction = 0.0
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var wakeups: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var suspended = Set<UUID>()
    @ObservationIgnored private var ready = false
    private let store: LibraryStore
    private let runner: JobRunner
    package var backend: AIBackend = .claudeCLI
    package var model = ""
    package var changed: (ModuleWorkspace, UUID) async -> Void = { _, _ in }
    package var report: (String) -> Void = { _ in }

    package init(store: LibraryStore, runner: JobRunner) {
        self.store = store
        self.runner = runner
    }

    package func start(_ modules: [Module]) async {
        for module in modules {
            if module.isArchived { suspended.insert(module.id) }
            await refresh(module.id, notify: false)
        }
        order.sort { (batches[$0]?.started ?? .distantFuture) < (batches[$1]?.started ?? .distantFuture) }
        enableProcessing()
    }

    package func enableProcessing() {
        ready = true
        schedule()
    }

    package func enqueue(_ uploads: [ModuleUpload], moduleID id: UUID) async throws {
        guard !uploads.isEmpty else { return }
        if running == id, batches[id]?.phase != .files { worker?.cancel() }
        try await store.admit(uploads, moduleID: id)
        await refresh(id)
        schedule()
    }

    package func prioritize(_ id: UUID) {
        guard order.contains(id) else { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }

    package func pause(_ id: UUID) {
        guard batches[id]?.inProgress == true else { return }
        if running == id { worker?.cancel() }
        batches[id]?.pause = .manual
        let progress = batches[id]?.progress ?? 0
        edit(id) { batch in
            guard batch.inProgress else { return }
            batch.pause = .manual
            batch.progress = max(batch.progress, progress)
        }
    }

    package func resume(_ id: UUID) {
        edit(id) { batch in batch.pause = nil }
    }

    package func setArchived(_ archived: Bool, moduleID id: UUID) {
        if archived {
            suspended.insert(id)
            if running == id { worker?.cancel() }
        } else { suspended.remove(id) }
        Task { await refresh(id); schedule() }
    }

    package func retry(_ id: UUID, itemID: UUID) {
        if running == id, batches[id]?.phase != .files { worker?.cancel() }
        edit(id) { batch in
            guard var item = batch.rows.first(where: { $0.id == itemID && $0.failure != nil }) else { return }
            item.failure = nil
            if !batch.inProgress || batch.earlierFailures.contains(where: { $0.id == itemID }) {
                batch.join([item], leftOut: [])
                batch.earlierFailures.removeAll { $0.id == itemID }
            } else {
                batch.items.removeAll { $0.id == itemID }
                batch.items.append(item)
            }
            batch.phase = .files
        }
    }

    package func remove(_ id: UUID, ids: Set<UUID>) {
        guard let batch = batches[id] else { return }
        let allowed = Set(batch.pending.map(\.id)).intersection(ids)
        if let active = batch.active, allowed.contains(active.id), running == id, batch.pause == nil { return }
        Task {
            do {
                try await store.removePending(allowed, moduleID: id)
            } catch { report(error.localizedDescription) }
            await refresh(id)
            schedule()
        }
    }

    package func dismiss(_ id: UUID) {
        guard let batch = batches[id], !batch.inProgress, !batch.dismissed else { return }
        edit(id) { if $0.id == batch.id { $0.dismissed = true } }
    }

    package func dismissOmissions(_ id: UUID, for destination: ModuleUpload.Destination) {
        edit(id) { _ = $0.hiddenOmissions.insert(destination) }
    }

    private func edit(_ id: UUID, change: @escaping @Sendable (inout ImportBatch) -> Void) {
        Task {
            do { try await store.editBatch(id, change) }
            catch { report(error.localizedDescription) }
            await refresh(id)
            schedule()
        }
    }

    private func refresh(_ id: UUID, notify: Bool = true) async {
        do {
            let workspace = try await store.workspace(id)
            guard var batch = workspace.batch else { return }
            if batch.id == batches[id]?.id { batch.progress = max(batch.progress, batches[id]?.progress ?? 0) }
            if suspended.contains(id), batch.inProgress { batch.pause = .archived }
            batches[id] = batch
            if !batch.inProgress { order.removeAll { $0 == id } }
            else if !order.contains(id) { order.append(id) }
            wakeups.removeValue(forKey: id)?.cancel()
            if let pause = batch.pause, batch.inProgress {
                switch pause {
                case .question: wake(id, after: workspace.conversation.questionPrompt == nil ? 0 : 1)
                case .offline, .signedOut: wake(id, after: 15)
                case .limit(let date): wake(id, after: max(1, date?.timeIntervalSinceNow ?? 60))
                default: break
                }
            }
            if notify { await changed(workspace, id) }
        } catch {
            order.removeAll { $0 == id }
            report(error.localizedDescription)
        }
    }

    private func wake(_ id: UUID, after delay: TimeInterval) {
        wakeups[id] = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
                guard let self, !self.suspended.contains(id) else { return }
                if self.batches[id]?.pause == .question, try await self.store.workspace(id).conversation.questionPrompt != nil {
                    self.wake(id, after: 1)
                } else if !Task.isCancelled { self.resume(id) }
            } catch { return }
        }
    }

    private func schedule() {
        guard ready, worker == nil else { return }
        guard let id = order.first(where: { !suspended.contains($0) && batches[$0]?.pause == nil }),
              let batch = batches[id] else {
            running = nil
            return
        }
        running = id
        worker = Task {
            var next = batch
            var staleAttempts = 0
            repeat {
                let ticker = tick(next)
                do {
                    try await runner.stepImport(next, backend: backend, model: model) { index, count in
                        await self.topicProgress(id, index: index, count: count)
                    }
                    staleAttempts = 0
                } catch LectureError.staleSnapshot {
                    staleAttempts += 1
                    if staleAttempts >= 3 { await record(LectureError.staleSnapshot, at: next) }
                    // A chat turn, a type change or another admission won the revision.
                    // Read back its state and reconcile at the same checkpoint.
                } catch {
                    if !Task.isCancelled { await record(error, at: next) }
                }
                ticker.cancel()
                await refresh(id)
                guard !Task.isCancelled, let latest = batches[id], latest.pause == nil,
                      latest.inProgress, latest.phase == next.phase,
                      latest.active?.id == next.active?.id else { break }
                next = latest
            } while true
            worker = nil
            fraction = 0
            schedule()
        }
    }

    private func record(_ error: Error, at snapshot: ImportBatch) async {
        let id = snapshot.moduleID
        if case LibraryError.archivedModule = error { suspended.insert(id); return }
        let pause: ImportBatch.Pause?
        switch error {
        case AIError.limit(let reason) where !["too large", "response limit", "request limit", "time limit",
                                               "too many messages", "stopped before completing", "max_tokens"]
            .contains(where: reason.lowercased().contains):
            let seconds = reason.components(separatedBy: "Retry after: ").dropFirst().first
                .flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: ". "))) }
            pause = .limit(seconds.map { Date.now.addingTimeInterval($0) })
        case AIError.configuration: pause = .signedOut
        case AIError.transport, is URLError: pause = .offline
        default: pause = snapshot.active == nil ? .failed(error.localizedDescription) : nil
        }
        let message = error.localizedDescription
        let progress = batches[id]?.progress ?? snapshot.progress
        do {
            try await store.editBatch(id) { value in
                guard value.pause == nil, value.id == snapshot.id, value.phase == snapshot.phase else { return }
                value.progress = max(value.progress, progress)
                if let pause { value.pause = pause }
                else if let i = value.items.firstIndex(where: { $0.id == snapshot.active?.id }) {
                    value.items[i].failure = message
                }
            }
        } catch { report(error.localizedDescription) }
    }

    private func topicProgress(_ id: UUID, index: Int, count: Int) async {
        guard !Task.isCancelled, var batch = batches[id], batch.phase == .topics else { return }
        fraction = 0
        batch.topicIndex = index
        batch.topicCount = count
        batch.advanceProgress()
        batches[id] = batch
        _ = try? await store.editBatch(id) { value in
            guard value.phase == .topics else { return }
            value.topicIndex = index
            value.topicCount = count
        }
    }

    private func tick(_ batch: ImportBatch) -> Task<Void, Never> {
        Task {
            let id = batch.moduleID
            let duration = batch.phase == .files ? 60.0 : 24.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard batches[id]?.pause == nil, batches[id]?.phase == batch.phase else { return }
                fraction = min(0.96, fraction + 0.2 / duration)
                batches[id]?.advanceProgress(fraction)
            }
        }
    }
}
