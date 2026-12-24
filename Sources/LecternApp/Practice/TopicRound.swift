import LecternCore
import SwiftUI

/// A one-place buffer owned by a single open topic. Nothing in the buffer is persisted.
@MainActor @Observable final class TopicRound {
    enum Stage: Equatable {
        case idle, drafting, ready, saving, complete, stopped, failed, exhausted, noSource
        var waiting: Bool { [.idle, .drafting, .ready, .saving].contains(self) }
        var label: String {
            switch self {
            case .drafting: "Creating the next exercise and solution…"
            case .complete: "All linked skills covered"
            case .stopped: "Topic practice stopped"
            case .failed: "Couldn’t create another exercise. Retry or return to the topic map."
            case .exhausted: "No more exercises are available for this round. Some skills still need practice."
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
    private let singleFollowUp: Bool
    private var token = UUID()
    private var work: Task<Void, Never>?
    private var held: PracticeVariant?
    private var request: VariantScope?
    var target: UUID? { request?.target }
    var skillName: String? { request?.skillName }
    private var baseline: ModuleWorkspace?
    private var count = 0
    private var declined = Set<UUID>()

    init(topic: UUID, tasks: [PracticeTask], workspace: ModuleWorkspace, cited: [UUID] = [], extra: Bool, followUp: UUID? = nil) {
        topicID = topic
        var seen = Set<UUID>()
        let catalog = PracticeCatalog(workspace)
        let links = catalog.sheets(for: .topic(topic)).flatMap(\.linkedSkills)
        singleFollowUp = followUp != nil
        skills = followUp.map { [$0] } ?? (tasks.compactMap { $0.parts.first?.skillID } + links + cited).filter { seen.insert($0).inserted }
        initial = workspace.practice?.goodSessions ?? [:]
        self.extra = extra
    }

    // Two positive demonstrations. An in-round miss restarts that skill. Scheduling
    // continues to aggregate by session, independently of this local stop condition.
    func needed(_ session: PracticeSession) -> [UUID] {
        var wins = initial
        for result in session.finished {
            for (skill, verdict) in PracticeRecord.results([result]) {
                if verdict == .gotIt { wins[skill, default: 0] += 1 }
                else { wins[skill] = 0 }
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
               store: LibraryStore, backend: AIBackend, model: String, template: String = PracticePrompt.generation.standard) {
        guard stage != .stopped, stage != .complete, stage != .saving else { return }
        if singleFollowUp && session.variant != nil { stop(.complete); return }
        guard !skills.isEmpty else { stop(.noSource); return }
        let weak = needed(session)
        if weak.isEmpty {
            stop(.complete)
            session.end()
            return
        }
        let left = session.tasks.count - session.position
        guard left <= 1 else { return }
        // Wait for the learner's result before requesting another generated exercise.
        if left == 1, session.variant != nil { return }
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
                    session.revision = saved.revision
                    session.appendVariant(held)
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model, template: template)
                } catch { if token == id { stop(.failed) } }
            }
            return
        }
        guard work == nil, held == nil else { return }
        let snapshot = controller.workspace
        let seen = Set(session.tasks.map(\.id))
        let candidates = PracticeRecord.priority(weak.filter { !declined.contains($0) }, record: snapshot.practice)
        // Prefer a different skill while the final question may still close this one.
        let current = session.current?.part.skillID
        let order = candidates.filter { $0 != current } + candidates.filter { $0 == current }
        guard let scope = order.lazy.compactMap({ skill in
            VariantScope(module: module, workspace: snapshot, catalog: controller.catalog,
                         topicID: self.topicID, skillID: skill, presented: seen)
        }).first else { stage = .exhausted; return }
        request = scope
        baseline = snapshot
        count = session.finished.count
        stage = scope.pending == nil ? .drafting : .ready
        let id = token
        work = Task {
            do {
                let candidate = try await runner.prepareVariant(scope, workspace: snapshot, backend: backend, model: model, template: template)
                guard !Task.isCancelled, token == id else { return }
                work = nil
                held = candidate
                stage = .ready
                if session.ended {
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model, template: template)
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
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model, template: template)
                }
            }
        }
    }
}
