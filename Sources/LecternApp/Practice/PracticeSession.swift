import LecternCore
import SwiftUI

@Observable final class PracticeSession: Identifiable {
    struct Feedback {
        let marks: [Bool]
        var options: [SolveOptionFeedback] = []
        var suggestion: PracticeVerdict? {
            guard !marks.isEmpty else { return nil }
            if !options.isEmpty {
                if marks.allSatisfy({ $0 }) { return .gotIt }
                return options.contains { $0.correct && $0.selected } ? .partly : .missed
            }
            return marks.allSatisfy { $0 } ? .gotIt : marks.contains(true) ? .partly : .missed
        }
    }

    private(set) var variant: PracticeVariant?

    static func generated(_ variant: PracticeVariant, workspace: ModuleWorkspace, moduleSession: Bool = false) -> PracticeSession? {
        let catalog = PracticeCatalog(workspace)
        let scope = PracticeScope.topic(variant.topicID)
        guard !catalog.completion.finished.contains(variant.id), let topic = catalog.members(scope).first else { return nil }
        let session = PracticeSession(scope: moduleSession ? .module : scope, name: moduleSession ? "Module practice" : topic.title,
                                      topics: [topic], tasks: [variant.task],
                                      before: PracticeProgress(workspace: workspace, linked: catalog),
                                      check: Feedback.deterministic)
        session?.revision = workspace.revision
        session?.moduleTopics = catalog.topics
        session?.variant = variant
        session?.resume(catalog.completion)
        return session
    }

    let comparison = PracticeComparison()
    let id = UUID()
    let scope: PracticeScope
    let name: String
    let topics: [TopicMap.Topic]
    private(set) var moduleTopics: [TopicMap.Topic]
    private(set) var tasks: [PracticeTask]
    var round: TopicRound?
    var revision: Int?
    private(set) var modulePreferences: String?
    struct Review {
        let answers: [SolveAnswer]
        let helped: Bool
        var rows: [PracticeObservation]
        var assessment: PracticeAssessment?
        var proposed: Bool { assessment != nil }
        var cancelled = false
        var failure = false
        var hasWork: Bool {
            PracticeAttempt.Response(answers: answers, verdict: .partly, helped: false).hasWork
        }
    }
    var focusedNumber: Int?
    var checkTimeout: Duration = .seconds(60)
    private var retried = Set<PracticeComparison.Key>()
    private var skipped = Set<Int>()

    func isRetry(_ item: Item) -> Bool { retried.contains(item.key) }
    var hasAnswer: Bool { PracticeAttempt.Response(answers: answers, verdict: .partly, helped: false).hasWork }
    var completedParts: Int {
        current?.task.visibleParts.filter { responses[$0] != nil || priorParts[$0] != nil || skipped.contains($0) }.count ?? 0
    }

    private var visit = UUID()
    private var revealed = Set<PracticeComparison.Key>()
    func hasRevealed(_ item: Item) -> Bool { revealed.contains(item.key) }
    func reveal(_ item: Item) { if isCurrent(item) { revealed.insert(item.key) } }

    func linked(_ item: Item) -> [UUID] {
        guard let source = sources[item.task.id] else {
            return item.part.rubrics?.map(\.skillID) ?? [item.part.skillID]
        }
        return source.sheet.linkedSkills(at: source.index)
    }

    func prepareReference(_ item: Item, controller: TopicController, runner: JobRunner, backend: AIBackend,
                          model: String, retry: Bool = false) {
        guard isCurrent(item) else { return }
        prepareReference(item, work: draft, controller: controller, runner: runner, backend: backend, model: model, retry: retry)
    }

    private func prepareReference(_ item: Item, work: Draft, controller: TopicController, runner: JobRunner,
                                  backend: AIBackend, model: String, retry: Bool) {
        guard owns(item, work), usesAI(item, work: work), revision == controller.workspace.revision,
              let source = sources[item.task.id],
              let file = controller.workspace.files.first(where: { $0.id == item.fileID }) else { return }
        let pages = item.task.visibleParts.flatMap { index in
            source.sheet.visuals(at: source.index, in: file, part: index, multipart: item.task.parts.count > 1).pages
        }
        comparison.prepare(item, controller: controller, runner: runner, backend: backend, model: model,
            reference: source.sheet.reference(at: source.index), figures: Array(Set(pages)).sorted(), retry: retry)
    }
    // Answer feedback is session-only. Only explicitly confirmed skill rows enter the record.
    private var assessments: [PracticeComparison.Key: PracticeAssessment] = [:]

    func assessment(for task: UUID, part: Int) -> PracticeAssessment? {
        assessments[.init(taskID: task, part: part)]
    }

    func answerRating(for task: PracticeTask) -> PracticeAssessment.Rating? {
        let ratings = task.visibleParts.compactMap { assessment(for: task.id, part: $0)?.rating }
        guard let first = ratings.first else { return nil }
        guard ratings.count == task.visibleParts.count, !ratings.contains(.unassessed) else { return .unassessed }
        return ratings.allSatisfy { $0 == first } ? first : .partial
    }

    func usesAI(_ item: Item) -> Bool { usesAI(item, work: draft) }

    private func usesAI(_ item: Item, work: Draft) -> Bool {
        guard priorParts[item.index] == nil, revision != nil, !work.helped else { return false }
        switch item.part.field {
        case .written, .formula: return true
        case .solve(let content):
            return content.fields.contains { $0.input?.kind == .term || $0.grid?.rows.joined().contains { $0.kind == .term } == true }
        case .matching: return false
        }
    }

    // Claim this submission synchronously, before SwiftUI can deliver a second
    // click or change tabs. The returned task covers the deterministic phase.
    @discardableResult
    func checkAnswer(_ item: Item, controller: TopicController, module: Module?, runner: JobRunner,
                     backend: AIBackend, model: String, template: String) -> Task<Void, Never>? {
        guard isCurrent(item), hasAnswer else { return nil }
        return startLocal(item) { session, work in
            guard session.usesAI(item, work: work), work.feedback?.suggestion == nil,
                  work.review?.hasWork == true else { return }
            guard let module else { work.review?.failure = true; return }
            session.startGrade(item, work: work, controller: controller, module: module, runner: runner,
                               backend: backend, model: model, template: template, requireReference: true)
        }
    }

    func refreshPreferences() {
        cancelGrading()
        comparison.clear()
        modulePreferences = nil
        if let round, round.stage.waiting { round.retry() }
    }

    func cancelGrading() {
        draft.cancel()
        for other in drafts.values { other.cancel() }
        comparison.cancel()
    }

    isolated deinit { cancelGrading() }

    func grade(_ item: Item, controller: TopicController, module: Module, runner: JobRunner,
               backend: AIBackend, model: String, template: String, requireReference: Bool = false) {
        guard isCurrent(item) else { return }
        startGrade(item, work: draft, controller: controller, module: module, runner: runner,
                   backend: backend, model: model, template: template, requireReference: requireReference)
    }

    private func startGrade(_ item: Item, work: Draft, controller: TopicController, module: Module, runner: JobRunner,
                            backend: AIBackend, model: String, template: String, requireReference: Bool) {
        guard owns(item, work), usesAI(item, work: work), !saving, !work.pending, work.feedback != nil,
              work.feedback?.suggestion == nil, work.review?.proposed == false, work.review?.answers == work.answers,
              let input = PracticeSubmission(task: item.task, index: item.index, answers: work.answers,
                                             earlier: item.responses, generated: variant?.id == item.task.id,
                                             topics: moduleTopics, target: variant?.skillID) else { return }
        let preferences = VariantScope.preferenceID(module)
        guard let revision, revision == controller.workspace.revision, module.id == controller.moduleID,
              modulePreferences == nil || modulePreferences == preferences else {
            work.error = "Practice material changed. Reopen this session to check your work."
            return
        }
        if requireReference {
            prepareReference(item, work: work, controller: controller, runner: runner, backend: backend, model: model, retry: false)
        }
        work.review?.failure = false
        work.review?.cancelled = false
        work.timeout = Task { [weak self, checkTimeout] in
            do { try await Task.sleep(for: checkTimeout) } catch { return }
            guard !Task.isCancelled, let self, self.owns(item, work), work.grading != nil else { return }
            work.cancel()
            if !self.hasPendingChecks { self.comparison.cancel() }
            work.review?.failure = true
        }
        work.grading = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    work.timeout?.cancel()
                    work.timeout = nil
                    work.grading = nil
                }
            }
            do {
                var submitted = input
                if requireReference, item.fileID != nil {
                    let reference = try await self?.comparison.prepared(item)
                    guard !Task.isCancelled, self?.owns(item, work) == true,
                          controller.workspace.revision == revision else { throw LectureError.staleSnapshot }
                    guard let solution = reference else {
                        work.review?.assessment = PracticeAssessment(rating: .unassessed,
                            feedback: "The source doesn’t give enough information to check this answer.", rows: work.review?.rows ?? [])
                        return
                    }
                    submitted.solution = solution
                } else if item.fileID == nil, submitted.solution == nil {
                    submitted.solution = item.part.solution
                }
                guard !Task.isCancelled, self?.owns(item, work) == true, work.review?.answers == work.answers,
                      !work.helped else { return }
                // JobRunner serializes provider calls. Other drafts stay usable while waiting for the slot.
                let assessment = try await runner.diagnose(submitted, module: module, revision: revision,
                    backend: backend, model: model, template: template, pages: self?.comparison.pages(for: item))
                guard !Task.isCancelled, let self, self.owns(item, work), work.review?.answers == work.answers,
                      !work.helped, work.feedback != nil else { return }
                guard controller.workspace.revision == revision, self.revision == revision,
                      self.modulePreferences == nil || self.modulePreferences == preferences else {
                    throw LectureError.staleSnapshot
                }
                self.modulePreferences = preferences
                if assessment.rating != .unassessed { work.review?.rows = assessment.rows }
                work.review?.assessment = assessment
                work.verdict = nil
            } catch {
                guard !Task.isCancelled, let self, self.owns(item, work), work.review?.answers == work.answers else { return }
                if case LectureError.staleSnapshot = error {
                    work.error = "Practice material changed. Reopen this session to check your work."
                } else {
                    work.review?.failure = true
                }
            }
        }
    }

    func appendVariant(_ next: PracticeVariant) {
        guard !stopped, position == tasks.count, !tasks.contains(where: { $0.id == next.id }) else { return }
        variant = next
        tasks.append(next.task)
        startExercise()
    }
    private(set) var position = 0
    private(set) var sheets: [PracticePilot] = []
    private var sources: [UUID: (sheet: PracticePilot, index: Int)] = [:]
    func source(for taskID: UUID) -> PracticePilot? { sources[taskID]?.sheet }
    func visuals(_ item: Item, file: PracticeFile) -> (images: [PracticeFigure], pages: [Int]) {
        guard let source = sources[item.task.id] else { return ([], []) }
        return source.sheet.visuals(at: source.index, in: file, part: item.index, multipart: item.task.parts.count > 1)
    }
    let before: PracticeProgress
    let check: (PracticeTask.Part, [SolveAnswer]) async -> Feedback
    private(set) var finished: [PracticeAttempt] = []
    private(set) var responses: [Int: PracticeAttempt.Response] = [:]
    private var partIndex = 0
    private var completion = PracticeCompletion(nil)
    // Previously confirmed answers supply context only. They are never saved a second time.
    private var priorParts: [Int: PracticeAttempt.Response] = [:]
    var previouslyConfirmed: Bool { priorParts[partIndex] != nil }

    private func resume(_ completion: PracticeCompletion) {
        self.completion = completion
        startExercise()
    }

    private func startExercise() {
        if tasks.indices.contains(position) {
            let task = tasks[position]
            priorParts = completion.previous(task)
            partIndex = task.visibleParts.first { priorParts[$0] == nil } ?? task.visibleParts.first ?? 0
        } else {
            priorParts = [:]
            partIndex = 0
        }
        resetPart()
    }
    // The selected tab only chooses which draft to display. Each draft owns its
    // local check, provider request, timeout and feedback until the exercise ends.
    @Observable fileprivate final class Draft {
        var answers: [SolveAnswer] = []
        var feedback: Feedback?
        var verdict: PracticeVerdict?
        var helped = false
        var review: Review?
        var error: String?
        var local: Task<Void, Never>?
        var grading: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var loading = false
        var pending: Bool { local != nil || grading != nil }

        func cancel() {
            if grading != nil { review?.cancelled = true }
            local?.cancel()
            local = nil
            loading = false
            timeout?.cancel()
            timeout = nil
            grading?.cancel()
            grading = nil
        }

        func clearCheck() {
            cancel()
            review = nil
            feedback = nil
            verdict = nil
            error = nil
        }
    }

    private var draft = Draft()
    private var drafts: [Int: Draft] = [:]
    private var stopped = false
    var ended: Bool { stopped || !tasks.indices.contains(position) }
    var answers: [SolveAnswer] {
        get { draft.answers }
        set {
            if draft.answers != newValue, draft.pending || draft.feedback != nil { draft.clearCheck() }
            draft.answers = newValue
        }
    }
    var hint = false
    var helped: Bool {
        get { draft.helped }
        set {
            if draft.helped != newValue, draft.pending { draft.clearCheck() }
            draft.helped = newValue
        }
    }
    var feedback: Feedback? {
        get { draft.feedback }
        set { draft.feedback = newValue }
    }
    var verdict: PracticeVerdict? {
        get { draft.verdict }
        set { draft.verdict = newValue }
    }
    var review: Review? {
        get { draft.review }
        set { draft.review = newValue }
    }
    var error: String? {
        get { draft.error }
        set { draft.error = newValue }
    }
    var checking: Bool { draft.local != nil }
    var grading: Task<Void, Never>? { draft.grading }
    var loading: Bool { draft.loading }
    var saving = false
    var hasPendingChecks: Bool { draft.pending || drafts.values.contains(where: \.pending) }

    private func owns(_ item: Item, _ work: Draft) -> Bool {
        !ended && tasks[position].id == item.task.id &&
            (item.index == partIndex ? draft : drafts[item.index]) === work
    }

    func isCheckingPart(_ index: Int) -> Bool {
        (index == partIndex ? draft : drafts[index])?.pending == true
    }

    // SwiftUI can evaluate a retained working view after the summary has taken over.
    // Resolve its task, part and page references together, before building child views.
    struct Item {
        let visit: UUID
        let task: PracticeTask
        let part: PracticeTask.Part
        let responses: [Int: PracticeAttempt.Response]
        let index: Int
        let fileID: UUID?
        let supplied: Bool
        var key: PracticeComparison.Key { .init(taskID: task.id, part: index) }
        var question: PracticeWorkedQuestion? {
            guard fileID != nil, !supplied else { return nil }
            // Multipart tasks put the page label before the shared stem.
            let stem = task.parts.count > 1 ? String(task.facts.drop(while: { $0 != "\n" })).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return .init(stem: stem, question: part.prompt)
        }
        let pages: (question: Int, solution: Int?)?
    }

    var current: Item? {
        guard !ended else { return nil }
        let task = tasks[position]
        guard task.parts.indices.contains(partIndex) else { return nil }
        let source = sources[task.id]
        return Item(visit: visit, task: task, part: task.parts[partIndex],
                    responses: responses.merging(priorParts) { new, _ in new }, index: partIndex,
                    fileID: source?.sheet.fileID, supplied: source.map { $0.sheet.hasVerifiedSolution(at: $0.index) } ?? false, pages: source.flatMap { $0.sheet.pages(at: $0.index) })
    }

    func isCurrent(_ item: Item) -> Bool {
        !ended && item.visit == visit && tasks[position].id == item.task.id && partIndex == item.index
    }

    var isModule: Bool { scope == .module }
    var isTheme: Bool { if case .theme = scope { true } else { false } }

    init?(scope: PracticeScope, name: String, topics: [TopicMap.Topic], tasks: [PracticeTask],
          before: PracticeProgress, waitingForFirst: Bool = false, check: @escaping (PracticeTask.Part, [SolveAnswer]) async -> Feedback) {
        guard waitingForFirst || !tasks.isEmpty, tasks.allSatisfy({ !$0.parts.isEmpty }),
              Set(tasks.map(\.id)).count == tasks.count else { return nil }
        self.scope = scope
        self.name = name
        self.topics = topics
        self.moduleTopics = topics
        self.tasks = tasks
        self.before = before
        self.check = check
        if tasks.isEmpty { answers = []; return }
        let first = tasks[0].visibleParts.first ?? 0
        partIndex = first
        answers = Self.blank(tasks[0].parts[first])
    }

    private static func blank(_ part: PracticeTask.Part) -> [SolveAnswer] {
        switch part.field {
        case .written: [.text("")]
        case .formula(let fields): fields.map { _ in .text("") }
        case .matching(let rows, _, _): rows.map { _ in .text("") }
        case .solve(let content):
            content.fields.map { field in
                if let order = field.order { return .order(order.items) }
                if field.choice != nil { return .choice([], none: false) }
                if let grid = field.grid { return .grid(grid.rows.map { $0.map { _ in "" } }) }
                return .text("")
            }
        }
    }

    func apply(_ proposal: PartProposal, controller: TopicController, store: LibraryStore) async throws {
        guard let item = current, item.task.id == proposal.taskID,
              let sheet = source(for: item.task.id), !hasPendingChecks, !saving, revision == controller.workspace.revision else { throw LectureError.staleSnapshot }
        saving = true
        defer { saving = false }
        let snapshot = try await store.applyParts(proposal, moduleID: controller.moduleID, pilot: sheet)
        guard snapshot.revision >= controller.workspace.revision, isCurrent(item),
              let revised = try sheet.material(in: snapshot).first(where: { $0.id == item.task.id }),
              let first = revised.visibleParts.first else { throw LectureError.staleSnapshot }
        comparison.clear()
        // A held variant was checked against the old workspace. Never publish it after an edit.
        if let round, round.stage.waiting { round.retry() }
        revision = snapshot.revision
        controller.workspace = snapshot
        // Discard proposals that used a now-hidden earlier answer.
        for index in revised.visibleParts where !revised.visibleParts.filter({ $0 < index }).elementsEqual(item.task.visibleParts.filter({ $0 < index })) {
            if index == partIndex, review?.proposed == true { review = nil; feedback = nil }
            if drafts[index]?.review?.proposed == true || assessment(for: item.task.id, part: index) != nil { invalidate(index) }
        }
        tasks[position] = revised
        priorParts = PracticeCatalog(snapshot).completion.previous(revised)
        if !revised.visibleParts.contains(partIndex) {
            showPart(revised.visibleParts.first { $0 > partIndex } ?? first)
        }
    }

    func submit() async {
        guard let item = current else { return }
        await startLocal(item) { _, _ in }?.value
    }

    private func startLocal(_ item: Item, then: @escaping (PracticeSession, Draft) -> Void) -> Task<Void, Never>? {
        guard isCurrent(item), !previouslyConfirmed, !draft.pending, !saving, feedback == nil else { return nil }
        let submitted = answers
        let work = draft
        work.timeout = Task {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            if !Task.isCancelled { work.loading = true }
        }
        work.local = Task { [weak self, check] in
            guard !Task.isCancelled else { return }
            let result = await check(item.part, submitted)
            // A cancelled task must never clear a replacement check, even for identical text.
            guard !Task.isCancelled, let self, self.owns(item, work) else { return }
            work.local = nil
            work.timeout?.cancel()
            work.timeout = nil
            work.loading = false
            guard work.answers == submitted else { return }
            if item.part.locallyKeyed, let assessment = result.localAssessment(item.part, helped: work.helped) {
                work.review = Review(answers: submitted, helped: work.helped, rows: assessment.rows, assessment: assessment)
            } else if result.suggestion == nil, self.usesAI(item, work: work) || item.part.rubrics != nil {
                work.review = Review(answers: submitted, helped: work.helped, rows: (item.part.rubrics ?? []).map { PracticeObservation($0) })
            }
            work.feedback = result
            work.verdict = nil
            then(self, work)
        }
        return work.local
    }

    private func invalidate(_ index: Int) {
        if let item = current { assessments[.init(taskID: item.task.id, part: index)] = nil }
        drafts[index]?.clearCheck()
        responses[index] = nil
    }

    func tryAgain() {
        guard let item = current, !saving, !checking, grading == nil else { return }
        revise()
        retried.insert(item.key)
        helped = false
    }

    func revise() {
        guard !saving else { return }
        draft.clearCheck()
        // Editing is provisional. The previous confirmation remains effective until replaced.
        if let item = current { revealed.remove(item.key) }
        skipped.remove(partIndex)
        helped = true
    }

    func selectPart(_ index: Int) {
        guard let item = current, !saving, item.task.visibleParts.contains(index), index != partIndex else { return }
        showPart(index)
    }

    private func showPart(_ index: Int) {
        drafts[partIndex] = draft
        partIndex = index
        resetPart()
    }

    func advance(save: (PracticeAttempt) async throws -> Void) async {
        if previouslyConfirmed, let item = current, !saving {
            if let next = nextPart(in: item.task) { showPart(next) }
            else { _ = await completeQuestion(item, save: save) }
            return
        }
        guard let item = current, !checking, !saving, grading == nil, feedback != nil else { return }
        var response: PracticeAttempt.Response
        if let review {
            guard review.answers == answers, review.helped == helped else { return }
            var rows = review.rows
            if let verdict, let primary = rows.firstIndex(where: { $0.skillID == item.part.skillID }),
               !review.proposed, review.hasWork, !helped {
                rows[primary].verdict = verdict
            }
            if rows.isEmpty, let verdict {
                response = PracticeAttempt.Response(answers: answers, verdict: verdict, helped: helped)
            } else {
                let focus = variant?.skillID ?? item.part.skillID
                let confirmed = rows.map { $0.confirmed(primary: focus) }
                response = PracticeAttempt.Response(answers: answers, helped: helped, observations: confirmed)
            }
        } else {
            guard let verdict else { return }
            response = PracticeAttempt.Response(answers: answers, verdict: verdict, helped: helped)
        }
        if isRetry(item) { response.retried = true }
        guard let result else { return }
        let checked = review?.assessment ?? PracticeAssessment(rating: result, feedback: "", rows: [])
        let prior = responses[partIndex]
        let wasSkipped = skipped.remove(partIndex) != nil
        responses[partIndex] = response
        let previousCheck = assessments.updateValue(checked, forKey: item.key)
        if let next = nextPart(in: item.task) {
            showPart(next)
        } else if !(await completeQuestion(item, save: save)) {
            responses[partIndex] = prior
            assessments[item.key] = previousCheck
            if wasSkipped { skipped.insert(partIndex) }
        }
    }

    private func nextPart(in task: PracticeTask) -> Int? {
        let remaining = task.visibleParts.filter { responses[$0] == nil && priorParts[$0] == nil && !skipped.contains($0) }
        return remaining.first { $0 > partIndex } ?? remaining.first
    }

    /// Declining a grade advances one part. Skip question and End leave the whole exercise.
    func continueWithoutGrade(save: (PracticeAttempt) async throws -> Void) async {
        guard let item = current, !saving, result == .unassessed else { return }
        if review?.failure == true, hasAnswer, responses[partIndex] == nil {
            // A provider outage must not lose the work or turn it into a miss.
            await advance(save: save)
            return
        }
        skipped.insert(partIndex)
        if let next = nextPart(in: item.task) {
            showPart(next)
        } else if !(await completeQuestion(item, save: save)) { skipped.remove(partIndex) }
    }

    func leaveQuestion(ending: Bool, save: (PracticeAttempt) async throws -> Void) async {
        guard let item = current, !saving else { return }
        if await completeQuestion(item, save: save), ending { end() }
    }

    private func completeQuestion(_ item: Item, save: (PracticeAttempt) async throws -> Void) async -> Bool {
        cancelGrading()
        let task = item.task
        error = nil
        guard task.visibleParts.contains(where: { responses[$0] != nil }) else { moveOn(); return true }
        // Keep legacy part alignment without attributing work or grades to untouched parts.
        var placeholder = PracticeAttempt.Response(answers: [], verdict: .partly, helped: false)
        placeholder.unassessed = true
        let ordered = task.visibleParts.map { responses[$0] ?? placeholder }
        let attempt = PracticeAttempt(sessionID: id, scope: scope, task: task, responses: ordered,
                                      ownerTopic: source(for: task.id)?.topicID ?? variant?.topicID)
        saving = true
        defer { saving = false }
        do { try await save(attempt) }
        catch {
            self.error = error.localizedDescription
            return false
        }
        finished.append(savedAttempt ?? attempt)
        savedAttempt = nil
        moveOn()
        return true
    }

    struct Assessor {
        let runner: JobRunner
        let backend: AIBackend
        let model: String
    }
    private var savedAttempt: PracticeAttempt?
    private(set) var progress: PracticeProgress?

    func save(_ attempt: PracticeAttempt, controller: TopicController, store: LibraryStore,
              assessor: Assessor) async throws {
        let expected = revision ?? controller.workspace.revision
        guard expected == controller.workspace.revision, attempt.sessionID == id, attempt.taskID == current?.task.id
        else { throw LectureError.staleSnapshot }
        // The latest compatible saved exercise may have been skipped in this round.
        let skipped = Set(tasks.prefix(position).map(\.id)).subtracting(finished.map(\.taskID))
        var assessed = attempt
        assessed.estimates = [:]
        if let task = current?.task {
            let snapshot = controller.workspace
            let module = controller.moduleID
            let estimation = Task {
                try await assessor.runner.assessPractice(attempt, task: task, workspace: snapshot, moduleID: module,
                                                         backend: assessor.backend, model: assessor.model)
            }
            let timeout = Task {
                try await Task.sleep(for: checkTimeout)
                estimation.cancel()
            }
            defer { timeout.cancel() }
            assessed.estimates = (try? await estimation.value) ?? [:]
        }
        let saved = try await store.savePracticeAttempt(assessed, moduleID: controller.moduleID, revision: expected,
                                                         pilot: source(for: attempt.taskID), modulePreferences: modulePreferences,
                                                         skippedVariants: skipped)
        savedAttempt = assessed
        progress = PracticeProgress(workspace: saved)
        revision = saved.revision
        if saved.revision >= controller.workspace.revision { controller.workspace = saved }
    }

    private func moveOn() {
        comparison.clear()
        responses = [:]
        drafts = [:]
        skipped = []
        modulePreferences = nil
        position += 1
        startExercise()
    }

    private func resetPart() {
        focusedNumber = nil
        visit = UUID()
        hint = false
        if let saved = drafts.removeValue(forKey: partIndex) {
            draft = saved
        } else {
            draft = Draft()
            answers = priorParts[partIndex]?.answers ?? current.map { Self.blank($0.part) } ?? []
        }
    }

    static func openSheet(_ data: Data, topicID: UUID, store: LibraryStore,
                          controller: TopicController) async throws -> PracticeSession {
        let moduleID = controller.moduleID
        let pilot = try JSONDecoder().decode(PracticePilot.self, from: data)
        let workspace = try await store.workspace(moduleID)
        guard let file = workspace.files.first(where: { $0.id == pilot.fileID }) else { throw LectureError.staleSnapshot }
        _ = try await store.practicePDF(moduleID: moduleID, file: file)
        guard workspace.revision == controller.workspace.revision else { throw LectureError.staleSnapshot }
        return try sheet(pilot, topicID: topicID, workspace: workspace)
    }

    static func sheet(_ pilot: PracticePilot, topicID: UUID, workspace: ModuleWorkspace) throws -> PracticeSession {
        try makeSession([pilot], scope: .topic(topicID), workspace: workspace, catalog: PracticeCatalog(workspace))
    }

    static func openTopic(_ topicID: UUID, store: LibraryStore, controller: TopicController,
                          supplied: [PracticePilot] = []) async throws -> PracticeSession? {
        try await openLinked(.topic(topicID), store: store, controller: controller, supplied: supplied)
    }

    static func openLinked(_ scope: PracticeScope, store: LibraryStore, controller: TopicController,
                           supplied: [PracticePilot] = [], now: Date = Date(), topicModule: Module? = nil, extra: Bool = false) async throws -> PracticeSession? {
        try await store.assertModuleEditable(moduleID: controller.moduleID)
        let workspace = try await store.workspace(controller.moduleID)
        let catalog = PracticeCatalog(workspace)
        let plan = scope == .module ? ModulePractice(catalog: catalog, record: workspace.practice, settings: workspace.practiceSettings).plan(now: now) : nil
        let sheets = catalog.sheets(for: scope).filter { plan?.includes($0) ?? true }
            .map { $0.applying(supplied, in: workspace) }
        let targets = topicModule.flatMap { module in
            module.id == controller.moduleID ? catalog.targets(in: scope, workspace: workspace, module: module) : nil
        } ?? []
        guard !sheets.isEmpty || !targets.isEmpty else { return nil }
        var checked = Set<UUID>()
        for sheet in sheets where checked.insert(sheet.fileID).inserted {
            guard let file = workspace.files.first(where: { $0.id == sheet.fileID }) else { throw LectureError.staleSnapshot }
            _ = try await store.practicePDF(moduleID: controller.moduleID, file: file)
        }
        guard controller.workspace.revision == workspace.revision else { throw LectureError.staleSnapshot }
        let session = try makeSession(sheets, scope: scope, workspace: workspace, catalog: catalog, plan: plan,
                                      waitingForFirst: sheets.isEmpty)
        session.tasks.removeAll { catalog.completion.finished.contains($0.id) }
        session.resume(catalog.completion)
        // A bounded module plan may still have another worksheet batch. Never
        // generate ahead of those remaining original questions.
        let moreSheets = plan != nil && catalog.hasUnseenWorksheet(in: scope, record: workspace.practice,
                                                                  presented: Set(session.tasks.map(\.id)))
        if !targets.isEmpty && !moreSheets {
            session.round = TopicRound(scope: scope, targets: targets, tasks: session.tasks,
                                       workspace: workspace, extra: extra)
        }
        return session.tasks.isEmpty && session.round == nil ? nil : session
    }

    private static func makeSession(_ sheets: [PracticePilot], scope: PracticeScope, workspace: ModuleWorkspace,
                                    catalog: PracticeCatalog, plan: ModulePractice.Plan? = nil, waitingForFirst: Bool = false) throws -> PracticeSession {
        let topics = catalog.members(scope)
        let name: String?
        switch scope {
        case .module: name = "Module practice"
        case .topic: name = topics.first?.title
        case .theme(let id): name = workspace.map?.themes.first { $0.id == id }?.name
        }
        var tasks = [PracticeTask]()
        var sources = [UUID: (sheet: PracticePilot, index: Int)]()
        for sheet in sheets {
            guard topics.contains(where: { $0.id == sheet.topicID }) else { throw LectureError.staleSnapshot }
            for (index, task) in try sheet.material(in: workspace).enumerated() where sources[task.id] == nil {
                if let plan, !plan.matches(task.id, sheet: sheet, index: index) { continue }
                tasks.append(task)
                sources[task.id] = (sheet, index)
            }
        }
        if let plan {
            let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            tasks = plan.ids.compactMap { byID[$0] }
            guard tasks.count == plan.count else { throw LectureError.staleSnapshot }
        }
        let before = plan == nil ? PracticeProgress(workspace: workspace, material: tasks)
                                 : PracticeProgress(workspace: workspace, linked: catalog)
        guard let name, let session = PracticeSession(scope: scope, name: name, topics: topics,
                                            tasks: tasks, before: before, waitingForFirst: waitingForFirst,
                                            check: Feedback.deterministic) else { throw LectureError.staleSnapshot }
        session.revision = workspace.revision
        session.moduleTopics = catalog.topics
        session.sheets = sheets
        session.sources = sources
        return session
    }

    func end() { if !saving { cancelGrading(); comparison.clear(); stopped = true } }
}

/// Only slot bundles can play the synthetic examples in the app.
extension PracticeSession {
    static func fixture(scope: PracticeScope, workspace: ModuleWorkspace) -> PracticeSession? {
        guard QAFixture.isQA else { return nil }
        return fixtureSession(scope: scope, workspace: workspace)
    }

    static func fixtureSession(scope: PracticeScope, workspace: ModuleWorkspace) -> PracticeSession? {
        guard let map = workspace.map, let record = workspace.practice else { return nil }
        let name: String
        let topics: [TopicMap.Topic]
        switch scope {
        case .module: return nil
        case .topic(let id):
            guard let topic = map.topics.first(where: { $0.id == id }) else { return nil }
            topics = [topic]
            name = topic.title
        case .theme(let id):
            guard let theme = map.themes.first(where: { $0.id == id }) else { return nil }
            topics = map.topics.filter { theme.topicIDs.contains($0.id) }
            name = theme.name
        }
        let progress = PracticeProgress(workspace: workspace)
        let ids = progress.summary(topics.map(\.id)).taskIDs
        return PracticeSession(scope: scope, name: name, topics: topics,
                               tasks: record.tasks.filter { ids.contains($0.id) }, before: progress,
                               check: Feedback.deterministic)
    }
}

extension PracticeSession.Feedback {
    // The answer and the suggested skill grade are separate. A partly right keyed
    // answer suggests Missed, but only a learner's confirmation saves evidence.
    func localAssessment(_ part: PracticeTask.Part, helped: Bool) -> PracticeAssessment? {
        guard let suggestion, let rubric = part.rubrics?.first, part.rubrics?.count == 1 else { return nil }
        let rating: PracticeAssessment.Rating = suggestion == .gotIt ? .correct : suggestion == .partly ? .partial : .incorrect
        let proposal: PracticeVerdict = rating == .correct ? .gotIt : .missed
        let row = PracticeObservation(rubric, proposed: helped ? nil : proposal)
        var lead = ""
        if case .solve(let content) = part.field, content.fields.first?.choice?.multiple == true {
            let hit = options.filter { $0.selected && $0.correct }.count
            let bad = options.filter { $0.selected && !$0.correct }.count
            lead = "You found \(hit) of \(options.filter(\.correct).count) right answers"
            lead += bad == 0 ? ". " : " and picked \(bad) wrong. "
        } else if options.isEmpty, marks.count > 1, rating != .correct {
            lead = "\(marks.filter { $0 }.count) of \(marks.count) are right. "
        }
        return PracticeAssessment(rating: rating, feedback: lead + part.solution, rows: [row])
    }

    private static func keyed(_ part: PracticeTask.Part, answers: [SolveAnswer]) -> Self {
        let manual = Self(marks: [])
        switch part.field {
        case .solve(let content):
            guard content.checkedContent != nil, answers.count == content.fields.count else { return manual }
            let normalized = answers.map { answer -> SolveAnswer in
                guard case .text(let value) = answer else { return answer }
                return .text(value.filter { !$0.isWhitespace && $0 != "€" })
            }
            let checked = SolveChecker.check(content, answers: normalized)
            if content.fields.first?.choice != nil {
                guard let field = checked.fields.first, !field.options.isEmpty else { return manual }
                return Self(marks: field.options.map { $0.selected == $0.correct }, options: field.options)
            }
            return Self(marks: checked.fields.map { $0.status == .correct })
        case .matching(let labels, let columns, let key):
            guard labels.count == answers.count, answers.count == key.count, columns == ["True", "False"] else { return manual }
            return Self(marks: zip(answers, key).map { $0 == .text(String($1)) })
        default: return manual
        }
    }

    /// An empty result asks for self-comparison. Avoid summarizing a partial key as a grade.
    static func deterministic(_ part: PracticeTask.Part, answers: [SolveAnswer]) -> Self {
        if part.locallyKeyed { return keyed(part, answers: answers) }
        let manual = Self(marks: [])
        switch part.field {
        case .written, .formula:
            // Example numerators do not establish mathematical equivalence.
            return manual
        case .matching(let rows, let columns, let key):
            guard validLabels(rows), validLabels(columns), key.count == rows.count,
                  answers.count == rows.count, key.allSatisfy(columns.indices.contains) else { return manual }
            var marks = [Bool]()
            for (answer, expected) in zip(answers, key) {
                guard case .text(let value) = answer, let index = Int(value),
                      columns.indices.contains(index), String(index) == value else { return manual }
                marks.append(index == expected)
            }
            return Self(marks: marks)
        case .solve(let content):
            guard content.variance == nil, answers.count == content.fields.count else { return manual }
            for (field, answer) in zip(content.fields, answers) {
                // A term may be a paraphrase. Solve also treats blank grid cells as wrong.
                if field.input?.kind == .term { return manual }
                if let grid = field.grid {
                    guard !grid.rows.joined().contains(where: { $0.kind == .term }),
                          case .grid(let rows) = answer, rows.count == grid.rows.count,
                          rows.allSatisfy({ $0.count == grid.columns.count }),
                          !rows.joined().contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    else { return manual }
                }
            }
            let result = SolveChecker.check(content, answers: answers)
            guard !result.hasInvalidInput else { return manual }
            return Self(marks: result.fields.flatMap { field in
                field.cells.isEmpty ? [field.status == .correct] : field.cells.joined().map { $0.status == .correct }
            })
        }
    }

    private static func validLabels(_ labels: [String]) -> Bool {
        let trimmed = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return !trimmed.isEmpty && !trimmed.contains("") && Set(trimmed).count == labels.count
    }
}
