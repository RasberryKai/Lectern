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
        guard let topic = catalog.members(scope).first else { return nil }
        let session = PracticeSession(scope: scope, name: topic.title, topics: [topic], tasks: [variant.task],
                                      before: PracticeProgress(workspace: workspace, linked: catalog)) { _, _ in
            Feedback(marks: [])
        }
        session?.variant = variant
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
        resetPart()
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
    private struct Draft {
        let answers: [SolveAnswer]
        let feedback: Feedback?
        let verdict: PracticeVerdict?
        let helped: Bool
    }
    private var drafts: [Int: Draft] = [:]
    private var stopped = false
    var ended: Bool { stopped || !tasks.indices.contains(position) }
    var answers: [SolveAnswer]
    var hint = false
    var helped = false
    var feedback: Feedback?
    var verdict: PracticeVerdict?
    var checking = false
    var loading = false
    var saving = false
    var error: String?

    // SwiftUI can evaluate a retained working view after the summary has taken over.
    // Resolve its task, part and page references together, before building child views.
    struct Item {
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
        return Item(task: task, part: task.parts[partIndex], responses: responses, index: partIndex,
                    fileID: source?.sheet.fileID, supplied: source.map { $0.sheet.hasVerifiedSolution(at: $0.index) } ?? false, pages: source.flatMap { $0.sheet.pages(at: $0.index) })
    }

    func isCurrent(_ item: Item) -> Bool {
        !ended && tasks[position].id == item.task.id && partIndex == item.index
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
              let sheet = source(for: item.task.id), !checking, !saving else { throw LectureError.staleSnapshot }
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
            drafts[partIndex] = Draft(answers: answers, feedback: feedback, verdict: verdict, helped: helped)
            showPart(revised.visibleParts.first { $0 > partIndex } ?? first)
        }
    }

    func submit() async {
        guard let item = current, !checking, !saving, feedback == nil else { return }
        checking = true
        let delay = Task {
            try await Task.sleep(for: .milliseconds(300))
            loading = true
        }
        defer {
            delay.cancel()
            checking = false
            loading = false
        }
        let result = await check(item.part, answers)
        guard isCurrent(item), !Task.isCancelled else { return }
        feedback = result
        verdict = nil
    }

    func revise() {
        comparison.cancel()
        responses[partIndex] = nil
        feedback = nil
        helped = true
        verdict = nil
        error = nil
    }

    func selectPart(_ index: Int) {
        guard let item = current, !sheets.isEmpty, !saving, !checking,
              item.task.visibleParts.contains(index), index != partIndex else { return }
        drafts[partIndex] = Draft(answers: answers, feedback: feedback, verdict: verdict, helped: helped)
        showPart(index)
    }

    private func showPart(_ index: Int) {
        partIndex = index
        resetPart()
        if let draft = drafts.removeValue(forKey: index) {
            answers = draft.answers
            feedback = draft.feedback
            verdict = draft.verdict
            helped = draft.helped
        } else if let previous = responses[index] {
            answers = previous.answers
            feedback = Feedback(marks: [])
            verdict = previous.verdict
            helped = previous.helped
        }
    }

    func advance(save: (PracticeAttempt) async throws -> Void) async {
        guard let item = current, let verdict, !checking, !saving, feedback != nil else { return }
        comparison.cancel()
        let task = item.task
        let response = PracticeAttempt.Response(answers: answers, verdict: verdict, helped: helped)
        var completed = responses
        completed[partIndex] = response
        if task.visibleParts.allSatisfy({ completed[$0] != nil }) {
            let ordered = task.visibleParts.compactMap { completed[$0] }
            guard ordered.count == task.visibleParts.count else { return }
            let attempt = PracticeAttempt(sessionID: id, scope: scope, task: task, responses: ordered,
                                          ownerTopic: source(for: task.id)?.topicID)
            saving = true
            defer { saving = false }
            do { try await save(attempt) }
            catch {
                self.error = error.localizedDescription
                return
            }
            finished.append(attempt)
            moveOn()
            return
        } else {
            responses = completed
            if let next = task.visibleParts.first(where: { responses[$0] == nil }) { showPart(next) }
        }
    }

    func skip() {
        guard !ended, !checking, !saving else { return }
        moveOn()
    }

    private func moveOn() {
        responses = [:]
        drafts = [:]
        position += 1
        partIndex = tasks.indices.contains(position) ? tasks[position].visibleParts.first ?? 0 : 0
        resetPart()
    }

    private func resetPart() {
        comparison.cancel()
        feedback = nil
        self.verdict = nil
        hint = false
        helped = false
        error = nil
        answers = current.map { Self.blank($0.part) } ?? []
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
        if case .topic(let id) = scope, topicModule != nil {
            session.round = TopicRound(topic: id, tasks: session.tasks, workspace: workspace, cited: cited, extra: extra)
        }
        return session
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

    func end() { if !saving { comparison.cancel(); stopped = true } }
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
