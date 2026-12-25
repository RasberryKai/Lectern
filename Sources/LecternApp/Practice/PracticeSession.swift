import LecternCore
import SwiftUI

@Observable final class PracticeSession: Identifiable {
    struct Feedback {
        let marks: [Bool]
        var suggestion: PracticeVerdict? {
            guard !marks.isEmpty else { return nil }
            return marks.allSatisfy { $0 } ? .gotIt : marks.contains(true) ? .partly : .missed
        }
    }

    private(set) var variant: PracticeVariant?

    static func generated(_ variant: PracticeVariant, workspace: ModuleWorkspace) -> PracticeSession? {
        let catalog = PracticeCatalog(workspace)
        let scope = PracticeScope.topic(variant.topicID)
        guard !catalog.completion.finished.contains(variant.id), let topic = catalog.members(scope).first else { return nil }
        let session = PracticeSession(scope: scope, name: topic.title, topics: [topic], tasks: [variant.task],
                                      before: PracticeProgress(workspace: workspace, linked: catalog)) { _, _ in
            Feedback(marks: [])
        }
        session?.variant = variant
        session?.resume(catalog.completion)
        return session
    }

    let comparison = PracticeComparison()
    let id = UUID()
    let scope: PracticeScope
    let name: String
    let topics: [TopicMap.Topic]
    private(set) var tasks: [PracticeTask]
    var round: TopicRound?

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
    private var visit = UUID()
    private var completion = PracticeCompletion(nil)
    // Previously confirmed answers supply context only. They are never saved a second time.
    private var priorParts: [Int: PracticeAttempt.Response] = [:]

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
    // local check, timeout and feedback until the exercise ends.
    @Observable fileprivate final class Draft {
        var answers: [SolveAnswer] = []
        var feedback: Feedback?
        var verdict: PracticeVerdict?
        var helped = false
        var error: String?
        var local: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var loading = false
        var pending: Bool { local != nil }

        func cancel() {
            local?.cancel()
            local = nil
            loading = false
            timeout?.cancel()
            timeout = nil
        }

        func clearCheck() {
            cancel()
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
    var error: String? {
        get { draft.error }
        set { draft.error = newValue }
    }
    var checking: Bool { draft.local != nil }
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

    func cancelChecks() {
        draft.cancel()
        for other in drafts.values { other.cancel() }
        comparison.cancel()
    }

    isolated deinit { cancelChecks() }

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
        return Item(visit: visit, task: task, part: task.parts[partIndex], responses: responses.merging(priorParts) { new, _ in new }, index: partIndex,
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
              let sheet = source(for: item.task.id), !hasPendingChecks, !saving else { throw LectureError.staleSnapshot }
        saving = true
        defer { saving = false }
        let snapshot = try await store.applyParts(proposal, moduleID: controller.moduleID, pilot: sheet)
        guard snapshot.revision >= controller.workspace.revision, isCurrent(item),
              let revised = try sheet.material(in: snapshot).first(where: { $0.id == item.task.id }),
              let first = revised.visibleParts.first else { throw LectureError.staleSnapshot }
        comparison.cancel()
        // A held variant was checked against the old workspace. Never publish it after an edit.
        if let round, round.stage.waiting { round.retry() }
        controller.workspace = snapshot
        tasks[position] = revised
        if !revised.visibleParts.contains(partIndex) {
            showPart(revised.visibleParts.first { $0 > partIndex } ?? first)
        }
    }

    func submit() async {
        guard let item = current else { return }
        await startLocal(item)?.value
    }

    @discardableResult
    func startLocal(_ item: Item) -> Task<Void, Never>? {
        guard isCurrent(item), !draft.pending, !saving, feedback == nil else { return nil }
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
            work.feedback = result
            work.verdict = nil
        }
        return work.local
    }

    func revise() {
        guard !saving, let item = current, priorParts[partIndex] == nil else { return }
        comparison.cancel(item.key)
        draft.clearCheck()
        helped = true
    }

    func selectPart(_ index: Int) {
        guard let item = current, !sheets.isEmpty || variant != nil, !saving,
              item.task.visibleParts.contains(index), index != partIndex else { return }
        showPart(index)
    }

    private func showPart(_ index: Int) {
        drafts[partIndex] = draft
        partIndex = index
        resetPart()
    }

    var previouslyConfirmed: Bool { priorParts[partIndex] != nil }
    var hasAnswer: Bool { PracticeAttempt.Response(answers: answers, verdict: .partly, helped: helped).hasWork }

    func advance(save: (PracticeAttempt) async throws -> Void) async {
        guard let item = current, let verdict, !checking, !saving, feedback != nil else { return }
        let old = responses[partIndex]
        if !previouslyConfirmed {
            var response = PracticeAttempt.Response(answers: answers, verdict: verdict, helped: helped)
            if item.part.rubrics?.isEmpty == true { response.unassessed = true }
            responses[partIndex] = response
        }
        if let next = item.task.visibleParts.first(where: { responses[$0] == nil && priorParts[$0] == nil }) {
            showPart(next)
        } else if !(await completeQuestion(item, save: save)) {
            responses[partIndex] = old
        }
    }

    func skip() {
        guard !ended, !saving, responses.isEmpty else { return }
        moveOn()
    }

    func leaveQuestion(ending: Bool, save: (PracticeAttempt) async throws -> Void) async {
        guard let item = current, !saving else { return }
        if await completeQuestion(item, save: save), ending { end() }
    }

    private func completeQuestion(_ item: Item, save: (PracticeAttempt) async throws -> Void) async -> Bool {
        cancelChecks()
        let task = item.task
        error = nil
        guard task.visibleParts.contains(where: { responses[$0] != nil }) else { moveOn(); return true }
        // Keep legacy part alignment without attributing work or grades to untouched parts.
        var blank = PracticeAttempt.Response(answers: [], verdict: .partly, helped: false)
        blank.unassessed = true
        let ordered = task.visibleParts.map { responses[$0] ?? blank }
        let attempt = PracticeAttempt(sessionID: id, scope: scope, task: task, responses: ordered,
                                      ownerTopic: source(for: task.id)?.topicID ?? variant?.topicID)
        saving = true
        defer { saving = false }
        do { try await save(attempt) }
        catch {
            self.error = error.localizedDescription
            return false
        }
        finished.append(attempt)
        moveOn()
        return true
    }

    private func moveOn() {
        cancelChecks()
        responses = [:]
        drafts = [:]
        position += 1
        startExercise()
    }

    private func resetPart() {
        visit = UUID()
        hint = false
        if let saved = drafts.removeValue(forKey: partIndex) {
            draft = saved
        } else {
            draft = Draft()
            if let previous = priorParts[partIndex] {
                answers = previous.answers
                draft.feedback = Feedback(marks: [])
                draft.verdict = previous.verdict
                draft.helped = previous.helped
            } else {
                answers = current.map { Self.blank($0.part) } ?? []
            }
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
        var cited = [UUID]()
        if case .topic = scope, let module = topicModule, module.id == controller.moduleID,
           let topic = catalog.members(scope).first {
            cited = topic.visibleSkills.filter { !workspace.citations($0, module: module).isEmpty }.map(\.id)
        }
        guard !sheets.isEmpty || !cited.isEmpty else { return nil }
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
        if case .topic(let id) = scope, topicModule != nil {
            session.round = TopicRound(topic: id, tasks: session.tasks, workspace: workspace, cited: cited, extra: extra)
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
        session.sheets = sheets
        session.sources = sources
        return session
    }

    func end() { if !saving { cancelChecks(); stopped = true } }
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
    /// An empty result asks for self-comparison. Avoid summarizing a partial key as a grade.
    static func deterministic(_ part: PracticeTask.Part, answers: [SolveAnswer]) -> Self {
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
            return Self(marks: result.fields.map { $0.status == .correct })
        }
    }

    private static func validLabels(_ labels: [String]) -> Bool {
        let trimmed = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return !trimmed.isEmpty && !trimmed.contains("") && Set(trimmed).count == labels.count
    }
}
