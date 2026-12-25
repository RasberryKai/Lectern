import LecternCore
import SwiftUI

/// A one-place buffer owned by a single open topic. Nothing in the buffer is persisted.
@MainActor @Observable final class TopicRound {
    enum Stage: Equatable {
        case idle, drafting, loading, ready, saving, complete, stopped, failed, rejected, timedOut, noSource
        var waiting: Bool { [.idle, .drafting, .loading, .ready, .saving].contains(self) }
        var interrupted: Bool { [.failed, .rejected, .timedOut, .noSource].contains(self) }
        var label: String {
            switch self {
            case .drafting: "Creating the next exercise and solution…"
            case .loading: "Opening a saved exercise…"
            case .saving: "Saving the next exercise…"
            case .complete: "Round complete"
            case .stopped: "Topic practice stopped"
            case .failed: "Couldn’t load the next exercise. Try again or reopen the topic if the material changed."
            case .rejected: "The generated exercises didn’t pass the checks. Try again for a new exercise."
            case .timedOut: "Preparing the next exercise took too long. Try again when you’re ready."
            case .noSource: "No usable worksheet or slide source for the remaining skills. Check the linked material."
            default: "Preparing the next exercise…"
            }
        }
    }

    private(set) var stage = Stage.idle
    let topicID: UUID
    let skills: [UUID]
    private let initiallyCovered: Set<UUID>
    private let singleFollowUp: Bool
    private var token = UUID()
    private var work: Task<Void, Never>?
    private var held: PracticeVariant?
    private var request: VariantScope?
    var target: UUID? { request?.target }
    var skillName: String? { request?.skillName }
    private var baseline: ModuleWorkspace?
    private var count = 0
    private var unreadable = Set<UUID>()
    private var timeout: Task<Void, Never>?
    var generationTimeout: Duration = .seconds(60)

    init(topic: UUID, tasks: [PracticeTask], workspace: ModuleWorkspace, cited: [UUID] = [], extra: Bool, followUp: UUID? = nil) {
        topicID = topic
        var seen = Set<UUID>()
        let catalog = PracticeCatalog(workspace)
        let links = catalog.sheets(for: .topic(topic)).flatMap(\.linkedSkills)
        singleFollowUp = followUp != nil
        skills = followUp.map { [$0] } ?? (tasks.compactMap { $0.parts.first?.skillID } + links + cited).filter { seen.insert($0).inserted }
        let solid = Set((workspace.practice?.goodSessions ?? [:]).compactMap { $0.value >= 2 ? $0.key : nil })
        // An explicit extra round on an already solid topic should still offer practice.
        initiallyCovered = followUp != nil || (extra && skills.allSatisfy(solid.contains)) ? [] : solid
    }

    // One fresh independent success covers a skill for this round. A later miss reopens it.
    // Permanent levels still use the full session in PracticeRecord.
    func needed(_ session: PracticeSession) -> [UUID] {
        var covered = initiallyCovered
        var eligible = skills
        for result in session.finished {
            for (skill, verdict) in PracticeRecord.results([result]) {
                // Reviewed worksheet observations can supply a link absent from a legacy map.
                if !singleFollowUp, !eligible.contains(skill), session.source(for: result.taskID) != nil {
                    eligible.append(skill)
                }
                if verdict == .gotIt { covered.insert(skill) }
                if verdict == .missed { covered.remove(skill) }
            }
        }
        return eligible.filter { !covered.contains($0) }
    }

    func stop(_ reason: Stage = .stopped) {
        token = UUID()
        timeout?.cancel()
        timeout = nil
        work?.cancel()
        work = nil
        held = nil
        request = nil
        baseline = nil
        stage = reason
    }

    func retry() {
        stop(.idle)
        unreadable = []
    }

    func drive(_ session: PracticeSession, controller: TopicController, module: Module, runner: JobRunner,
               store: LibraryStore, backend: AIBackend, model: String, template: String = PracticePrompt.generation.standard) {
        guard stage != .stopped, stage != .complete, stage != .saving else { return }
        if singleFollowUp && session.variant != nil { stop(.complete); return }
        let left = session.tasks.count - session.position
        guard left <= 1 else { return }
        guard !skills.isEmpty else { stop(.noSource); return }
        let weak = needed(session)
        if weak.isEmpty {
            // Always show the remaining linked worksheet, even with no outstanding skills.
            if left == 0 { stop(.complete); session.end() }
            return
        }
        if let request, !weak.contains(request.target) { stop(.idle) }
        if stage.interrupted { return }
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
                } catch { if token == id { stop(error as? VariantFailure == .noSource ? .noSource : .failed) } }
            }
            return
        }
        guard work == nil, held == nil else { return }
        let snapshot = controller.workspace
        let seen = Set(session.tasks.map(\.id))
        let focus = Set(weak).subtracting(unreadable)
        let candidates = PracticeRecord.priority(weak.filter(focus.contains), record: snapshot.practice)
        let current = session.current == nil ? nil : session.variant?.skillID ?? session.current?.part.skillID
        // Prefer saved work. Otherwise prepare a different skill while the active one may be covered.
        let order = candidates.filter { $0 != current } + candidates.filter { $0 == current }
        let catalog = controller.catalog
        let scopes = order.compactMap { skill in
            VariantScope(module: module, workspace: snapshot, catalog: catalog,
                         topicID: topicID, skillID: skill, presented: seen, topicFocus: singleFollowUp ? nil : focus)
        }
        guard let scope = scopes.first(where: { $0.pending != nil }) ?? scopes.first else {
            if left == 0 { stop(.noSource) }
            return
        }
        // A generated exercise with only its own skill left may finish the round. Don't queue
        // a competing solve for that same skill ahead of the learner's Check.
        if left == 1, session.variant != nil, scope.target == current, scope.pending == nil { return }
        request = scope
        baseline = snapshot
        count = session.finished.count
        stage = scope.pending == nil ? .drafting : .loading
        let id = token
        timeout = Task { [weak self, generationTimeout] in
            do { try await Task.sleep(for: generationTimeout) } catch { return }
            guard let self, self.token == id else { return }
            self.work?.cancel()
            self.work = nil
            self.token = UUID()
            self.stage = .timedOut
        }
        work = Task {
            do {
                let candidate: PracticeVariant
                do {
                    candidate = try await runner.prepareVariant(scope, workspace: snapshot, backend: backend, model: model, template: template)
                } catch VariantFailure.unsuitable where !singleFollowUp {
                    // One replacement for an unusable draft, never a second pass over a valid one.
                    try Task.checkCancellation()
                    guard token == id, needed(session).contains(scope.target) else { return }
                    candidate = try await runner.prepareVariant(scope, workspace: snapshot, backend: backend, model: model, template: template)
                }
                guard !Task.isCancelled, token == id else { return }
                timeout?.cancel()
                timeout = nil
                work = nil
                held = candidate
                stage = .ready
                if session.ended {
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model, template: template)
                }
            } catch {
                guard token == id else { return }
                if error as? VariantFailure == .noSource {
                    unreadable.insert(scope.target)
                    stop(.idle)
                    drive(session, controller: controller, module: module, runner: runner, store: store, backend: backend, model: model, template: template)
                } else {
                    timeout?.cancel()
                    work = nil
                    stage = error as? VariantFailure == .unsuitable ? .rejected : .failed
                }
            }
        }
    }
}
