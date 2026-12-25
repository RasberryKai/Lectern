import LecternCore
import SwiftUI

/// A one-place buffer owned by a single open topic. Nothing in the buffer is persisted.
@MainActor @Observable final class TopicRound {
    enum Stage: Equatable {
        case idle, drafting, ready, saving, complete, stopped, failed, exhausted, noSource
        var waiting: Bool { [.idle, .drafting, .ready, .saving].contains(self) }
        var label: String {
            switch self {
            case .drafting: "Creating the next exercise…"
            case .complete: "All linked skills covered"
            case .stopped: "Topic practice stopped"
            case .failed: "Couldn’t check another exercise. Retry or return to the topic map."
            case .exhausted: "Couldn’t prepare a usable exercise. Some skills still need practice."
            case .noSource: "No readable cited slides. Check the lecture PDF and update the topic map."
            default: "Preparing the next exercise…"
            }
        }
    }

    private(set) var stage = Stage.idle
    let topicID: UUID
    let skills: [UUID]
    let initial: [UUID: Int]
    let extra: Bool
    private var token = UUID()
    private var work: Task<Void, Never>?
    private var held: PracticeVariant?
    private var request: VariantScope?
    private var baseline: ModuleWorkspace?
    private var count = 0
    private var declined = Set<UUID>()

    init(topic: UUID, tasks: [PracticeTask], workspace: ModuleWorkspace, cited: [UUID] = [], extra: Bool) {
        topicID = topic
        var seen = Set<UUID>()
        let linked = PracticeCatalog(workspace).sheets(for: .topic(topic)).flatMap(\.linkedSkills)
        skills = (linked + tasks.compactMap { $0.parts.first?.skillID } + cited).filter { seen.insert($0).inserted }
        initial = workspace.practice?.goodSessions ?? [:]
        self.extra = extra
    }

    // Two positive demonstrations. An in-round miss restarts that skill. Scheduling
    // continues to aggregate by session, independently of this local stop condition.
    func needed(_ session: PracticeSession) -> [UUID] {
        var wins = initial
        for result in session.finished {
            for (skill, verdict) in PracticeRecord.results([result]) {
                if verdict == .gotIt && !zip(result.skills, result.responses).contains(where: { $0 == skill && $1.helped }) {
                    wins[skill, default: 0] += 1
                } else { wins[skill] = 0 }
            }
        }
        let weak = skills.filter { wins[$0, default: 0] < 2 }
        if extra && weak.isEmpty && session.variant == nil { return skills }
        return weak
    }

    func stop(_ reason: Stage = .stopped) {
        token = UUID()
        work?.cancel()
        work = nil
        held = nil
        request = nil
        baseline = nil
        stage = reason
    }

    func retry() {
        stop(.idle)
        declined = []
    }

    func drive(_ session: PracticeSession, controller: TopicController, module: Module, runner: JobRunner,
               store: LibraryStore, backend: AIBackend, model: String) {
        guard stage != .stopped, stage != .complete, stage != .saving else { return }
        guard !skills.isEmpty else { stop(.noSource); return }
        let weak = needed(session)
        if weak.isEmpty {
            guard session.ended else { return }
            stop(.complete)
            session.end()
            return
        }
        let left = session.tasks.count - session.position
        guard left <= 1 else { return }
        if let request, !weak.contains(request.target) { stop(.idle) }
        if stage == .failed { return }
        if let held, let request, let baseline, left == 0 {
            let id = token
            let verdict = session.finished.count == count ? nil : session.finished.last
            stage = .saving
            work = Task {
                do {
                    let saved = try await store.deliverVariant(held, scope: request, baseline: baseline, verdict: verdict)
                    guard !Task.isCancelled, token == id, controller.workspace.revision <= saved.revision,
                          needed(session).contains(request.target) else {
                        if token == id { stop(.failed) }
                        return
                    }
                    controller.workspace = saved
                    stop(.idle)
                    session.appendVariant(held)
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model)
                } catch { if token == id { stop(.failed) } }
            }
            return
        }
        guard work == nil, held == nil else { return }
        // Avoid creating a second example for the active skill before its result is known.
        if left == 1, let variant = session.variant, weak == [variant.skillID] { return }
        let snapshot = controller.workspace
        let seen = Set(session.tasks.map(\.id))
        let candidates = weak.filter { !declined.contains($0) }
        // Prefer a different skill while the final question may still close this one.
        let current = session.current?.part.skillID
        let presented = Set(session.tasks.compactMap { $0.parts.first?.skillID })
        let order = candidates.filter { !presented.contains($0) }
            + candidates.filter { presented.contains($0) && $0 != current }
            + candidates.filter { $0 == current }
        guard let scope = order.lazy.compactMap({ skill in
            VariantScope(module: module, workspace: snapshot, catalog: controller.catalog,
                         topicID: self.topicID, skillID: skill, presented: seen, topicFocus: Set(weak))
        }).first else { stage = .exhausted; return }
        request = scope
        baseline = snapshot
        count = session.finished.count
        stage = scope.pending == nil ? .drafting : .ready
        let id = token
        work = Task {
            do {
                let candidate = try await runner.prepareVariant(scope, workspace: snapshot, backend: backend, model: model)
                guard !Task.isCancelled, token == id else { return }
                work = nil
                held = candidate
                stage = .ready
                if session.ended {
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model)
                }
            } catch {
                guard token == id else { return }
                if error as? VariantFailure == .noSource {
                    declined.insert(scope.target)
                    stop(.noSource)
                } else if error as? VariantFailure == .unsuitable {
                    declined.insert(scope.target)
                    stop(.exhausted)
                } else { stop(.failed); return }
                if session.ended && weak.contains(where: { !declined.contains($0) }) {
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model)
                }
            }
        }
    }
}
